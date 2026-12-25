import AppKit
import XCTest
@testable import damson

@MainActor
final class WindowChromeTests: XCTestCase {
    private func window() -> NSWindow {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                 styleMask: [.titled, .resizable], backing: .buffered, defer: true)
    }

    /// A fully clear window makes the window server redo the shadow for every frame, which
    /// is many times the GPU cost of the terminal. The color must stay non-zero, yet too
    /// faint to change the chosen opacity.
    func testTranslucentWindowIsNotFullyClear() {
        for blur in [true, false] {
            let w = window()
            WindowChrome.apply(to: w, opacity: 0.9, blur: blur, radius: 8)
            XCTAssertFalse(w.isOpaque)
            XCTAssertGreaterThan(w.backgroundColor.alphaComponent, 0)
            XCTAssertLessThan(w.backgroundColor.alphaComponent, 1.0 / 255)
        }
    }

    func testOpaqueWindowKeepsTheSystemBackground() {
        let w = window()
        WindowChrome.apply(to: w, opacity: 1, blur: true, radius: 8)
        XCTAssertTrue(w.isOpaque)
        XCTAssertEqual(w.backgroundColor, .windowBackgroundColor)
    }
}
