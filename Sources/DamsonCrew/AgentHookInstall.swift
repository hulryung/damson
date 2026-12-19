import Foundation

/// Wiring agents that publish no session record — Codex, Antigravity — to damson's status
/// badge.
///
/// Claude Code writes its own record and needs none of this. The others only offer
/// lifecycle hooks, so damson installs one small script and registers it for the moments
/// that change what the pane should say. The script writes an `OSC 777 ; damson ; agent`
/// report (docs/WORKBENCH.md) to the pane's terminal.
///
/// Both tools keep their hooks in a JSON file the user may already own, so every edit here
/// is a merge: entries damson did not write are kept as they are, and a file that does not
/// parse is refused rather than replaced.
public enum AgentHookInstall {
    /// File name of the installed script; also how damson recognises its own entries.
    public static let scriptName = "damson-agent-report"

    /// The key damson's hooks live under in Antigravity's file, where every hook is named.
    public static let antigravityHookName = "damson-status"

    public enum Failure: LocalizedError, Equatable {
        case unreadable(String)

        public var errorDescription: String? {
            switch self {
            case .unreadable(let path):
                return "\(path) is not a JSON object damson can merge into. "
                    + "Fix or move it, then try again."
            }
        }
    }

    /// The shell command a hook runs. The path is single-quoted: it sits under
    /// "Application Support".
    public static func command(script: String, state: String, json: Bool = false) -> String {
        "'" + script.replacingOccurrences(of: "'", with: "'\\''") + "' " + state
            + (json ? " --json" : "")
    }

    // MARK: Codex — ~/.codex/hooks.json

    /// Event → state. `PostToolUse` is what takes the pane back out of `waiting` once an
    /// approval has been answered; Codex has no event for the answer itself.
    static let codexEvents: [(event: String, state: String)] = [
        ("SessionStart", "idle"),
        ("UserPromptSubmit", "running"),
        ("PermissionRequest", "waiting"),
        ("PostToolUse", "running"),
        ("Stop", "idle"),
        ("SessionEnd", "clear"),
    ]

    /// `existing` with damson's hooks added, replacing any earlier damson entries.
    public static func mergedCodexHooks(existing: Data?, script: String) throws -> [String: Any] {
        var root = try object(from: existing, path: "~/.codex/hooks.json")
        var hooks = root["hooks"] as? [String: Any] ?? [:]
        for (event, state) in codexEvents {
            var groups = (hooks[event] as? [Any] ?? []).filter { !isOurs($0) }
            groups.append(["hooks": [["type": "command",
                                      "command": command(script: script, state: state),
                                      "timeout": 5] as [String: Any]]])
            hooks[event] = groups
        }
        root["hooks"] = hooks
        return root
    }

    // MARK: Antigravity — ~/.gemini/config/hooks.json

    /// Antigravity has no event for "waiting on an approval", so its panes only ever show
    /// working and idle. `PreInvocation` runs before every model call.
    static let antigravityEvents: [(event: String, state: String)] = [
        ("SessionStart", "idle"),
        ("PreInvocation", "running"),
        ("Stop", "idle"),
    ]

    public static func mergedAntigravityHooks(existing: Data?, script: String) throws -> [String: Any] {
        var root = try object(from: existing, path: "~/.gemini/config/hooks.json")
        var ours: [String: Any] = [:]
        for (event, state) in antigravityEvents {
            ours[event] = [["type": "command",
                            "command": command(script: script, state: state, json: true),
                            "timeout": 5] as [String: Any]]
        }
        root[antigravityHookName] = ours
        return root
    }

    // MARK: Writing

    /// Copy the script into place and make it executable. Returns whether it changed.
    @discardableResult
    public static func installScript(from source: URL, to destination: URL) throws -> Bool {
        let fm = FileManager.default
        let data = try Data(contentsOf: source)
        let same = (try? Data(contentsOf: destination)) == data
        if !same {
            try fm.createDirectory(at: destination.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
        return !same
    }

    /// Merge damson's hooks into the file at `url`. Returns whether the file changed, so the
    /// UI can say "already up to date" instead of claiming an install on every click.
    @discardableResult
    public static func install(into url: URL,
                               merge: (Data?) throws -> [String: Any]) throws -> Bool {
        let existing = try? Data(contentsOf: url)
        let merged = try merge(existing)
        if let existing,
           let before = try? JSONSerialization.jsonObject(with: existing) as? NSDictionary,
           before.isEqual(to: merged) {
            return false
        }
        let data = try JSONSerialization.data(
            withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try (data + Data("\n".utf8)).write(to: url, options: .atomic)
        return true
    }

    // MARK: Helpers

    /// A missing or empty file is an empty object; anything else must already be one.
    private static func object(from data: Data?, path: String) throws -> [String: Any] {
        guard let data,
              !String(decoding: data, as: UTF8.self)
                  .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return [:] }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.unreadable(path)
        }
        return root
    }

    /// A matcher group damson wrote: one whose commands all run damson's script. A group
    /// that mixes in someone else's command is theirs, and stays.
    private static func isOurs(_ group: Any) -> Bool {
        guard let handlers = (group as? [String: Any])?["hooks"] as? [[String: Any]],
              !handlers.isEmpty else { return false }
        return handlers.allSatisfy { ($0["command"] as? String)?.contains(scriptName) == true }
    }
}
