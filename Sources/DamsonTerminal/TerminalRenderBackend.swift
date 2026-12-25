import AppKit

/// A grid position in unified scrollback+viewport row indices
/// (`row == scrollback.count + viewportRow`).
public struct GridPos: Equatable {
    public var row: Int
    public var col: Int
    public init(row: Int, col: Int) { self.row = row; self.col = col }
}

/// Geometry of the underline/bar cursor overlay the host draws on its own layer.
public struct CursorOverlay {
    /// Frame in `contentView`-relative (== host) coordinates.
    public var frame: NSRect
    public var color: NSColor
    public init(frame: NSRect, color: NSColor) {
        self.frame = frame
        self.color = color
    }
}

/// Cell size in points. Computed ONCE by the host (`reportSizeIfChanged`) and
/// handed to whichever backend is active, so flipping the render toggle never
/// changes the reported `(cols, rows)` and never fires a spurious SIGWINCH.
public struct CellMetrics: Equatable {
    public var width: CGFloat
    public var height: CGFloat
    public init(width: CGFloat, height: CGFloat) { self.width = width; self.height = height }
}

/// Snapshot of the *view-local* render inputs — everything the renderer needs
/// beyond `Grid` + `DamsonConfig`. The host builds this each render; a backend
/// turns it (plus the grid/config) into pixels. It is `Equatable` so it can also
/// back a dedupe check, but the host currently keeps its own composite dirty key
/// and uses this purely as a data carrier (no behavior change in Phase 0).
public struct RenderState: Equatable {
    /// IME preedit text shown inline at the cursor (empty when not composing).
    public var markedText: String
    /// Selection endpoints (unnormalized: anchor = mouseDown, head = drag end).
    public var selectionAnchor: GridPos?
    public var selectionHead: GridPos?
    /// When true, the selection is rectangular (block): the same column span on
    /// every covered row rather than a linear row-major run.
    public var selectionRectangular: Bool
    /// Find matches keyed by unified row → list of column ranges.
    public var findMatchesByRow: [Int: [Range<Int>]]
    /// The single active (Cmd+G-selected) match, if any, and its row.
    public var activeFindRow: Int?
    public var activeFindRange: Range<Int>?
    /// Cmd-hovered URL highlight (row + column range), if any.
    /// Hovered-URL highlight, per unified row → column range. A URL wrapped across
    /// rows highlights every segment (not just the row under the mouse).
    public var hoveredSegments: [Int: Range<Int>]
    /// Cursor blink: whether blinking is enabled, and whether it's visible now.
    public var cursorBlinkEnabled: Bool
    public var cursorBlinkVisible: Bool

    public init(
        markedText: String = "",
        selectionAnchor: GridPos? = nil,
        selectionHead: GridPos? = nil,
        selectionRectangular: Bool = false,
        findMatchesByRow: [Int: [Range<Int>]] = [:],
        activeFindRow: Int? = nil,
        activeFindRange: Range<Int>? = nil,
        hoveredSegments: [Int: Range<Int>] = [:],
        cursorBlinkEnabled: Bool = false,
        cursorBlinkVisible: Bool = true
    ) {
        self.markedText = markedText
        self.selectionAnchor = selectionAnchor
        self.selectionHead = selectionHead
        self.selectionRectangular = selectionRectangular
        self.findMatchesByRow = findMatchesByRow
        self.activeFindRow = activeFindRow
        self.activeFindRange = activeFindRange
        self.hoveredSegments = hoveredSegments
        self.cursorBlinkEnabled = cursorBlinkEnabled
        self.cursorBlinkVisible = cursorBlinkVisible
    }
}

/// The seam between `DamsonSurfaceView` (input/IME/selection owner) and the
/// mechanism that actually draws the grid and owns scroll geometry. The Metal
/// renderer conforms today; the protocol stays as the open seam for any future
/// backend, keeping Metal out of the host's public API.
///
/// The host stays the source of truth for: keyboard/IME/mouse input, the render
/// dedupe key, the follow-bottom/anchor *policy*, and the single shared
/// `CellMetrics`. A backend is responsible for: drawing (`render`), scroll
/// primitives, and host↔cell geometry (so IME `firstRect` and mouse hit-testing
/// work against whatever surface is live).
public protocol TerminalRenderBackend: AnyObject {
    /// The view inserted into `DamsonSurfaceView` that hosts this backend's
    /// content (a `CAMetalLayer`-backed view). The host frames it to its bounds.
    var contentView: NSView { get }

