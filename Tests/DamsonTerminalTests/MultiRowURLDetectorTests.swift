import XCTest
@testable import DamsonTerminal

/// Unit tests for multi-row URL detection: soft-wrapped URLs, TUI-style hard-wrapped
/// URLs with indented continuation rows (the Claude Code shape), and the prose guards
/// that keep ordinary wrapped text from being glued onto a URL.
final class MultiRowURLDetectorTests: XCTestCase {

    /// Build rows from strings; pad to `cols`. `wrappedRows` marks soft-wrap flags.
    private func probe(
        rows: [String], wrappedRows: Set<Int> = [], cols: Int = 40,
        resolveFile: (String) -> URL? = { _ in nil },
        at: (row: Int, col: Int)
    ) -> MultiRowURLDetector.Match? {
        MultiRowURLDetector.match(at: at.row, col: at.col, totalCols: cols, resolveFile: resolveFile) { r in
            guard r >= 0, r < rows.count else { return nil }
            var text = Array(rows[r])
            if text.count < cols { text += Array(repeating: " ", count: cols - text.count) }
            return MultiRowURLDetector.RowData(
                chars: text, cols: Array(0..<text.count), wrapped: wrappedRows.contains(r))
        }
    }

    // MARK: - Single row (baseline)

    func testSingleRowURLStillDetects() {
        let m = probe(rows: ["see https://example.com/x ok"], at: (0, 10))
        XCTAssertEqual(m?.url.absoluteString, "https://example.com/x")
        XCTAssertEqual(m?.segments.count, 1)
        XCTAssertEqual(m?.segments[0].cols, 4..<25)
    }

    func testClickOutsideURLReturnsNil() {
        XCTAssertNil(probe(rows: ["see https://example.com/x ok"], at: (0, 1)))
        XCTAssertNil(probe(rows: ["plain text no link here"], at: (0, 5)))
    }

    // MARK: - Hangul glued to the URL

    /// Korean attaches particles to the preceding word with no space, so prose reads
    /// "https://developer.apple.com/account에 가서…". The particle is not part of the URL.
    func testHangulParticleAfterURLIsNotPartOfTheLink() {
        let m = probe(rows: ["https://developer.apple.com/account에 이런식으로"], at: (0, 10))
        XCTAssertEqual(m?.url.absoluteString, "https://developer.apple.com/account")
        XCTAssertEqual(m?.segments[0].cols, 0..<35)
    }

    func testHangulAfterURLLeavesTrailingPunctuationOut() {
        let m = probe(rows: ["(https://example.com/a.b)를 참고, https://example.com/x.에서"],
                      at: (0, 5))
        XCTAssertEqual(m?.url.absoluteString, "https://example.com/a.b")
        let m2 = probe(rows: ["(https://example.com/a.b)를 참고, https://example.com/x.에서"],
                       cols: 60, at: (0, 40))
        XCTAssertEqual(m2?.url.absoluteString, "https://example.com/x")
    }

    func testHangulDirectlyBeforeURLDoesNotHideIt() {
        let m = probe(rows: ["주소는https://example.com/x입니다"], at: (0, 10))
        XCTAssertEqual(m?.url.absoluteString, "https://example.com/x")
    }

    func testClickOnTheHangulItselfIsNotALink() {
        XCTAssertNil(probe(rows: ["https://example.com/x입니다"], at: (0, 22)))
    }

    // MARK: - Brackets and sentence punctuation

    private func link(_ text: String, probing needle: String = "example") -> String? {
        let col = text.distance(from: text.startIndex, to: text.range(of: needle)!.lowerBound)
        return probe(rows: [text], cols: 80, at: (0, col))?.url.absoluteString
    }

    func testTrailingColonIsNotPartOfTheLink() {
        XCTAssertEqual(link("https://example.com/a: 설명"), "https://example.com/a")
        XCTAssertEqual(link("https://example.com/a:설명"), "https://example.com/a")
        XCTAssertEqual(link("see https://example.com/a; and"), "https://example.com/a")
    }

    func testColonInsideTheURLSurvives() {
        XCTAssertEqual(link("http://localhost:8080/x: ok", probing: "localhost"),
                       "http://localhost:8080/x")
        XCTAssertEqual(link("https://example.com/wiki/Category:Foo x"),
                       "https://example.com/wiki/Category:Foo")
    }

