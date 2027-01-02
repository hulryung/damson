import DamsonTerminal

/// What a setting's current value costs in GPU or CPU, in words for the Settings window.
/// `nil` means nothing worth mentioning.
///
/// Based on measurements of a large window (GPU power of the whole Mac, CPU of the app),
/// not on guesses. Settings that made no repeatable difference, such as cursor blink, are
/// left out on purpose: a warning on everything would say nothing.
enum SettingCost {
    /// Moving effects took 1.7 to 3.4 W with an idle terminal, against under 0.1 W without.
    static func screenEffect(_ effect: ScreenEffect) -> String? {
        guard effect != .none else { return nil }
        return effect.isAnimated
            ? String(localized: "High GPU use: this effect redraws the window up to 60 times a second for as long as it is visible, even when the terminal is idle. Expect more heat and shorter battery life.")
            : String(localized: "Slightly higher GPU use while the screen is changing. Nothing extra when idle.")
    }

    /// About 5 times the GPU power and 3 to 5 times the CPU of plain typing.
    static func textAnimation(appear: GlyphAnimStyle, disappear: GlyphAnimStyle) -> String? {
        guard appear != .none || disappear != .none else { return nil }
        return String(localized: "Higher GPU and CPU use while you type or delete. Nothing extra when idle.")
    }

    /// About 7 times the GPU power and 4 times the CPU while the cursor keeps moving.
    /// `motionEnabled`: the Animations switch and macOS Reduce Motion both turn the slide off.
    static func cursorMotion(_ style: CursorMotionStyle, motionEnabled: Bool) -> String? {
        guard style != .none, motionEnabled else { return nil }
        return String(localized: "Higher GPU and CPU use while the cursor is moving. Nothing extra when idle.")
    }

    /// About 4 times the CPU while text streams; the GPU barely changes.
    static func ligatures(on: Bool, proportionalText: Bool) -> String? {
        guard on, !proportionalText else { return nil }   // not applied together
        return String(localized: "Higher CPU use while text is streaming or scrolling. Nothing extra when idle.")
    }

    /// 1.4 to 2.7 times the CPU while text streams.
    static func proportionalText(on: Bool) -> String? {
        on ? String(localized: "Slightly higher CPU use while text is streaming or scrolling. Nothing extra when idle.") : nil
    }
}
