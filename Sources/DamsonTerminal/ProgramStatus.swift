import Foundation

/// OSC 7501, the program status protocol: a program says whether it is working, waiting for
/// the user, or finished. https://control-codes.page/proposals/osc-7501/
///
/// Everything in a report is untrusted: whatever can print to the terminal can send one. So
/// it only ever becomes a badge and a line of cleaned text, and is never sent back.
public struct ProgramStatus: Equatable {
    public enum State: String, CaseIterable {
        case idle, working, done, blocked, error
    }

    public enum Kind: String, CaseIterable {
        case permission, question, auth
    }

    public enum Command: Equatable {
        case query
        /// nil clears every record.
        case clear(id: String?)
        /// A nil id is the root record: the program itself, not one of its workers.
        case report(id: String?, ProgramStatus)
    }

    public let state: State
    /// Only with `blocked`.
    public let kind: Kind?
    public let message: String?

    public init(state: State, kind: Kind? = nil, message: String? = nil) {
        self.state = state
        self.kind = kind
        self.message = message
    }

    /// The answer to a query: what damson accepts.
    static let queryReply = "\u{1B}]7501;?:states=\(State.allCases.map(\.rawValue).joined(separator: ","))"
        + ":kinds=\(Kind.allCases.map(\.rawValue).joined(separator: ","))\u{1B}\\"

    /// Parse the part after `OSC 7501 ;`. nil when the report must be ignored whole.
    public static func parse(_ body: String) -> Command? {
        if body == "?" { return .query }
        // 4096 covers the whole sequence: `ESC ] 7501 ;` and `ESC \` take nine bytes.
        guard body.utf8.count <= 4096 - 9 else { return nil }

        var values: [String: String] = [:]
        for pair in body.split(separator: ":") {
            guard let equals = pair.firstIndex(of: "=") else { continue }
            let key = pair[..<equals], value = pair[pair.index(after: equals)...]
            guard key.utf8.count <= 16 else { return nil }
            guard !key.isEmpty, key.utf8.allSatisfy({ (0x61...0x7A).contains($0) }),
                  value.utf8.allSatisfy(isValueByte) else { continue }
            values[String(key)] = String(value)
        }

        // A bad id drops the report rather than the pair: without it the report would be
        // taken for the root's.
        let id = values["id"]
        if let id, !isValidID(id) { return nil }
        guard let name = values["state"] else { return nil }
        if name == "clear" { return .clear(id: id) }
        guard let state = State(rawValue: name) else { return nil }

        var message: String?
        if let encoded = values["msg"] {
            guard let text = decode(encoded, maxEncoded: 2732, maxDecoded: 2048) else { return nil }
            message = text.isEmpty ? nil : text
        }
        // damson does not show the title, but a report with a bad one is still a bad report.
        if let encoded = values["title"], decode(encoded, maxEncoded: 256, maxDecoded: 192) == nil { return nil }

        return .report(id: id, ProgramStatus(
            state: state, kind: state == .blocked ? values["kind"].flatMap(Kind.init) : nil, message: message))
    }

    private static func isValueByte(_ b: UInt8) -> Bool {
        switch b {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true
        default: return "_.,+/=-".utf8.contains(b)
        }
    }

    private static func isValidID(_ id: String) -> Bool {
        let segments = id.split(separator: "/", omittingEmptySubsequences: false)
        return id.utf8.count <= 128 && segments.count <= 8
            && segments.allSatisfy { (1...32).contains($0.utf8.count) }
    }

    /// nil when the text is oversized, is not base64 of UTF-8, or holds a control character.
    private static func decode(_ encoded: String, maxEncoded: Int, maxDecoded: Int) -> String? {
        guard encoded.utf8.count <= maxEncoded else { return nil }
        var padded = encoded
        while padded.hasSuffix("=") { padded.removeLast() }
        padded += String(repeating: "=", count: (4 - padded.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), data.count <= maxDecoded,
              let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        return clean(text)
    }

    /// Drop what is invisible or reorders the text around it, so a message cannot disguise
    /// the line it is shown in. The joiners stay: emoji and some scripts need them.
    private static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .format where scalar.value != 0x200C && scalar.value != 0x200D: continue
            case .lineSeparator, .paragraphSeparator: out.append(" ")
            default: out.append(scalar)
            }
        }
        return String(out)
    }
}

/// The program status records of one terminal, and the one state they add up to.
struct ProgramStatusRecords {
    static let limit = 256

    struct Record: Equatable {
        let status: ProgramStatus
        let receivedAt: Date
        /// See `AgentReport.ownerProcessGroup`.
        let owner: pid_t?
        fileprivate let order: UInt64
    }

    /// Keyed by id; the root is "".
    private(set) var records: [String: Record] = [:]
    private var counter: UInt64 = 0

    mutating func set(id: String?, _ status: ProgramStatus, at date: Date, owner: pid_t?) {
        let key = id ?? ""
        if records[key] == nil, records.count >= Self.limit,
           let oldest = records.min(by: { $0.value.order < $1.value.order })?.key {
            records[oldest] = nil
        }
        counter += 1
        records[key] = Record(status: status, receivedAt: date, owner: owner, order: counter)
    }

    /// Clearing a record clears its children; nil clears all.
    mutating func clear(id: String?) {
        guard let id else { records.removeAll(); return }
        records = records.filter { $0.key != id && !$0.key.hasPrefix(id + "/") }
    }

    /// A shell prompt: the program that was working, waiting or resting is over. What it
    /// finished with stays to be seen.
    mutating func promptStarted() {
        records = records.filter { $0.value.status.state.isResult }
    }

    /// A new command makes the last one's result old news.
    mutating func commandStarted() {
        records = records.filter { !$0.value.status.state.isResult }
    }

    /// Drop records whose program is gone. A result outlives its program, but only until
    /// something else runs: without shell integration nothing else would ever retire it.
    mutating func dropStale(anotherJobRuns: () -> Bool,
                            groupExists: (pid_t) -> Bool = AgentReport.processGroupExists) {
        let dead = records.filter { !($0.value.owner.map(groupExists) ?? true) }
        guard !dead.isEmpty else { return }
        let keepResults = !anotherJobRuns()
        for (key, record) in dead where !(keepResults && record.status.state.isResult) { records[key] = nil }
    }

    /// What the pane as a whole is doing. A worker that is blocked needs the user whatever
    /// the rest do, and one still working means the work goes on; otherwise the program
    /// speaks for itself, and its workers only when it says nothing.
    var summary: Record? {
        func latest(_ state: ProgramStatus.State) -> Record? {
            records.values.filter { $0.status.state == state }.max { $0.order < $1.order }
        }
        return latest(.blocked) ?? latest(.working) ?? records[""]
            ?? latest(.error) ?? latest(.done) ?? latest(.idle)
    }
}

extension ProgramStatus.State {
    /// `done` and `error` describe finished work, so they outlive the program.
    var isResult: Bool { self == .done || self == .error }

    var agentState: ReportedAgentState {
        switch self {
        case .idle: return .idle
        case .working: return .running
        case .blocked: return .waiting
        case .done: return .completed
        case .error: return .failed
        }
    }
}
