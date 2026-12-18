import Foundation

/// Detects plain-text URLs and file paths across rows, joining rows around the probe
/// position before running NSDataDetector. Pure logic over an abstract row provider so
/// it's unit-testable without a view/grid.
///
/// Two kinds of row continuation are joined:
///
/// 1. **Soft wrap** (the row's `wrapped` flag): the terminal itself wrapped one logical
///    line across physical rows. Lossless — always joined, full row text.
///
/// 2. **TUI hard wrap**: a full-screen app (Claude Code etc.) printed a long URL across
///    several rows itself, usually indenting the continuation rows. There is no wrap
///    flag — the rows are separate logical lines — so joining is heuristic: the upper
///    row's trailing blanks and the lower row's leading indent are dropped. Some TUIs
///    wrap at a slash or inside a filename well before the margin. Accept those breaks
///    with evidence of a path continuation.
///    Otherwise require the upper row to end within 3 cells of the right edge and one of:
///      • the upper row's text ends in a "cut mid-URL" character (`/ - _ = & ? % + , .`), or
///      • the lower row's first token carries URL structure (`/ ? = & # % ~`), or
///      • the lower row finishes a filename or a parenthesized link, or
///      • the lower row's first token is long (≥ 8 chars).
enum MultiRowURLDetector {
    /// One row's text content for detection: characters (continuation/wide-spacer cells
    /// excluded), each character's starting column, and the soft-wrap flag.
    struct RowData {
        var chars: [Character]
        var cols: [Int]
        var wrapped: Bool
    }

    /// A detected URL plus, per touched row, the column range it occupies (for hover).
    struct Match {
        var url: URL
        var line: Int? = nil
        var column: Int? = nil
        var segments: [(row: Int, cols: Range<Int>)]
    }

    /// Max rows joined in each direction — bounds work and absurd joins (≈ 8×cols chars).
    private static let maxChain = 8

    /// Link detector, built once — constructing an NSDataDetector is not cheap and this
    /// runs on every hover probe. `.link` type is fixed, so a single shared instance is
    /// safe (NSDataDetector matching is thread-safe / stateless per call).
    private static let linkDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Probe for a URL at (row, col). `rowAt` returns nil for out-of-range rows.
    static func match(
        at row: Int, col: Int,
        totalCols: Int,
        resolveFile: (String) -> URL? = { _ in nil },
        rowAt: (Int) -> RowData?
    ) -> Match? {
        guard rowAt(row) != nil else { return nil }

        // 1. Decide the chain of joined rows around the probe row.
        var start = row
        while row - start < maxChain,
              let upper = rowAt(start - 1), let lower = rowAt(start),
              joins(upper: upper, lower: lower, totalCols: totalCols) {
            start -= 1
        }
        var end = row
        while end - row < maxChain,
              let upper = rowAt(end), let lower = rowAt(end + 1),
              joins(upper: upper, lower: lower, totalCols: totalCols) {
            end += 1
        }

        // 2. Build the joined text with a per-character (row, col) map. At a soft
        //    boundary the upper row contributes everything; at a hard boundary the
        //    upper row is trimmed of trailing blanks and the lower of leading blanks.
        var original: [Character] = []
        var pos: [(row: Int, col: Int)] = []
        for r in start...end {
            guard let data = rowAt(r) else { continue }
            var lo = 0
            var hi = data.chars.count
            let hardFromPrev = r > start && !(rowAt(r - 1)?.wrapped ?? false)
            let hardToNext = r < end && !data.wrapped
            if hardFromPrev {
                while lo < hi, data.chars[lo] == " " { lo += 1 }
            }
            if hardToNext || r == end {
                while hi > lo, data.chars[hi - 1] == " " { hi -= 1 }
            }
            guard lo < hi else { continue }
            for i in lo..<hi {
                original.append(data.chars[i])
                pos.append((r, data.cols[i]))
            }
        }

        // Do not snap clicks on stripped padding to the final character.
        guard let charIndex = pos.lastIndex(where: { $0.row == row && $0.col <= col }),
              pos[charIndex].col == col || (pos[charIndex].col + 1 == col && Cell.isWide(original[charIndex]))
        else { return nil }

        func mapped(_ url: URL, _ range: Range<Int>) -> Match {
            var segments: [(row: Int, cols: Range<Int>)] = []
            var i = range.lowerBound
            while i < range.upperBound {
                let start = pos[i]
                while i < range.upperBound, pos[i].row == start.row { i += 1 }
                let width = Cell.isWide(original[i - 1]) ? 2 : 1
                segments.append((start.row, start.col..<(pos[i - 1].col + width)))
            }
            return Match(url: url, segments: segments)
        }

        // Keep raw Unicode and existing percent escapes in file URIs.
        if let uri = ContextMenuFile.uri(at: charIndex, chars: original) {
            return mapped(uri.url, uri.cols)
        }
        // NSDataDetector infers https:// for the middle of paths like
        // ./docs/foo.ai/test. Never turn that component into a web destination.
        if let web = webLink(in: original, at: charIndex),
           web.range.lowerBound == 0 || original[web.range.lowerBound - 1] != "/" {
            return mapped(web.url, web.range)
        }

        // Virtual columns are character indices in the joined text. Resolve the
        // complete path before considering a single row from a speculative TUI join.
        func file(in range: Range<Int>) -> Match? {
            let chars = Array(original[range])
            for token in FilePathDetector.candidates(at: charIndex - range.lowerBound,
                                                     chars: chars, cols: Array(chars.indices)) {
                guard let url = resolveFile(token.path) else { continue }
                let lower = range.lowerBound + token.cols.lowerBound
                var match = mapped(url, lower..<(lower + token.cols.count))
                match.line = token.line
                match.column = token.column
                return match
            }
            return nil
        }
        if let match = file(in: original.indices) { return match }
        if start != end, let first = pos.firstIndex(where: { $0.row == row }),
           let last = pos.lastIndex(where: { $0.row == row }),
           (row == start || rowAt(row - 1)?.wrapped == false),
           (row == end || rowAt(row)?.wrapped == false) {
            return file(in: first..<(last + 1))
        }
        return nil
    }

