import AppKit
import CoreText

/// Rasterizes a single character into a grayscale coverage bitmap sized to the
/// full cell (1 cell wide, or 2 for wide/CJK), at the backing scale for retina
/// crispness.
///
/// **Fallback policy.** The configured base font draws everything it can. What it
/// lacks falls through, in order, to: (1) for private-use icons only, the installed
/// Nerd Font (`anyInstalledNerdFont`, the same face the legacy cascade lists) when the
/// base is not itself a Nerd Font — CoreText's own recommendation for a BMP PUA
/// codepoint is LastResort, so without this tier a Starship or Powerlevel10k prompt on a
/// plain coding font drew bordered boxes for every icon; (2) the pinned CJK face
/// (`cjkFallbackFont`, D2Coding family) — tried for ANY missing character, not just
/// East-Asian, so symbols that Korean coding fonts carry (circled digits ①–⑳ etc.)
/// render deterministically the same on every machine; (3) the system-recommended
/// font for that character (`CTFontCreateForString` — Apple Symbols, Hiragino, …).
/// Every fallback tier scales the glyph down to fit the cell when its ink
/// overflows (ambiguous-width symbols like ④ drawn into a 1-cell box, which the
/// CJK face renders full-width). Glyph lookup is a direct per-font cmap query
/// (`CTFontGetGlyphsForCharacters`), which does NOT honor `NSFont.cascadeList`;
/// fallbacks are therefore resolved explicitly here. Only a character no installed
/// font can draw stays blank.
///
/// Rasterizing into the full cell (rather than a tight bbox) trades atlas space
/// for simplicity: the render quad is exactly the cell rect, no per-glyph
/// bearing math. Atlas growth/eviction is a later optimization.
final class GlyphRasterizer {
    /// How a glyph whose ink overflows its assigned cell box is handled.
    enum OverflowFit {
        /// Natural pen layout, no overflow handling (the common monospace case).
        case none
        /// Shrink the overflowing ink to fit 1 cell, centered (powerline shapes
        /// fill the cell edge-to-edge). Used for fallback faces and, when
        /// double-width is off, for oversized Nerd icons.
        case fitOneCell
        /// Render the icon at natural size into a 2-cell box, centered in it, and
        /// flag the bitmap (`overflowCells`) so the quad spans the icon's cell and
        /// the one after it — keeps non-Mono Nerd icons big, the way kitty and
        /// Ghostty place them.
        case doubleWidthIcon
    }

    private let font: NSFont
    private let boldFont: NSFont
    /// CJK-only fallback face (e.g. D2CodingLigature Nerd Font Mono); nil if none
    /// installed. Used solely for East-Asian glyphs the base font lacks.
    private let cjkFont: NSFont?
    private let boldCJKFont: NSFont?
    /// The user picked the Hangul face, so it also wins over Hangul the base font carries.
    private let koreanChosen: Bool
    /// Nerd Font for private-use icons the base font lacks; nil when the base is a
    /// Nerd Font already (it carries the whole set) or none is installed. Mirrors the
    /// `fontWithNerdFallback` cascade, which the direct cmap lookup here never sees.
    private let nerdFont: NSFont?
    private let boldNerdFont: NSFont?
    /// Color-emoji fallback face (Apple Color Emoji), sized to fit a cell.
    private let emojiFont: NSFont?
    private let cellW: CGFloat
    private let cellH: CGFloat
    private let scale: CGFloat
    /// Baseline distance from the cell's top, in points.
    private let baseline: CGFloat
    private let gray = CGColorSpaceCreateDeviceGray()
    private let rgb = CGColorSpaceCreateDeviceRGB()

    struct Bitmap {
        var bytes: [UInt8]
        var width: Int
        var height: Int
        /// false = R8 coverage mask (modulated by fg); true = premultiplied BGRA
        /// color (emoji), drawn as-is ignoring fg.
        var isColor: Bool = false
        /// Extra cells the render quad should span beyond the glyph's grid width,
        /// always to the RIGHT: the box is the glyph's own cell plus the cells after
        /// it, which is where the Nerd Fonts convention ("icon, then a space") and
        /// full-width symbol designs both put the spill. The renderer grants the box
        /// only when those cells are blank (see `MetalTerminalBackend.mayOverflowRight`)
        /// and otherwise draws the `forceFit` variant.
        var overflowCells: CGFloat = 0
    }

