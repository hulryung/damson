import XCTest
@testable import DamsonTerminal

/// OSC 52: a program puts text on the clipboard, and can never read it back.
final class ClipboardWriteTests: XCTestCase {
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
    }

    /// What reached the clipboard, and what was sent back to the program.
    private func run(_ output: String, allowed: Bool = true) -> (copied: [String], reply: Data) {
        let backend = Backend()
        var config = DamsonConfig()
        config.allowClipboardWrite = allowed
        let session = DamsonSession(config: config, backend: backend)
        var copied: [String] = []
        session.onClipboardWrite = { copied.append($0) }
        withExtendedLifetime(session) { backend.onData?(Data(output.utf8)) }
        return (copied, backend.written)
    }

    private func osc(_ payload: String, selection: String = "c", end: String = "\u{07}") -> String {
        "\u{1b}]52;\(selection);\(payload)\(end)"
    }

    private func base64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }

    func testWritesTheDecodedText() {
        XCTAssertEqual(run(osc(base64("한글 and\nlines"))).copied, ["한글 and\nlines"])
        XCTAssertEqual(run(osc(base64("st"), end: "\u{1b}\\")).copied, ["st"])
        XCTAssertEqual(run(osc(base64("tmux"), selection: "")).copied, ["tmux"])
    }

    func testLongTextSurvives() {
        let long = String(repeating: "0123456789", count: 20_000)
        XCTAssertEqual(run(osc(base64(long))).copied, [long])
    }

    func testReadingIsNeverAnswered() {
        let r = run(osc("?"))
        XCTAssertTrue(r.copied.isEmpty)
        XCTAssertTrue(r.reply.isEmpty)
    }

    func testBadOrEmptyTextLeavesTheClipboardAlone() {
        for payload in ["", "!", "not base64", Data([0xFF, 0xFE]).base64EncodedString()] {
            XCTAssertTrue(run(osc(payload)).copied.isEmpty, payload)
        }
    }

    func testOffMeansOff() {
        XCTAssertTrue(run(osc(base64("x")), allowed: false).copied.isEmpty)
        XCTAssertFalse(DamsonConfig().allowClipboardWrite, "an embedder opts in")
    }

    /// A theme change under vim must not turn its insert-mode bar back into a block.
    func testAnUnrelatedConfigChangeKeepsTheProgramsCursorShape() {
        let backend = Backend()
        let session = DamsonSession(config: DamsonConfig(), backend: backend)
        backend.onData?(Data("\u{1b}[6 q".utf8))
        var config = session.config
        config.theme = .solarizedLight
        session.updateConfig(config)
        XCTAssertEqual(session.grid.cursorShape, .bar)
        config.cursorShape = .underline
        session.updateConfig(config)
        XCTAssertEqual(session.grid.cursorShape, .underline)
    }
}
