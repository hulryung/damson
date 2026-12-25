import AppKit
import XCTest
@testable import DamsonTerminal

final class ProportionalLayoutTests: XCTestCase {
    private let cellW: CGFloat = 9
    private lazy var layout = ProportionalLayout(family: "Helvetica", size: 14, cellW: cellW)

    private func cells(_ s: String, cols: Int = 0, attrs: CellAttrs = CellAttrs()) -> [Cell] {
        var out: [Cell] = []
        for ch in s {
            out.append(Cell(char: ch, attrs: attrs))
            if Cell.isWide(ch) { out.append(.continuation(attrs: attrs)) }
        }
        while out.count < cols { out.append(.empty(attrs: CellAttrs())) }
        return out
    }

    private func grid(_ col: Int) -> CGFloat { CGFloat(col) * cellW }

    private func assertMonotonic(_ row: ProportionalLayout.Row, _ message: String = "",
                                 line: UInt = #line) {
        for (a, b) in zip(row.edges, row.edges.dropFirst()) {
            XCTAssertLessThanOrEqual(a, b + 0.001, message, line: line)
        }
    }

    func testProseFlowsNarrowerThanTheGrid() {
        let row = layout.row(cells("illicit little fills", cols: 40))
        XCTAssertLessThan(row.x(20), grid(20) * 0.7)
        XCTAssertEqual(row.x(40), grid(40), accuracy: 0.001)
        assertMonotonic(row)
    }

    func testBoxSidesStayOnTheirColumns() {
        for text in ["illicit", "WWWWWWWWWWWWWWWW", "한글 상자", "a → b 🎉"] {
            var c = cells("│ " + text, cols: 21)
            c.append(contentsOf: cells("│"))
            let row = layout.row(c)
            XCTAssertEqual(row.x(0), 0)
            XCTAssertEqual(row.x(21), grid(21), accuracy: 0.001, text)
            XCTAssertFalse(row.isText[21])
            assertMonotonic(row, text)
        }
    }

    func testColumnsAfterTwoBlanksAreAnchored() {
        let row = layout.row(cells("ill  WWWW  end", cols: 20))
        XCTAssertEqual(row.x(5), grid(5), accuracy: 0.001)
        XCTAssertEqual(row.x(11), grid(11), accuracy: 0.001)
        assertMonotonic(row)
    }

    func testWideTextIsCondensedOnlyWhenOutOfRoom() throws {
        let roomy = layout.row(cells("WWWW", cols: 20))
        XCTAssertEqual(try XCTUnwrap(roomy.glyphs[0]?.first).scaleX, 1)
        XCTAssertGreaterThan(roomy.x(4), grid(4))
        let tight = layout.row(cells("WWWWWWWW│"))
        XCTAssertLessThan(try XCTUnwrap(tight.glyphs[0]?.first).scaleX, 1)
        XCTAssertEqual(tight.x(8), grid(8), accuracy: 0.001)
    }

    func testAsciiRulesAreBordersButFlagsAreText() {
        XCTAssertEqual(ProportionalLayout.classify(cells("+---+")), Array(repeating: .border, count: 5))
        XCTAssertEqual(ProportionalLayout.classify(cells("--x")), Array(repeating: .text, count: 3))
        XCTAssertEqual(ProportionalLayout.classify(cells("a...")), Array(repeating: .text, count: 4))
    }

    func testNumbersThatOpenAColumnKeepTheirCells() {
        for s in ["1024 a", " 512 a", "x  4.0K b"] {
            let c = cells(s)
            let row = layout.row(c)
            let kinds = ProportionalLayout.classify(c)
            XCTAssertTrue(kinds.contains(.number), s)
            for i in kinds.indices where kinds[i] == .number { XCTAssertEqual(row.x(i), grid(i), accuracy: 0.001, s) }
        }
        XCTAssertFalse(ProportionalLayout.classify(cells("about 12 files")).contains(.number))
    }

    /// Claude Code draws its own cursor as one inverse cell inside the line.
    func testInverseCursorDoesNotTearTheSentence() {
        let plain = cells("some words here", cols: 30)
        var marked = plain
        for col in [4, 7] {
            marked = plain
            marked[col].attrs.inverse = true
            XCTAssertEqual(layout.row(marked).edges, layout.row(plain).edges)
        }
    }

    func testInlineHighlightInAFilledRowFlows() {
        var a = CellAttrs(); a.bg = .palette(1)
        var b = CellAttrs(); b.bg = .palette(2)
        let row = cells("  let foo ", attrs: a) + cells("bar", attrs: b) + cells(" baz     ", attrs: a)
        XCTAssertTrue(ProportionalLayout.panelEdges(row).isEmpty)
    }

    func testPaddedPanelIsAnchored() {
        var a = CellAttrs(); a.bg = .palette(4)
        let row = cells("illi") + cells(" item ", attrs: a) + cells("tail")
        XCTAssertEqual(ProportionalLayout.panelEdges(row), [4, 10])
        let placed = layout.row(row)
        XCTAssertEqual(placed.x(4), grid(4), accuracy: 0.001)
        XCTAssertEqual(placed.x(10), grid(10), accuracy: 0.001)
    }

    func testColumnLookupInvertsEdges() {
        let row = layout.row(cells("│ illicit 한글 WW │ 12  end", cols: 40))
        for col in 0..<40 where row.x(col + 1) > row.x(col) {
            XCTAssertEqual(row.column(at: (row.x(col) + row.x(col + 1)) / 2), col)
        }
        XCTAssertEqual(row.column(at: -5), 0)
        XCTAssertEqual(row.column(at: grid(41)), 40)
    }

