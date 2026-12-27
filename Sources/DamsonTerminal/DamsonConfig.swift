import AppKit
import Foundation

/// How text being composed by the IME (Korean / Japanese / Chinese, etc.) is displayed visually.
/// Configured via `DamsonConfig.imeStyle`.
public enum IMECompositionStyle: String, Codable, CaseIterable, Sendable {
    /// Thin underline only (the most subtle option, the default).
    case underline
    /// Thick underline. Similar to macOS's default IME presentation.
    case thickUnderline
    /// Background highlight only.
    case background
    /// Background + thick underline (the previous behavior).
    case both
    /// No indicator — just a different text color.
    case none
}

/// A configuration snapshot injected into a single `DamsonSession`.
/// A value type. To change it, build a new value and call `DamsonSession.updateConfig(_:)`.
public struct DamsonConfig {
    public var fontFamily: String
    public var fontSize: CGFloat
    /// Draw prose in this proportional family while borders, rules and columns stay on the
    /// `fontFamily` grid (see `ProportionalLayout`). Empty = the system font; nil (the
    /// default) = everything in `fontFamily`.
    public var proportionalFontFamily: String?
    /// Draw Hangul in this family, even when `fontFamily` has Hangul of its own. nil (the
    /// default) = `fontFamily`'s, else the first installed face in `cjkFallbackFont`'s list.
    public var koreanFontFamily: String?
    public var theme: DamsonTheme
    public var scrollbackBytes: Int
    public var scrollbackLines: Int
    public var imeStyle: IMECompositionStyle
    public var cursorBlink: Bool
    /// Whether to enable tab/pane lifecycle motion. Default ON. macOS Reduce Motion always takes precedence regardless.
    public var animations: Bool
    /// Default cursor shape. If the shell/app changes it via DECSCUSR that wins; ps=0 (reset) reverts to this value.
    public var cursorShape: Grid.CursorShape
    /// How the cursor moves between cells. Default `.none` (jump) — the others change how
    /// every keystroke looks. macOS Reduce Motion overrides them, like the other animations.
    public var cursorMotion: CursorMotionStyle
    /// Whether to render programming ligatures (=>, !=, ->, ===, etc.) cell-aligned. Default OFF.
    /// Depends on the font's own OpenType liga/calt tables — fonts without ligatures (Menlo, etc.)
    /// show no change even when enabled. Visible with Fira Code / JetBrains Mono / D2CodingLigature, etc.
    public var ligatures: Bool
    /// Pin the right-edge scroll-position indicator (thumb) on. Default OFF, which does NOT
    /// mean hidden: the thumb still fades in while scrolling and while the pointer is near the
    /// right edge, the way macOS overlay scrollers behave. This makes it permanent instead.
    /// Either way it only appears when the scrollback is longer than the viewport.
    public var showScrollbar: Bool
    /// Render oversized Nerd Font icons (powerline prompts etc.) at natural size
    /// across two cells, centered on their grid slot, instead of shrinking them
    /// into one cell. No longer read: an oversized icon now draws at its font's own
    /// size whenever both neighboring cells are blank and shrinks only when they are
    /// occupied, per instance, so the choice this made is decided where the overlap
    /// would happen. Kept so downstream embedders still compile.
    public var doubleWidthIcons: Bool
    /// Allocate 2 grid cells to EAW-Ambiguous symbols CJK fonts design full-width
    /// (①…⑳, Ⓐⓐ, ※★→ …) so they render at their designed size even in consecutive
    /// runs. Default off — apps assuming wcwidth(ambiguous)=1 would misalign.
    /// Applied via `Cell.treatAmbiguousAsWide` (process-global, at cell-write time).
    public var ambiguousWide: Bool
    /// Terminal background opacity (0.2~1.0). 1.0 is fully opaque (the existing behavior). Below 1,
    /// only the background/selection/cursor fills become that translucent (text, emoji, and underlines
    /// stay opaque) and what's behind the window shows through. The window's isOpaque/blur is matched
    /// alongside by the app (window controller).
    public var backgroundOpacity: CGFloat
    /// Whether to lay a frosted-glass blur (NSVisualEffectView) behind the translucent background. Default ON.
    /// Not visible when backgroundOpacity is 1.0 (the background is opaque).
    public var backgroundBlur: Bool
    /// Inner padding between the window edges and the terminal grid, in points
    /// (width = left/right, height = top/bottom). Default 4×4 — the historical inset.
    public var padding: NSSize
    /// Full-screen post-processing effect (CRT, etc.). Default none (= zero cost). [[ScreenEffect]].
    public var screenEffect: ScreenEffect
    /// Screen-effect intensity (0~1). 1 uses the effect's default values; lower softens it.
    public var screenEffectIntensity: CGFloat
    /// Animation for characters appearing near the cursor. Default none. [[GlyphAnimStyle]].
    public var glyphAppear: GlyphAnimStyle
    /// Animation for characters being erased near the cursor. Default none.
    public var glyphDisappear: GlyphAnimStyle
    /// Automatically copy to the clipboard when text is selected (drag / double- or triple-click). Default ON.
    public var copyOnSelect: Bool
    /// Speed multiplier when forwarding trackpad-wheel events to a mouse-reporting TUI (Claude Code, etc.).
    /// 1.0 = ≈one wheel tick per line of movement. Higher is faster. No effect on native scrollback scrolling.
    public var scrollSpeed: CGFloat
    /// Characters that break a word for double-click selection. Whitespace/tab
    /// always break regardless. Default is empty so `-_/.` and similar stay part
    /// of a word, letting paths and identifiers select cleanly.
    public var wordSeparators: String

