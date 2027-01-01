import AppKit
import DamsonAgents
import DamsonTerminal
import Foundation

/// Keeps damson's panes labelled with what the Claude Code session inside them is doing.
///
/// The whole mechanism is two facts joined:
///  - a pane can name the process group owning its tty (`DamsonSession.foregroundProcessID`,
///    which only the holder of the PTY master can obtain), and
///  - Claude Code publishes one record per live session keyed by that same pid.
///
/// So the "am I an agent, and how is it going" question is a dictionary lookup, not an
/// inference. Nothing here reads terminal output, matches rendered text, or writes to a
/// pane — damson observes, and the human still drives.
///
/// **Hot-path rule.** This runs on a timer and nowhere else. It must never be wired to
/// `DamsonSession.onOutput`, `outputEvents`, or any render callback: a pane under an output
/// flood already spends its main-thread budget parsing, and this feature is not worth a
/// single byte of it. The steady-state cost per pane per tick is one `tcgetpgrp` ioctl and
/// one dictionary miss.
final class CrewController {
    /// How often to re-read Claude Code's session records. Slow on purpose: these badges
    /// are ambient context, and a human reading a status pill cannot tell 3s from 1s.
    private static let refreshInterval: TimeInterval = 3.0

    private let registry = ClaudeSessionRegistry()
    private var timer: DispatchSourceTimer?
    /// Windows to sweep. Supplied by the app delegate rather than held, so the controller
    /// never becomes a second owner of a window's lifetime.
    private let windows: () -> [CompactWindowController]

    private var didLogVersion = false

    /// Publishes state changes to `watch-agents` subscribers. Owned by the delegate so it
    /// outlives any one connection.
    private let broadcaster: AgentEventBroadcaster
    /// Resolves a session to its stable pane id, so an event names the pane a driver holds.
    private let paneID: (DamsonSession) -> UUID?

    init(windows: @escaping () -> [CompactWindowController],
         broadcaster: AgentEventBroadcaster,
         paneID: @escaping (DamsonSession) -> UUID?) {
        self.windows = windows
        self.broadcaster = broadcaster
        self.paneID = paneID
    }

    /// Begin sweeping. Safe to call twice — the previous timer is cancelled first.
    func start() {
        stop()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + Self.refreshInterval,
                   repeating: Self.refreshInterval,
                   leeway: .milliseconds(500))
        // `[weak self]` plus an explicit `stop()` in deinit: a DispatchSourceTimer keeps its
        // handler alive until cancelled, so a strong capture here would pin the controller
        // (and through it nothing else, but the timer would keep firing) for the process's life.
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    deinit { stop() }

    /// The agent status of a pane right now, from the table the last sweep read. Used by
    /// the control socket so a script sees the same status the badge shows, without paying
    /// for a fresh directory scan per query.
    func status(for session: DamsonSession) -> String? {
        session.reportedAgentState?.rawValue ?? badge(for: session)?.rawValue
    }

    func badge(for session: DamsonSession) -> AgentBadge? {
        if let state = session.reportedAgentState {
            switch state {
            case .running: return .busy
            case .waiting: return .waiting
            case .idle: return .idle
            // At rest, while the agent is still there. Once it has exited, the pane is a shell.
            case .completed, .failed: return session.agentReport?.isCurrent() == true ? .idle : nil
            case .unknown: return nil
            }
        }
        switch presence(of: session) {
        case .none:                 return nil
        case .starting:             return .starting
        case .reported(let status): return AgentBadge(status: status)
        }
    }

    /// What damson can say about this pane's agent. One decision, used by the badge, the
    /// control socket and the event stream alike, so the three cannot disagree about a pane.
    private func presence(of session: DamsonSession) -> AgentPresence {
        if let state = session.reportedAgentState { return .reported(state.rawValue) }
        return AgentPresence.of(row: registry.session(forForegroundPID: session.foregroundProcessID),
                                argv: session.launchArgv)
    }

    /// One sweep: re-read the session records, then relabel every pane in every window.
    private func tick() {
        registry.refresh()

        // Notice — once — when Claude Code has moved past the version this was written
        // against. The badge vocabulary is not ours; if it drifts, `AgentBadge` degrades to
        // "no badge" and this line is the only breadcrumb saying why.
        if !didLogVersion, let v = registry.observedVersion, v != Self.knownGoodVersion {
            didLogVersion = true
            NSLog("damson: Claude Code \(v) (agent badges verified against \(Self.knownGoodVersion))")
        }

        // NOT gated on the record table any more: a pane that is `starting` has no record by
        // definition, so skipping the sweep when the table is empty would hide exactly the
        // case this is for — a fan-out whose agents are all still on a first-run prompt.
        var sawAny = false
        // Built while the badges are applied, so the events a subscriber sees and the pills
        // the user sees come from ONE observation of the world rather than two sweeps that
        // could disagree.
        var observed: [AgentObservation] = []
        for controller in windows() {
            controller.refreshAgentBadges { [paneID] session in
                let row = session.reportedAgentState == nil ? registry.session(forForegroundPID: session.foregroundProcessID) : nil
                let presence = self.presence(of: session)
                guard presence != .none else { return nil }
                sawAny = true
                // An id is minted here: a pane running an agent is exactly the pane a driver
                // will want to name, and an event with no id would be unactionable.
                if let id = paneID(session) {
                    // A `starting` pane has no record, so its pid comes from the tty and its
                    // cwd from the session. Reporting the pid matters: it is what keeps the
                    // later check-in a `changed` rather than a second `appeared`.
                    observed.append(AgentObservation(
                        paneID: id.uuidString,
                        pid: row?.pid ?? session.foregroundProcessID,
                        status: session.reportedAgentState?.rawValue ?? row?.status ?? AgentBadge.starting.rawValue,
                        waitingFor: row?.waitingFor ?? session.agentReport.flatMap { $0.state == .waiting ? $0.message : nil },
                        cwd: row?.cwd ?? session.currentWorkingDirectory ?? session.currentDirectory))
                }
                // The badge vocabulary is closed; the event stream forwards the raw status
                // so a driver isn't limited to what damson happens to draw.
                return self.badge(for: session)
            }
        }
        broadcaster.publish(observed)
        // Once agents have been seen, keep sweeping even after the table empties, so the
        // last badges get cleared rather than frozen on screen.
        didSeeAgents = sawAny
    }

    /// True while at least one pane showed a badge on the previous tick.
    private var didSeeAgents = false

    /// The Claude Code release whose session-record format and status vocabulary
    /// (`busy` / `shell` / `idle` / `waiting`) this integration was last verified against.
    /// Written against 2.1.228; re-checked against 2.1.251 with the vocabulary unchanged.
    /// Purely informational — see `AgentBadge` for the fail-quiet behaviour.
    private static let knownGoodVersion = "2.1.251"
}
