import AppKit
import XCTest
@testable import DamsonTerminal

@MainActor
final class TerminalPreviewTests: XCTestCase {
    private func draw(_ config: DamsonConfig, scale: CGFloat = 2) throws -> NSBitmapImageRep {
        guard MetalDevice.shared != nil else { throw XCTSkip("Metal device unavailable") }
        return NSBitmapImageRep(cgImage: try XCTUnwrap(TerminalPreview.image(
            of: "\u{1b}[31millicit\u{1b}[0m\nsecond line", config: config, cols: 20, rows: 2, scale: scale)))
    }

    /// Previews share one renderer, so nothing of the previous font may carry over.
    func testSwitchingFontsBackAndForthIsRepeatable() throws {
        let plain = DamsonConfig(fontFamily: "Menlo", fontSize: 14)
        var prose = plain
        prose.proportionalFontFamily = "Helvetica"
        let first = try draw(plain).tiffRepresentation
        let second = try draw(prose).tiffRepresentation
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try draw(plain).tiffRepresentation, first)
        XCTAssertEqual(try draw(prose).tiffRepresentation, second)
    }

    func testSizeFollowsFontPaddingAndScale() throws {
        let config = DamsonConfig(fontFamily: "Menlo", fontSize: 14, padding: NSSize(width: 10, height: 8))
        let cell = CellMetrics.measured(font: try XCTUnwrap(NSFont(name: "Menlo", size: 14)), scale: 2)
        let rep = try draw(config)
        let size = TerminalPreview.size(config: config, cols: 20, rows: 2, scale: 2)
        XCTAssertEqual(rep.pixelsWide, Int((size.width * 2).rounded()))
        XCTAssertEqual(rep.pixelsHigh, Int((size.height * 2).rounded()))
        XCTAssertEqual(rep.pixelsWide, Int(((cell.width * 20 + 20) * 2).rounded()))
        XCTAssertEqual(rep.pixelsHigh, Int(((cell.height * 2 + 16) * 2).rounded()))
    }
}