    // Colors are derived from the theme — computed properties for backward compatibility with existing call sites.
    public var backgroundColor: NSColor { theme.background }
    public var foregroundColor: NSColor { theme.foreground }
    public var cursorColor: NSColor { theme.cursor }

    // PTY spawn
    public var argv: [String]
    public var env: [String: String]
    public var cwd: String?
    /// Point a supported shell (zsh, bash, fish) at damson's integration scripts when it is
    /// spawned — see `ShellIntegration`. Off by default so a library embedder or a test
    /// spawns exactly what it asked for.
    public var shellIntegration = false
    /// Let programs put text on the clipboard with OSC 52. When `onClipboardWrite` is set the
    /// text goes there instead of the system pasteboard. Off by default so an embedder opts
    /// in. Reading the clipboard is never answered.
    public var allowClipboardWrite = false

    public init(
        fontFamily: String = "Menlo",
        fontSize: CGFloat = 13,
        proportionalFontFamily: String? = nil,
        koreanFontFamily: String? = nil,
        theme: DamsonTheme = .initial,
        scrollbackBytes: Int = 10_000_000,
        scrollbackLines: Int = 10_000,
        imeStyle: IMECompositionStyle = .none,
        cursorBlink: Bool = false,
        animations: Bool = true,
        cursorShape: Grid.CursorShape = .block,
        cursorMotion: CursorMotionStyle = .none,
        ligatures: Bool = false,
        showScrollbar: Bool = false,
        doubleWidthIcons: Bool = true,
        ambiguousWide: Bool = false,
        backgroundOpacity: CGFloat = 0.9,
        backgroundBlur: Bool = true,
        padding: NSSize = NSSize(width: 4, height: 4),
        screenEffect: ScreenEffect = .none,
        screenEffectIntensity: CGFloat = 1.0,
        glyphAppear: GlyphAnimStyle = .none,
        glyphDisappear: GlyphAnimStyle = .none,
        copyOnSelect: Bool = true,
        scrollSpeed: CGFloat = 1.0,
        wordSeparators: String = "",
        argv: [String] = DamsonConfig.defaultArgv(),
        env: [String: String] = DamsonConfig.defaultEnv(),
        cwd: String? = nil
    ) {
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.proportionalFontFamily = proportionalFontFamily
        self.koreanFontFamily = koreanFontFamily
        self.theme = theme
        self.scrollbackBytes = scrollbackBytes
        self.scrollbackLines = scrollbackLines
        self.imeStyle = imeStyle
        self.cursorBlink = cursorBlink
        self.animations = animations
        self.cursorShape = cursorShape
        self.cursorMotion = cursorMotion
        self.ligatures = ligatures
        self.showScrollbar = showScrollbar
        self.doubleWidthIcons = doubleWidthIcons
        self.ambiguousWide = ambiguousWide
        self.backgroundOpacity = backgroundOpacity
        self.backgroundBlur = backgroundBlur
        self.padding = padding
        self.screenEffect = screenEffect
        self.screenEffectIntensity = screenEffectIntensity
        self.glyphAppear = glyphAppear
        self.glyphDisappear = glyphDisappear
        self.copyOnSelect = copyOnSelect
        self.scrollSpeed = scrollSpeed
        self.wordSeparators = wordSeparators
        self.argv = argv
        self.env = env
        self.cwd = cwd
    }

    /// Default environment for the child process to spawn. Inherits the parent environment but declares the terminal type.
    ///
    /// A terminal emulator must declare which terminal it emulates via `TERM`
    /// (Terminal.app/iTerm2/Ghostty all set it directly rather than relying on inheritance). When a GUI app is
    /// launched via LaunchServices, the inherited environment has no `TERM`/`COLORTERM` at all, so a TUI that
    /// detects capabilities from env (Claude Code, etc.) fails to recognize color support and drops colors.
    /// (The shell prompt is unaffected since it's raw ANSI escapes — which is why only the prompt was colored.)
    ///
    /// Since the renderer supports 256-color and truecolor (24-bit), declare both. We don't ship our own terminfo,
    /// so we use `xterm-256color`, which is installed everywhere, as the TERM value.
    public static func defaultEnv() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        return env
    }

    public static func defaultArgv() -> [String] {
        // Spawn a login shell (-l) so that /etc/zprofile's path_helper runs and
        // Homebrew (/opt/homebrew/bin) etc. get added to PATH. A shell spawned by a GUI
        // app (launched via LaunchServices) is non-login by default, so PATH holds only the
        // system defaults and brew-installed tools like starship can't be found
        // ("command not found"). Terminal.app/iTerm2 also launch a login shell.
        return [loginShellPath(), "-l"]
    }

    /// The user's login shell path. Prefers the SHELL env var; since it may be empty in a GUI
    /// app, falls back to the passwd DB (getpwuid), and to /bin/zsh if that's also unavailable.
    public static func loginShellPath() -> String {
        if let s = ProcessInfo.processInfo.environment["SHELL"], !s.isEmpty {
            return s
        }
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell {
            let path = String(cString: sh)
            if !path.isEmpty { return path }
        }
        return "/bin/zsh"
    }
}
