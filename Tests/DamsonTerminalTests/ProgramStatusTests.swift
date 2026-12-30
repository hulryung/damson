import XCTest
@testable import DamsonTerminal

/// OSC 7501, the program status protocol.
final class ProgramStatusTests: XCTestCase {
    private final class Backend: SessionIOBackend {
        var onData: ((Data) -> Void)?
        var onExit: ((Int32) -> Void)?
        var written = Data()
        var isRunningForegroundJob = false
        var foregroundPID: pid_t?
        func spawn(argv: [String], env: [String: String], cwd: String?, cols: Int, rows: Int) throws {}
        func write(_ data: Data) { written.append(data) }
        func resize(cols: Int, rows: Int) {}
        func terminate() {}
        var childWorkingDirectory: String? { nil }
    }

    private let backend = Backend()
    private lazy var session = DamsonSession(config: DamsonConfig(), backend: backend)

    private func feed(_ text: String) {
        _ = session
        backend.onData?(Data(text.utf8))
    }
    private func report(_ body: String) { feed("\u{1B}]7501;\(body)\u{1B}\\") }
    private func b64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }

    private func parsed(_ body: String) -> ProgramStatus? {
        if case .report(_, let status)? = ProgramStatus.parse(body) { return status }
        return nil
    }

    // MARK: Parsing

    func testAReportCarriesStateKindAndMessage() {
        XCTAssertEqual(ProgramStatus.parse("state=blocked:kind=permission:id=a/b:msg=\(b64("테스트 실행?"))"),
                       .report(id: "a/b", ProgramStatus(state: .blocked, kind: .permission, message: "테스트 실행?")))
        // `kind` means nothing outside `blocked`.
        XCTAssertEqual(parsed("state=working:kind=auth"), ProgramStatus(state: .working))
        // Padding is optional.
        XCTAssertEqual(parsed("state=done:msg=b2s")?.message, "ok")
    }

    func testMalformedPairsAndUnknownKeysAreSkippedAndTheLastValueWins() {
        XCTAssertEqual(parsed("junk:Bad=1::state=idle:future=x:state=working:progress=250"), ProgramStatus(state: .working))
    }

    func testReportsThatMustBeIgnoredWhole() {
        for body in ["", "kind=auth", "state=sleeping", "state=done:msg=a", "state=done:msg=\(b64("a\nb"))",
                     "state=done:msg=\(b64("a\u{9B}b"))", "state=done:title=\(b64("\u{1B}[31m"))",
                     "state=done:msg=/w==", "state=done:id=", "state=done:id=a//b", "state=done:id=1/2/3/4/5/6/7/8/9",
                     "state=done:id=\(String(repeating: "x", count: 33))",
                     "state=done:msg=\(b64(String(repeating: "x", count: 2049)))",
                     "state=done:\(String(repeating: "k", count: 17))=1",
                     "state=done:" + String(repeating: "x=1:", count: 1100)] {
            XCTAssertNil(ProgramStatus.parse(body), String(body.prefix(60)))
        }
        XCTAssertNotNil(parsed("state=done:msg=\(b64(String(repeating: "x", count: 2048)))"))
    }

    func testAMessageCannotDisguiseItsLine() {
        XCTAssertEqual(parsed("state=done:msg=\(b64("a\u{202E}b\u{200B}c\u{2028}d 👩‍💻"))")?.message, "abc d 👩‍💻")
    }

    // MARK: Session

    func testQueryIsAnswered() {
        report("?")
        XCTAssertEqual(String(decoding: backend.written, as: UTF8.self),
                       "\u{1B}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\u{1B}\\")
    }

    func testStatesMapOntoAgentStates() {
        for (state, expected) in [("idle", ReportedAgentState.idle), ("working", .running), ("blocked", .waiting),
                                  ("done", .completed), ("error", .failed)] {
            report("state=\(state)")
            XCTAssertEqual(session.reportedAgentState, expected)
        }
        report("state=clear")
        XCTAssertNil(session.reportedAgentState)
    }

    func testAReplacedReportDropsWhatItOmits() {
        report("state=blocked:kind=question")
        XCTAssertEqual(session.agentReport?.message, "question")
        report("state=blocked:kind=question:msg=\(b64("Which one?"))")
        XCTAssertEqual(session.agentReport?.message, "Which one?")
        report("state=blocked")
        XCTAssertNil(session.agentReport?.message)
    }

    func testWorkersAndTheProgramAddUpToOneState() {
        report("state=idle")
        report("state=working:id=w/1")
        XCTAssertEqual(session.reportedAgentState, .running)
        report("state=blocked:id=w/2")
        XCTAssertEqual(session.reportedAgentState, .waiting)
        report("state=clear:id=w/2")
        report("state=error:id=w/1")
        // The program speaks for itself once no worker is active…
        XCTAssertEqual(session.reportedAgentState, .idle)
        // …and a clear of the parent takes its workers along.
        report("state=blocked:id=w/3")
        report("state=blocked:id=wide")
        report("state=clear:id=w")
        report("state=clear:id=wide")
        XCTAssertEqual(session.reportedAgentState, .idle)
    }

    func testPromptEndsActivityAndTheNextCommandEndsAResult() {
        report("state=working")
        feed("\u{1B}]133;A\u{7}")
        XCTAssertNil(session.reportedAgentState)
        report("state=done")
        feed("\u{1B}]133;A\u{7}")
        XCTAssertEqual(session.reportedAgentState, .completed)
        feed("\u{1B}]133;C\u{7}")
        XCTAssertNil(session.reportedAgentState)
    }

    func testTheProgramsOwnStatusWinsOverAHooksReport() {
        report("state=blocked")
        feed("\u{1B}]777;damson;agent;running\u{7}")
        XCTAssertEqual(session.reportedAgentState, .waiting)
        report("state=clear")
        XCTAssertEqual(session.reportedAgentState, .running)
    }

    func testResetClearsButTheAlternateScreenDoesNot() {
        report("state=working")
        feed("\u{1B}[?1049h\u{1B}[?1049l\u{1B}[!p")
        XCTAssertEqual(session.reportedAgentState, .running)
        feed("\u{1B}c")
        XCTAssertNil(session.reportedAgentState)
    }

    func testAResultOutlivesItsProgramUntilSomethingElseRuns() throws {
        let finished = Process()
        finished.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try finished.run()
        finished.waitUntilExit()
        backend.foregroundPID = finished.processIdentifier   // reaped: no such group

        report("state=working")
        XCTAssertNil(session.reportedAgentState)
        report("state=error")
        XCTAssertEqual(session.reportedAgentState, .failed)
        backend.isRunningForegroundJob = true
        XCTAssertNil(session.reportedAgentState)
    }

    func testTheOldestRecordMakesRoom() {
        var records = ProgramStatusRecords()
        for i in 0...ProgramStatusRecords.limit {
            records.set(id: "\(i)", ProgramStatus(state: .working), at: Date(), owner: nil)
        }
        XCTAssertEqual(records.records.count, ProgramStatusRecords.limit)
        XCTAssertNil(records.records["0"])
        XCTAssertNotNil(records.records["1"])
    }
}
