import AppKit
import DamsonTerminal

/// How to indicate the active (focused) pane among split panes. The mode and the rest of
/// the pane-chrome settings, plus how they resolve to colors, live in DamsonTerminal's
/// `PaneIndicatorStyle` so they can be tested; this file only adds the Settings labels.
typealias ActivePaneIndicator = PaneIndicatorMode

extension PaneIndicatorMode {
    var displayName: String {
        switch self {
        case .dimInactive: return String(localized: "Dim inactive (dim the inactive pane)")
        case .accentBorder: return String(localized: "Accent border (highlighted border)")
        case .subtleBorder: return String(localized: "Subtle border (faint border)")
        case .dimAndBorder: return String(localized: "Dim + accent border (both)")
        case .none: return String(localized: "None (no indicator)")
        }
    }
}

extension PaneDimTint {
    var displayName: String {
        switch self {
        case .auto: return String(localized: "Automatic (black on dark, background on light)")
        case .black: return String(localized: "Black")
        case .background: return String(localized: "Theme background")
        }
    }
}
