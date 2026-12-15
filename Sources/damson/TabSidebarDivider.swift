import AppKit

/// The hit region stays inside the sidebar, clear of the terminal's scrollbar.
final class TabSidebarDivider: NSView {
    static let defaultWidth: CGFloat = 168
    static let minimumBody: CGFloat = 300
    static let widthKey = "damson.tabSidebarWidth"

    static func clamped(_ width: CGFloat) -> CGFloat {
        min(420, max(120, width))
    }

    static var savedWidth: CGFloat {
        let value = UserDefaults.standard.double(forKey: widthKey)
        return value > 0 ? clamped(value) : defaultWidth
    }

    var onResize: ((CGFloat) -> Void)?
    var isLeft = true { didSet { needsDisplay = true } }
    private var startX: CGFloat?
    private var startWidth: CGFloat = 0

    override var mouseDownCanMoveWindow: Bool { false }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: isLeft ? bounds.maxX - 1 : 0, y: 0, width: 1, height: bounds.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            startX = nil
            onResize?(Self.defaultWidth)
            return
        }
        guard let parent = superview else { return }
        startX = event.locationInWindow.x
        startWidth = isLeft ? frame.maxX : parent.bounds.width - frame.minX
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX, let parent = superview else { return }
        let delta = (event.locationInWindow.x - startX) * (isLeft ? 1 : -1)
        let available = parent.bounds.width - Self.minimumBody
        onResize?(Self.clamped(min(available, (startWidth + delta).rounded())))
    }

    override func mouseUp(with event: NSEvent) {
        startX = nil
    }
}