    init(font: NSFont, koreanFamily: String? = nil, cellW: CGFloat, cellH: CGFloat, scale: CGFloat) {
        self.font = font
        self.boldFont = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        let cjk = cjkFallbackFont(size: font.pointSize, family: koreanFamily)
        self.koreanChosen = koreanFamily.map { NSFont(name: $0, size: font.pointSize) != nil } ?? false
        self.cjkFont = cjk
        self.boldCJKFont = cjk.map { NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask) }
        let nerd: NSFont? = isNerdFont(font.familyName ?? font.fontName)
            ? nil
            : anyInstalledNerdFont().flatMap { NSFont(name: $0, size: font.pointSize) }
        self.nerdFont = nerd
        self.boldNerdFont = nerd.map { NSFontManager.shared.convert($0, toHaveTrait: .boldFontMask) }
        // Size the emoji face to fit the cell box (emoji glyphs are ~1em square).
        self.emojiFont = NSFont(name: "Apple Color Emoji", size: min(cellH, cellW * 2))
        self.cellW = cellW
        self.cellH = cellH
        self.scale = max(scale, 1)
        // Center the ascent+descent box vertically in the cell; baseline sits
        // ascent below the box top. Approximates NSTextView; pixel-tunable.
        let ascent = font.ascender
        let descent = -font.descender
        let topGap = max(0, (cellH - (ascent + descent)) / 2)
        self.baseline = (topGap + ascent).rounded()
    }

    /// Coverage bitmap (mask) or color bitmap for `ch`, or nil for blanks /
    /// unrenderable glyphs.
    ///
    /// Tiers: (1) emoji-presentation chars → Apple Color Emoji as a **color** BGRA
    /// bitmap; (2) base font mask; (3) the installed Nerd Font, for private-use
    /// icons only; (4) pinned CJK face for anything the base lacks (Hangul, and
    /// symbols like ④ that coding fonts carry); (5) the system-recommended font,
    /// fit-scaled into the cell. See the type doc.
    /// `forceFit`: request the shrink-to-one-cell variant of a glyph whose natural-size
    /// (left-anchored, 2-cell) variant would spill into an occupied right neighbor — the
    /// renderer picks per instance (blank neighbor → natural, occupied → fitted).
    func raster(_ ch: Character, bold: Bool, wide: Bool, forceFit: Bool = false) -> Bitmap? {
        if ch == " " || ch == "\u{00A0}" { return nil }
        // Emoji first: emoji-presentation chars (incl. VS16 / ZWJ sequences) render
        // in colour, not as a base-font monochrome glyph.
        if Cell.isEmojiPresentation(ch), let bmp = drawColor(ch, wide: wide) {
            return bmp
        }
        // Private-use icons (Nerd Font symbols) get the overflow check even on
        // the base font: non-Mono variants ("Nerd Font" / "… Propo") give them
        // wider-than-cell advances while the grid assigns 1 cell, and so does a
        // Nerd face standing in for a half-width base (Sarasa, D2Coding). Without
        // it the icon's right half is clipped at the bitmap edge. The icon renders
        // at the size its font designed — double-width, overflowing into the
        // neighbors — and the renderer asks for the shrink-to-one-cell variant
        // (`forceFit`) only for an instance whose neighbors are occupied, the same
        // per-instance rule full-width symbols get. Powerline shapes always fit
        // one cell, edge to edge, because they tile.
        let baseFit: OverflowFit
        if Self.isPrivateUse(ch) {
            baseFit = (forceFit || Self.isPowerline(ch)) ? .fitOneCell : .doubleWidthIcon
        } else {
            // The base font gets the ink-overflow check too (it reroutes only when ink
            // actually escapes the cell box): Korean coding fonts (D2Coding) design
            // EAW-ambiguous symbols (①…⑳, ※, ★) at FULL width while the grid — like
            // every terminal's wcwidth — allocates 1 cell. Unfitted they'd clip at the
            // bitmap edge here (or overlap neighbors via the ligature-shaping path).
            // Normal monospace glyphs never overflow, so they keep the natural pen
            // layout; the bounds query cost is amortized by the atlas cache.
            baseFit = .fitOneCell

            // FULL-WIDTH design in a narrow slot (D2Coding's ①…⑳ etc.): honor the
            // designer's intent — render at NATURAL size on a 2-cell canvas, ink
            // left-anchored at the glyph's own cell so it spills only into the RIGHT
            // neighbor. The renderer uses this variant only when that neighbor is
            // blank; otherwise it re-requests the shrink-fitted variant (`forceFit`).
            // Applies to whichever face would draw the char: the base font, or the
            // pinned CJK fallback when the base lacks the glyph.
            // Gate by the SAME semantic set the width policy uses (Cell.isAmbiguous
            // FullWidthSymbol): only genuine full-width symbol designs (①…⑳, ※, ★ …)
            // earn natural-size overflow. Without this, any wide-ink glyph qualifies —
            // including the geometric shapes/arrows TUIs draw as 1-cell particles and
            // spinners, which would then render oversized and overlap their neighbors.
            if !wide, !forceFit,
               ch.unicodeScalars.count == 1,
               Cell.isAmbiguousFullWidthSymbol(ch.unicodeScalars.first!.value) {
                let f = bold ? boldFont : font
                let face: NSFont? = (fitFactor(ch, in: f, wide: false) != nil)
                    ? f : (bold ? boldCJKFont : cjkFont)
                if let face,
                   let narrowFit = fitFactor(ch, in: face, wide: false),
                   narrowFit < Self.legibleFitFloor,
                   let wideFit = fitFactor(ch, in: face, wide: true), wideFit >= 0.9,
                   var bmp = draw(ch, in: face, wide: true, centered: false) {
                    bmp.overflowCells = 1
                    return bmp
                }
            }
        }
        for (face, fit) in faceChain(for: ch, bold: bold, baseFit: baseFit) {
            if let bmp = draw(ch, in: face, wide: wide, overflow: fit) { return bmp }
        }
        // System fallback: whatever CoreText recommends for this character.
        return drawSystemFallback(ch, bold: bold, wide: wide)
    }

    /// The faces `raster` tries for `ch`, in order, each with its overflow handling,
    /// before asking CoreText. One list for drawing and for `resolvedFace`, so the
    /// policy cannot drift between what is tested and what is drawn.
    private func faceChain(for ch: Character, bold: Bool,
                           baseFit: OverflowFit) -> [(NSFont, OverflowFit)] {
        var chain: [(NSFont, OverflowFit)] = [(bold ? boldFont : font, baseFit)]
        // Icons the base lacks come from the Nerd Font with the same overflow handling
        // the base's own icons get (double-width or fit-one-cell, powerline fills the
        // cell), so a prompt looks the same whichever face supplied each glyph. PUA
        // only: letting the Nerd face answer for Hangul would squash it to half a cell.
        if Self.isPrivateUse(ch), let nerd = bold ? boldNerdFont : nerdFont {
            chain.append((nerd, baseFit))
        }
        // Pinned fallback face — deterministic across machines. Its metrics don't
        // match the base cell, so overflowing ink (full-width ① in a 1-cell
        // ambiguous-width box) is shrink-to-fit instead of clipped.
        if let cjk = bold ? boldCJKFont : cjkFont {
            let first = koreanChosen && Self.isHangul(ch)
            chain.insert((cjk, .fitOneCell), at: first ? 0 : chain.count)
        }
        return chain
    }

    /// Syllables and every jamo block — a syllable being composed shows as a lone jamo.
    private static func isHangul(_ ch: Character) -> Bool {
        guard let u = ch.unicodeScalars.first else { return false }
        switch u.value {
        case 0x1100...0x11FF, 0x3131...0x318E, 0xA960...0xA97F, 0xAC00...0xD7FF: return true
        default: return false
        }
    }

    /// The face `raster` will draw `ch` with: the first in `faceChain` whose own cmap
    /// covers it, else CoreText's recommendation (nil when that is the base face —
    /// no new coverage). A glyph the chosen face has but draws blank still falls
    /// through in `raster`; this answers the policy question, which is what tests ask.
    func resolvedFace(for ch: Character, bold: Bool) -> NSFont? {
        for (face, _) in faceChain(for: ch, bold: bold, baseFit: .none) where hasGlyph(ch, in: face) {
            return face
        }
        return systemResolvedFont(for: ch, bold: bold)
    }

    /// Direct per-font cmap coverage for `ch` (the same query `draw` starts with).
    private func hasGlyph(_ ch: Character, in f: NSFont) -> Bool {
        let utf16 = Array(String(ch).precomposedStringWithCanonicalMapping.utf16)
        guard !utf16.isEmpty else { return false }
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        return utf16.withUnsafeBufferPointer { buf in
            CTFontGetGlyphsForCharacters(f as CTFont, buf.baseAddress!, &glyphs, utf16.count)
        }
    }

    /// Private Use Area codepoints — Nerd Font / powerline icon space. The grid
    /// always treats these as 1 cell, but only Mono font variants constrain
    /// their ink to one cell.
    static func isPrivateUse(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let u = ch.unicodeScalars.first else { return false }
        switch u.value {
        case 0xE000...0xF8FF, 0xF0000...0xFFFFD, 0x100000...0x10FFFD: return true
        default: return false
        }
    }

    /// Powerline separators/shapes (U+E0B0–U+E0D7): designed to butt flush
    /// against neighboring cells — when fitted, they must FILL the cell box
    /// edge-to-edge or segmented prompt bars show seams.
    static func isPowerline(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let u = ch.unicodeScalars.first else { return false }
        return (0xE0B0...0xE0D7).contains(u.value)
    }

    /// Below this fit factor a shrink-to-cell glyph stops being legible (a full-width
    /// ① squeezed into a 1-cell slot lands ~0.64). Under it, `raster` prefers a
    /// narrower-designed face at near-natural size over shrinking the wide design.
    private static let legibleFitFloor: CGFloat = 0.82

    /// How much taller than wide a squeezed enclosed alphanumeric may get, and the stroke
    /// added to it (fraction of the point size).
    private static let condensedStretch: CGFloat = 1.35
    private static let condensedStroke: CGFloat = 0.02

    /// ①…⓿, ❶…➓, ㉈…㉏ — a digit or letter inside a ring, which survives being narrowed
    /// into an oval. ★ or ※ would only look distorted.
    private static func isEnclosedAlphanumeric(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let u = ch.unicodeScalars.first else { return false }
        switch u.value {
        case 0x2460...0x24FF, 0x2776...0x2793, 0x3248...0x324F: return true
        default: return false
        }
    }

    /// ❶ ⓫ ➊ ㉈ — the digit is a hole in a solid shape, so added stroke would close it.
    private static func isFilledEnclosure(_ ch: Character) -> Bool {
        guard let u = ch.unicodeScalars.first else { return false }
        switch u.value {
        case 0x24EB...0x24F4, 0x24FF, 0x2776...0x277F, 0x278A...0x2793, 0x3248...0x324F: return true
        default: return false
        }
    }

    /// The uniform scale `drawFitted` would apply to `f`'s rendition of `ch` (1 = fits
    /// naturally, no shrink). nil when `f`'s cmap lacks the glyph. Mirrors `draw()`'s
    /// pen-layout ink measurement; cheap, and amortized by the atlas cache.
    private func fitFactor(_ ch: Character, in f: NSFont, wide: Bool) -> CGFloat? {
        let ctFont = f as CTFont
        let utf16 = Array(String(ch).precomposedStringWithCanonicalMapping.utf16)
        guard !utf16.isEmpty else { return nil }
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        let hasAll = utf16.withUnsafeBufferPointer { buf in
            CTFontGetGlyphsForCharacters(ctFont, buf.baseAddress!, &glyphs, utf16.count)
        }
        guard hasAll else { return nil }
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, glyphs, &advances, glyphs.count)
        var boxes = [CGRect](repeating: .zero, count: glyphs.count)
        CTFontGetBoundingRectsForGlyphs(ctFont, .horizontal, glyphs, &boxes, glyphs.count)
        var penX: CGFloat = 0
        var inkMinX = CGFloat.greatestFiniteMagnitude
        var inkMaxX = -CGFloat.greatestFiniteMagnitude
        var inkH: CGFloat = 0
        for i in glyphs.indices {
            if !boxes[i].isNull, boxes[i].width > 0 {
                inkMinX = min(inkMinX, penX + boxes[i].minX)
                inkMaxX = max(inkMaxX, penX + boxes[i].maxX)
                inkH = max(inkH, boxes[i].height)
            }
            penX += advances[i].width
        }
        guard inkMaxX > inkMinX else { return nil }
        let glyphCellW = wide ? cellW * 2 : cellW
        let inset = 1 / scale
        let boxW = glyphCellW - inset * 2, boxH = cellH - inset * 2
        guard boxW > 0, boxH > 0 else { return nil }
        return min(1, min(boxW / (inkMaxX - inkMinX), boxH / max(inkH, 0.001)))
    }

    /// The face CoreText recommends for `ch` (`CTFontCreateForString`), bold-converted;
    /// nil when it resolves back to the base face (no new coverage).
    private func systemResolvedFont(for ch: Character, bold: Bool) -> NSFont? {
        let str = String(ch)
        let base = (bold ? boldFont : font) as CTFont
        var resolved = CTFontCreateForString(base, str as CFString,
                                             CFRange(location: 0, length: str.utf16.count))
        // A symbol that defaults to TEXT presentation (⏺, ✔) can still be answered with
        // Apple Color Emoji, whose artwork is a smudge in a coverage mask. Ask again for
        // the text style explicitly (VS15).
        if !Cell.isEmojiPresentation(ch), Self.isColorEmoji(resolved) {
            let text = str + "\u{FE0E}"
            resolved = CTFontCreateForString(base, text as CFString,
                                             CFRange(location: 0, length: text.utf16.count))
            if Self.isColorEmoji(resolved) || !hasGlyph(ch, in: resolved as NSFont) {
                let faces = ["STIXTwoMath-Regular", "ZapfDingbatsITC", "AppleSymbols"]
                if let face = faces.lazy.compactMap({ NSFont(name: $0, size: self.font.pointSize) })
                    .first(where: { hasGlyph(ch, in: $0) }) { resolved = face as CTFont }
            }
        }
        if CFEqual(resolved, base) { return nil }
        var f = resolved as NSFont
        if bold { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
        return f
    }

    private static func isColorEmoji(_ f: CTFont) -> Bool {
        (CTFontCopyPostScriptName(f) as String) == "AppleColorEmoji"
    }

    /// Tier-4 fallback: ask CoreText which installed font covers `ch`
    /// (`CTFontCreateForString`) and rasterize with it, scaled down to fit the
    /// cell box if the glyph ink overflows (e.g. full-square ④ in a 1-cell box).
    /// nil when even the system has no coverage — genuine tofu.
    private func drawSystemFallback(_ ch: Character, bold: Bool, wide: Bool) -> Bitmap? {
        guard let f = systemResolvedFont(for: ch, bold: bold) else { return nil }
        return drawFitted(ch, in: f, wide: wide)
    }

    /// Rasterize via CTLine with shrink-to-fit (never upscaled): used for system-
    /// fallback glyphs whose metrics don\'t match the monospace cell.
    /// `fillCell` (powerline shapes): stretch the ink to exactly the cell box —
    /// non-uniformly and upscaling if needed — because these glyphs are abstract
    /// geometry meant to butt flush against the neighboring cell's fill; the
    /// usual centered inset would leave a visible seam in segmented prompt bars.
    private func drawFitted(_ ch: Character, in f: NSFont, wide: Bool,
                            fillCell: Bool = false) -> Bitmap? {
        let glyphCellW = wide ? cellW * 2 : cellW
        let pw = Int(ceil(glyphCellW * scale))
        let ph = Int(ceil(cellH * scale))
        guard pw > 0, ph > 0 else { return nil }

        // CTLineDraw ignores the context fill color unless told otherwise — the
        // default foreground is BLACK, invisible on the zeroed coverage bitmap.
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: String(ch), attributes: [
                .font: f,
                kCTForegroundColorFromContextAttributeName as NSAttributedString.Key: true,
            ]))

        var data = [UInt8](repeating: 0, count: pw * ph)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: pw, height: ph, bitsPerComponent: 8,
                bytesPerRow: pw, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.setShouldAntialias(true)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldSmoothFonts(false)
            ctx.scaleBy(x: scale, y: scale)
            ctx.setFillColor(CGColor(gray: 1.0, alpha: 1.0))   // white = full coverage

            var ib = CTLineGetImageBounds(line, ctx)
            guard ib.width > 0, ib.height > 0 else { return false }
            if fillCell {
                let sx = glyphCellW / ib.width, sy = cellH / ib.height
                ctx.translateBy(x: -sx * ib.minX, y: -sy * ib.minY)
                ctx.scaleBy(x: sx, y: sy)
                ctx.textPosition = .zero
                CTLineDraw(line, ctx)
                return true
            }
            // Shrink-to-fit only (cap 1): center the ink in the cell box. The fit
            // box is inset one device pixel per side, a seam so a box-filling glyph
            // (full-width ① squeezed into a 1-cell ambiguous-width slot) never abuts
            // neighboring cells' ink flush. Glyph origins are not snapped to whole
            // pixels here: snapping can shift the outline by up to a pixel, which would
            // need a second pixel of inset — a lot of size for a glyph this small.
            ctx.setAllowsFontSubpixelPositioning(true)
            ctx.setShouldSubpixelPositionFonts(true)
            ctx.setAllowsFontSubpixelQuantization(false)
            ctx.setShouldSubpixelQuantizeFonts(false)
            let inset = 1 / scale
            let boxW = glyphCellW - inset * 2, boxH = cellH - inset * 2
            guard boxW > 0, boxH > 0 else { return false }
            var fit = min(1, min(boxW / ib.width, boxH / ib.height))
            // An enclosed digit or letter squeezed into one cell is limited by the cell's
            // WIDTH while half its height stays empty. Let it grow taller than wide — the
            // narrow oval a half-width face would design — and put back the stroke weight
            // the shrink took away, or the digit inside is unreadable.
            let condensed = !wide && fit < Self.legibleFitFloor && Self.isEnclosedAlphanumeric(ch)
            // The stroke grows the ink by half its width on every side; count it, or it
            // eats the seam.
            let stroke = condensed && !Self.isFilledEnclosure(ch)
                ? f.pointSize * Self.condensedStroke : 0
            ib = ib.insetBy(dx: -stroke / 2, dy: -stroke / 2)
            if stroke > 0 { fit = min(fit, boxW / ib.width) }
            let fitY = condensed
                ? min(1, fit * Self.condensedStretch, boxH / ib.height) : fit
            let drawnW = ib.width * fit, drawnH = ib.height * fitY
            ctx.translateBy(x: (glyphCellW - drawnW) / 2 - fit * ib.minX,
                            y: (cellH - drawnH) / 2 - fitY * ib.minY)
            ctx.scaleBy(x: fit, y: fitY)
            if stroke > 0 {
                ctx.setStrokeColor(CGColor(gray: 1.0, alpha: 1.0))
                ctx.setLineWidth(stroke)
                ctx.setTextDrawingMode(.fillStroke)
            }
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            return true
        }
        guard ok, data.contains(where: { $0 != 0 }) else { return nil }
        return Bitmap(bytes: data, width: pw, height: ph)
    }

    /// Rasterize a color-emoji grapheme via CoreText (CTLine shapes ZWJ/flag/
    /// skin-tone sequences and renders the colour tables) into a premultiplied
    /// BGRA bitmap, centred in the cell box. nil if no emoji face or empty result.
    private func drawColor(_ ch: Character, wide: Bool) -> Bitmap? {
        guard let emojiFont else { return nil }
        let glyphCellW = wide ? cellW * 2 : cellW
        let pw = Int(ceil(glyphCellW * scale))
        let ph = Int(ceil(cellH * scale))
        guard pw > 0, ph > 0 else { return nil }

        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: String(ch), attributes: [.font: emojiFont]))

        // BGRA premultiplied — matches the Metal .bgra8Unorm color atlas and the
        // colour pipeline's premultiplied (.one) blend. Keep these two in sync.
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue
        var data = [UInt8](repeating: 0, count: pw * ph * 4)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: pw, height: ph, bitsPerComponent: 8,
                bytesPerRow: pw * 4, space: rgb, bitmapInfo: info
            ) else { return false }
            ctx.setShouldAntialias(true)
            ctx.scaleBy(x: scale, y: scale)   // work in points; cell box = glyphCellW × cellH

            // Fit the emoji's actual INK box into the cell (emoji ink overflows the
            // em box, so typographic bounds would clip top/right). Scale to fit and
            // centre using the real image bounds.
            let ib = CTLineGetImageBounds(line, ctx)
            guard ib.width > 0, ib.height > 0 else { return false }
            let fit = min(glyphCellW / ib.width, cellH / ib.height)
            let drawnW = ib.width * fit, drawnH = ib.height * fit
            ctx.translateBy(x: (glyphCellW - drawnW) / 2 - fit * ib.minX,
                            y: (cellH - drawnH) / 2 - fit * ib.minY)
            ctx.scaleBy(x: fit, y: fit)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            return true
        }
        guard ok, data.contains(where: { $0 != 0 }) else { return nil }
        return Bitmap(bytes: data, width: pw, height: ph, isColor: true)
    }

    /// The base / bold rendering face, exposed so `LineShaper` shapes ligature
    /// runs with the exact same font the atlas rasterizes them from.
    func face(bold: Bool) -> NSFont { bold ? boldFont : font }

    /// Horizontal padding (in cells) added on each side of a shaped-glyph bitmap,
    /// so a connecting ligature form whose ink overflows its cell isn't clipped.
    /// The renderer offsets the quad left by this much (see `ligaturePadPts`).
    static let ligaturePadCells = 1

    /// Rasterize a single, already-shaped `CGGlyph` (from `LineShaper`) into an R8
    /// coverage bitmap. The glyph's pen origin sits one cell in from the left
    /// (`ligaturePadCells`) so contextual connecting forms (Fira Code's "=", "-",
    /// arrow halves) can extend past their cell into the padding instead of being
    /// clipped — the renderer shifts the quad back by the same pad so the ink
    /// lands exactly where CoreText placed it. `bold` must match the shaping font.
    func rasterGlyph(_ glyph: CGGlyph, bold: Bool, cellSpan: Int) -> Bitmap? {
        let ctFont = (bold ? boldFont : font) as CTFont
        let pad = CGFloat(Self.ligaturePadCells) * cellW
        let boxW = cellW * CGFloat(max(cellSpan, 1)) + pad * 2
        let pw = Int(ceil(boxW * scale))
        let ph = Int(ceil(cellH * scale))
        guard pw > 0, ph > 0 else { return nil }

        var data = [UInt8](repeating: 0, count: pw * ph)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: pw, height: ph, bitsPerComponent: 8,
                bytesPerRow: pw, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.setShouldAntialias(true)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldSmoothFonts(false)
            ctx.scaleBy(x: scale, y: scale)
            ctx.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
            var g = glyph
            var pos = CGPoint(x: pad, y: cellH - baseline)
            CTFontDrawGlyphs(ctFont, &g, &pos, 1, ctx)
            return true
        }
        guard ok, data.contains(where: { $0 != 0 }) else { return nil }
        return Bitmap(bytes: data, width: pw, height: ph)
    }

    /// Quarter-pixel pen offsets a proportional glyph is rasterized at, so letter spacing
    /// stays even when advances are not whole pixels.
    static let textPhases = 4

    /// Rasterize one glyph of proportional text into a bitmap as wide as its ink and as tall
    /// as the cell, on the same baseline as the fixed-width text beside it. `left` is where
    /// the bitmap starts relative to the pen, in device pixels.
    func rasterText(_ glyph: CGGlyph, font f: NSFont, phase: Int) -> (bitmap: Bitmap, left: Int)? {
        let ctFont = f as CTFont
        var g = glyph
        var box = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(ctFont, .horizontal, &g, &box, 1)
        guard !box.isNull, box.width > 0 else { return nil }
        let shift = CGFloat(phase) / CGFloat(Self.textPhases)
        // One spare pixel per side for the antialiasing fringe.
        let left = Int(floor(box.minX * scale + shift)) - 1
        let pw = Int(ceil(box.maxX * scale + shift)) + 1 - left
        let ph = Int(ceil(cellH * scale))
        guard pw > 0, ph > 0 else { return nil }

        var data = [UInt8](repeating: 0, count: pw * ph)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: pw, height: ph, bitsPerComponent: 8,
                bytesPerRow: pw, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.setShouldAntialias(true)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldSmoothFonts(false)
            ctx.setAllowsFontSubpixelPositioning(true)
            ctx.setShouldSubpixelPositionFonts(true)
            ctx.setAllowsFontSubpixelQuantization(false)
            ctx.setShouldSubpixelQuantizeFonts(false)
            ctx.scaleBy(x: scale, y: scale)
            ctx.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
            var pos = CGPoint(x: (shift - CGFloat(left)) / scale, y: cellH - baseline)
            CTFontDrawGlyphs(ctFont, &g, &pos, 1, ctx)
            return true
        }
        guard ok, data.contains(where: { $0 != 0 }) else { return nil }
        return (Bitmap(bytes: data, width: pw, height: ph), left)
    }

    /// Rasterize `ch` with `f`, or nil if `f`'s own cmap lacks the glyph (a direct
    /// per-font query — `NSFont.cascadeList` is intentionally not consulted).
    ///
    /// `overflow` (≠ .none): when the natural pen layout's ink would overflow the
    /// cell box, reroute instead of clipping at the bitmap edge. `.fitOneCell`
    /// shrinks+centers into one cell (D2Coding's full-width ①…⑳; oversized icons
    /// when double-width is off). `.doubleWidthIcon` renders the icon at natural
    /// size into a 2-cell box and flags `overflowCells` so the quad spans two
    /// cells centered on the slot. Plain monospace text lays out at x=0, so the
    /// common path stays `.none` (cheap, unfitted).
    private func draw(_ ch: Character, in f: NSFont, wide: Bool,
                      overflow: OverflowFit = .none, centered: Bool = true) -> Bitmap? {
        let ctFont = f as CTFont

        // Normalize to precomposed (NFC). The terminal can receive decomposed
        // Hangul (NFD Jamo) — e.g. syllables with a final consonant (batchim) arrive
        // as lead + vowel + final Jamo — and a per-glyph cmap lookup can't compose
        // Jamo, so it would draw 2–3 separate Jamo or, lacking a final-consonant
        // glyph, render nothing. Composing to the single precomposed syllable
        // (U+AC00…D7A3) draws one correct glyph, matching the legacy
        // CTLine/NSAttributedString path.
        let utf16 = Array(String(ch).precomposedStringWithCanonicalMapping.utf16)
        guard !utf16.isEmpty else { return nil }
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        let hasAll = utf16.withUnsafeBufferPointer { buf in
            CTFontGetGlyphsForCharacters(ctFont, buf.baseAddress!, &glyphs, utf16.count)
        }
        guard hasAll else { return nil }   // this font lacks the glyph

        let glyphCellW = wide ? cellW * 2 : cellW
        let pw = Int(ceil(glyphCellW * scale))
        let ph = Int(ceil(cellH * scale))
        guard pw > 0, ph > 0 else { return nil }

        // Position each glyph at the baseline (y-up: cellH − baseline from
        // bottom), accumulating advances for multi-glyph clusters.
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, glyphs, &advances, glyphs.count)
        var positions = [CGPoint](repeating: .zero, count: glyphs.count)
        var penX: CGFloat = 0
        for i in glyphs.indices {
            positions[i] = CGPoint(x: penX, y: cellH - baseline)
            penX += advances[i].width
        }
        // A face designed narrower than two cells (Apple SD Gothic Neo's ㉠, ㈜, 한 beside
        // a Latin base) would sit against the left edge of its slot: split the slack.
        // `centered` is off for the natural-size variant of a ONE-cell symbol, which has
        // to start at its own cell.
        if wide, centered, penX > 0, penX < glyphCellW {
            let shift = (glyphCellW - penX) / 2
            for i in positions.indices { positions[i].x += shift }
        }

        if overflow != .none {
            // Ink bounds under the pen layout; anything outside [0, glyphCellW]
            // would be silently clipped by the CGContext bitmap below.
            var boxes = [CGRect](repeating: .zero, count: glyphs.count)
            CTFontGetBoundingRectsForGlyphs(ctFont, .horizontal, glyphs, &boxes, glyphs.count)
            var inkMinX = CGFloat.greatestFiniteMagnitude
            var inkMaxX = -CGFloat.greatestFiniteMagnitude
            var inkMinY = CGFloat.greatestFiniteMagnitude
            var inkMaxY = -CGFloat.greatestFiniteMagnitude
            for i in glyphs.indices where !boxes[i].isNull && boxes[i].width > 0 {
                inkMinX = min(inkMinX, positions[i].x + boxes[i].minX)
                inkMaxX = max(inkMaxX, positions[i].x + boxes[i].maxX)
                inkMinY = min(inkMinY, positions[i].y + boxes[i].minY)
                inkMaxY = max(inkMaxY, positions[i].y + boxes[i].maxY)
            }
            // 0.5pt slack: antialiasing fringe / rounding, not real overflow.
            // Vertical overflow only matters for PUA icons (oversized in non-Mono
            // Nerd variants); CJK fallback faces legitimately ride the cell's
            // vertical metrics and must not be rerouted by a tall ascender.
            let overflowsX = inkMinX < -0.5 || inkMaxX > glyphCellW + 0.5
            let overflowsY = Self.isPrivateUse(ch)
                && (inkMinY < -0.5 || inkMaxY > cellH + 0.5)
            if inkMaxX > inkMinX, overflowsX || overflowsY {
                switch overflow {
                case .none:
                    break
                case .fitOneCell:
                    return drawFitted(ch, in: f, wide: wide, fillCell: Self.isPowerline(ch))
                case .doubleWidthIcon:
                    // Natural size into a 2-cell box (drawFitted upscales nothing,
                    // so an icon ≤2 cells keeps its size), centered in the box. The
                    // grid slot is 1 cell (wide=false); the box extends one cell to
                    // the right → overflowCells = 1.
                    guard var bmp = drawFitted(ch, in: f, wide: true, fillCell: false)
                    else { return nil }
                    bmp.overflowCells = wide ? 0 : 1
                    return bmp
                }
            }
        }

        var data = [UInt8](repeating: 0, count: pw * ph)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: pw, height: ph, bitsPerComponent: 8,
                bytesPerRow: pw, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.setShouldAntialias(true)
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldSmoothFonts(false)   // grayscale coverage, not subpixel
            ctx.scaleBy(x: scale, y: scale)   // work in points
            ctx.setFillColor(CGColor(gray: 1.0, alpha: 1.0))   // white = full coverage
            CTFontDrawGlyphs(ctFont, glyphs, positions, glyphs.count, ctx)
            return true
        }
        guard ok else { return nil }
        if !data.contains(where: { $0 != 0 }) { return nil }
        return Bitmap(bytes: data, width: pw, height: ph)
    }
}
