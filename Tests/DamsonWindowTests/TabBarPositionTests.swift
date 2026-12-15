import AppKit
import XCTest
@testable import damson

final class TabBarPositionTests: XCTestCase {
    func testForwardSwitchFollowsTabOrder() {
        let size = CGSize(width: 700, height: 430)
        for position in TabBarPosition.allCases {
            let side = position == .left || position == .right
            XCTAssertEqual(position.entryDistance(in: size, style: .slide), side ? -430 : 700)
            XCTAssertEqual(position.entryDistance(in: size, style: .crossfade), side ? -24 : 24)
            XCTAssertEqual(position.translationKey, side ? "transform.translation.y" : "transform.translation.x")
        }
    }

    @MainActor
    func testMovingStripKeepsButtonsAndOrdersThemAlongEdge() {
        _ = NSApplication.shared
        let bar = CompactTabBarView(frame: .zero)
        bar.update(titles: ["One", "Two", "Three"], selectedIndex: 1)
        let tabs = bar.subviews.filter { $0 is ImmediateTitlebarClick }
        XCTAssertEqual(tabs.count, 3)
        for position in TabBarPosition.allCases + [.top] {
            bar.position = position
            bar.setFrameSize(position.isVertical ? NSSize(width: 168, height: 202) : NSSize(width: 480, height: 38))
            bar.layoutSubtreeIfNeeded()
            for tab in tabs {
                XCTAssertTrue(tab.superview === bar)
                XCTAssertTrue(bar.bounds.contains(tab.frame))
                XCTAssertFalse(tab.frame.isEmpty)
            }
            for (a, b) in zip(tabs, tabs.dropFirst()) {
                XCTAssertFalse(a.frame.intersects(b.frame))
                XCTAssertLessThan(position.coordinate(a.frame.origin), position.coordinate(b.frame.origin))
            }
            if position == .top { XCTAssertEqual(tabs.first?.frame.minX, 80) }
            if position == .bottom { XCTAssertEqual(tabs.first?.frame.maxY, bar.bounds.maxY) }
        }
    }

    @MainActor
    func testShortSidebarRevealsSelectionAcrossCollapsedGroup() {
        _ = NSApplication.shared
        let bar = CompactTabBarView(frame: NSRect(x: 0, y: 0, width: 168, height: 202))
        bar.position = .left
        let titles = (1...18).map(String.init)
        var groups = Array<CompactTabBarView.GroupSlot?>(repeating: nil, count: titles.count)
        for i in 1...3 {
            groups[i] = .init(name: "Build", colorIndex: 1, collapsed: true,
                              isFirst: i == 1, memberCount: 3, attention: false)
        }
        for index in [17, 0, 16] {
            bar.update(titles: titles, selectedIndex: index, groups: groups)
            bar.layoutSubtreeIfNeeded()
            let tabs = bar.subviews.filter { $0 is ImmediateTitlebarClick && !($0 is TabGroupHeaderView) }
            XCTAssertTrue(bar.bounds.contains(tabs[index].frame))
            XCTAssertTrue(tabs[1...3].allSatisfy(\.isHidden))
            XCTAssertEqual(tabs[0].frame.minY - tabs[4].frame.minY, 64)
        }
    }
}

extension TabBarPositionTests {
    @MainActor
    func testCompactWindowSwitchesEdgesWithoutReplacingSessions() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        let controller = CompactWindowController(firstTab: .init(argv: ["/bin/cat"]))
        controller.addNewTab(configOverride: .init(argv: ["/bin/cat"]))
        let sessions = controller.sessions.map(ObjectIdentifier.init)
        let root = try XCTUnwrap(controller.window?.contentView)
        for position in TabBarPosition.allCases + [.top] {
            var settings = original
            settings["damson.tabBarPosition"] = position.rawValue
            settings["damson.tabTransition"] = "slide"
            settings["damson.animations"] = true
            defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
            controller.applyTabBarBackground()
            root.layoutSubtreeIfNeeded()
            let body = controller.contentContainer.frame
            let strip = controller.tabBar.frame
            XCTAssertEqual(controller.tabBar.position, position)
            XCTAssertFalse(body.intersects(strip))
            XCTAssertFalse(body.isEmpty)
            XCTAssertFalse(strip.isEmpty)
            switch position {
            case .top: XCTAssertEqual(strip.minY, body.maxY)
            case .bottom: XCTAssertEqual(strip.maxY, body.minY)
            case .left: XCTAssertEqual(strip.maxX, body.minX)
            case .right: XCTAssertEqual(strip.minX, body.maxX)
            }
            controller.selectNextTab(nil)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let layer = controller.tabs[0].tree.layer
                let group = try XCTUnwrap(layer?.animation(forKey: "switchIn") as? CAAnimationGroup)
                let slide = try XCTUnwrap(group.animations?.first as? CASpringAnimation)
                XCTAssertEqual(slide.keyPath, position.translationKey)
                let start = try XCTUnwrap(slide.fromValue as? NSNumber)
                XCTAssertEqual(start.doubleValue.sign, position.isVertical ? .minus : .plus)
            }
            controller.selectPreviousTab(nil)
            XCTAssertEqual(controller.currentIndex, 1)

            settings["damson.tabTransition"] = "none"
            defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
            controller.selectNextTab(nil)
            XCTAssertNil(controller.tabs[0].tree.layer?.animation(forKey: "switchIn"))

            settings["damson.tabTransition"] = "crossfade"
            defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
            controller.selectPreviousTab(nil)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let layer = controller.tabs[1].tree.layer
                let group = try XCTUnwrap(layer?.animation(forKey: "switchIn") as? CAAnimationGroup)
                let push = try XCTUnwrap(group.animations?.first as? CABasicAnimation)
                XCTAssertEqual(push.keyPath, position.translationKey)
                XCTAssertEqual(push.fromValue as? NSNumber, position.isVertical ? 24 : -24)
                XCTAssertEqual((group.animations?.last as? CABasicAnimation)?.keyPath, "opacity")
            }
            XCTAssertEqual(controller.currentIndex, 1)
            XCTAssertEqual(controller.sessions.map(ObjectIdentifier.init), sessions)
        }
    }
}