    func testTypingASpaceThenAWordDoesNotMoveBack() {
        let before = layout.row(cells("hello ", cols: 40)).x(6)
        let after = layout.row(cells("hello w", cols: 40)).x(6)
        XCTAssertEqual(before, after, accuracy: 0.5)
    }

    func testOddRowsDoNotTrap() {
        let orphan = [Cell.continuation(attrs: CellAttrs())]
        for c in [[], orphan, orphan + cells("a"), cells("a") + orphan, cells("e\u{301}\u{302} שלום ไทย 각"),
                  cells("한") + orphan, cells("|"), cells(" a")] {
            let row = layout.row(c)
            XCTAssertEqual(row.edges.count, c.count + 1)
            assertMonotonic(row)
        }
    }

    // MARK: - Through the renderer

    private func sample() -> Grid {
        let grid = Grid(cols: 64, rows: 17, pen: CellAttrs(fg: .default))
        func at(_ r: Int, _ c: Int) { grid.setCursor(row: r + 1, col: c + 1) }   // CUP is 1-based
        func line(_ r: Int, _ s: String) { at(r, 0); for ch in s { grid.putChar(ch) } }
        line(0, "╭──────────────────────────────────────────────────────────╮")
        line(1, "│ Proportional prose reads easier. 가변 글꼴 본문입니다.   │")
        line(2, "│ WWWW ILLICIT → arrows ✓ and 🎉 flow with the sentence.   │")
        line(3, "╰──────────────────────────────────────────────────────────╯")
        line(4, "┌──────────┬────────┬──────────────┐")
        line(5, "│ Name     │ Size   │ 설명         │")
        line(6, "├──────────┼────────┼──────────────┤")
        line(7, "│ main.rs  │   1024 │ 진입점       │")
        line(8, "│ lib.rs   │    512 │ 라이브러리   │")
        line(9, "└──────────┴────────┴──────────────┘")
        line(10, "+------+------+")
        line(11, "| ill  | WWWW |")
        line(12, "    func add(a: Int) { return a + 1 }")
        at(13, 0)
        grid.applySGR([48, 5, 22]); for ch in "+ let name = " { grid.putChar(ch) }
        grid.applySGR([48, 5, 28]); for ch in "\"inline\"" { grid.putChar(ch) }
        grid.applySGR([48, 5, 22]); for ch in " // same row          " { grid.putChar(ch) }
        grid.applySGR([0])
        at(14, 0)
        grid.applySGR([1]); for ch in "Bold text " { grid.putChar(ch) }; grid.applySGR([0])
        grid.applySGR([4]); for ch in "underlined text" { grid.putChar(ch) }; grid.applySGR([0])
        line(15, "~/dev/damson $ echo hello")
        at(15, 20)
        grid.setCursorVisible(true)
        return grid
    }

    func testRenderedSheetKeepsBordersAndHitTesting() throws {
        guard MetalDevice.shared != nil else { throw XCTSkip("Metal device unavailable") }
        var config = DamsonConfig(fontFamily: "Menlo", fontSize: 14, proportionalFontFamily: "")
        let grid = sample()
        let metrics = CellMetrics(width: ("M" as NSString).size(withAttributes: [
            .font: NSFont(name: "Menlo", size: 14)!]).width, height: 17)
        func render(_ name: String, state: RenderState = RenderState()) throws -> (NSBitmapImageRep, MetalTerminalBackend) {
            let backend = try XCTUnwrap(MetalTerminalBackend(config: config))
            let cg = try XCTUnwrap(backend.renderToCGImage(
                grid: grid, config: config, state: state, metrics: metrics, cols: 64, rows: 17, scale: 2))
            let rep = NSBitmapImageRep(cgImage: cg)
            if let dir = ProcessInfo.processInfo.environment["DAMSON_SHOT_DIR"] {
                try rep.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
            }
            return (rep, backend)
        }
        let (prose, backend) = try render("proportional")
        var composing = RenderState(markedText: "한글")
        composing.selectionAnchor = GridPos(row: 1, col: 2)
        composing.selectionHead = GridPos(row: 1, col: 14)
        _ = try render("proportional-ime")
        _ = try render("proportional-ime", state: composing)
        config.proportionalFontFamily = nil
        let (plain, _) = try render("fixed")

        // The box's right side occupies the same pixels in both renderings.
        func strip(_ rep: NSBitmapImageRep, row: Int, col: Int) -> [NSColor?] {
            let x0 = Int((4 + CGFloat(col) * metrics.width) * 2) + 2, y = (4 + row * 17) * 2 + 17
            return (0..<Int(metrics.width * 2) - 4).map { rep.colorAt(x: x0 + $0, y: y) }
        }
        for (row, col) in [(1, 59), (2, 59), (5, 11), (7, 20), (8, 35)] {
            XCTAssertEqual(strip(prose, row: row, col: col), strip(plain, row: row, col: col), "\(row),\(col)")
        }

        // A click in the middle of where a character is drawn lands on that character.
        let layout = ProportionalLayout(family: "", size: 14, cellW: metrics.width).row(grid.unifiedRow(1))
        for col in 2..<30 {
            let p = NSPoint(x: 4 + (layout.x(col) + layout.x(col + 1)) / 2, y: 4 + 17 * 1.5)
            let hit = backend.cell(at: backend.contentView.convert(p, to: nil), grid: grid, metrics: metrics)
            XCTAssertEqual(hit, GridPos(row: 1, col: col))
        }
    }
}
