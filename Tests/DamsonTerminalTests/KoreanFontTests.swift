import AppKit
import XCTest
@testable import DamsonTerminal

final class KoreanFontTests: XCTestCase {
    private let korean = "Apple SD Gothic Neo"   // on every Mac

    private func rasterizer(base: String, korean: String?) throws -> GlyphRasterizer {
        let font = try XCTUnwrap(NSFont(name: base, size: 16))
        return GlyphRasterizer(font: font, koreanFamily: korean, cellW: 10, cellH: 20, scale: 2)
    }

    /// The choice must win even over a base font that has Hangul, or picking one would
    /// appear to do nothing with the merged fonts Korean developers use.
    func testTheChosenFontDrawsHangulEvenWhenTheBaseHasIt() throws {
        let base = "AppleMyungjo"
        try XCTSkipIf(NSFont(name: base, size: 16) == nil, "\(base) not installed")
        for ch: Character in ["한", "ㅎ"] {
            XCTAssertEqual(try rasterizer(base: base, korean: korean).resolvedFace(for: ch, bold: false)?.familyName, korean)
            XCTAssertEqual(try rasterizer(base: base, korean: nil).resolvedFace(for: ch, bold: false)?.familyName, base)
        }
    }

    func testOtherTextStaysInTheBaseFont() throws {
        let r = try rasterizer(base: "Menlo", korean: korean)
        XCTAssertEqual(r.resolvedFace(for: "A", bold: false)?.familyName, "Menlo")
        XCTAssertEqual(r.resolvedFace(for: "한", bold: false)?.familyName, korean)
        XCTAssertNotNil(r.raster("한", bold: false, wide: true))
    }

    func testAMissingFontFallsBackToAutomatic() throws {
        let automatic = try rasterizer(base: "Menlo", korean: nil).resolvedFace(for: "한", bold: false)
        let missing = try rasterizer(base: "Menlo", korean: "No Such Font").resolvedFace(for: "한", bold: false)
        XCTAssertEqual(missing?.fontName, automatic?.fontName)
    }
}