    func testBracketsEndTheLink() {
        XCTAssertEqual(link("https://example.com/a(note) x"), "https://example.com/a")
        XCTAssertEqual(link("https://example.com/a(참고)"), "https://example.com/a")
        XCTAssertEqual(link("링크(https://example.com/a):"), "https://example.com/a")
        XCTAssertEqual(link("[https://example.com/a]: x"), "https://example.com/a")
        XCTAssertEqual(link("https://example.com/a':x"), "https://example.com/a")
    }

    func testClickOnTheCutOffTailIsNotALink() {
        // col 22 is inside "(note)".
        XCTAssertNil(probe(rows: ["https://example.com/a(note) x"], cols: 80, at: (0, 23)))
    }

    // MARK: - Soft wrap

    func testSoftWrappedURLJoinsBothRows() {
        // One logical line, terminal-wrapped at col 40 mid-URL.
        let r0 = "open https://example.com/aaaa/bbbb/cccc/"  // 40 cols exactly
        let r1 = "dddd?x=1 now"
        let m = probe(rows: [r0, r1], wrappedRows: [0], at: (0, 20))
        XCTAssertEqual(m?.url.absoluteString, "https://example.com/aaaa/bbbb/cccc/dddd?x=1")
        XCTAssertEqual(m?.segments.count, 2, "match must span both rows")
        // Clicking the SECOND row's portion resolves the same full URL.
        let m2 = probe(rows: [r0, r1], wrappedRows: [0], at: (1, 3))
        XCTAssertEqual(m2?.url.absoluteString, "https://example.com/aaaa/bbbb/cccc/dddd?x=1")
    }

    func testSoftWrapChainOfThreeRows() {
        let r0 = "x https://e.com/aaaaaaaaaaaaaaaaaaaaaaaaaa"  // wraps
        let r1 = String(repeating: "b", count: 40)              // wraps
        let r2 = "cc/end"
        let m = probe(rows: [r0, r1, r2], wrappedRows: [0, 1], at: (1, 10))
        XCTAssertEqual(m?.url.absoluteString,
                       "https://e.com/aaaaaaaaaaaaaaaaaaaaaaaaaa"
                       + String(repeating: "b", count: 40) + "cc/end")
        XCTAssertEqual(m?.segments.count, 3)
    }

    // MARK: - TUI hard wrap (indented continuation — the Claude Code shape)

    func testHardWrapIndentedContinuationWithSlash() {
        // Continuation token carries URL structure ('/') → joined despite no wrap flag.
        let rows = [
            "  Read https://github.com/anthropics/cc",
            "     issues/123/comments",
        ]
        let m = probe(rows: rows, at: (0, 12))
        XCTAssertEqual(m?.url.absoluteString,
                       "https://github.com/anthropics/ccissues/123/comments")
        // Click on the continuation row resolves the same URL.
        let m2 = probe(rows: rows, at: (1, 8))
        XCTAssertEqual(m2?.url.absoluteString,
                       "https://github.com/anthropics/ccissues/123/comments")
    }

    func testHardWrapCutMidTokenFlushToEdge() {
        // Cut mid-token at the right edge; long continuation token, no symbols —
        // joins via the (length ≥ 8 + flush-to-edge) rule.
        let rows = [
            "x https://e.com/path?id=ABCDEFGHIJKLMNOPQ",   // ends at col 41 of 42
            "   RSTUVWXYZ123",
        ]
        let m = probe(rows: rows, cols: 42, at: (0, 10))
        XCTAssertEqual(m?.url.absoluteString,
                       "https://e.com/path?id=ABCDEFGHIJKLMNOPQRSTUVWXYZ123")
    }

    func testHardWrapUpperEndsWithCutCharacter() {
        // Upper row is FULL and ends in '-' (cut at the right edge) → joined.
        let r0 = "  https://e.com/issue-"
        let m = probe(rows: [r0, "    42"], cols: r0.count, at: (0, 8))
        XCTAssertEqual(m?.url.absoluteString, "https://e.com/issue-42")
    }

    func testTrailingSlashURLMidLineDoesNotSwallowNextLineDash() {
        // Reported bug: a URL ending in '/' mid-line (not flush to the edge) must NOT glue
        // the following line's leading '-'.
        let rows = [
            "open: http://127.0.0.1:8092/",
            "- WASD / move",
        ]
        let m = probe(rows: rows, cols: 60, at: (0, 12))
        XCTAssertEqual(m?.url.absoluteString, "http://127.0.0.1:8092/",
                       "the next line's dash must not be pulled into the link")
        XCTAssertEqual(m?.segments.count, 1, "match must stay on the single row")
    }

