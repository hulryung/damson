import AppKit

/// Applies window transparency/blur. When background opacity < 1, the window is made
/// non-opaque (clear) so the terminal's transparent background shows through behind the
/// window; when blur is on, what is behind the window is blurred by a chosen radius.
///
/// This is a per-window setting separate from the renderer (background alpha), so the
/// window controller calls it directly.
enum WindowChrome {
    /// Blur radius used when `damson.backgroundBlurRadius` is unset: enough to take the
    /// edge off text behind the window without turning the backdrop into fog.
    static let defaultBlurRadius = 8.0
    static let blurRadiusRange = 1.0...40.0

    /// The window color behind a translucent terminal: invisible, but deliberately not
    /// `.clear`. With a fully clear window the window server derives the shadow from the
    /// content's alpha and redoes it for every presented frame, which on a large window
    /// costs over ten times the GPU power of the drawing itself. Any non-zero alpha gives
    /// the window a fixed shape, so the shadow is computed once.
    static let translucentBackground = NSColor(white: 0, alpha: 0.001)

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
        window.backgroundColor = translucent ? translucentBackground : .windowBackgroundColor

        let clamped = min(max(radius, blurRadiusRange.lowerBound), blurRadiusRange.upperBound)
        let wanted = translucent && blur ? clamped : 0

        // Preferred: a backdrop layer inside the window, which the window's own rounded
        // corners clip like any other content. Fallback: the window-server blur.
        if let content = window.contentView, BackdropBlurView.isAvailable {
            let existing = content.subviews.first { $0 is BackdropBlurView } as? BackdropBlurView
            if wanted > 0 {
                let view = existing ?? BackdropBlurView(frame: content.bounds)
                view.frame = content.bounds
                view.radius = wanted
                // Bottom-most, so every pane and bar composites over the blurred backdrop.
                if content.subviews.first !== view {
                    view.removeFromSuperview()
                    content.addSubview(view, positioned: .below, relativeTo: nil)
                }
            } else {
                existing?.removeFromSuperview()
            }
            return
        }

        let serverRadius = Int32(wanted.rounded())
        if window.windowNumber > 0 {
            setBackgroundBlur(window, radius: serverRadius)
        } else {
            // Not on the window server yet (a deferred window): apply once it is.
            DispatchQueue.main.async { [weak window] in
                if let window, window.windowNumber > 0 { setBackgroundBlur(window, radius: serverRadius) }
            }
        }
    }

    // MARK: - Window-server blur (fallback)

    // The window server's own per-window blur takes a radius, but its blur region keeps a
    // smaller corner radius than the window's on current macOS: a sliver of blurred
    // desktop shows outside each rounded corner. It is used only when the backdrop layer
    // (below) is unavailable. The two functions are not in the public headers, so they are
    // looked up at run time: if a future macOS drops them, the window is simply
    // translucent without blur.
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

/// Blurs what is behind the window, from inside the window: a `CABackdropLayer` with a
/// Gaussian filter — the mechanism `NSVisualEffectView` is built on, without its fixed
/// strength and milky tint, which are far heavier than a terminal wants. Being ordinary
/// window content, it is clipped by the window's real corner shape.
///
/// The layer and filter classes are not in the public headers, so they are looked up at run
/// time; `isAvailable` is false if a future macOS drops them.
final class BackdropBlurView: NSView {
    private static let layerClass = NSClassFromString("CABackdropLayer") as? CALayer.Type
    private static let filterClass: NSObject.Type? = {
        guard let cls = NSClassFromString("CAFilter") as? NSObject.Type,
              cls.responds(to: NSSelectorFromString("filterWithType:")) else { return nil }
        return cls
    }()
    static var isAvailable: Bool { layerClass != nil && filterClass != nil }

    /// The setting's radius is in window-server blur units (what the slider was tuned
    /// against); the same look from a backdrop layer's Gaussian takes about a third of it.
    private static let radiusScale = 1.0 / 3.0

    private var backdrop: CALayer?

    /// Blur radius in the setting's units.
    var radius: Double = WindowChrome.defaultBlurRadius {
        didSet { if radius != oldValue { applyFilter() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        // The backdrop is a SUBLAYER of a plain host layer: as the view's own backing
        // layer, AppKit strips its filters and nothing is blurred.
        guard let cls = Self.layerClass else { return }
        let layer = cls.init()
        layer.setValue(true, forKey: "windowServerAware")   // sample behind the window
        layer.frame = bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        self.layer?.addSublayer(layer)
        backdrop = layer
        applyFilter()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Purely a backdrop: clicks and window drags behave as if it were not there.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func applyFilter() {
        guard let cls = Self.filterClass,
              let filter = cls.perform(NSSelectorFromString("filterWithType:"), with: "gaussianBlur")?
                .takeUnretainedValue() as? NSObject else { return }
        filter.setValue(radius * Self.radiusScale, forKey: "inputRadius")
        filter.setValue(true, forKey: "inputNormalizeEdges")   // no dark fringe at the edges
        backdrop?.filters = [filter]
    }
}
