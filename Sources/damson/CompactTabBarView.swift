import AppKit
import DamsonTabGroups  // TabRow (visible-row stepping)
import DamsonTerminal  // Motion (shared animation timing)

/// Marker for views that must receive clicks IMMEDIATELY when they sit in the
/// window's titlebar region. The theme frame otherwise holds every titlebar
/// click for the system double-click interval (~0.5s) to disambiguate the
/// title-bar double-click action — which made tab clicks feel laggy.
/// `CompactWindow.sendEvent` forwards clicks that hit one of these straight to
/// it and skips the delay.
protocol ImmediateTitlebarClick: NSView {}

/// Compact tabs run left to right at the top/bottom, top to bottom on either side.
///
/// Reorder: the bar lives in the window's titlebar region, where the window
/// server normally eats horizontal drags as a window-move before they reach a
/// subview's mouseDragged. Reordering is gated behind Cmd+Shift: holding it
/// "pops out" the tabs and pins the window immovable (isMovable=false), which
/// lets the drag flow through TabButton's responder chain. A local event
/// monitor only watches the chord; the slide animations ride AppKit's normal
/// display cycle.
final class CompactTabBarView: NSView {
    var position: TabBarPosition = .top {
        didSet {
            guard position != oldValue else { return }
            selectionPill.removeAllAnimations()
            pillDisplayedIndex = -1
            pillPathSize = .zero
            scrollOffset = 0
            revealSelection = true
            needsLayout = true
        }
    }
    private var scrollOffset: CGFloat = 0
    private var overflow: CGFloat = 0
    private var revealSelection = true
    private var lastHeight: CGFloat = 0

    var onTabSelected: ((Int) -> Void)?
    var onTabClosed: ((Int) -> Void)?
    var onNewTab: (() -> Void)?
    /// Reorder result after a drag: move the tab from `from` to `to`.
    var onTabReordered: ((Int, Int) -> Void)?
    /// A tab was released outside the bar. The controller decides whether a window is there
    /// and moves it; returning false means it stayed, and the tab snaps back into the row.
    var onTabDraggedOut: ((Int, NSPoint) -> Bool)?
    /// Double-click rename result: set tab `index`'s title to `title` ("" = revert to auto).
    var onTabRenamed: ((Int, String) -> Void)?

    private var tabButtons: [TabButton] = []
    private let newTabButton = NSButton()
    private var selectedIndex: Int = 0

