import DamsonTerminal
import XCTest
@testable import damson

final class SettingCostTests: XCTestCase {
    func testDefaultsCarryNoWarning() {
        XCTAssertNil(SettingCost.screenEffect(.none))
        XCTAssertNil(SettingCost.textAnimation(appear: .none, disappear: .none))
        XCTAssertNil(SettingCost.cursorMotion(.none, motionEnabled: true))
        XCTAssertNil(SettingCost.ligatures(on: false, proportionalText: false))
        XCTAssertNil(SettingCost.proportionalText(on: false))
    }

    /// An effect that redraws forever must never be described as free when idle.
    func testMovingEffectsWarnAboutIdleUse() {
        for effect in ScreenEffect.allCases where effect != .none {
            let note = SettingCost.screenEffect(effect)
            XCTAssertEqual(note?.hasPrefix("High GPU use"), effect.isAnimated, effect.rawValue)
            XCTAssertEqual(note?.contains("Nothing extra when idle"), !effect.isAnimated, effect.rawValue)
        }
    }

    func testEitherTextAnimationWarns() {
        XCTAssertNotNil(SettingCost.textAnimation(appear: .fade, disappear: .none))
        XCTAssertNotNil(SettingCost.textAnimation(appear: .none, disappear: .burn))
    }

    func testCursorMotionIsSilentWhenAnimationsAreOff() {
        XCTAssertNotNil(SettingCost.cursorMotion(.trail, motionEnabled: true))
        XCTAssertNil(SettingCost.cursorMotion(.trail, motionEnabled: false))
    }

    /// Ligatures are not applied while proportional text is on, so they cost nothing then.
    func testLigaturesAreSilentWithProportionalText() {
        XCTAssertNotNil(SettingCost.ligatures(on: true, proportionalText: false))
        XCTAssertNil(SettingCost.ligatures(on: true, proportionalText: true))
    }
}
