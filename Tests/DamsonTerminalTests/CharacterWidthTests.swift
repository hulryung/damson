import AppKit
import XCTest
@testable import DamsonTerminal

/// The width policy: a character takes the number of cells the shell's `wcwidth` gives it,
/// and the renderer fits the glyph to those cells — never the other way round.
final class CharacterWidthTests: XCTestCase {
    override func setUp() { Cell.treatAmbiguousAsWide = false }

    private func assertCells(_ chars: String, _ cells: Int, line: UInt = #line) {
        for ch in chars {
            XCTAssertEqual(Cell.isWide(ch) ? 2 : 1, cells, "\(ch)", line: line)
        }
    }

    func testHangulAndFullwidthTakeTwoCells() {
        assertCells("한글각ㄱㅏ漢あア、。「」ＡＢ１！￦", 2)
    }

    func testLatinTakesOneCell() {
        assertCells("Aaé0~ｱ￩", 1)
    }

    /// Ambiguous in Unicode, 1 in every `wcwidth`: ㉈ belongs with ①, not with ㉠.
    func testAmbiguousSymbolsTakeOneCell() {
        assertCells("①⑳Ⓐⓐ❶Ⅳ※★℃●→“”…—·㉈㉏", 1)
    }

    /// Wide in Unicode (enclosed CJK), so these take two whatever the setting says.
    func testEnclosedHangulTakesTwoCells() {
        assertCells("㉠㉮㈀㈜㎏㊀", 2)
    }

    func testRarerWideBlocksTakeTwoCells() {
        assertCells("〈〉ꥠ︐﹐﹫𗀀𛀀🈂🈷", 2)
    }

    private func raster(_ ch: Character, wide: Bool) throws -> (GlyphRasterizer.Bitmap, [Int]) {
        let r = GlyphRasterizer(font: try XCTUnwrap(NSFont(name: "Menlo", size: 16)),
                                cellW: 10, cellH: 20, scale: 2)
        let bmp = try XCTUnwrap(r.raster(ch, bold: false, wide: wide))
        let inked = (0..<bmp.width).filter { x in
            (0..<bmp.height).contains { bmp.bytes[$0 * bmp.width + x] > 60 }
        }
        return (bmp, inked)
    }

    func testTwoCellSymbolIsCenteredInItsSlot() throws {
        let (bmp, inked) = try raster("㉠", wide: true)
        let left = try XCTUnwrap(inked.first), right = bmp.width - 1 - (try XCTUnwrap(inked.last))
        XCTAssertLessThanOrEqual(abs(left - right), 3, "left gap \(left)px, right gap \(right)px")
    }

    /// ① squeezed into one cell uses the height the cell has to spare instead of staying a
    /// tiny circle, and the digit in ❶ stays open.
    func testSqueezedCircledDigitIsTallerThanWide() throws {
        let r = GlyphRasterizer(font: try XCTUnwrap(NSFont(name: "Menlo", size: 16)),
                                cellW: 10, cellH: 20, scale: 2)
        let bmp = try XCTUnwrap(r.raster("①", bold: false, wide: false, forceFit: true))
        let on = { (x: Int, y: Int) in bmp.bytes[y * bmp.width + x] > 60 }
        let xs = (0..<bmp.width).filter { x in (0..<bmp.height).contains { on(x, $0) } }
        let ys = (0..<bmp.height).filter { y in (0..<bmp.width).contains { on($0, y) } }
        XCTAssertEqual(bmp.width, 20, "still one cell")
        XCTAssertGreaterThan(Double(ys.count), Double(xs.count) * 1.15)
    }

    /// ⏺ defaults to text presentation. Drawn from Apple Color Emoji into a coverage mask
    /// it was a faint square; a text face gives a solid disc.
    func testRecordSymbolIsASolidTextGlyph() throws {
        let (bmp, _) = try raster("⏺", wide: false)
        XCTAssertFalse(bmp.isColor)
        XCTAssertGreaterThan(bmp.bytes.filter { $0 > 240 }.count, 60)
    }
}
