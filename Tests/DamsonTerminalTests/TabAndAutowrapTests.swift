import XCTest
@testable import DamsonTerminal

/// Cursor controls a cell-diffing renderer leans on: backward/forward tabulation (CBT/CHT),
/// the tab-stop reset (DECST8C), repeat (REP) and autowrap (DECAWM).
///
/// Field report: Antigravity CLI (Bubble Tea) showed a message line two or three times over.
/// Its renderer moves along a row by whichever sequence is shortest, and from column 104 to
/// column 65 that is `CSI 5 Z` — back five tab stops. Ignored, the text that followed was
/// written at column 104 instead, ran into the right margin and wrapped, so the cursor ended
/// a row lower than the program believed and every later frame was drawn one row down, over
/// a copy of itself. Captured from a real session with DAMSON_DUMP_OUTPUT on 2026-11-30.
final class TabAndAutowrapTests: XCTestCase {
    private final class CapturingBackend: SessionIOBackend {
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

    private func session(cols: Int = 106, rows: Int = 10) -> (DamsonSession, CapturingBackend) {
        let backend = CapturingBackend()
        let s = DamsonSession(config: DamsonConfig(), backend: backend)
        s.resize(cols: cols, rows: rows)
        return (s, backend)
    }

    private func feed(_ b: CapturingBackend, _ s: String) { b.onData?(Data(s.utf8)) }

    private func text(_ s: DamsonSession, row: Int) -> String {
        var line = ""
        for c in s.grid.row(row) where !c.isContinuation && !c.isWideSpacer { line.append(c.char) }
        while line.hasSuffix(" ") { line.removeLast() }
        return line
    }

    // MARK: - CBT / CHT

    /// The sequence from the capture, verbatim: park at column 104, go down a row, tab back
    /// five stops and patch six cells.
    func testBackwardTabulationFromTheCapturedFrame() {
        let (s, b) = session()
        feed(b, "\u{1B}[104G\n\u{1B}[5Znsumpt\n")
        XCTAssertEqual(text(s, row: 1), String(repeating: " ", count: 64) + "nsumpt",
                       "five stops back from column 104 is column 65")
        XCTAssertEqual(text(s, row: 2), "", "nothing may wrap onto the next row")
        XCTAssertEqual(s.grid.cursorRow, 2, "one LF before, one after: the cursor is on row 2")
    }

    func testBackwardTabulationDefaultsToOneStopAndStopsAtTheMargin() {
        let (s, b) = session()
        feed(b, "\u{1B}[20G\u{1B}[Z")
        XCTAssertEqual(s.grid.cursorCol, 16)
        feed(b, "\u{1B}[99Z")
        XCTAssertEqual(s.grid.cursorCol, 0)
    }

    func testForwardTabulation() {
        let (s, b) = session()
        feed(b, "\u{1B}[2IX")
        XCTAssertEqual(text(s, row: 0), String(repeating: " ", count: 16) + "X")
        feed(b, "\u{1B}[99I")
        XCTAssertEqual(s.grid.cursorCol, 105, "past the last stop the cursor rests on the margin")
    }

    /// `CSI ? 5 W` puts a stop back on every eighth column — Bubble Tea sends it at startup so
    /// that its tab arithmetic holds whatever the previous program left behind.
    func testDECST8CRestoresTheDefaultStops() {
        let (s, b) = session()
        feed(b, "\u{1B}[3g\u{1B}[?5W\tX")
        XCTAssertEqual(text(s, row: 0), String(repeating: " ", count: 8) + "X")
    }

    // MARK: - REP

    func testRepeatWritesThePrecedingCharacterAgain() {
        let (s, b) = session()
        feed(b, "ab\u{1B}[3b-\u{1B}[b")
        XCTAssertEqual(text(s, row: 0), "abbbb--")
    }

    func testRepeatCarriesAWideCharacterAtItsFullWidth() {
        let (s, b) = session()
        feed(b, "가\u{1B}[2b")
        XCTAssertEqual(text(s, row: 0), "가가가")
        XCTAssertEqual(s.grid.cursorCol, 6)
    }

    // MARK: - DECAWM

    /// With autowrap off, text that runs past the margin stays on its row: each further
    /// character replaces the last cell. The same renderer brackets every row in `?7l`/`?7h`.
    func testAutowrapOffKeepsOverflowOnTheRow() {
        let (s, b) = session(cols: 5, rows: 4)
        feed(b, "\u{1B}[?7labcdefg")
        XCTAssertEqual(text(s, row: 0), "abcdg")
        XCTAssertEqual(text(s, row: 1), "")
        XCTAssertEqual(s.grid.cursorRow, 0)
        XCTAssertEqual(s.grid.cursorCol, 4)
    }

    func testAutowrapOnAgainWrapsAsBefore() {
        let (s, b) = session(cols: 5, rows: 4)
        feed(b, "\u{1B}[?7l\u{1B}[?7habcdefg")
        XCTAssertEqual(text(s, row: 0), "abcde")
        XCTAssertEqual(text(s, row: 1), "fg")
    }

    /// Filling the row with autowrap off and turning it back on must not leave a wrap armed:
    /// the next character belongs on the margin, not at the start of the next row.
    func testNoWrapIsLeftPendingFromARowFilledWithAutowrapOff() {
        let (s, b) = session(cols: 5, rows: 4)
        feed(b, "\u{1B}[?7labcde\u{1B}[?7hX")
        XCTAssertEqual(text(s, row: 0), "abcdX")
        XCTAssertEqual(text(s, row: 1), "")
    }

    /// A wide character with one cell left cannot be drawn there and may not move down.
    func testAWideCharacterThatDoesNotFitIsDroppedWithAutowrapOff() {
        let (s, b) = session(cols: 5, rows: 4)
        feed(b, "\u{1B}[?7labcd가")
        XCTAssertEqual(text(s, row: 0), "abcd")
        XCTAssertEqual(text(s, row: 1), "")
        XCTAssertEqual(s.grid.cursorRow, 0)
    }

    func testAutowrapStateIsReported() {
        let (s, b) = session()
        _ = s
        feed(b, "\u{1B}[?7$p")
        XCTAssertEqual(String(decoding: b.written, as: UTF8.self), "\u{1B}[?7;1$y")
        b.written.removeAll()
        feed(b, "\u{1B}[?7l\u{1B}[?7$p")
        XCTAssertEqual(String(decoding: b.written, as: UTF8.self), "\u{1B}[?7;2$y")
    }

    func testAFullResetTurnsAutowrapBackOn() {
        let (s, b) = session(cols: 5, rows: 4)
        feed(b, "\u{1B}[?7l\u{1B}cabcdefg")
        XCTAssertEqual(text(s, row: 1), "fg")
    }
}