    // MARK: - Prose guards (must NOT join)

    func testCompleteURLDoesNotSwallowNextProseLine() {
        // URL ends mid-row (not flush), next line is ordinary indented prose.
        let rows = [
            "see https://a.com",
            "    and then do something",
        ]
        let m = probe(rows: rows, at: (0, 8))
        XCTAssertEqual(m?.url.absoluteString, "https://a.com",
                       "prose continuation must not be glued onto a complete URL")
    }

    func testProseFlushToEdgeWithShortNextWordDoesNotJoin() {
        // Upper row is prose ending flush at the edge with a URL at the end; the next
        // word is short and symbol-free → no join.
        let rows = [
            "go to https://ex.com/page now read this",   // 39 of 40 — near edge
            "  carefully please",
        ]
        let m = probe(rows: rows, at: (0, 12))
        XCTAssertEqual(m?.url.absoluteString, "https://ex.com/page")
    }

    func testNewSchemeOnNextLineIsSeparateURL() {
        // Two stacked URLs (a list) must stay separate — the lower starts a scheme.
        let rows = [
            "https://first.example.com/aaaaaaaaaaaaaa",
            "https://second.example.com/b",
        ]
        let m = probe(rows: rows, at: (0, 10))
        XCTAssertEqual(m?.url.absoluteString, "https://first.example.com/aaaaaaaaaaaaaa")
        let m2 = probe(rows: rows, at: (1, 10))
        XCTAssertEqual(m2?.url.absoluteString, "https://second.example.com/b")
    }

    func testClickOnIndentBeforeContinuationIsNotALink() {
        let rows = [
            "  https://e.com/issue-",
            "    42",
        ]
        // Col 1 of the continuation row is inside the stripped indent.
        XCTAssertNil(probe(rows: rows, at: (1, 1)))
    }

    // MARK: - Segments (hover ranges)

    func testSegmentsCoverEachRowsPortion() {
        // cols: 22 makes the upper row flush with the right edge — the hard-wrap
        // join requires that (a URL ending mid-line with trailing blanks was not
        // wrapped and must not swallow the next line; see the joins() doc).
        let rows = [
            "  https://e.com/issue-",
            "    42 tail",
        ]
        let m = probe(rows: rows, cols: 22, at: (0, 8))
        XCTAssertEqual(m?.url.absoluteString, "https://e.com/issue-42")
        guard let segs = m?.segments, segs.count == 2 else {
            return XCTFail("expected 2 segments, got \(m?.segments.count ?? 0)")
        }
        XCTAssertEqual(segs[0].row, 0)
        XCTAssertEqual(segs[0].cols, 2..<22)
        XCTAssertEqual(segs[1].row, 1)
        XCTAssertEqual(segs[1].cols, 4..<6)
    }
}

