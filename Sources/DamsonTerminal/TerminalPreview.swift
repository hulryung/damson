import AppKit

/// Draws a short piece of terminal output to an image with the real renderer, so a settings
/// preview shows exactly what a pane would: the same fallback faces, cell size and
/// proportional layout.
@MainActor
public enum TerminalPreview {
    /// One renderer for every preview; changing fonts only rebuilds its glyph atlas.
    private static var backend: MetalTerminalBackend?

    /// `text` may contain SGR colors and `\n`; other control sequences are ignored. The
    /// cursor is drawn after the last character. nil when Metal is unavailable.
    public static func image(of text: String, config: DamsonConfig, cols: Int, rows: Int,
                             scale: CGFloat) -> CGImage? {
        guard let backend = backend ?? MetalTerminalBackend(config: config) else { return nil }
        self.backend = backend
        backend.applyConfig(config)
        let grid = Grid(cols: cols, rows: rows, pen: CellAttrs(fg: .default))
        let writer = Writer(grid)
        let parser = VTParser()
        parser.delegate = writer
        parser.feed(Data((text + "\u{1b}[0m").utf8))
        return backend.renderToCGImage(
            grid: grid, config: config, state: RenderState(),
            metrics: CellMetrics.measured(font: backend.renderFont, scale: scale),
            cols: cols, rows: rows, scale: scale)
    }

    /// The size in points `image` will have, without drawing it.
    public static func size(config: DamsonConfig, cols: Int, rows: Int, scale: CGFloat) -> CGSize {
        let cell = CellMetrics.measured(
            font: fontWithNerdFallback(family: config.fontFamily, size: config.fontSize), scale: scale)
        return CGSize(width: cell.width * CGFloat(cols) + config.padding.width * 2,
                      height: cell.height * CGFloat(rows) + config.padding.height * 2)
    }

    private final class Writer: VTParserDelegate {
        let grid: Grid
        init(_ grid: Grid) { self.grid = grid }
        func vtParser(_ parser: VTParser, didEmitText text: String) { for ch in text { grid.putChar(ch) } }
        func vtParser(_ parser: VTParser, didExecute byte: UInt8) {
            if byte == 0x0A { grid.setCursor(row: grid.cursorRow + 2, col: 1) }   // CUP is 1-based
        }
        func vtParser(_ parser: VTParser, didEmitCSI params: [Int], intermediates: [UInt8],
                      finalByte: UInt8, privateMarker: UInt8?) {
            if finalByte == UInt8(ascii: "m"), privateMarker == nil { grid.applySGR(params) }
        }
        func vtParser(_ parser: VTParser, didEmitOSC params: [String]) {}
    }
}
