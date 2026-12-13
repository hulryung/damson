import AppKit
import Metal
import XCTest
@testable import DamsonTerminal

final class LinkClickTests: XCTestCase {
    @MainActor
    func testCommandClickWithMouseReporting() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Requires Metal") }
        _ = NSApplication.shared
        let backend = OutputDumpReplayTests.FakeBackend()
        let session = DamsonSession(config: DamsonConfig(), backend: backend)
        let view = DamsonSurfaceView(session: session)
        var opened: [URL] = []
        session.onURLClick = { opened.append($0) }
        session.resize(cols: 40, rows: 10)
        backend.onData?(Data("\u{1b}[?1002hhttps://example.com/test".utf8))
        XCTAssertEqual(session.mouseReportingMode, 1002)
        func event(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        view.mouseDown(with: try event(.leftMouseDown, []))
        view.mouseUp(with: try event(.leftMouseUp, []))
        XCTAssertTrue(opened.isEmpty)
        let down = try event(.leftMouseDown, .command)
        let up = try event(.leftMouseUp, .command)
        view.mouseDown(with: down)
        view.mouseUp(with: up)
        XCTAssertEqual(opened.map(\.absoluteString), ["https://example.com/test"])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("문서-\(UUID()).txt")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        backend.onData?(Data("\u{1b}[2J\u{1b}[H\(file.path)".utf8))
        view.mouseDown(with: down)
        view.mouseUp(with: up)
        XCTAssertEqual(opened.count, 2)
        XCTAssertEqual(opened.last?.path, file.standardizedFileURL.path)
        let menu = try XCTUnwrap(view.menu(for: try event(.rightMouseDown, [])))
        XCTAssertEqual((menu.item(withTitle: "Open File")?.representedObject as? URL)?.path, opened.last?.path)
    }
}