    /// Fired on any scroll-geometry change (programmatic or user). The host
    /// repositions the cursor overlay. (Legacy: clipView `boundsDidChange`.)
    var onScrollGeometryChanged: (() -> Void)? { get set }
    /// Fired only on user-initiated scroll. The host re-evaluates follow-bottom.
    /// (Legacy: `didLiveScrollNotification`.)
    var onUserScroll: (() -> Void)? { get set }

    /// The font the backend currently lays out with (config font × zoom). The
    /// host derives the shared `CellMetrics` from this so metrics and rendering
    /// never disagree.
    var renderFont: NSFont { get }

    /// Visible content area + content inset, so the host derives the same usable
    /// width/height (→ cols/rows) regardless of which backend is live.
    var contentSize: NSSize { get }
    var contentInset: NSSize { get }

    /// React to a font/color/theme/scrollback config change.
    func applyConfig(_ config: DamsonConfig)

    /// Replace the render font directly (font zoom — same family, scaled size).
    func setRenderFont(_ font: NSFont)

    /// Draw the grid + overlays described by `state`. The host has already run
    /// its dedupe; this unconditionally produces the frame. Does NOT apply
    /// follow/anchor scroll — the host orchestrates that via the scroll
    /// primitives below using its own policy flags.
    func render(grid: Grid, config: DamsonConfig, state: RenderState, metrics: CellMetrics)

    /// Capture the current on-screen frame as a bitmap, for tab/pane transition
    /// snapshots. `cacheDisplay` can't read a `CAMetalLayer` framebuffer, so the
    /// backend re-renders its current frame offscreen instead of going blank.
    func captureImage() -> CGImage?

    /// Geometry of the underline/bar cursor overlay, in `contentView`-relative
    /// (== host) coordinates, or `nil` when it should be hidden (block cursor,
    /// invisible, IME-composing, blink-off, or scrolled out of view). The host
    /// owns the overlay layer and positions it from this — keeping the layer on
    /// a coordinate basis the math was written for. (A Metal backend that draws
    /// the cursor inside its own frame returns `nil`.)
    func cursorOverlay(grid: Grid, config: DamsonConfig, state: RenderState, metrics: CellMetrics) -> CursorOverlay?

    // MARK: Geometry (host coordinate space)

    /// Map a point in `DamsonSurfaceView` coordinates to a unified (row, col),
    /// clamped to grid bounds. Backs mouse hit-testing and hover.
    func cell(at pointInHost: NSPoint, grid: Grid, metrics: CellMetrics) -> GridPos

    /// Screen-space rect of the cursor cell, for IME candidate-window placement
    /// (`NSTextInputClient.firstRect`).
    func cursorScreenRect(grid: Grid, metrics: CellMetrics, window: NSWindow) -> NSRect

    // MARK: Scroll primitives

    /// Current vertical scroll offset in content pixels (0 = top).
    var scrollYPixels: CGFloat { get }
    /// Where scrolling is headed — differs from `scrollYPixels` only while an ease
    /// (a mouse-wheel glide, snap-to-cursor) is in flight.
    var scrollDestinationYPixels: CGFloat { get }
    /// Scroll to a content-pixel offset; `animated` drives the smooth snap.
    func setScrollY(_ y: CGFloat, animated: Bool)
    /// Jump to a content-pixel offset *without* presenting a frame, priming the
    /// content-height clamp with `totalRows` for the frame about to be drawn. The
    /// host calls this right before `render()` to follow new output, so the frame
    /// is presented once at the final position instead of being drawn at the stale
    /// position and corrected on a second frame (a one-row scroll flicker).
    /// `animated` eases to the target instead of jumping — used during live window
    /// resizes, where each scrollback pull moves the TUI grid-top anchor a whole
    /// cell at once and a hard jump reads as the content lurching per cell crossing.
    /// `floor` clamps the top of the scroll range (default 0 = scroll to content
    /// top). A TUI whose grid is anchored flush to the viewport top passes the top
    /// inset here so the user can't scroll up into the blank padding above the grid
    /// (a zero-scrollback TUI then has no scroll room).
    func alignScroll(to y: CGFloat, totalRows: Int, animated: Bool, floor: CGFloat)
    /// Drop any follow anchor set by `alignScroll`, reverting the bottom scroll
    /// clamp to the natural content bottom. The host calls this for a plain
    /// (non-anchored) shell so a grid-top anchor from a prior TUI can't strand the
    /// clamp below the cursor-visible rest (empty-prompt scroll into dead space).
    func clearFollowAnchor()
    /// Handle a scroll-wheel/trackpad event. Returns `true` if the backend
    /// consumed it (and scrolled), so the host won't fall through to a no-op
    /// `super.scrollWheel`. The Metal backend applies the delta itself.
    /// Mouse-reporting is handled by the host upstream.
    func handleScrollWheel(_ event: NSEvent) -> Bool
    /// Total laid-out content height in pixels.
    var contentHeight: CGFloat { get }
    /// Visible viewport height in pixels.
    var viewportHeight: CGFloat { get }
    /// Force synchronous layout so heights/offsets are current before measuring.
    func ensureLayout()
    /// Flush a programmatic scroll change to the on-screen scroller.
    func reflectScroll()

