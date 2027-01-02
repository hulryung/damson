import Foundation
import XCTest
@testable import DamsonSettings

/// Keeps the Korean table honest against the source. The English text is the key, so a
/// reworded English sentence silently loses its Korean; these read the source files and fail
/// instead. They look for text in the places it reaches the screen from, listed in `shown`.
final class LocalizationTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Same in every language: names and units.
    private static let untranslated: Set<String> = [
        "Damson", "GitHub", "Claude Code", "Codex", "Antigravity", "\u{fffc} pt", "\u{fffc}",
    ]

    /// What precedes a literal that is looked up in the table.
    private static let shown = [
        #"\blocalized\(\s*"#, #"String\(localized:\s*"#,
        // SwiftUI looks its literals up by itself; the last ones are helpers that do.
        #"\b(?:Text|Toggle|Picker|Button|Section|Label|Menu|TextField|ColorPicker|Link)\(\s*"#,
        #"\.(?:help|accessibilityLabel|confirmationDialog)\(\s*"#, #"prompt:\s*"#,
        #"\b(?:caption|sliderRow|optionalColorRow|menuItem|addSubmenu)\(\s*"#, #"SettingsSection\(\.\w+,\s*"#,
        // AppAction's title and category, and the Tools menu's (title, action) pairs.
        #"\ba\(\.\w+,\s*"#, #"\ba\(\.\w+, "[^"]*",\s*"#, #"\((?="[^"\n]*", #selector)"#,
    ]

    /// What precedes a literal that AppKit shows as it is, so it must not be a bare literal.
    private static let bare =
        #"(?:(?:\.title|messageText|informativeText|placeholderString|toolTip|stringValue) = "#
        + #"|(?:withTitle:|abelWithString:|(?:NSMenuItem|NSButton|NSMenu)\(title:|\balert\(|showWorkbenchError\()\s*)"#

    private func table(_ language: String) throws -> [String: String] {
        let url = Self.root.appendingPathComponent("Resources/\(language).lproj/Localizable.strings")
        return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String], url.path)
    }

    /// Interpolations and format specifiers both become U+FFFC.
    private func normalized(_ key: String) -> String {
        key.replacingOccurrences(of: #"%(?:\d+\$)?(?:@|lld)"#, with: "\u{fffc}", options: .regularExpression)
    }

    /// App and library sources, without comment lines and with "a" + "b" joined. The command
    /// line tools speak English.
    private func sources() throws -> [(name: String, text: String)] {
        let base = Self.root.appendingPathComponent("Sources")
        let dirs = try FileManager.default.contentsOfDirectory(atPath: base.path).filter {
            !$0.hasPrefix("damson-") && !["DamsonCrew", "DamsonControl", "DamsonKeeperCore", "CFDPass"].contains($0)
        }
        return try dirs.flatMap { dir -> [(String, String)] in
            let files = FileManager.default.enumerator(atPath: base.appendingPathComponent(dir).path)?
                .compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") } ?? []
            return try files.map { file in
                let text = try String(contentsOf: base.appendingPathComponent("\(dir)/\(file)"), encoding: .utf8)
                    .components(separatedBy: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                    .joined(separator: "\n")
                    .replacingOccurrences(of: #"(?<=[^\\])"\s*\+\s*""#, with: "", options: .regularExpression)
                return ("\(dir)/\(file)", text)
            }
        }
    }

    /// The literals that follow `pattern`, unescaped.
    private func literals(after pattern: String, in text: String) throws -> [String] {
        let re = try NSRegularExpression(pattern: pattern + "(?=\")")
        let units = Array(text.utf16)
        return re.matches(in: text, range: NSRange(location: 0, length: units.count)).compactMap {
            var i = NSMaxRange($0.range)
            return Self.literal(units, &i)
        }
    }

    /// Reads the string literal at `i` and leaves `i` after it; nil for a multi-line one.
    private static func literal(_ s: [UInt16], _ i: inout Int) -> String? {
        func at(_ c: Character) -> Bool { i < s.count && s[i] == c.utf16.first! }
        var out: [UInt16] = []
        i += 1
        while i < s.count, !at("\"") {
            if at("\n") { return nil }
            guard at("\\") else { out.append(s[i]); i += 1; continue }
            i += 1
            if at("(") {
                var depth = 0
                repeat {
                    if at("\"") { _ = literal(s, &i); continue }
                    if at("(") { depth += 1 } else if at(")") { depth -= 1 }
                    i += 1
                } while depth > 0 && i < s.count
                out.append(0xFFFC)
            } else {
                out.append(at("n") ? 10 : s[i])
                i += 1
            }
        }
        i += 1
        return String(decoding: out, as: UTF16.self)
    }

    private func textsOnScreen() throws -> [String: String] {
        var found: [String: String] = [:]
        for file in try sources() {
            for pattern in Self.shown {
                for text in try literals(after: pattern, in: file.text) where !text.isEmpty { found[text] = file.name }
            }
        }
        for item in SettingsCatalog.all { found[item.title] = "catalogue"; found[item.section] = "catalogue" }
        for page in SettingsPage.allCases { found[page.title] = "catalogue" }
        return found.filter { !Self.untranslated.contains($0.key) }
    }

    func testEverythingOnScreenHasKorean() throws {
        let korean = Set(try table("ko").keys.map(normalized))
        let texts = try textsOnScreen()
        XCTAssertGreaterThan(texts.count, 500, "the patterns no longer match the source")
        for (text, file) in texts where !korean.contains(text) { XCTFail("\(file): no Korean for \"\(text)\"") }
    }

    func testTheTableHasNothingTheSourceDoesNotUse() throws {
        let used = Set(try textsOnScreen().keys)
        for key in try table("ko").keys where !used.contains(normalized(key)) { XCTFail("unused: \"\(key)\"") }
    }

    func testTranslationsTakeTheSameArguments() throws {
        let re = try NSRegularExpression(pattern: "%(?:@|lld)")
        func specifiers(_ s: String) -> [String] {
            re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { (s as NSString).substring(with: $0.range) }
        }
        for (key, value) in try table("ko") {
            XCTAssertFalse(value.isEmpty, key)
            XCTAssertEqual(specifiers(key), specifiers(value), key)
        }
    }

    func testAppKitTextIsNotABareLiteral() throws {
        for file in try sources() {
            for text in try literals(after: Self.bare, in: file.text) {
                let words = text.replacingOccurrences(of: "Damson", with: "")
                XCTAssertNil(words.rangeOfCharacter(from: .letters), "\(file.name): \"\(text)\" is not localized")
            }
        }
    }

    /// Without an English folder macOS takes Korean for the only language and shows it to all.
    func testEnglishIsALanguageOfItsOwn() throws {
        XCTAssertTrue(try table("en").isEmpty)
    }

    func testSettingsSearchFindsBothLanguages() throws {
        let korean = try table("ko")
        func keys(_ query: String) -> [String] {
            SettingsCatalog.search(query) { korean[$0] ?? $0 }.map(\.key)
        }
        XCTAssertEqual(keys("커서 깜빡임").first, "damson.cursorBlink")
        XCTAssertEqual(keys("cursor blink").first, "damson.cursorBlink")
        XCTAssertTrue(keys("여백").contains("damson.paddingH"))
    }
}