    /// The selection highlight, detached from the buttons so it can SLIDE between tabs on a
    /// switch (the buttons are recreated on every update, which can only ever snap). Lives
    /// at the bottom of the bar's layer stack; buttons render on top of it.
    ///
    /// Shape: a Chrome-style tab — rounded top corners, outward-flaring bottom corners,
    /// flush with the bar's bottom edge, FILLED with the terminal's background color — so
    /// the active tab and the content below read as one connected surface. The layer's
    /// frame is always `pillFrame(for:)` of a tab frame (widened by the flares), so the
    /// existing slide/swipe animations drive it unchanged; only the look differs.
    private let selectionPill = CAShapeLayer()
    /// Radius of the top rounding AND the bottom flares of the selection shape.
    private let pillCorner: CGFloat = 8
    /// The path's size signature, to rebuild only when tab metrics change.
    private var pillPathSize: CGSize = .zero
    /// Fill for the selection shape — the CONTENT (terminal) background, set by the
    /// controller from the live theme. This is what visually merges tab and body.
    var contentFill: NSColor = NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1) {
        didSet { selectionPill.fillColor = contentFill.cgColor }
    }
    /// Thin vertical dividers between adjacent tabs (Chrome-style). The ones touching
    /// the selected tab are hidden — its shape provides that edge.
    private var separators: [CALayer] = []
    /// The tab index the pill currently sits on (-1 = not placed yet → first placement snaps).
    private var pillDisplayedIndex: Int = -1
    /// While an interactive trackpad swipe drives the pill directly, a stray
    /// `update()` (e.g. a PTY title refresh) must not snap the pill back — the
    /// controller owns its position until `swipePillEnd()`.
    private var swipePillTracking = false

    /// Scroll distance banked since the last tab step, in points.
    private var wheelAccum: CGFloat = 0
    /// Timestamp of the last wheel event, to spot the gap between two notches.
    private var wheelLastTime: TimeInterval = 0
    /// Precise-scroll points banked per tab step. macOS smooths one mouse-wheel
    /// notch into a burst of ~29 precise events totalling ~66 points, so anything
    /// in (33, 66] turns exactly one notch into exactly one tab; the rest of the
    /// range is what a trackpad swipe has to cover to move a tab.
    fileprivate static let wheelPointsPerTab: CGFloat = 40

    // Drag-reorder state.
    private var perTab: CGFloat = 100   // current per-tab width (updated in layout)
    private var dragTargetIndex: Int?
    // Reorder mode (Cmd+Shift held). A local event monitor owns the drag so the
    // events never reach the window's titlebar drag machinery.
    private var reorderModeActive = false
    private var draggingIndex: Int?
    private var dragOffset: CGFloat = 0
    private var eventMonitor: Any?
    // The window server handles titlebar drag-to-move from the draggable region,
    // before our monitor sees leftMouseDragged. Pinning isMovable=false for the
    // duration of the chord stops that so the drag events reach us. We capture
    // the prior value and always restore it (release, window change, teardown).
    private var savedIsMovable: Bool?

    // Space for the traffic lights (close/minimize/zoom buttons). In full screen the traffic
    // lights are hidden, so drop the reservation and let tabs start from the left edge
    // (removes the awkward empty gap).
    private var leadingReservation: CGFloat {
        position != .top || window?.styleMask.contains(.fullScreen) == true ? 12 : 80
    }
    private let trailingReservation: CGFloat = 12
    private let tabSpacing: CGFloat = 2
    private let maxTabWidth: CGFloat = 200
    private let minTabWidth: CGFloat = 80
    /// The width below which a tab stops being readable. `minTabWidth` is what the bar
    /// prefers; this is what it will actually go down to before it would rather overflow.
    private let hardMinTabWidth: CGFloat = 34
    /// A header squeezed this far still shows its colour dot and the start of its name.
    private let hardMinHeaderWidth: CGFloat = 26
    /// How much every group header is shrunk this pass so the row fits. 1 = no squeeze.
    private var headerScale: CGFloat = 1
    /// True while the grabbed tab is being held outside the bar, so the release moves it to
    /// another window instead of reordering the row.
    private var draggedOut = false
    /// Tabs sit flush with the bar's BOTTOM edge (Chrome-style) so the selected tab's
    /// shape can run straight into the content below it.
    private let tabHeight: CGFloat = 30

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        // Transparent — so the NSVisualEffectView behind it shows through.
        layer?.backgroundColor = NSColor.clear.cgColor

        // Selection shape UNDER the buttons (insert at 0; subview layers append above).
        selectionPill.fillColor = contentFill.cgColor
        selectionPill.isHidden = true
        layer?.insertSublayer(selectionPill, at: 0)

        newTabButton.title = "+"
        newTabButton.bezelStyle = .inline
        newTabButton.isBordered = false
        newTabButton.font = NSFont.systemFont(ofSize: 16, weight: .light)
        newTabButton.contentTintColor = .secondaryLabelColor
        newTabButton.target = self
        newTabButton.action = #selector(newTabClicked)
        addSubview(newTabButton)

        // Right-side badge — git hash (orange) for dev builds, release version (muted color) for release builds.
        if let badge = BuildInfo.badgeText {
            let l = NSTextField(labelWithString: badge)
            l.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
            l.textColor = BuildInfo.isDevBuild ? .systemOrange : .tertiaryLabelColor
            l.alignment = .right
            addSubview(l)
            devLabel = l
        }
    }

    private var devLabel: NSTextField?

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// What the bar needs to know about the group a tab is in. nil = the tab is loose.
    struct GroupSlot: Equatable {
        let name: String
        let colorIndex: Int?
        let collapsed: Bool
        /// True on the group's first tab — the one that gets a header in front of it.
        let isFirst: Bool
        let memberCount: Int
        /// Any tab in this group needs the user. Surfaced on the header while folded.
        let attention: Bool
    }

    /// Group membership per tab, parallel to `titles`. Empty means no groups at all, which
    /// is the ordinary case and the one that must lay out exactly as it always did.
    private var groupSlots: [GroupSlot?] = []
    private var groupHeaders: [Int: TabGroupHeaderView] = [:]     // keyed by tab index
    var onGroupToggled: ((String) -> Void)?
    var onGroupRenamed: ((String, String) -> Void)?

    /// Tabs hidden because their group is folded. Everything that indexes tab buttons has to
    /// agree on this set, so it is computed once per update.
    private var hiddenTabs: Set<Int> = []

    /// One rounded band behind each group's run, in the group's colour, keyed by group name.
    /// A grouped tab is drawn exactly like a loose one, so without this the only sign that a
    /// group exists is its header chip — and where the group ENDS is not shown at all.
    private var groupBands: [String: CALayer] = [:]

    func update(titles: [String], selectedIndex: Int, groups: [GroupSlot?] = []) {
        if self.selectedIndex != selectedIndex || titles.count != tabButtons.count {
            revealSelection = true
        }
        self.selectedIndex = selectedIndex
        self.groupSlots = groups.count == titles.count ? groups : Array(repeating: nil, count: titles.count)
        let oldHidden = hiddenTabs
        hiddenTabs = Set(self.groupSlots.enumerated().compactMap { i, slot in
            (slot?.collapsed == true) ? i : nil
        })
        if hiddenTabs != oldHidden { revealSelection = true }
        rebuildGroupHeaders()
        // When only titles/selection change (the common case — every PTY title
        // refresh calls here), reuse the existing buttons in place. Recreating
        // them would remove the view the user is mid-click on: a title refresh
        // landing between mouseDown and mouseUp drops the click, so tab switches
        // intermittently fail. Reuse also avoids per-refresh view churn.
        // Only a tab add/remove (count change) rebuilds.
        if tabButtons.count == titles.count {
            for (i, title) in titles.enumerated() {
                tabButtons[i].setTitle(title)
                tabButtons[i].setSelected(i == selectedIndex)
                tabButtons[i].isHidden = hiddenTabs.contains(i)
            }
            needsLayout = true
            return
        }
        draggingIndex = nil
        draggedOut = false
        tabButtons.forEach { $0.removeFromSuperview() }
        tabButtons.removeAll()
        for (i, title) in titles.enumerated() {
            let btn = TabButton(title: title.isEmpty ? "Damson" : title,
                                isSelected: i == selectedIndex)
            btn.onClick = { [weak self] in self?.onTabSelected?(i) }
            btn.onClose = { [weak self] in self?.onTabClosed?(i) }
            btn.onRename = { [weak self] title in self?.onTabRenamed?(i, title) }
            btn.isReorderActive = { [weak self] in self?.reorderModeActive ?? false }
            btn.onDragBegan = { [weak self] in self?.beginDrag(i) }
            btn.onDragMoved = { [weak self] dx, p in self?.updateDrag(dx, p) }
            btn.onDragEnded = { [weak self] in self?.finishDrag() }
            if reorderModeActive { btn.setReorderMode(true) }
            btn.isHidden = hiddenTabs.contains(i)
            addSubview(btn)
            tabButtons.append(btn)
        }
        needsLayout = true
    }

    /// One header per group, in front of its first tab. Reused across refreshes for the same
    /// reason the tab buttons are: rebuilding would remove the view mid-click.
    private func rebuildGroupHeaders() {
        var wanted: Set<Int> = []
        for (i, slot) in groupSlots.enumerated() {
            guard let slot, slot.isFirst else { continue }
            wanted.insert(i)
            if let existing = groupHeaders[i] {
                existing.configure(name: slot.name, colorIndex: slot.colorIndex,
                                   collapsed: slot.collapsed, memberCount: slot.memberCount,
                                   attention: slot.attention)
            } else {
                let header = TabGroupHeaderView(name: slot.name, colorIndex: slot.colorIndex,
                                                collapsed: slot.collapsed,
                                                memberCount: slot.memberCount,
                                                attention: slot.attention)
                addSubview(header)
                groupHeaders[i] = header
            }
            // The closures captured the old name; refresh them so a renamed group still
            // addresses itself correctly.
            // Rebound every pass: the closures capture the group's name and its first tab's
            // index, and both move when tabs are reordered or the group is renamed.
            groupHeaders[i]?.onToggle = { [weak self] in self?.onGroupToggled?(slot.name) }
            groupHeaders[i]?.onRename = { [weak self] new in self?.onGroupRenamed?(slot.name, new) }
            groupHeaders[i]?.onDragBegan = { [weak self] in self?.beginGroupDrag(slot.name, firstTab: i) }
            groupHeaders[i]?.onDragMoved = { [weak self] dx in self?.updateGroupDrag(dx) }
            groupHeaders[i]?.onDragEnded = { [weak self] in self?.finishGroupDrag() }
        }
        for (index, header) in groupHeaders where !wanted.contains(index) {
            header.removeFromSuperview()
            groupHeaders.removeValue(forKey: index)
        }
    }

    // MARK: - Reorder mode (Cmd+Shift)

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { installMonitor() } else { removeMonitor() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // Restore the outgoing window's movability while we still hold its
        // reference; viewDidMoveToWindow runs after `window` is already nil.
        restoreWindowMovable()
    }

    deinit { removeMonitor() }

    /// Enter/leave reorder mode: pop the tabs out and pin window movability so
    /// the server doesn't eat the drag.
    private func setReorderMode(active: Bool) {
        guard active != reorderModeActive else { return }
        reorderModeActive = active
        tabButtons.forEach { $0.setReorderMode(active) }
        // The pill doesn't track the chip drag — hide it for the mode, re-place on exit.
        positionSelectionPill()
        if active {
            if savedIsMovable == nil { savedIsMovable = window?.isMovable }
            window?.isMovable = false
        } else {
            if draggingIndex != nil { finishDrag() }
            restoreWindowMovable()
        }
    }

    private func restoreWindowMovable() {
        if let saved = savedIsMovable {
            window?.isMovable = saved
            savedIsMovable = nil
        }
    }

    private func installMonitor() {
        guard eventMonitor == nil else { return }
        // Only the Cmd+Shift chord is watched here. The drag runs through
        // TabButton's responder chain so AppKit's normal display cycle drives
        // the slide animations (no manual flush, no judder).
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.flagsChanged]
        ) { [weak self] event in
            self?.handleMonitorEvent(event) ?? event
        }
        // The chord can be released somewhere this monitor will never hear about: a local
        // monitor only sees events delivered to THIS app, and the very chord that enters
        // the mode also leaves it (Cmd+Shift+Tab switches apps, Cmd+` switches windows).
        // The release then lands elsewhere, `reorderModeActive` stays true, and the window
        // is left with accent-bordered tabs AND `isMovable = false` — visibly wrong and
        // undraggable until the user happens to press the chord again over this window.
        //
        // Losing active/key status is the signal the keystrokes can't give us. Resigning
        // ACTIVE is the load-bearing one: on an app switch no flagsChanged arrives at all.
        observe(NSApplication.didResignActiveNotification, object: nil)
        observe(NSWindow.didResignKeyNotification, object: window)
        // And on the way back, trust the hardware over our own bookkeeping: whatever we
        // believe, the mode is exactly "is the chord held right now". This reconciles any
        // transition we missed rather than the two we know about, so a future path that
        // swallows the release can't latch the mode on again.
        observe(NSWindow.didBecomeKeyNotification, object: window, reconcile: true)
    }

    /// Add a reorder-mode lifecycle observer. `reconcile` re-derives the mode from the
    /// live modifier state instead of forcing it off.
    private func observe(_ name: NSNotification.Name, object: Any?, reconcile: Bool = false) {
        modeObservers.append(NotificationCenter.default.addObserver(
            forName: name, object: object, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let held = NSEvent.modifierFlags.contains([.command, .shift])
                self.setReorderMode(active: reconcile ? held : false)
            }
        })
    }

    private func removeMonitor() {
        setReorderMode(active: false)
        restoreWindowMovable()
        if let m = eventMonitor { NSEvent.removeMonitor(m); eventMonitor = nil }
        for token in modeObservers { NotificationCenter.default.removeObserver(token) }
        modeObservers.removeAll()
    }

    /// Observers that exit reorder mode when the chord's release can't reach us.
    /// Torn down in `removeMonitor` (view leaves its window, and `deinit`).
    private var modeObservers: [NSObjectProtocol] = []

    /// Toggle reorder mode on the Cmd+Shift chord. We never consume the event —
    /// the drag is handled by TabButton, and pinning `isMovable=false` (in
    /// setReorderMode) is what stops the window server from eating the drag.
    private func handleMonitorEvent(_ event: NSEvent) -> NSEvent? {
        guard let window, event.window === window, event.type == .flagsChanged else {
            return event
        }
        let active = event.modifierFlags.contains([.command, .shift])
        if active != reorderModeActive {
            setReorderMode(active: active)
        }
        return event
    }

    // MARK: - Titlebar double-click

    /// Double-clicking an empty (non-tab) area (beside the traffic lights / between tabs /
    /// the right margin) zooms the window. Since this view covers the titlebar area of a
    /// `.fullSizeContentView` window, the system's default double-click doesn't reach it, so
    /// we handle it directly. It always zooms, regardless of the system preference ("Double-click
    /// a window's title bar to…").
    /// Tab buttons / close / + buttons are separate subviews, so hitTest routes to them and they never reach here.
    override func mouseDown(with event: NSEvent) {
        if position == .top, event.clickCount == 2, !reorderModeActive {
            window?.performZoom(nil)
            return
        }
        super.mouseDown(with: event)
    }

    /// Where tab `i` rests when nothing is being dragged. Recorded during layout rather
    /// than recomputed: with group headers on the row, and folded groups giving their width
    /// back, positions are no longer `i * (perTab + spacing)` and a formula would drift from
    /// what is on screen the moment a group exists.
    private var restingOffsets: [CGFloat] = []

    // Distances along the strip increase toward later tabs, including during drag.
    private func origin(of view: NSView) -> CGFloat {
        position.isVertical ? bounds.height - view.frame.maxY : view.frame.minX
    }

    private func move(_ view: NSView, to distance: CGFloat) {
        if position.isVertical {
            view.frame.origin.y = bounds.height - distance - view.frame.height
        } else {
            view.frame.origin.x = distance
        }
    }

    private func tabBaseOffset(_ i: Int) -> CGFloat {
        guard restingOffsets.indices.contains(i) else {
            return leadingReservation + CGFloat(i) * (perTab + tabSpacing)
        }
        return restingOffsets[i]
    }

    /// The model is already in its final order. Animate the remaining
    /// distance from where this tab was visible when the mouse was released.
    private func settle(_ button: TabButton, fromOffset: CGFloat) {
        guard let layer = button.layer else { return }
        layer.removeAnimation(forKey: "reorderSlide")
        let offset = (fromOffset - origin(of: button)) * (position.isVertical ? -1 : 1)
        guard abs(offset) > 0.5, Motion.enabled else { return }
        let spring = CASpringAnimation(keyPath: position.isVertical ? "position.y" : "position.x")
        spring.isAdditive = true
        spring.fromValue = offset
        spring.toValue = 0
        spring.mass = 1
        spring.stiffness = 520
        spring.damping = 38
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "reorderSlide")
    }

    private func beginDrag(_ idx: Int) {
        guard idx < tabButtons.count else { return }
        draggingIndex = idx
        dragTargetIndex = idx
        dragOffset = 0
        draggedOut = false
        for button in tabButtons { button.layer?.removeAnimation(forKey: "reorderSlide") }
        let btn = tabButtons[idx]
        btn.layer?.zPosition = 10   // float above its neighbors
        btn.setGrabbed(true)
        layoutSeparators()
    }

    /// The width a group header takes on the row this pass. One definition, used by both the
    /// layout pass and the drag, so a dragged tab's gap cannot land somewhere the layout
    /// would not have put it.
    private func headerWidth(at index: Int) -> CGFloat {
        guard let header = groupHeaders[index] else { return 0 }
        if position.isVertical { return tabHeight }
        return max(hardMinHeaderWidth, (header.preferredWidth * headerScale).rounded())
    }

    private func updateDrag(_ dx: CGFloat, _ screenPoint: NSPoint) {
        guard let idx = draggingIndex, idx < tabButtons.count else { return }
        let btn = tabButtons[idx]
        // Only dragging across the strip can detach a tab. Allow a titlebar's
        // worth of slack past either edge before treating it as a window move.
        if let win = window {
            let inBar = convert(win.convertPoint(fromScreen: screenPoint), from: nil)
            draggedOut = position.isVertical ? (inBar.x < -38 || inBar.x > bounds.width + 38)
                : inBar.y < -bounds.height || inBar.y > bounds.height * 2
            btn.alphaValue = draggedOut ? 0.55 : 1
        }
        dragOffset = dx
        positionDraggedTabs()
        layoutGroupBands()
    }

    /// Each neighbor gives up its slot progressively as the leading edge enters it.
    /// Use resting coordinates throughout so reversing direction retraces the same path.
    private func positionDraggedTabs() {
        guard let idx = draggingIndex else { return }
        let x = tabBaseOffset(idx) + dragOffset
        let stride = perTab + tabSpacing
        var target = idx
        var foldedHeaderCenter: CGFloat = 0
        let animate = Motion.enabled
        move(tabButtons[idx], to: x)
        for i in tabButtons.indices where i != idx {
            let direction: CGFloat = i > idx ? 1 : -1
            let base = tabBaseOffset(i)
            let fraction: CGFloat
            if hiddenTabs.contains(i) {
                // A folded group has one visible handle. Its members must all
                // cross together when the dragged tab passes that handle.
                if groupHeaders[i] != nil {
                    foldedHeaderCenter = base - tabSpacing - headerWidth(at: i) / 2
                }
                fraction = 0.5 + direction * (x + perTab / 2 - foldedHeaderCenter) / stride
            } else {
                fraction = 1 + direction * (x - base) / stride
            }
            let progress = min(1, max(0, fraction))
            let crossed = progress > 0.5
            if crossed { target += i > idx ? 1 : -1 }
            let eased = animate ? progress * progress * (3 - 2 * progress) : (crossed ? 1.0 : 0.0)
            let shift = -direction * stride * eased
            move(tabButtons[i], to: base + shift)
            if let header = groupHeaders[i] {
                move(header, to: base - headerWidth(at: i) - tabSpacing + shift)
            }
        }
        dragTargetIndex = target
    }

    // MARK: - Group drag
    //
    // A group moves as a RANGE. Dragging one of its member tabs can only ever take that tab
    // out of the group — which for a group of one would destroy the thing being dragged — so
    // the header is the handle for moving the group itself.

    private var groupDrag: (name: String, first: Int, count: Int, startOffset: CGFloat)?
    var onGroupMoved: ((String, Int) -> Void)?

    private func beginGroupDrag(_ name: String, firstTab: Int) {
        // The run is contiguous, so it is the header's tab plus every following tab in the
        // same group — which the bar knows from the slots it was handed.
        var count = 0
        var i = firstTab
        while i < groupSlots.count, groupSlots[i]?.name == name { count += 1; i += 1 }
        guard count > 0 else { return }
        groupDrag = (name, firstTab, count, tabBaseOffset(firstTab))
        if let header = groupHeaders[firstTab] { header.layer?.zPosition = 10 }
        for j in firstTab..<(firstTab + count) where j < tabButtons.count {
            tabButtons[j].layer?.zPosition = 10
        }
    }

    private func updateGroupDrag(_ dx: CGFloat) {
        guard let drag = groupDrag else { return }
        // The whole block tracks the cursor together.
        if let header = groupHeaders[drag.first] {
            move(header, to: drag.startOffset - headerWidth(at: drag.first) - tabSpacing + dx)
        }
        for j in drag.first..<(drag.first + drag.count) where j < tabButtons.count {
            move(tabButtons[j], to: tabBaseOffset(j) + dx)
        }
        layoutGroupBands()
    }

    private func finishGroupDrag() {
        guard let drag = groupDrag else { return }
        groupDrag = nil
        if let header = groupHeaders[drag.first] { header.layer?.zPosition = 0 }
        for j in drag.first..<(drag.first + drag.count) where j < tabButtons.count {
            tabButtons[j].layer?.zPosition = 0
        }
        // Where the block's leading edge came to rest, as an index among the tabs that are
        // NOT in this group — the same space `moveGroup` inserts into.
        let block = Set(drag.first..<(drag.first + drag.count))
        let leadOffset = tabButtons.indices.contains(drag.first) ? origin(of: tabButtons[drag.first]) : drag.startOffset
        let target = tabButtons.indices.filter { j in
            guard !block.contains(j) else { return false }
            return tabBaseOffset(j) + (hiddenTabs.contains(j) ? 0 : perTab / 2) < leadOffset
        }.count
        onGroupMoved?(drag.name, target)
    }

    private func finishDrag() {
        guard let idx = draggingIndex else { return }
        draggingIndex = nil
        let target = dragTargetIndex ?? idx
        dragTargetIndex = nil
        guard tabButtons.indices.contains(idx) else { return }
        let btn = tabButtons[idx]
        btn.setGrabbed(false)
        btn.setReorderMode(reorderModeActive)
        btn.layer?.zPosition = 0
        btn.alphaValue = 1

        let outside = draggedOut
        draggedOut = false
        if outside, onTabDraggedOut?(idx, NSEvent.mouseLocation) == true { return }

        // Buttons are reused by index on refresh; carry the visible origins
        // through the same permutation as the titles before settling the row.
        var origins = tabButtons.map { origin(of: $0) }
        if !outside, target != idx {
            let moved = origins.remove(at: idx)
            origins.insert(moved, at: target)
            onTabReordered?(idx, target)
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        for (button, x) in zip(tabButtons, origins) where !button.isHidden {
            settle(button, fromOffset: x)
        }
    }

    override func layout() {
        super.layout()
        if position.isVertical {
            layoutSidebar()
            return
        }
        let btnSize: CGFloat = 24
        // dev label — at the far right. newTabButton sits to its left.
        var rightEdge = bounds.width - trailingReservation
        if let dev = devLabel {
            dev.sizeToFit()
            let w = dev.frame.width
            dev.frame = NSRect(x: rightEdge - w, y: (bounds.height - dev.frame.height) / 2,
                               width: w, height: dev.frame.height)
            rightEdge -= w + 8
        }
        newTabButton.frame = NSRect(
            x: max(leadingReservation, rightEdge - btnSize),
            y: (bounds.height - btnSize) / 2,
            width: btnSize, height: btnSize
        )

        guard !tabButtons.isEmpty else { return }
        // Headers take their width off the top; a folded group's tabs give theirs back. So
        // the tabs still on screen share what is left, and a header can never overlap the
        // first tab of its own group.
        let visible = tabButtons.indices.filter { !hiddenTabs.contains($0) }
        let count = CGFloat(max(visible.count, 1))
        // `rightEdge` already has the dev label subtracted; using it here rather than the
        // constant reservation is what stops the badge being drawn over the last tab.
        let barSpace = rightEdge - leadingReservation - btnSize - 4
        let spacing = tabSpacing * (count - 1 + CGFloat(groupHeaders.count))

        // Headers must not be able to starve the tabs. When the row cannot hold every
        // header at its preferred width plus a readable sliver of every tab, the headers
        // give way first: a truncated group name is still a group name, whereas a tab
        // squeezed to nothing is gone. Without this the row simply overflowed and the
        // headers, tabs and the new-tab button drew on top of each other.
        let wantHeaders = groupHeaders.values.reduce(0) { $0 + $1.preferredWidth }
        let tabsFloor = count * hardMinTabWidth
        let headerTotal = min(wantHeaders, max(0, barSpace - tabsFloor - spacing))
        headerScale = wantHeaders > 0 ? headerTotal / wantHeaders : 1

        let available = barSpace - headerTotal - spacing
        // `minTabWidth` is a preference, `hardMinTabWidth` a limit: past the preference the
        // tabs keep shrinking rather than running off the end of the bar.
        perTab = max(hardMinTabWidth, min(maxTabWidth, available / count))
        // Flush with the bar's bottom edge — the selected tab's shape continues into
        // the content area below, Chrome-style.
        let tabY: CGFloat = position == .bottom ? bounds.height - tabHeight : 0

        // One left-to-right pass so headers and tabs cannot disagree about where the run
        // starts: each group's header is placed immediately before its own first tab.
        var x = leadingReservation
        restingOffsets = Array(repeating: leadingReservation, count: tabButtons.count)
        for (i, btn) in tabButtons.enumerated() {
            if let header = groupHeaders[i] {
                let w = headerWidth(at: i)
                header.frame = NSRect(x: x, y: tabY, width: w, height: tabHeight)
                x += w + tabSpacing
            }
            restingOffsets[i] = x
            guard !hiddenTabs.contains(i) else {
                // Folded away: park it under its header so any animation that reads the
                // frame has something sane rather than a stale position from before.
                btn.frame = NSRect(x: x, y: tabY, width: 0, height: tabHeight)
                continue
            }
            btn.frame = NSRect(x: x, y: tabY, width: perTab, height: tabHeight)
            x += perTab + tabSpacing
        }
        // Pin the new-tab button just past the last thing on the row, but never past the
        // trailing reservation — otherwise a row that still overruns leaves it drawn on top
        // of a tab instead of at the end.
        newTabButton.frame.origin.x = max(leadingReservation, min(x + 4, rightEdge - btnSize))
        finishLayout()
    }

    private func layoutSidebar() {
        perTab = tabHeight
        let stride = tabHeight + tabSpacing
        let rows = tabButtons.count - hiddenTabs.count + groupHeaders.count
        let footer = 8 + CGFloat(rows) * stride
        overflow = max(0, footer + 36 - bounds.height)
        // Keep the active row visible on selection/resize. A PTY title refresh
        // must not undo manual scrolling through a long list.
        if revealSelection || lastHeight != bounds.height {
            let preceding = tabButtons.indices.prefix(max(0, selectedIndex))
            let row = preceding.filter { !hiddenTabs.contains($0) }.count
                + groupHeaders.keys.filter { $0 <= selectedIndex }.count
            let top = CGFloat(row) * stride
            scrollOffset = min(top, max(scrollOffset, top + stride + 16 - bounds.height))
            revealSelection = false
            lastHeight = bounds.height
        }
        scrollOffset = min(overflow, max(0, scrollOffset))
        var distance = 8 - scrollOffset
        let width = max(0, bounds.width - 16)
        func rowFrame() -> NSRect {
            NSRect(x: 8, y: bounds.height - distance - tabHeight, width: width, height: tabHeight)
        }
        restingOffsets = []
        for (i, button) in tabButtons.enumerated() {
            if let header = groupHeaders[i] {
                header.frame = rowFrame()
                distance += stride
            }
            restingOffsets.append(distance)
            button.frame = rowFrame()
            if !hiddenTabs.contains(i) { distance += stride }
        }
        let y = bounds.height - distance - 28
        newTabButton.frame = NSRect(x: 10, y: y, width: 24, height: 24)
        if let dev = devLabel {
            dev.sizeToFit()
            let w = min(dev.frame.width, max(0, bounds.width - 48))
            dev.frame = NSRect(x: bounds.width - w - 10, y: y + 4, width: w, height: 16)
        }
        finishLayout()
    }

    private func finishLayout() {
        positionDraggedTabs()
        updatePillPathIfNeeded()
        layoutSeparators()
        layoutGroupBands()
        positionSelectionPill()
    }

    // MARK: - Chrome-style selection shape

    /// The selection layer's frame for a given tab frame: widened by the bottom flares,
    /// pinned to the bar's bottom edge. All placement paths (layout snap, switch slide,
    /// swipe track/settle) go through this, so the shape follows the exact same motion
    /// the plain pill did.
    private func pillFrame(for tabFrame: NSRect) -> NSRect {
        if position.isVertical { return tabFrame }
        return NSRect(x: tabFrame.minX - pillCorner, y: tabFrame.minY,
               width: tabFrame.width + pillCorner * 2, height: tabHeight)
    }

    /// Chrome tab outline, in the selection layer's local coordinates (y-up): rounded
    /// top corners, bottom corners flaring OUTWARD into the bar's bottom edge — the
    /// curve that makes the tab look attached to the surface below rather than floating.
    private func updatePillPathIfNeeded() {
        let size = CGSize(width: position.isVertical ? max(0, bounds.width - 16) : perTab + pillCorner * 2,
                          height: tabHeight)
        guard size != pillPathSize else { return }
        pillPathSize = size
        let r = pillCorner
        let w = size.width
        let h = size.height
        if position.isVertical {
            selectionPill.path = CGPath(roundedRect: CGRect(origin: .zero, size: size),
                                        cornerWidth: r, cornerHeight: r, transform: nil)
            return
        }
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 0, y: 0))
        // Bottom-left flare: outward quarter-arc up into the tab's left edge.
        p.addArc(center: CGPoint(x: 0, y: r), radius: r,
                 startAngle: -.pi / 2, endAngle: 0, clockwise: false)
        p.addLine(to: CGPoint(x: r, y: h - r))
        // Top-left rounding.
        p.addArc(center: CGPoint(x: r * 2, y: h - r), radius: r,
                 startAngle: .pi, endAngle: .pi / 2, clockwise: true)
        p.addLine(to: CGPoint(x: w - r * 2, y: h))
        // Top-right rounding.
        p.addArc(center: CGPoint(x: w - r * 2, y: h - r), radius: r,
                 startAngle: .pi / 2, endAngle: 0, clockwise: true)
        p.addLine(to: CGPoint(x: w - r, y: r))
        // Bottom-right flare.
        p.addArc(center: CGPoint(x: w, y: r), radius: r,
                 startAngle: .pi, endAngle: .pi * 1.5, clockwise: false)
        p.closeSubpath()
        if position == .bottom {
            var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
            selectionPill.path = p.copy(using: &flip)
        } else {
            selectionPill.path = p
        }
    }

    /// Thin vertical dividers on the boundaries between tabs. The two boundaries
    /// touching the selected tab stay hidden — its shape draws that edge itself.
    /// The span each group occupies on the row right now: its header plus the members still
    /// on screen. Read from the live frames rather than recomputed from the layout pass, so
    /// a drag — which moves frames directly — keeps the band under the tabs it belongs to.
    private func groupRuns() -> [(name: String, colorIndex: Int?, rect: NSRect)] {
        var runs: [(String, Int?, NSRect)] = []
        var i = 0
        while i < groupSlots.count {
            guard let slot = groupSlots[i], slot.isFirst else { i += 1; continue }
            var rect = groupHeaders[i]?.frame
            var j = i
            while j < groupSlots.count, groupSlots[j]?.name == slot.name {
                // The tab under the cursor has left the row; stretching the band after it
                // would claim space the group no longer occupies.
                if !hiddenTabs.contains(j), j != draggingIndex, j < tabButtons.count {
                    rect = rect.map { $0.union(tabButtons[j].frame) } ?? tabButtons[j].frame
                }
                j += 1
            }
            if let rect, rect.width > 0 {
                runs.append((slot.name, slot.colorIndex, rect.insetBy(dx: -3, dy: 0)))
            }
            i = j
        }
        return runs
    }

    private func layoutGroupBands() {
        var wanted: Set<String> = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for run in groupRuns() {
            wanted.insert(run.name)
            let band: CALayer
            if let existing = groupBands[run.name] {
                band = existing
            } else {
                band = CALayer()
                band.cornerRadius = 9
                // Behind the separators and the selection shape whatever order those were
                // created in: the selected tab has to stay cut out of the band, the way
                // Chrome draws the active tab inside a group strip.
                band.zPosition = -1
                layer?.addSublayer(band)
                groupBands[run.name] = band
            }
            band.frame = run.rect
            band.backgroundColor = TabGroupHeaderView.color(for: run.colorIndex)
                .withAlphaComponent(0.22).cgColor
        }
        for (name, band) in groupBands where !wanted.contains(name) {
            band.removeFromSuperlayer()
            groupBands.removeValue(forKey: name)
        }
        CATransaction.commit()
    }

    private func layoutSeparators() {
        let needed = position.isVertical ? 0 : max(0, tabButtons.count - 1)
        while separators.count < needed {
            let sep = CALayer()
            sep.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
            // Below the selection shape (which is at index 0 → insert separators at 0 too,
            // pushing the pill up is fine: the pill just needs to cover them when passing).
            layer?.insertSublayer(sep, at: 0)
            separators.append(sep)
        }
        while separators.count > needed {
            separators.removeLast().removeFromSuperlayer()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let sepHeight: CGFloat = 14
        for (b, sep) in separators.enumerated() {
            // Boundary b sits between tab b and tab b+1.
            let x = tabButtons[b].frame.maxX + tabSpacing / 2
            sep.frame = NSRect(x: x.rounded(), y: tabButtons[b].frame.midY - sepHeight / 2,
                               width: 1, height: sepHeight)
            // A boundary touching a folded-away tab has no two tabs to divide, and a group
            // header already draws the edge in front of its own run.
            sep.isHidden = draggingIndex != nil || (b == selectedIndex - 1 || b == selectedIndex)
                || hiddenTabs.contains(b) || hiddenTabs.contains(b + 1)
                || groupHeaders[b + 1] != nil
        }
        CATransaction.commit()
    }

    /// Place the selection pill on the selected tab. A selection CHANGE slides it there
    /// (same 0.16s/easeOut as the content cross-slide, so the bar and the content move as
    /// one gesture); anything else — title refresh, window resize, tab add/remove — snaps,
    /// so the pill simply tracks layout. Hidden while reorder mode rearranges the buttons.
    /// Interactive trackpad swipe: place the pill at the interpolated position
    /// between the `from` and `to` tab frames (fraction 0 = from … 1 = to),
    /// tracking the finger with no animation. Mirrors the content cross-slide so
    /// the bar and the content move as one gesture (keyboard switches already get
    /// this for free via the animated `positionSelectionPill`). The controller
    /// drives this every gesture frame.
    func swipePillTrack(fromIndex: Int, toIndex: Int, fraction: CGFloat) {
        guard !reorderModeActive,
              fromIndex >= 0, fromIndex < tabButtons.count,
              toIndex >= 0, toIndex < tabButtons.count else { return }
        swipePillTracking = true
        let f = max(0, min(1, fraction))
        let a = pillFrame(for: tabButtons[fromIndex].frame)
        let b = pillFrame(for: tabButtons[toIndex].frame)
        let frame = NSRect(x: a.minX + (b.minX - a.minX) * f,
                           y: a.minY + (b.minY - a.minY) * f,
                           width: a.width + (b.width - a.width) * f,
                           height: a.height + (b.height - a.height) * f)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionPill.isHidden = false
        selectionPill.frame = frame
        CATransaction.commit()
    }

    /// Settle the pill onto `index`'s tab over the given motion, in sync with the
    /// content swipe settle. Records `index` as displayed so the follow-up
    /// `selectTab` snap is a no-op.
    func swipePillSettle(toIndex index: Int, duration: CFTimeInterval,
                         timing: CAMediaTimingFunction) {
        guard !reorderModeActive, index >= 0, index < tabButtons.count else { return }
        pillDisplayedIndex = index
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        CATransaction.setAnimationTimingFunction(timing)
        selectionPill.isHidden = false
        selectionPill.frame = pillFrame(for: tabButtons[index].frame)
        CATransaction.commit()
    }

    /// End interactive ownership of the pill (controller's swipe teardown).
    func swipePillEnd() { swipePillTracking = false }

    private func positionSelectionPill() {
        // The controller is driving the pill through a live swipe — don't fight it.
        if swipePillTracking { return }
        guard !reorderModeActive, selectedIndex >= 0, selectedIndex < tabButtons.count else {
            selectionPill.isHidden = true
            if reorderModeActive { pillDisplayedIndex = -1 }  // re-place (snap) after reorder
            return
        }
        let target = pillFrame(for: tabButtons[selectedIndex].frame)
        let isSwitch = pillDisplayedIndex != -1 && pillDisplayedIndex != selectedIndex
        pillDisplayedIndex = selectedIndex

        // Slide style: match the content's spring so the pill and the content settle together.
        if isSwitch && Motion.enabled && TabTransitionStyle.current == .slide {
            let fromPos = selectionPill.presentation()?.position ?? selectionPill.position
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            selectionPill.isHidden = false
            selectionPill.frame = target                  // model jumps to the final position
            let spring = CompactWindowController.tabSlideSpring(
                "position", from: NSValue(point: fromPos), to: NSValue(point: selectionPill.position))
            selectionPill.add(spring, forKey: "pillSwitch")
            CATransaction.commit()
            return
        }

        CATransaction.begin()
        if isSwitch && Motion.enabled && TabTransitionStyle.current == .crossfade {
            // Crossfade: a plain settle in step with the content.
            CATransaction.setAnimationDuration(Motion.duration)
            CATransaction.setAnimationTimingFunction(Motion.timing)
        } else {
            CATransaction.setDisableActions(true)
        }
        selectionPill.isHidden = false
        selectionPill.frame = target
        CATransaction.commit()
    }

    @objc private func newTabClicked() {
        onNewTab?()
    }
}