    /// The pointer moved to `point` in `contentView` coordinates, or left the surface (nil).
    /// Backends that reveal an overlay scrollbar on proximity use this; the host reports the
    /// position rather than tracking the edge itself, so the reveal geometry stays with
    /// whoever draws the bar.
    ///
    /// Has a default implementation, so adding it does not break existing conformers.
    func pointerMoved(to point: NSPoint?)

    /// Try to grab the scrollbar thumb at `point` (`contentView` coordinates). Returns true if
    /// it took the click, in which case the host must route the rest of the drag here instead
    /// of to text selection, and must not start a selection.
    func scrollbarDragBegan(at point: NSPoint) -> Bool
    /// Continue a grab started by `scrollbarDragBegan`.
    func scrollbarDragMoved(to point: NSPoint)
    /// End it. Safe to call when no drag is in progress.
    func scrollbarDragEnded()
}

public extension TerminalRenderBackend {
    /// Default for backends with nothing that reacts to pointer proximity.
    func pointerMoved(to point: NSPoint?) {}
    /// Defaults for backends with no draggable scrollbar: never take the click.
    func scrollbarDragBegan(at point: NSPoint) -> Bool { false }
    func scrollbarDragMoved(to point: NSPoint) {}
    func scrollbarDragEnded() {}
}

extension CellMetrics {
    /// The cell a font is laid out in: its "M" advance by its line height, the height
    /// quantised to whole device pixels (see `deviceAlignedHeight`).
    static func measured(font: NSFont, scale: CGFloat) -> CellMetrics {
        let width = ("M" as NSString).size(withAttributes: [.font: font]).width
        return CellMetrics(width: max(width, 1),
                           height: deviceAlignedHeight(lineHeight(of: font), scale: scale))
    }

    /// The single-line height text layout actually uses. `defaultLineHeight` can differ
    /// slightly (typesetter, leading), which over-reports rows.
    private static func lineHeight(of font: NSFont) -> CGFloat {
        let lm = NSLayoutManager()
        let storage = NSTextStorage(string: "M\nM\nM", attributes: [.font: font])
        storage.addLayoutManager(lm)
        let container = NSTextContainer(size: NSSize(width: 10000, height: 10000))
        lm.addTextContainer(container)
        lm.ensureLayout(for: container)
        return lm.usedRect(for: container).height / 3.0
    }

    /// A measured row height rounded to whole device pixels.
    ///
    /// Font families do not all measure integral: Menlo does at every size, Sarasa
    /// Mono K at 14pt measures 17.980103pt — 35.96px at 2×. A fractional row height
    /// puts consecutive rows on alternating pixel boundaries, so the renderer draws
    /// one row's cell 36px tall and the next one's 35px. A box-drawing rule is a
    /// ~1px stroke inside that cell, so it lands differently on the two, and as a
    /// TUI's output scrolls the same rule crosses both and visibly thins and
    /// thickens — parts of a box appearing to flicker away line by line.
    ///
    /// Whole pixels per row also make a followed TUI's rest position
    /// (`scrollback.count * cellH + inset`) a whole number of pixels, so the whole
    /// grid sits on the pixel grid without anything being re-snapped at draw time.
    public static func deviceAlignedHeight(_ measured: CGFloat, scale: CGFloat) -> CGFloat {
        let s = max(scale, 1)
        return max((max(measured, 1) * s).rounded() / s, 1)
    }
}
