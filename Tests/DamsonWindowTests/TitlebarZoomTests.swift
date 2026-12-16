import AppKit
import XCTest
@testable import damson

final class TitlebarZoomTests: XCTestCase {
    private final class ZoomRecorder: NSObject, NSWindowDelegate {
        var requests = 0

        func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
            requests += 1
            return false
        }
    }

    @MainActor
    func testDoubleClickBesideTrafficLightsZoomsOnceOnEveryEdge() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var settings = original
        let controller = CompactWindowController(firstTab: .init(argv: ["/bin/cat"]))
        let window = try XCTUnwrap(controller.window as? CompactWindow)
        let root = try XCTUnwrap(window.contentView)
        let recorder = ZoomRecorder()
        window.delegate = recorder
        defer { window.delegate = controller }

        for position in [TabBarPosition.left, .bottom, .right, .top] {
            settings["damson.tabBarPosition"] = position.rawValue
            defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
            controller.applyTabBarBackground()
            root.layoutSubtreeIfNeeded()
            controller.centerTrafficLights()
            let green = try XCTUnwrap(window.standardWindowButton(.zoomButton))
            let frame = green.convert(green.bounds, to: nil)
            let point = NSPoint(x: frame.maxX + 5, y: frame.midY)
            recorder.requests = 0
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 2,
                    pressure: type == .leftMouseUp ? 0 : 1))
                window.sendEvent(event)
            }
            XCTAssertEqual(recorder.requests, 1, "Double click with tabs at \(position)")
        }
    }

    @MainActor
    func testZoomExcludesWindowButtonsTabsAndTerminal() throws {
        _ = NSApplication.shared
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        var settings = original
        let controller = CompactWindowController(firstTab: .init(argv: ["/bin/cat"]))
        let window = try XCTUnwrap(controller.window as? CompactWindow)
        let root = try XCTUnwrap(window.contentView)
        for position in TabBarPosition.allCases {
            settings["damson.tabBarPosition"] = position.rawValue
            defaults.setVolatileDomain(settings, forName: UserDefaults.argumentDomain)
            controller.applyTabBarBackground()
            root.layoutSubtreeIfNeeded()
            controller.centerTrafficLights()
            func center(_ view: NSView) -> NSPoint {
                let rect = view.convert(view.bounds, to: nil)
                return NSPoint(x: rect.midX, y: rect.midY)
            }
            for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                let button = try XCTUnwrap(window.standardWindowButton(type))
                XCTAssertFalse(window.isEmptyTitlebar(at: center(button)))
            }
            let bar = try XCTUnwrap(controller.tabBar)
            let tab = try XCTUnwrap(bar.subviews.first { $0 is ImmediateTitlebarClick })
            let plus = try XCTUnwrap(bar.subviews.first { $0 is NSButton })
            XCTAssertFalse(window.isEmptyTitlebar(at: center(tab)))
            XCTAssertFalse(window.isEmptyTitlebar(at: center(plus)))
            XCTAssertFalse(window.isEmptyTitlebar(at: center(controller.contentContainer)))
            XCTAssertEqual(window.isEmptyTitlebar(at: center(bar)), position == .top)
        }
    }
}