/// One tab: title + trailing close X. Click selects, the X closes. In reorder
/// mode (Cmd+Shift) a horizontal drag is reported to the bar; the window is
/// pinned immovable then, so these drag events actually reach us.
extension CompactTabBarView {
    // MARK: - Wheel over the bar → switch tabs

    /// Scroll over the tab bar switches tabs: wheel down (or a two-finger swipe
    /// left) moves toward the next tab, matching both the pane swipe and ⌘→.
    ///
    /// The bar sits in the window's titlebar region, where scroll events never
    /// reach a content view on their own — `CompactWindow.sendEvent` forwards
    /// them here.
    override func scrollWheel(with event: NSEvent) {
        // Dominant axis: a mouse wheel gives dy, a trackpad swipe across the bar dx.
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if position.isVertical, overflow > 0, abs(dy) > abs(dx) {
            scrollOffset = min(overflow, max(0, scrollOffset - dy * (event.hasPreciseScrollingDeltas ? 1 : tabHeight)))
            needsLayout = true
            return
        }
        let delta = abs(dx) > abs(dy) ? dx : dy

        guard event.hasPreciseScrollingDeltas else {
            // A wheel whose notches are not smoothed (some third-party drivers):
            // the delta arrives in line units → one notch, one tab.
            if abs(delta) > 0.1 { stepTab(towardNext: delta < 0) }
            return
        }
        // Everything else — a trackpad gesture, and an ordinary wheel too, since
        // macOS smooths its notches into precise deltas — arrives as a dense
        // stream of small deltas, so bank the distance and step per threshold.
        // A trackpad marks the start of a gesture; a wheel has no phase at all, so
        // fall back to the pause between notches. Without a boundary the leftover
        // of one notch tops up the next, and every other notch moves two tabs.
        if event.phase.contains(.began) || event.timestamp - wheelLastTime > 0.1 {
            wheelAccum = 0
        }
        wheelLastTime = event.timestamp
        // Drop the momentum tail, or one flick keeps spinning through tabs long
        // after the fingers lift.
        guard event.momentumPhase.isEmpty else { return }
        wheelAccum += delta
        guard abs(wheelAccum) >= Self.wheelPointsPerTab else { return }
        stepTab(towardNext: wheelAccum < 0)
        wheelAccum = 0   // drop the overshoot: never burst several tabs at once
    }

