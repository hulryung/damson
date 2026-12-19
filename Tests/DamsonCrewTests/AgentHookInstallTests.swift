import XCTest
@testable import DamsonCrew

/// Installing status hooks into files the user may already own. The rule under test is the
/// same one ToolInstall keeps: never lose something that is not ours.
final class AgentHookInstallTests: XCTestCase {
    private let script = "/Users/x/Library/Application Support/Damson/agent-hooks/damson-agent-report"

    private func json(_ text: String) -> Data { Data(text.utf8) }

    private func commands(_ groups: Any?) -> [String] {
        (groups as? [[String: Any]] ?? []).flatMap { group in
            (group["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String }
        }
    }

    func testCommandQuotesThePath() {
        XCTAssertEqual(AgentHookInstall.command(script: script, state: "idle"),
                       "'\(script)' idle")
        XCTAssertEqual(AgentHookInstall.command(script: "/a/it's", state: "running", json: true),
                       "'/a/it'\\''s' running --json")
    }

    func testCodexHooksFromNothing() throws {
        let root = try AgentHookInstall.mergedCodexHooks(existing: nil, script: script)
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        XCTAssertEqual(Set(hooks.keys), ["SessionStart", "UserPromptSubmit", "PermissionRequest",
                                         "PostToolUse", "Stop", "SessionEnd"])
        XCTAssertEqual(commands(hooks["PermissionRequest"]), ["'\(script)' waiting"])
        XCTAssertEqual(commands(hooks["Stop"]), ["'\(script)' idle"])
        XCTAssertEqual(commands(hooks["SessionEnd"]), ["'\(script)' clear"])
    }

    func testCodexMergeKeepsTheUsersHooksAndReplacesOurs() throws {
        let existing = json("""
        {"description": "mine",
         "hooks": {
           "Stop": [{"hooks": [{"type": "command", "command": "say done"}]},
                    {"hooks": [{"type": "command", "command": "'/old/damson-agent-report' completed"}]}],
           "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "./check"}]}]}}
        """)
        let root = try AgentHookInstall.mergedCodexHooks(existing: existing, script: script)
        XCTAssertEqual(root["description"] as? String, "mine")
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        XCTAssertEqual(commands(hooks["Stop"]), ["say done", "'\(script)' idle"])
        XCTAssertEqual(commands(hooks["PreToolUse"]), ["./check"])
    }

    func testAntigravityHooksLiveUnderOneNamedKey() throws {
        let existing = json(#"{"lint": {"PostToolUse": []}, "damson-status": {"Stop": []}}"#)
        let root = try AgentHookInstall.mergedAntigravityHooks(existing: existing, script: script)
        XCTAssertNotNil(root["lint"])
        let ours = try XCTUnwrap(root[AgentHookInstall.antigravityHookName] as? [String: Any])
        XCTAssertEqual(Set(ours.keys), ["SessionStart", "PreInvocation", "Stop"])
        let pre = try XCTUnwrap(ours["PreInvocation"] as? [[String: Any]])
        XCTAssertEqual(pre.first?["command"] as? String, "'\(script)' running --json")
    }

    func testAFileThatIsNotAnObjectIsRefused() {
        XCTAssertThrowsError(try AgentHookInstall.mergedCodexHooks(existing: json("[1, 2"), script: script))
        XCTAssertThrowsError(try AgentHookInstall.mergedAntigravityHooks(existing: json("[]"), script: script))
        // An empty file is a fresh start, not damage.
        XCTAssertNoThrow(try AgentHookInstall.mergedCodexHooks(existing: json(" \n"), script: script))
    }

    func testInstallWritesOnceAndThenReportsNoChange() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("agent-hooks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("nested/hooks.json")
        let merge: (Data?) throws -> [String: Any] = {
            try AgentHookInstall.mergedCodexHooks(existing: $0, script: self.script)
        }
        XCTAssertTrue(try AgentHookInstall.install(into: file, merge: merge))
        XCTAssertFalse(try AgentHookInstall.install(into: file, merge: merge))

        let source = dir.appendingPathComponent("report.sh")
        try Data("#!/bin/sh\n".utf8).write(to: source)
        let installed = dir.appendingPathComponent("bin/damson-agent-report")
        XCTAssertTrue(try AgentHookInstall.installScript(from: source, to: installed))
        XCTAssertFalse(try AgentHookInstall.installScript(from: source, to: installed))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installed.path))
    }
}