extension MultiRowURLDetectorTests {
    func testWrappedKoreanFileAcrossEveryCell() throws {
        let cwd = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = "./software-ai/output/exams/2026-final/2026_소프트웨어와인공지능_유형3_기말시험_수정"
        let tail = "본.docx"
        let file = cwd.appendingPathComponent(first + tail).standardizedFileURL
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cwd) }
        try Data().write(to: file)
        for soft in [true, false] {
            let indent = soft ? 0 : 2
            var width = 0
            let rows = ["(" + first, String(repeating: " ", count: indent) + tail + ")"].map { text in
                var col = 0
                let cols = text.map { ch in
                    defer { col += Cell.isWide(ch) ? 2 : 1 }
                    return col
                }
                width = max(width, col)
                return MultiRowURLDetector.RowData(chars: Array(text), cols: cols, wrapped: soft && text.hasPrefix("("))
            }
            func hit(_ row: Int, _ col: Int) -> MultiRowURLDetector.Match? {
                MultiRowURLDetector.match(at: row, col: col, totalCols: width,
                    resolveFile: { ContextMenuFile.resolve(path: $0, cwd: cwd.path) }
                ) { rows.indices.contains($0) ? rows[$0] : nil }
            }
            for (row, range) in [1..<width, indent..<(indent + 7)].enumerated() {
                for col in range {
                    let match = try XCTUnwrap(hit(row, col), "row \(row), col \(col)")
                    XCTAssertEqual(match.url.path, file.path)
                    XCTAssertEqual(match.segments.map(\.cols), [1..<width, indent..<(indent + 7)])
                }
            }
            XCTAssertNil(hit(0, 0))
            XCTAssertNil(hit(1, indent + 7))
            if !soft { XCTAssertNil(hit(1, 1)) }
        }
    }

    func testDomainLikeDirectoryAndWrappedEditorLocation() {
        let path = "./docs/foo.ai/main.swift"
        let file = URL(fileURLWithPath: "/tmp/main.swift")
        let rows = ["./docs/foo.ai/ma", "  in.swift:12:3"]
        for cell in [(0, 8), (1, 5)] {
            let hit = MultiRowURLDetector.match(at: cell.0, col: cell.1, totalCols: 16,
                resolveFile: { $0 == path ? file : nil }
            ) { row in
                guard rows.indices.contains(row) else { return nil }
                let chars = Array(rows[row])
                return .init(chars: chars, cols: Array(chars.indices), wrapped: false)
            }
            XCTAssertEqual(hit?.url, file)
            XCTAssertEqual(hit?.line, 12)
            XCTAssertEqual(hit?.column, 3)
        }
    }

    func testShortWrappedWebTailAndPadding() {
        let rows = ["(https://example.com/abc", "  12)"]
        for cell in [(0, 4), (1, 3)] {
            XCTAssertEqual(probe(rows: rows, cols: 24, at: cell)?.url.absoluteString, "https://example.com/abc12")
        }
        XCTAssertNil(probe(rows: ["https://example.com"], at: (0, 25)))
    }
}

extension MultiRowURLDetectorTests {
    func testSlashWrapBeforeRightMargin() {
        let rows = ["  https://example.com/repos/", "    team/project/", "    issues/42 details"]
        for cell in [(0, 27), (1, 6), (2, 11)] {
            let hit = probe(rows: rows, cols: 60, at: cell)
            XCTAssertEqual(hit?.url.absoluteString, "https://example.com/repos/team/project/issues/42")
            XCTAssertEqual(hit?.segments.map(\.cols), [2..<28, 4..<17, 4..<13])
        }
        XCTAssertNil(probe(rows: rows, cols: 60, at: (1, 2)))
        XCTAssertNil(probe(rows: rows, cols: 60, at: (0, 28)))
        XCTAssertEqual(probe(rows: ["https://example.com/docs/", "  api"], cols: 32, at: (1, 3))?.url.absoluteString,
                       "https://example.com/docs/api")
    }

    func testDirectoryBeforeMarginResolvesWrappedFileFirst() {
        let rows = ["  ./output/", "    회로도.kicad_sch:12"]
        for cell in [(0, 6), (1, 8)] {
            let hit = MultiRowURLDetector.match(at: cell.0, col: cell.1, totalCols: 60,
                resolveFile: { ["./output/", "./output/회로도.kicad_sch"].contains($0)
                    ? URL(fileURLWithPath: "/tmp/" + $0) : nil }
            ) { row in
                guard rows.indices.contains(row) else { return nil }
                let chars = Array(rows[row])
                return .init(chars: chars, cols: Array(chars.indices), wrapped: false)
            }
            XCTAssertEqual(hit?.url.lastPathComponent, "회로도.kicad_sch")
            XCTAssertEqual(hit?.line, 12)
        }
    }

    func testSlashDoesNotJoinListProseOrAnotherURL() {
        let url = "https://example.com/docs/"
        for next in ["  - next", "  and then read", "  https://example.org/other", "  /tmp/log.txt"] {
            XCTAssertEqual(probe(rows: [url, next], cols: 60, at: (0, 5))?.url.absoluteString, url)
        }
    }