    private static func webLink(in original: [Character], at charIndex: Int) -> (url: URL, range: Range<Int>)? {
        guard let detector = linkDetector else { return nil }
        // Hangul ends a URL. Korean glues particles onto the word before them with no
        // space — "https://developer.apple.com/account에 가서" — and NSDataDetector takes
        // the particle as path, yielding a percent-encoded link to a page that does not
        // exist. Blank each Hangul character before detecting: one Character for one, so
        // `pos` still lines up, and the detector then trims a trailing "." or ")" the way
        // it does before any other space.
        let text = String(original.map { isHangul($0) ? " " : $0 })
        // NSRange is UTF-16-based; our index is in Characters. Map through the string.
        let chars = Array(text)
        for m in detector.matches(in: text, options: [],
                                  range: NSRange(text.startIndex..<text.endIndex, in: text)) {
            guard let r = Range(m.range, in: text), var url = m.url else { continue }
            let mStart = text.distance(from: text.startIndex, to: r.lowerBound)
            var mEnd = text.distance(from: text.startIndex, to: r.upperBound)
            // The detector is generous about where prose ends: it keeps a trailing ":",
            // runs through "]" ("[url]: note" → "url%5D:") and takes "(note)" as path.
            // Cut the match back to where the URL plausibly stops.
            let kept = mStart + urlLength(chars[mStart..<mEnd])
            if kept < mEnd {
                let cut = String(chars[mStart..<kept])
                guard let again = detector.firstMatch(
                    in: cut, options: [], range: NSRange(cut.startIndex..<cut.endIndex, in: cut)),
                      let cutURL = again.url else { continue }
                url = cutURL
                mEnd = kept
            }
            guard mStart <= charIndex, charIndex < mEnd else { continue }
            return (url, mStart..<mEnd)
        }
        return nil
    }

    /// Hangul syllables and jamo (conjoining, compatibility, extended A/B). A URL written
    /// with Korean in it is percent-encoded on the wire and almost always in a terminal
    /// too; raw Hangul right after one is prose.
    static func isHangul(_ ch: Character) -> Bool {
        guard let v = ch.unicodeScalars.first?.value else { return false }
        return (0xAC00...0xD7A3).contains(v) || (0x1100...0x11FF).contains(v)
            || (0x3130...0x318F).contains(v) || (0xA960...0xA97F).contains(v)
            || (0xD7B0...0xD7FF).contains(v)
    }

