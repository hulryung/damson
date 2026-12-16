import AppKit
import XCTest
@testable import damson

final class TabTransitionTests: XCTestCase {
    @MainActor
    private func makeWindow() -> CompactWindowController {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        addTeardownBlock { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var settings = original
        settings["damson.tabBarPosition"] = "left"
        settings["damson.tabTransition"] = "slide"
        settings["damson.animations"] = false  // skip tab creation effects
        defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
        let controller = CompactWindowController(firstTab: .init(argv: ["/bin/cat"]))
        for _ in 0..<2 { controller.addNewTab(configOverride: .init(argv: ["/bin/cat"])) }
        controller.window?.contentView?.layoutSubtreeIfNeeded()
        settings["damson.animations"] = true
        defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
        return controller
    }

    private func scroll(_ dx: Int32, phase: CGScrollPhase = .changed) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                          wheel1: 0, wheel2: dx, wheel3: 0))
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    @MainActor
    private func checkSlide(incoming: PaneTreeView, outgoing: PaneTreeView, edge: CGFloat) throws {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            XCTAssertNil(incoming.layer?.animation(forKey: "switchIn"))
            return
        }
        let arrival = try XCTUnwrap(incoming.layer?.animation(forKey: "switchIn") as? CAAnimationGroup)
        let exit = try XCTUnwrap(outgoing.layer?.animation(forKey: "switchOut") as? CAAnimationGroup)
        let slideIn = try XCTUnwrap(arrival.animations?.first as? CASpringAnimation)
        let slideOut = try XCTUnwrap(exit.animations?.first as? CASpringAnimation)
        XCTAssertEqual(slideIn.keyPath, "transform.translation.x")
        XCTAssertEqual(slideOut.keyPath, "transform.translation.x")
        XCTAssertEqual(slideIn.fromValue as? CGFloat, edge)
        XCTAssertEqual(slideIn.toValue as? CGFloat, 0)
        XCTAssertEqual(slideOut.fromValue as? CGFloat, 0)
        XCTAssertEqual(slideOut.toValue as? CGFloat, -edge)
    }

    @MainActor
    func testKeyboardAndSwipeSlideHorizontallyOnEveryEdge() throws {
        let controller = makeWindow()
        let defaults = UserDefaults.standard
        var settings = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        for position in TabBarPosition.allCases {
            settings["damson.tabBarPosition"] = position.rawValue
            defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
            controller.applyTabBarBackground()
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            let width = controller.contentContainer.bounds.width
            // Wrap both ways. Next always enters from the right, previous from the left.
            for next in [true, false] {
                let source = next ? 2 : 0
                let destination = next ? 0 : 2
                let incoming = controller.tabs[destination].tree
                let outgoing = controller.tabs[source].tree
                let edge = next ? width : -width
                controller.selectTab(source)
                if next { controller.selectNextTab(nil) } else { controller.selectPreviousTab(nil) }
                XCTAssertEqual(controller.currentIndex, destination)
                try checkSlide(incoming: incoming, outgoing: outgoing, edge: edge)

                controller.selectTab(source)
                controller.tabBar.scrollWheel(with: try scroll(next ? -80 : 80))
                XCTAssertEqual(controller.currentIndex, destination)
                try checkSlide(incoming: incoming, outgoing: outgoing, edge: edge)

                // Clicking the same destination follows index order, without wrapping.
                controller.selectTab(source)
                controller.tabBar.onTabSelected?(destination, nil)
                try checkSlide(incoming: incoming, outgoing: outgoing, edge: -edge)

                controller.selectTab(source)
                let dx = -edge / 4
                controller.tabSwipeUpdate(translation: dx)
                XCTAssertEqual(outgoing.swipeTranslationX, dx)
                XCTAssertEqual(incoming.swipeTranslationX, edge + dx)
                controller.tabSwipeEnd(translation: dx, velocity: 0)
                let settle = try XCTUnwrap(outgoing.layer?.animation(forKey: "swipeSettle") as? CABasicAnimation)
                XCTAssertEqual(settle.keyPath, "transform.translation.x")
                XCTAssertEqual(settle.toValue as? CGFloat, -edge)
                controller.selectTab(source)
            }
        }
    }

    @MainActor
    func testPagesStayOneWidthApartBeforeRepaintingOnReversalAndRepeat() {
        let controller = makeWindow()
        let incoming = controller.tabs[0].tree
        let outgoing = controller.tabs[2].tree
        let width = controller.contentContainer.bounds.width
        let reentry = TabTransitionCoordinator.SwitchReentry(incomingOffset: -width / 4)

        // Reversing brings the page on the left back from its current position.
        controller.tabTransitions.parkTabSwitch(incoming: incoming, outgoing: outgoing,
                                                towardNext: false, reentry: reentry)
        XCTAssertEqual(incoming.swipeTranslationX, -width / 4)
        XCTAssertEqual(outgoing.swipeTranslationX, width * 0.75)

        // Repeating next must start a fresh pair, even if the old page was still visible.
        controller.tabTransitions.parkTabSwitch(incoming: incoming, outgoing: outgoing,
                                                towardNext: true, reentry: reentry)
        XCTAssertEqual(incoming.swipeTranslationX, width)
        XCTAssertEqual(outgoing.swipeTranslationX, 0)
    }

    @MainActor
    func testSwipeTakesOverAnUnfinishedKeyboardSlide() {
        let controller = makeWindow()
        let width = controller.contentContainer.bounds.width
        let current = controller.tabs[0].tree
        let previous = controller.tabs[2].tree

        controller.selectNextTab(nil)
        controller.tabSwipeUpdate(translation: width / 4)
        XCTAssertNil(current.layer?.animation(forKey: "switchIn"))
        XCTAssertNil(previous.layer?.animation(forKey: "switchOut"))
        XCTAssertTrue(previous.isSwipePreview)
        XCTAssertTrue(previous.superview === controller.contentContainer)
        XCTAssertEqual(previous.swipeTranslationX, -width * 0.75)

        controller.selectTab(2)
        controller.selectNextTab(nil)
        controller.tabSwipeUpdate(translation: -width / 4)
        XCTAssertNil(previous.superview)
        XCTAssertTrue(controller.tabs[1].tree.isSwipePreview)
        XCTAssertEqual(current.swipeTranslationX, -width / 4)
        controller.selectTab(0)
    }

    @MainActor
    func testSecondFlickEndsEvenWhenTheFirstFlickDetachesItsSurface() throws {
        let controller = makeWindow()
        let surface = try XCTUnwrap(controller.activeSurfaceView)
        for _ in 0..<2 {
            surface.scrollWheel(with: try scroll(0, phase: .began))
            surface.scrollWheel(with: try scroll(-120))
            surface.scrollWheel(with: try scroll(0, phase: .ended))
        }
        XCTAssertNil(surface.window)
        XCTAssertEqual(controller.currentIndex, 0)
        XCTAssertNotNil(controller.tabs[1].tree.layer?.animation(forKey: "swipeSettle"))
        // A new touch finishes the pending switch without starting another one.
        controller.tabSwipeUpdate(translation: 0)
        XCTAssertEqual(controller.currentIndex, 1)
        XCTAssertTrue(controller.tabs.allSatisfy { !$0.tree.isSwipePreview && $0.tree.swipeTranslationX == 0 })
    }
}
