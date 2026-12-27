import AppKit
import DamsonTerminal

/// Which theme the settings ask for: one fixed theme, or a light and a dark one that follow
/// macOS. `damson.theme` is the fixed theme and doubles as the dark one, so turning
/// following on or off never loses the theme already chosen.
enum ThemeSelection {
    static let defaultLight = "GitHub Light"

    static var systemIsDark: Bool {
        NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    static func followsSystem(in d: UserDefaults = .standard) -> Bool {
        d.bool(forKey: "damson.themeFollowsSystem")
    }

    /// nil when nothing valid is stored: the caller keeps its default.
    static func current(in d: UserDefaults = .standard, dark: Bool = systemIsDark) -> DamsonTheme? {
        if followsSystem(in: d), !dark {
            return theme(named: d.string(forKey: "damson.lightTheme") ?? defaultLight)
                ?? theme(named: defaultLight)
        }
        return d.string(forKey: "damson.theme").flatMap(theme(named:))
    }

    static func theme(named name: String) -> DamsonTheme? {
        name == DamsonTheme.customName ? CustomTheme.load().toTheme() : DamsonTheme.preset(named: name)
    }
}
