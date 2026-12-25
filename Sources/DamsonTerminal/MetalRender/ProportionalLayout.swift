import AppKit
import CoreText

/// Places one grid row's cells when prose is drawn in a proportional face.
///
/// The grid itself is untouched: the PTY, selection and copy still work in columns. This
/// only answers "where on screen is column c of this row", as `cols + 1` edges, plus the
/// shaped glyphs of the prose. Every cell falls in one of these kinds:
///
/// - **text** — letters, digits, punctuation, CJK. Flows at the face's own advances.
/// - **inline** — symbols and emoji (→ ✓ 🎉). Drawn by the fixed-width path, one slot
///   wide, but carried along by the text around them.
/// - **border** — box drawing, blocks, `|`, ASCII rules like `-----`. Fixed-width face, at
///   exactly the column the program put it.
/// - **number** — a number standing at the start of a column. Drawn in the text face, one
///   character per cell, so columns of figures still line up.
///
/// A run of text starts at its own grid column, and ends at two blanks, a border, or the
/// edge of a filled panel. Each run is therefore re-anchored, which is what keeps columns,
/// indents and box sides aligned however far the text before them drifted. Text wider than
/// its cells first uses up the blanks after it and only then is condensed.
final class ProportionalLayout {
    struct Glyph {
        let id: CGGlyph
        /// Index into `fonts`.
        let font: Int
        /// Pen position from the row's first column, in points.
        var x: CGFloat
        /// Horizontal condensing (1 = natural).
        var scaleX: CGFloat
        /// CJK-width glyphs are wide enough that whole-pixel placement is not noticeable.
        let wide: Bool
    }

    struct Row {
        /// Left edge of each column from the row's first, plus the right edge of the last.
        /// Never decreasing.
        var edges: [CGFloat]
        /// Text glyphs by the column of the character they draw.
        var glyphs: [Int: [Glyph]] = [:]
        /// Columns drawn from `glyphs` rather than by the fixed-width path.
        var isText: [Bool]

        func x(_ col: Int) -> CGFloat { edges[min(max(col, 0), edges.count - 1)] }

        /// Position between columns, for a cursor in motion.
        func x(_ col: Double) -> CGFloat {
            let lo = Int(col.rounded(.down))
            return x(lo) + (x(lo + 1) - x(lo)) * CGFloat(col - Double(lo))
        }