    /// Select the next/previous tab in the row the user can actually see.
    private func stepTab(towardNext next: Bool) {
        guard let idx = TabRow.neighbor(of: selectedIndex, count: tabButtons.count,
                                        hidden: hiddenTabs, next: next) else { return }
        onTabSelected?(idx)
    }
}

extension CompactTabBarView {
    /// The tab bar `view` belongs to, if any. A scroll lands on whatever sits under
    /// the pointer — a tab, a group header, the "+" button, or the bar's own
    /// background — and all of them answer with the same bar.
    static func enclosing(_ view: NSView?) -> CompactTabBarView? {
        var v = view
        while let current = v {
            if let bar = current as? CompactTabBarView { return bar }
            v = current.superview
        }
        return nil
    }
}

private final class TabButton: NSView, ImmediateTitlebarClick {
    var onClick: (() -> Void)?
    var onClose: (() -> Void)?
    /// Committed inline rename (Return or focus loss). "" reverts to the auto title.
    var onRename: ((String) -> Void)?
    /// Returns whether the bar is in Cmd+Shift reorder mode right now.
    var isReorderActive: (() -> Bool)?
    /// Drag-to-reorder callbacks. `dx` is the cursor's horizontal offset from
    /// the grab point, in window coordinates.
    var onDragBegan: (() -> Void)?
    /// `dx` is the horizontal offset from the grab point; the point is where the cursor is
    /// on screen, which is what tells the bar whether the tab has been pulled out of it.
    var onDragMoved: ((CGFloat, NSPoint) -> Void)?
    var onDragEnded: (() -> Void)?

