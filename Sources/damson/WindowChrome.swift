import AppKit

/// Applies window transparency/blur. When background opacity < 1, the window is made
/// non-opaque (clear) so the terminal's transparent background shows through behind the
/// window; when blur is on, the window server blurs what is behind it by a chosen radius.
///
/// This is a per-window setting separate from the renderer (background alpha), so the
/// window controller calls it directly.
enum WindowChrome {
    /// Blur radius used when `damson.backgroundBlurRadius` is unset: enough to take the
    /// edge off text behind the window without turning the backdrop into fog.
    static let defaultBlurRadius = 8.0
    static let blurRadiusRange = 1.0...40.0

    /// Reads the current settings from UserDefaults and applies them.
    static func applyFromDefaults(to window: NSWindow) {
        let d = UserDefaults.standard
        let opacity = (d.object(forKey: "damson.backgroundOpacity") as? Double) ?? 0.9
        // bool(forKey:) reads an unset key as false, which can't express default-on.
        let blur = (d.object(forKey: "damson.backgroundBlur") as? Bool) ?? true
        let radius = (d.object(forKey: "damson.backgroundBlurRadius") as? Double) ?? defaultBlurRadius
        apply(to: window, opacity: CGFloat(opacity), blur: blur, radius: radius)
    }

    static func apply(to window: NSWindow, opacity: CGFloat, blur: Bool, radius: Double) {
        let translucent = opacity < 1.0
        window.isOpaque = !translucent
        window.backgroundColor = translucent ? .clear : .windowBackgroundColor

        let clamped = min(max(radius, blurRadiusRange.lowerBound), blurRadiusRange.upperBound)
        let wanted = translucent && blur ? Int32(clamped.rounded()) : 0
        if window.windowNumber > 0 {
            setBackgroundBlur(window, radius: wanted)
        } else {
            // Not on the window server yet (a deferred window): apply once it is.
            DispatchQueue.main.async { [weak window] in
                if let window, window.windowNumber > 0 { setBackgroundBlur(window, radius: wanted) }
            }
        }
    }

    // MARK: - Window-server blur

    // AppKit's only public blur is `NSVisualEffectView`, whose strength is fixed and which
    // adds its own milky tint — far heavier than a terminal wants. The window server's own
    // per-window blur takes a radius; it is what Terminal.app uses for its "Blur" slider.
    // The two functions are not in the public headers, so they are looked up at run time:
    // if a future macOS drops them, the window is simply translucent without blur.
    private typealias SetBlurFn = @convention(c) (Int32, UInt32, Int32) -> Int32
    private typealias ConnectionFn = @convention(c) () -> Int32

    private static let blurFunctions: (set: SetBlurFn, connection: ConnectionFn)? = {
        let global = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        guard let set = dlsym(global, "CGSSetWindowBackgroundBlurRadius"),
              let connection = dlsym(global, "CGSDefaultConnectionForThread") else { return nil }
        return (unsafeBitCast(set, to: SetBlurFn.self),
                unsafeBitCast(connection, to: ConnectionFn.self))
    }()

    private static func setBackgroundBlur(_ window: NSWindow, radius: Int32) {
        guard let fn = blurFunctions else { return }
        _ = fn.set(fn.connection(), UInt32(window.windowNumber), radius)
    }
}
