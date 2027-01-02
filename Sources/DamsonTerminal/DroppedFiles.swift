import Foundation

/// The text that dropping files on a terminal types: each path as one shell word, and a space
/// after each so the next word can follow at once.
///
/// Backslashes rather than quotes around the path: besides the shell, programs such as Claude
/// Code read this text themselves, and this is the form Terminal.app gives them.
enum DroppedFiles {
    static func text(for urls: [URL]) -> String {
        urls.filter(\.isFileURL).map { shellWord($0.path) + " " }.joined()
    }

    static func shellWord(_ path: String) -> String {
        // A file name may hold a line break or an escape sequence. A backslash does not make
        // those safe to type, so such a path is spelled out in ASCII instead.
        if path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) {
            return "$'" + path.utf8.map { byte in
                isPlain(byte) ? String(UnicodeScalar(byte)) : "\\" + octal(byte)
            }.joined() + "'"
        }
        var word = ""
        for scalar in path.unicodeScalars {
            if let ascii = UInt8(exactly: scalar.value), ascii < 0x80, !isPlain(ascii) { word += "\\" }
            word.unicodeScalars.append(scalar)
        }
        return word
    }

    /// ASCII no shell gives a meaning to inside a path.
    private static func isPlain(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"): return true
        default: return "/._-+,:@%".utf8.contains(byte)
        }
    }

    /// Always three digits, so a digit that follows is not read as part of it.
    private static func octal(_ byte: UInt8) -> String {
        let digits = String(byte, radix: 8)
        return String(repeating: "0", count: 3 - digits.count) + digits
    }
}