    private func dragCoordinate(_ event: NSEvent) -> CGFloat {
        let position = (superview as? CompactTabBarView)?.position ?? .top
        return position.coordinate(event.locationInWindow)
    }

    private var dragStartOffset: CGFloat?
    private var didDrag = false

    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var isSelected: Bool

    init(title: String, isSelected: Bool) {
        self.isSelected = isSelected
        super.init(frame: .zero)
        wantsLayer = true
        updateBackground()

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 11)
        titleLabel.textColor = isSelected ? .labelColor : .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        closeButton.title = "✕"
        closeButton.bezelStyle = .inline
        closeButton.isBordered = false
        closeButton.font = NSFont.systemFont(ofSize: 9)
        closeButton.contentTintColor = .tertiaryLabelColor
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        // Chrome-style: the close affordance appears only while the pointer is over
        // the tab (mouseEntered/Exited below). hitTest already skips it when hidden.
        closeButton.isHidden = true
        addSubview(closeButton)

        // The title's trailing gap to the close button is NOT required: a freshly
        // created TabButton is momentarily 0pt wide (its real width is set in the
        // bar's layout()), and at 0pt the leading(10) + gap(4) + close button
        // (14) + trailing(6) chain can't be satisfied — required-vs-required would
        // log an Auto Layout conflict every launch. Dropping this one to 999 lets
        // it yield only at that impossible transient width; at any real tab width
        // it's fully satisfied, so the layout is unchanged.
        let titleTrailing = titleLabel.trailingAnchor.constraint(
            lessThanOrEqualTo: closeButton.leadingAnchor, constant: -4)
        titleTrailing.priority = .init(999)
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            titleTrailing,

            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 14),
            closeButton.heightAnchor.constraint(equalToConstant: 14),
        ])

        let tracking = NSTrackingArea(
            rect: .zero,
            options: [.activeInActiveApp, .inVisibleRect, .mouseEnteredAndExited],
            owner: self, userInfo: nil
        )
        addTrackingArea(tracking)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// In-place title update (button reuse path). Skipped while an inline rename
    /// field is open so it doesn't clobber what the user is typing.
    func setTitle(_ title: String) {
        guard editField == nil else { return }
        let t = title.isEmpty ? "Damson" : title
        if titleLabel.stringValue != t { titleLabel.stringValue = t }
    }

    /// In-place selection update (button reuse path). Drives the title color;
    /// the sliding pill (bar-level) shows the highlight itself. Re-applies the
    /// reorder fill, which is selection-dependent, while that mode is active.
    func setSelected(_ sel: Bool) {
        guard isSelected != sel else { return }
        isSelected = sel
        titleLabel.textColor = sel ? .labelColor : .secondaryLabelColor
        if (layer?.borderWidth ?? 0) > 0 {
            setReorderMode(true)
        } else {
            updateBackground()   // drop/allow the hover wash as selection moves
        }
    }

    // The tab bar sits in the titlebar region, whose background is window-
    // draggable. A custom NSView with a clear background defaults to
    // `mouseDownCanMoveWindow == true`, so the window server HOLDS each
    // mouseDown for ~0.5s to disambiguate a window-move drag before delivering
    // it — that delay was the whole "tab switch is slow" symptom. Returning
    // false makes a click on a tab claim its mouseDown immediately. (Empty bar
    // areas keep the default, so the window stays draggable by them.)
    override var mouseDownCanMoveWindow: Bool { false }

    // Route all events to self except the close button, otherwise the title
    // label (an NSTextField) swallows mouseDown and clicks miss the tab.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if !closeButton.isHidden, closeButton.frame.contains(local) {
            return closeButton
        }
        return bounds.contains(local) ? self : nil
    }

    private var hovered = false

    private func updateBackground() {
        layer?.cornerRadius = 7
        // The selection highlight is the bar's sliding shape (rendered beneath the
        // buttons), so the button itself stays clear in normal mode — a per-button
        // background could only ever snap, since buttons are recreated on every update.
        // Unselected tabs get a Chrome-like hover wash.
        layer?.backgroundColor = (hovered && !isSelected)
            ? NSColor.white.withAlphaComponent(0.06).cgColor
            : NSColor.clear.cgColor
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        closeButton.isHidden = false
        if (layer?.borderWidth ?? 0) == 0 { updateBackground() }   // not in reorder chip mode
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        closeButton.isHidden = true
        if (layer?.borderWidth ?? 0) == 0 { updateBackground() }
    }

    /// Pop-out styling while Cmd+Shift reorder mode is active: accent border +
    /// a subtle lift so it reads as a draggable chip.
    func setReorderMode(_ on: Bool) {
        if on {
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.secondaryLabelColor.withAlphaComponent(0.32).cgColor
            layer?.backgroundColor = NSColor.white
                .withAlphaComponent(isSelected ? 0.18 : 0.10).cgColor
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.25
            layer?.shadowRadius = 3
            layer?.shadowOffset = CGSize(width: 0, height: -1)
        } else {
            layer?.borderWidth = 0
            layer?.shadowOpacity = 0
            updateBackground()
        }
    }

    /// Stronger "lifted" styling while this tab is being dragged: deeper shadow
    /// and a brighter fill so it clearly reads as picked up. Releasing returns
    /// to the (still active) reorder-mode look.
    func setGrabbed(_ on: Bool) {
        if on {
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = NSColor(white: dark ? 0.23 : 0.94, alpha: 1).cgColor
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.5
            layer?.shadowRadius = 7
            layer?.shadowOffset = CGSize(width: 0, height: -2)
        } else {
            setReorderMode(true)
        }
    }

    override func mouseDown(with event: NSEvent) {
        // Claim the sequence; the click is acted on in mouseUp, a drag (in
        // reorder mode) in mouseDragged.
        dragStartOffset = dragCoordinate(event)
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startOffset = dragStartOffset, isReorderActive?() == true else { return }
        let dx = dragCoordinate(event) - startOffset
        if !didDrag, abs(dx) > 4 {
            didDrag = true
            onDragBegan?()
        }
        if didDrag { onDragMoved?(dx, NSEvent.mouseLocation) }
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag {
            onDragEnded?()
        } else if event.clickCount >= 2, isReorderActive?() != true {
            // Double-click → inline title editing. (Single click is selection.)
            beginEditing()
        } else {
            onClick?()
        }
        dragStartOffset = nil
        didDrag = false
    }

    @objc private func closeClicked() {
        onClose?()
    }

    // MARK: - Middle-click to close

    /// True between a middle-button press on this tab and its release.
    private var middleDown = false

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseDown(with: event) }
        middleDown = true
    }

    /// Closes on RELEASE, and only while the cursor is still over the tab — so a middle
    /// press that wanders off before letting go is a cancel, the same escape hatch every
    /// browser gives for a gesture that shuts something.
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, middleDown else { return super.otherMouseUp(with: event) }
        middleDown = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClose?() }
    }

    // MARK: - Inline rename

    private var editField: NSTextField?

    private func beginEditing() {
        guard editField == nil else { return }
        let f = NSTextField(string: titleLabel.stringValue)
        f.font = titleLabel.font
        f.isBezeled = false
        f.drawsBackground = true
        f.backgroundColor = .textBackgroundColor
        f.textColor = .labelColor
        f.focusRingType = .none
        f.usesSingleLineMode = true
        f.lineBreakMode = .byTruncatingTail
        f.delegate = self
        f.translatesAutoresizingMaskIntoConstraints = false
        addSubview(f)
        NSLayoutConstraint.activate([
            f.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            f.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            f.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        editField = f
        titleLabel.isHidden = true
        window?.makeFirstResponder(f)
        f.currentEditor()?.selectAll(nil)
    }

    /// End editing — remove the field and restore the label. editField is set to nil first to prevent re-entry (controlTextDidEndEditing).
    private func endEditing() -> String? {
        guard let f = editField else { return nil }
        editField = nil
        let text = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        f.removeFromSuperview()
        titleLabel.isHidden = false
        return text
    }
}

extension TabButton: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            if let text = endEditing() { onRename?(text) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            _ = endEditing()   // Esc — discard changes
            return true
        default:
            return false
        }
    }

    // If editing ends via focus loss (clicking elsewhere), commit the current value.
    func controlTextDidEndEditing(_ obj: Notification) {
        if let text = endEditing() { onRename?(text) }
    }
}
