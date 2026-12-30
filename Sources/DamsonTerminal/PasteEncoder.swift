import Foundation

/// The bytes a paste sends to the program.
///
/// Pasted text comes from anywhere, and what it shows on a web page need not be all it holds.
/// An embedded `ESC[201~` would end the bracketed paste early, so the shell would take the
/// rest as typed and run it; a bare Ctrl-C or Ctrl-D acts on the program directly. Every
/// control character except tab and the line breaks therefore becomes a space, which leaves
/// whatever followed it visible as plain text.
public enum PasteEncoder {
    public static func encode(_ text: String, bracketed: Bool) -> Data {
        var clean = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let keep = !isControl(scalar) || scalar == "\t" || scalar == "\n" || scalar == "\r"
            clean.append(keep ? scalar : " ")
        }
        let body = String(clean)
        return Data((bracketed ? "\u{1B}[200~\(body)\u{1B}[201~" : body).utf8)
    }

    /// C0, DEL and C1.
    private static func isControl(_ s: Unicode.Scalar) -> Bool {
        s.value < 0x20 || (0x7F...0x9F).contains(s.value)
    }
}
