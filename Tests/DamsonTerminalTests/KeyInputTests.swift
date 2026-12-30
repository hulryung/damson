import AppKit
import XCTest
@testable import DamsonTerminal

/// Keys that used to reach the program in the wrong form, or not at all.
final class KeyInputTests: XCTestCase {
    private final class Backend: SessionIOBackend {
        var onData: ((Data) -> Void)?
        var onExit: ((Int32) -> Void)?
        var written = Data()
        func spawn(argv: [String], env: [String: String], cwd: String?, cols: Int, rows: Int) throws {}
        func write(_ data: Data) { written.append(data) }
        func resize(cols: Int, rows: Int) {}
        func terminate() {}
        var childWorkingDirectory: String? { nil }
        var isRunningForegroundJob: Bool { false }
        func take() -> String {
            defer { written.removeAll() }
            return String(decoding: written, as: UTF8.self).replacingOccurrences(of: "\u{1B}", with: "ESC ")
        }
    }

    private func text(_ key: FunctionKey?, shift: Bool = false, option: Bool = false, control: Bool = false) -> String? {
        key.map { String(decoding: $0.sequence(shift: shift, option: option, control: control), as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}", with: "ESC ") }
    }

    func testFunctionKeysFollowXterm() {
        let codes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        XCTAssertEqual(codes.map { text(FunctionKey(keyCode: $0)) }, [
            "ESC OP", "ESC OQ", "ESC OR", "ESC OS", "ESC [15~", "ESC [17~", "ESC [18~", "ESC [19~",
            "ESC [20~", "ESC [21~", "ESC [23~", "ESC [24~",
        ])
        XCTAssertEqual(text(FunctionKey(keyCode: 122), shift: true), "ESC [1;2P")
        XCTAssertEqual(text(FunctionKey(keyCode: 96), control: true), "ESC [15;5~")
        XCTAssertNil(FunctionKey(keyCode: 0))
    }

    func testCursorKeyModeIsTrackedReportedRestoredAndReset() {
        let backend = Backend()
        let session = DamsonSession(config: DamsonConfig(), backend: backend)
        session.writeCursorKey(0x41)
        XCTAssertEqual(backend.take(), "ESC [A")
        backend.onData?(Data("\u{1B}[?1h\u{1B}[?1$p".utf8))
        XCTAssertEqual(backend.take(), "ESC [?1;1$y")
        session.writeCursorKey(0x41)
        XCTAssertEqual(backend.take(), "ESC OA")
        XCTAssertTrue(String(decoding: session.stateRestorationPreamble(), as: UTF8.self).contains("\u{1B}[?1h"))
        backend.onData?(Data("\u{1B}c".utf8))
        XCTAssertFalse(session.applicationCursorKeys)
    }

    /// Through the view's own keyDown, as AppKit delivers them.
    @MainActor
    func testKeysTypedIntoTheView() throws {
        guard MetalDevice.shared != nil else { throw XCTSkip("Metal device unavailable") }
        _ = NSApplication.shared
        let backend = Backend()
        let session = DamsonSession(config: DamsonConfig(), backend: backend)
        let view = DamsonSurfaceView(session: session)
        func press(_ keyCode: UInt16, _ chars: String, _ flags: NSEvent.ModifierFlags = []) throws -> String {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
                context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode))
            view.keyDown(with: event)
            return backend.take()
        }
        XCTAssertEqual(try press(96, "\u{F708}", .function), "ESC [15~")
        XCTAssertEqual(try press(51, "\u{7F}", .option), "ESC \u{7F}")

        view.doCommand(by: #selector(NSResponder.moveUp(_:)))
        view.doCommand(by: #selector(NSResponder.scrollToBeginningOfDocument(_:)))
        XCTAssertEqual(backend.take(), "ESC [AESC [H")
        backend.onData?(Data("\u{1B}[?1h".utf8))
        view.doCommand(by: #selector(NSResponder.moveUp(_:)))
        view.doCommand(by: #selector(NSResponder.scrollToEndOfDocument(_:)))
        XCTAssertEqual(backend.take(), "ESC OAESC OF")
    }

    /// An underline color is not drawn, but it must not be read as other attributes.
    func testUnderlineColorLeavesTheRestOfThePenAlone() {
        let grid = Grid(cols: 10, rows: 2, pen: CellAttrs(fg: .default))
        grid.applySGR([31, 4, 58, 2, 0, 255, 0, 1])
        XCTAssertEqual(grid.pen, CellAttrs(fg: .palette(1), bold: true, underline: true))
        grid.applySGR([58, 5, 7, 59])
        XCTAssertEqual(grid.pen, CellAttrs(fg: .palette(1), bold: true, underline: true))
    }
}
