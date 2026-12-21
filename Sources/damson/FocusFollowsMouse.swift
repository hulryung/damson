import Foundation

/// "Focus follows mouse" for split panes — the pane the cursor hovers over becomes active without a click.
/// Stored as a Bool in UserDefaults("damson.focusFollowsMouse"). **Off by default.**
/// PaneLeafWrapper's mouseEntered reads this directly on each hover (no hot reload needed).
enum FocusFollowsMouse {
    static var enabled: Bool {
        UserDefaults.standard.bool(forKey: "damson.focusFollowsMouse")
    }
}