    func testFilenameWrappedBeforeMarginResolvesEveryCellOfBothRows() throws {
        let label = "• Download ZIP ("
        let head = "output/delivery/BOARD-REV-"
        let tail = "16S_RELEASE_20261218.zip"
        let rows = [label + head, "  " + tail + ")"]
        let ranges = [label.count..<rows[0].count, 2..<(2 + tail.count)]
        let file = URL(fileURLWithPath: "/tmp/" + head + tail)
        for (row, range) in ranges.enumerated() {
            for col in (range.lowerBound - 1)...range.upperBound {
                let hit = probe(rows: rows, cols: 88, resolveFile: { $0 == head + tail ? file : nil },
                                at: (row, col))
                guard range.contains(col) else {
                    XCTAssertNil(hit, "row \(row), col \(col)")
                    continue
                }
                let match = try XCTUnwrap(hit, "row \(row), col \(col)")
                XCTAssertEqual(match.url, file)
                XCTAssertEqual(match.segments.map(\.row), [0, 1])
                XCTAssertEqual(match.segments.map(\.cols), ranges)
            }
        }
    }

    func testIndentedFilenameTailBeforeMarginPreservesEditorLocation() {
        let rows = ["  src/generated/Build_", "    info.swift:12:3"]
        let file = URL(fileURLWithPath: "/tmp/Build_info.swift")
        for cell in [(0, 8), (1, 4)] {
            let hit = probe(rows: rows, cols: 80, resolveFile: {
                $0 == "src/generated/Build_info.swift" ? file : nil
            }, at: cell)
            XCTAssertEqual(hit?.url, file)
            XCTAssertEqual(hit?.line, 12)
            XCTAssertEqual(hit?.column, 3)
        }
    }

    func testEarlyWrapInsideParenthesizedDownloadURL() {
        let rows = ["Download (https://example.com/build-", "  2026.zip)"]
        for cell in [(0, 20), (1, 4)] {
            let hit = probe(rows: rows, cols: 88, at: cell)
            XCTAssertEqual(hit?.url.absoluteString, "https://example.com/build-2026.zip")
        }
    }

    func testEarlyWrapInsideFileExtension() {
        let file = URL(fileURLWithPath: "/tmp/report-final.zip")
        for cell in [(0, 2), (1, 3)] {
            let hit = probe(rows: ["(report-final.z", "  ip)"], cols: 88,
                            resolveFile: { $0 == file.lastPathComponent ? file : nil }, at: cell)
            XCTAssertEqual(hit?.url, file)
        }
    }

    func testParenthesizedLocalPathSplitBeforeSlashMustResolveOnDisk() {
        let rows = ["Archive (output", "  /delivery/archive.zip)"]
        let path = "output/delivery/archive.zip"
        let file = URL(fileURLWithPath: "/tmp/" + path)
        for cell in [(0, 10), (1, 4)] {
            let hit = probe(rows: rows, cols: 88, resolveFile: { $0 == path ? file : nil }, at: cell)
            XCTAssertEqual(hit?.url, file)
            XCTAssertNil(probe(rows: rows, cols: 88, at: cell))
        }
        let separate = URL(fileURLWithPath: "/delivery/archive.zip")
        let hit = probe(rows: rows, cols: 88, resolveFile: { $0 == separate.path ? separate : nil }, at: (1, 4))
        XCTAssertEqual(hit?.url, separate)
        XCTAssertEqual(hit?.segments.map(\.row), [1])
    }

    func testEarlyHyphenDoesNotAbsorbProseOrAnotherLink() {
        let url = "https://example.com/build-"
        for next in ["  - item", "  --help)", "  more details", "  other.zip", "  /tmp/b.zip)", "  ./b.zip)",
                     "  ../b.zip)", "  ~/b.zip)", "  https://example.org/b.zip)"] {
            let hit = probe(rows: ["Download (" + url, next], cols: 88, at: (0, 20))
            XCTAssertEqual(hit?.url.absoluteString, url, next)
            XCTAssertEqual(hit?.segments.count, 1, next)
        }
    }

    func testEarlyWrapCannotChangeHostOrAppendToStandaloneURL() throws {
        for (head, next) in [
            ("(https://example.com", "  other.zip)"),
            ("(https://example.com/docs", "  next)"),
            ("example.com/build-", "  other.zip")
        ] {
            // NSDataDetector infers http or https for bare domains depending on macOS.
            // The second row must leave both the destination and its highlight unchanged.
            let original = try XCTUnwrap(probe(rows: [head], cols: 88, at: (0, 5)))
            let hit = try XCTUnwrap(probe(rows: [head, next], cols: 88, at: (0, 5)))
            XCTAssertEqual(hit.url, original.url)
            XCTAssertEqual(hit.segments.map(\.row), [0])
            XCTAssertEqual(hit.segments.map(\.cols), original.segments.map(\.cols))
        }
    }
}
