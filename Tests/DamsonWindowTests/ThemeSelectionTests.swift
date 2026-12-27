import DamsonTerminal
import XCTest
@testable import damson

final class ThemeSelectionTests: XCTestCase {
    private func suite() -> UserDefaults {
        let name = "damson.test.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func testAFixedThemeIgnoresTheSystem() {
        let d = suite()
        d.set("Nord", forKey: "damson.theme")
        d.set("One Light", forKey: "damson.lightTheme")
        XCTAssertEqual(ThemeSelection.current(in: d, dark: true)?.name, "Nord")
        XCTAssertEqual(ThemeSelection.current(in: d, dark: false)?.name, "Nord")
    }

    func testFollowingTheSystemPicksOneOfTwo() {
        let d = suite()
        d.set(true, forKey: "damson.themeFollowsSystem")
        d.set("Nord", forKey: "damson.theme")
        XCTAssertEqual(ThemeSelection.current(in: d, dark: true)?.name, "Nord")
        XCTAssertEqual(ThemeSelection.current(in: d, dark: false)?.name, ThemeSelection.defaultLight)
        d.set("One Light", forKey: "damson.lightTheme")
        XCTAssertEqual(ThemeSelection.current(in: d, dark: false)?.name, "One Light")
        d.set("no such theme", forKey: "damson.lightTheme")
        XCTAssertEqual(ThemeSelection.current(in: d, dark: false)?.name, ThemeSelection.defaultLight)
    }

    func testNothingStoredLeavesTheDefault() {
        XCTAssertNil(ThemeSelection.current(in: suite(), dark: true))
    }
}