        /// The column whose slot contains `x`; `edges.count - 1` past the end.
        func column(at x: CGFloat) -> Int {
            var lo = 0, hi = edges.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if edges[mid] <= x { lo = mid + 1 } else { hi = mid }
            }
            return max(lo - 1, 0)
        }
    }

    enum Kind { case blank, text, inline, border, number }

    /// Faces the shaped glyphs refer to: the text face plus whatever CoreText substituted
    /// for characters it lacks (Apple SD Gothic Neo for Hangul beside a Latin face).
    private(set) var fonts: [NSFont] = []
    private var fontIndex: [NSFont: Int] = [:]
    private let regular: NSFont
    private let bold: NSFont
    private let cellW: CGFloat
    private let spaceW: CGFloat

    private struct PieceKey: Hashable { let chars: [Character]; let bold: Bool }
    private struct Piece {
        /// Left edge of each character, plus the total width.
        var edges: [CGFloat]
        /// Glyphs with the index of the character they belong to; `x` from the piece start.
        var glyphs: [(char: Int, glyph: Glyph)]
        var width: CGFloat { edges[edges.count - 1] }
    }
    private var pieces: [PieceKey: Piece] = [:]
    private static let maxPieces = 8192

    init(family: String, size: CGFloat, cellW: CGFloat) {
        (regular, bold) = Self.faces(family: family, size: size)
        self.cellW = cellW
        spaceW = min((" " as NSString).size(withAttributes: [.font: regular]).width, cellW)
    }

    /// Empty family = the system font. An uninstalled one falls back to it as well.
    static func faces(family: String, size: CGFloat) -> (regular: NSFont, bold: NSFont) {
        if !family.isEmpty, let f = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)
            ?? NSFont(name: family, size: size) {
            return (f, NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask))
        }
        return (.systemFont(ofSize: size), .systemFont(ofSize: size, weight: .bold))
    }

    // MARK: - Classification

    /// Kind of a character on its own, before its neighbours are considered.
    static func kind(of ch: Character) -> Kind {
        if ch == " " || ch == "\u{00A0}" { return .blank }
        if ch == "|" { return .border }
        if ch.isASCII { return .text }
        guard let v = ch.unicodeScalars.first?.value else { return .blank }
        switch v {
        case 0x2320...0x2321, 0x239B...0x23BD,   // tall brackets, scan lines
             0x2500...0x259F,                    // box drawing, blocks
             0x2800...0x28FF,                    // braille graphs
             0xE000...0xF8FF, 0xF0000...0x10FFFF, // Powerline, Nerd Font icons
             0x1FB00...0x1FBFF:                  // legacy computing
            return .border
        default: break
        }
        if Cell.isEmojiPresentation(ch) { return .inline }
        switch v {
        case 0x0590...0x08FF: return .inline     // right-to-left: stays in grid order
        case 0x00A1..<0x2000, 0x2010...0x2027, 0x2030...0x205E, 0x20A0...0x20CF,
             0x2E80...0x3247, 0x3250...0xD7FF, 0xF900...0xFAFF,
             0xFE10...0xFE6F, 0xFF01...0xFFEE, 0x20000...0x3FFFF:
            return .text
        default: return .inline
        }
    }

    static func classify(_ cells: [Cell]) -> [Kind] {
        let n = cells.count
        var kinds = [Kind](repeating: .blank, count: n)
        for c in 0..<n {
            if cells[c].isContinuation {
                // Follows its lead; an orphan (its lead was overwritten) is just a gap.
                kinds[c] = c > 0 && !cells[c - 1].isContinuation ? kinds[c - 1] : .blank
            } else {
                kinds[c] = kind(of: cells[c].char)
            }
        }
        markRules(cells, &kinds)
        markNumbers(cells, &kinds)
        return kinds
    }

    /// `-----`, `=====`, `+---+`, `.....`: borders drawn in ASCII. Two in a row is `--flag`
    /// or `==`, and three dots is an ellipsis, so those stay text.
    private static func markRules(_ cells: [Cell], _ kinds: inout [Kind]) {
        var c = 0
        while c < cells.count {
            let ch = cells[c].char
            var end = c + 1
            while end < cells.count, cells[end].char == ch { end += 1 }
            let needed: Int
            switch ch {
            case "-", "=", "_", "*", "~", "#", "+": needed = 3
            case ".": needed = 4
            default: needed = .max
            }
            if end - c >= needed { for i in c..<end { kinds[i] = .border } }
            c = end
        }
        for i in cells.indices where cells[i].char == "+" || cells[i].char == ":" {
            func isRule(_ j: Int) -> Bool {
                cells.indices.contains(j) && kinds[j] == .border && "-=".contains(cells[j].char)
            }
            if isRule(i - 1) || isRule(i + 1) { kinds[i] = .border }
        }
    }

    /// A whole number (`1024`, `4.0K`, `12:30`, `-3%`) that opens a column: at the row's
    /// start, after two blanks, or just inside a border.
    private static func markNumbers(_ cells: [Cell], _ kinds: inout [Kind]) {
        var c = 0
        while c < cells.count {
            guard kinds[c] != .blank else { c += 1; continue }
            var end = c
            while end < cells.count, kinds[end] != .blank, kinds[end] != .border { end += 1 }
            guard end > c else { c += 1; continue }
            let opens = c == 0 || kinds[c - 1] == .border
                || (kinds[c - 1] == .blank && (c == 1 || kinds[c - 2] == .blank || kinds[c - 2] == .border))
            if opens, isNumber(cells[c..<end].map(\.char)) { for i in c..<end { kinds[i] = .number } }
            c = end
        }
    }

    private static func isNumber(_ word: [Character]) -> Bool {
        var body = word[...]
        var unit = 0
        while let last = body.last, "KMGTPBkib".contains(last), unit < 3 { body.removeLast(); unit += 1 }
        return body.contains { ("0"..."9").contains($0) }
            && body.allSatisfy { ("0"..."9").contains($0) || ".,:%+-/".contains($0) }
    }

    /// Columns where a filled panel begins or ends, which no run may cross.
    ///
    /// A background change on its own is not enough: an inline highlight, a word-level diff
    /// or a TUI's own inverse-video cursor sits in the middle of a sentence, and anchoring
    /// there would tear the sentence open. A panel is told apart by its padding — blank on
    /// both sides of the boundary, or a fill that both starts and ends with one.
    static func panelEdges(_ cells: [Cell]) -> Set<Int> {
        struct Fill: Equatable { var bg: TermColor?; var inverse: Bool; var fg: TermColor? }
        func fill(_ c: Cell) -> Fill {
            Fill(bg: c.attrs.bg, inverse: c.attrs.inverse, fg: c.attrs.inverse ? c.attrs.fg : nil)
        }
        func blank(_ i: Int) -> Bool { cells[i].char == " " && !cells[i].isContinuation }
        var segments: [(range: Range<Int>, fill: Fill)] = []
        for c in cells.indices {
            let f = fill(cells[c])
            if let last = segments.last, last.fill == f || cells[c].isContinuation {
                segments[segments.count - 1].range = last.range.lowerBound..<(c + 1)
            } else {
                segments.append((c..<(c + 1), f))
            }
        }
        guard segments.count > 1 else { return [] }
        var out: Set<Int> = []
        for (i, s) in segments.enumerated() {
            let lo = s.range.lowerBound, hi = s.range.upperBound
            if i > 0, blank(lo - 1), blank(lo) { out.insert(lo) }
            // The same fill two segments away means this is one fill with a highlight in it.
            let resumed = (i >= 2 && segments[i - 2].fill == s.fill)
                || (i + 2 < segments.count && segments[i + 2].fill == s.fill)
            let filled = s.fill.bg != nil || s.fill.inverse
            if filled, !resumed, s.range.count >= 3, blank(lo), blank(hi - 1) {
                out.insert(lo)
                out.insert(hi)
            }
        }
        return out
    }

    // MARK: - Layout

    func row(_ cells: [Cell]) -> Row {
        let n = cells.count
        let kinds = Self.classify(cells)
        let anchors = Self.panelEdges(cells)
        var row = Row(edges: (0...n).map { CGFloat($0) * cellW },
                      isText: kinds.map { $0 == .text || $0 == .number })
        var c = 0
        while c < n {
            switch kinds[c] {
            case .blank, .border:
                c += 1
            case .number:
                placeInCell(c, cells, &row)
                c += 1
            case .text, .inline:
                c = placeRun(from: c, cells, kinds, anchors, &row)
            }
        }
        return row
    }

    private func placeInCell(_ c: Int, _ cells: [Cell], _ row: inout Row) {
        guard !cells[c].isContinuation else { return }
        let p = piece([cells[c].char], bold: cells[c].attrs.bold)
        let scale = min(1, cellW / max(p.width, 0.01))
        let x = CGFloat(c) * cellW + (cellW - p.width * scale) / 2
        row.glyphs[c] = p.glyphs.map { place($0.glyph, at: x, scale: scale) }
    }

    /// Lay out the run starting at `start` and the blanks after it; returns the column
    /// after those blanks.
    private func placeRun(from start: Int, _ cells: [Cell], _ kinds: [Kind],
                          _ anchors: Set<Int>, _ row: inout Row) -> Int {
        let n = cells.count
        func flows(_ i: Int) -> Bool { i < n && (kinds[i] == .text || kinds[i] == .inline) }
        var end = start + 1
        while end < n, !anchors.contains(end) {
            if flows(end) { end += 1; continue }
            guard kinds[end] == .blank, flows(end + 1), !anchors.contains(end + 1) else { break }
            end += 2
        }
        var next = end
        while next < n, kinds[next] == .blank, next == end || !anchors.contains(next) { next += 1 }
        if anchors.contains(end) { next = end }

        // Natural layout, from 0.
        var edges = [CGFloat](repeating: 0, count: end - start + 1)
        var placed: [(col: Int, glyph: Glyph)] = []
        var pen: CGFloat = 0
        var c = start
        while c < end {
            if kinds[c] == .inline {
                edges[c - start] = pen
                pen += cellW
                c += 1
                continue
            }
            var cols: [Int] = [], chars: [Character] = []
            let isBold = cells[c].attrs.bold
            var stop = c
            while stop < end, kinds[stop] != .inline, cells[stop].attrs.bold == isBold {
                if !cells[stop].isContinuation { cols.append(stop); chars.append(cells[stop].char) }
                stop += 1
            }
            guard !cols.isEmpty else { edges[c - start] = pen; c = stop; continue }
            let p = piece(chars, bold: isBold)
            for (i, col) in cols.enumerated() {
                let left = pen + p.edges[i], right = pen + p.edges[i + 1]
                edges[col - start] = left
                // A wide character's second column is the middle of its glyph.
                if col + 1 < stop, cells[col + 1].isContinuation { edges[col + 1 - start] = (left + right) / 2 }
            }
            placed += p.glyphs.map { (cols[$0.char], place($0.glyph, at: pen, scale: 1)) }
            pen += p.width
            c = stop
        }
        edges[end - start] = pen

        // Fit: up to the next thing on the row, less a gap so the two stay apart.
        let origin = CGFloat(start) * cellW
        let nextX = CGFloat(next) * cellW
        let room = nextX - origin - (next > end && next < n ? cellW / 2 : 0)
        let scale = pen > room ? room / pen : 1
        for i in edges.indices { row.edges[start + i] = origin + edges[i] * scale }
        for (col, g) in placed {
            row.glyphs[col, default: []].append(
                Glyph(id: g.id, font: g.font, x: origin + g.x * scale, scaleX: scale, wide: g.wide))
        }

        // The blanks take up the slack. The first is a normal space, so that a cursor after
        // "word " does not move back once the next word is typed.
        if next > end {
            let from = row.edges[end]
            let count = next - end
            let first = count == 1 ? nextX - from : min(spaceW, (nextX - from) / CGFloat(count))
            for i in 1...count {
                row.edges[end + i] = i == count ? nextX
                    : from + first + (nextX - from - first) * CGFloat(i - 1) / CGFloat(count - 1)
            }
        } else {
            row.edges[end] = nextX   // the slot before a border reaches it, leaving no seam
        }
        return next
    }

    private func place(_ g: Glyph, at x: CGFloat, scale: CGFloat) -> Glyph {
        Glyph(id: g.id, font: g.font, x: x + g.x * scale, scaleX: scale, wide: g.wide)
    }

    // MARK: - Shaping

    private func piece(_ chars: [Character], bold isBold: Bool) -> Piece {
        let key = PieceKey(chars: chars, bold: isBold)
        if let hit = pieces[key] { return hit }
        if pieces.count >= Self.maxPieces { pieces.removeAll(keepingCapacity: true) }
        let p = shape(chars, font: isBold ? bold : regular)
        pieces[key] = p
        return p
    }

    private func shape(_ chars: [Character], font: NSFont) -> Piece {
        var text = ""
        var starts: [Int] = []          // UTF-16 offset of each character
        var charAt: [Int] = []          // and back
        for (i, ch) in chars.enumerated() {
            // Composed, as in `GlyphRasterizer.draw`: Hangul can arrive as separate Jamo.
            let s = String(ch).precomposedStringWithCanonicalMapping
            starts.append(charAt.count)
            charAt += repeatElement(i, count: s.utf16.count)
            text += s
        }
        // Ligatures off: each character keeps its own glyph, hence its own color and slot.
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [.font: font, .ligature: 0]))
        let width = max(CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), 0)

        var edges: [CGFloat] = []
        for s in starts {
            let x = CGFloat(CTLineGetOffsetForStringIndex(line, s, nil))
            edges.append(min(max(x, edges.last ?? 0), width))
        }
        edges.append(width)

        var glyphs: [(char: Int, glyph: Glyph)] = []
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            guard let face = attrs[kCTFontAttributeName as String] as? NSFont else { continue }
            let n = CTRunGetGlyphCount(run)
            var ids = [CGGlyph](repeating: 0, count: n)
            var positions = [CGPoint](repeating: .zero, count: n)
            var indices = [CFIndex](repeating: 0, count: n)
            CTRunGetGlyphs(run, CFRange(location: 0, length: n), &ids)
            CTRunGetPositions(run, CFRange(location: 0, length: n), &positions)
            CTRunGetStringIndices(run, CFRange(location: 0, length: n), &indices)
            let f = index(of: face)
            for k in 0..<n where charAt.indices.contains(indices[k]) {
                let c = charAt[indices[k]]
                guard chars[c] != " " else { continue }
                glyphs.append((c, Glyph(id: ids[k], font: f, x: positions[k].x, scaleX: 1,
                                        wide: Cell.isWide(chars[c]))))
            }
        }
        return Piece(edges: edges, glyphs: glyphs)
    }

    private func index(of font: NSFont) -> Int {
        if let i = fontIndex[font] { return i }
        fonts.append(font)
        fontIndex[font] = fonts.count - 1
        return fonts.count - 1
    }
}
