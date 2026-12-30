import XCTest
@testable import DamsonTerminal

/// Pasted text must not be able to act as anything but text.
final class PasteEncoderTests: XCTestCase {
    private func encode(_ s: String, bracketed: Bool = true) -> String {
        String(decoding: PasteEncoder.encode(s, bracketed: bracketed), as: UTF8.self)
    }

    func testBracketsOnlyWhenTheProgramAsked() {
        XCTAssertEqual(encode("ls"), "\u{1B}[200~ls\u{1B}[201~")
        XCTAssertEqual(encode("ls", bracketed: false), "ls")
    }

    func testAnEmbeddedEndMarkerCannotEndThePaste() {
        XCTAssertEqual(encode("a\u{1B}[201~\nrm -rf x\n"), "\u{1B}[200~a [201~\nrm -rf x\n\u{1B}[201~")
        // The one-byte C1 form of `ESC [`.
        XCTAssertEqual(encode("a\u{9B}201~b"), "\u{1B}[200~a 201~b\u{1B}[201~")
    }

    func testControlCharactersBecomeSpaces() {
        XCTAssertEqual(encode("a\u{03}b\u{04}c\u{7F}d\u{00}e", bracketed: false), "a b c d e")
    }

    func testOrdinaryTextIsUntouched() {
        let text = "한글 조합 e\u{301}\t👩‍👩‍👧 🇰🇷\r\nline\n"
        XCTAssertEqual(encode(text, bracketed: false).unicodeScalars.map(\.value), text.unicodeScalars.map(\.value))
    }
}
