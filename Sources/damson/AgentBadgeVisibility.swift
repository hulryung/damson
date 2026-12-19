import Foundation

/// Whether panes draw the agent status pill in their top-right corner.
/// Stored as a Bool in UserDefaults("damson.showAgentBadges"). **Off by default.**
/// Read on each badge sweep (every few seconds), so a change needs no hot reload.
/// Only the pill is gated: the tab-title "?" for an agent waiting on the user, the
/// control socket and the event stream keep reporting either way.
enum AgentBadgeVisibility {
    static var enabled: Bool { UserDefaults.standard.bool(forKey: "damson.showAgentBadges") }
}