    /// How many leading characters of a detected URL are the URL, the rest being prose
    /// that ran into it. Two rules, shared with smart selection:
    ///
    /// - a bracket or quote ends it — `( ) [ ] { } < > " '`. "url(참고)", "[url]: note".
    ///   A URL that really contains one carries it percent-encoded nearly everywhere it
    ///   is printed; the exception, a Wikipedia-style `Foo_(bar)`, loses its tail.
    /// - sentence punctuation left at the end is dropped — `: ; , . ! ?`. "url: 설명".
    ///   Only at the end: a colon inside is a port or a path (`:8080`, `Category:Foo`).
    static func urlLength(_ chars: ArraySlice<Character>) -> Int {
        var n = 0
        for ch in chars {
            if "()[]{}<>\"'".contains(ch) { break }
            n += 1
        }
        while n > 0, ":;,.!?".contains(chars[chars.startIndex + n - 1]) { n -= 1 }
        return n
    }

    /// Should `lower` be treated as a continuation of `upper`?
    private static func joins(upper: RowData, lower: RowData, totalCols: Int) -> Bool {
        if upper.wrapped { return true }   // soft wrap — lossless
        // Hard (TUI) wrap heuristics.
        guard let last = upper.chars.lastIndex(where: { $0 != " " }) else { return false }
        let lastChar = upper.chars[last]
        let lastCol = upper.cols[last]
        let nearEdge = lastCol >= totalCols - 3
        guard nearEdge || "/-_.".contains(lastChar) || upper.chars.contains("(") else { return false }

        guard let lo = lower.chars.firstIndex(where: { $0 != " " }) else { return false }
        let end = lower.chars[lo...].firstIndex(of: " ") ?? lower.chars.endIndex
        let token = String(lower.chars[lo..<end])
        guard !token.contains("://") else { return false }

        if !nearEdge, lastChar != "/" {
            return continuesFilename(upper.chars[...last], token: token, indented: lo > 0)
        }

        if lastChar == "/" {
            // A list marker or a new absolute path starts a separate item.
            guard token != "-", token != "*", token != "•", !token.hasPrefix("/") else { return false }
            if !nearEdge {
                guard last > 0, upper.chars[last - 1] != " ",
                      let first = token.first, FilePathDetector.isPathChar(first) || "?#".contains(first)
                else { return false }
                // A component may have been moved intact to the next line.
                // Require path syntax, or an isolated component with indentation
                // or insufficient space on the preceding row.
                if token.contains(where: { "/?=#%&".contains($0) }) { return true }
                if token.contains("."), !token.hasSuffix(".") { return true }
                let isolated = lower.chars[end...].allSatisfy { $0 == " " }
                return isolated && (lo > 0 || token.count > totalCols - lastCol - 1)
            }
        }
        if "/-_=&?%+,.".contains(lastChar) || token.contains(where: { "/?=&#%~".contains($0) }) { return true }
        // A short filename tail ("본.docx)") or a closing delimiter can
        // finish a parenthesized link even when only a few cells wrapped.
        if token.hasSuffix(")") && upper.chars.contains("(") { return true }
        if token.contains("."), !token.hasSuffix("."), upper.chars.contains("/") { return true }
        return token.count >= 8
    }

    /// A TUI may break `(output/board-2026.zip)` at the hyphen even in a wide
    /// terminal. Only the token touching the break can supply the opening paren
    /// or path separator. A slash elsewhere in the description isn't evidence.
    private static func continuesFilename(_ upper: ArraySlice<Character>, token: String, indented: Bool) -> Bool {
        guard let first = token.first, FilePathDetector.isPathChar(first), token != "-", !token.hasPrefix("--"),
              !token.hasPrefix("//"), !token.hasPrefix("~/"), !token.hasPrefix("./"), !token.hasPrefix("../")
        else { return false }

        let boundary = upper.lastIndex { $0 == " " || $0 == "(" }
        let head = upper[(boundary.map { $0 + 1 } ?? upper.startIndex)...]
        guard let last = head.last, FilePathDetector.isPathChar(last) else { return false }
        let paired = boundary.map { upper[$0] == "(" } == true && token.contains(")")
        let cut = "-_.".contains(last)
        let tail = token.prefix(while: FilePathDetector.isPathChar)
        let hasExtension = tail.contains(".") && !tail.hasSuffix(".")
        guard paired || (indented && cut && first != "/" && head.contains("/") && hasExtension) else { return false }

        // An inferred web link (even without a scheme) has no filesystem check.
        // Only extend its path inside matching parentheses, never its hostname.
        if head.contains(":") || head.contains("."), let link = webLink(in: Array(head), at: 0) {
            return paired && first != "/" && !link.url.path.isEmpty && (cut || hasExtension)
        }
        // A local path can also wrap just before a slash. file(in:) checks
        // the combined name on disk and falls back to the individual rows.
        return head.contains("/") || tail.contains("/") || head.contains(".") || hasExtension
    }
}
