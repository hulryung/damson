import AppKit

enum TabBarPosition: String, CaseIterable {
    case top, bottom, left, right

    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey: "damson.tabBarPosition") ?? "") ?? .top
    }

    var isVertical: Bool { self == .left || self == .right }

    // Logical order runs left to right or top to bottom. AppKit's y axis points up.
    func coordinate(_ point: NSPoint) -> CGFloat { isVertical ? -point.y : point.x }
}
