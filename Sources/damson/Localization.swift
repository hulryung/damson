import Foundation

// The app's language follows macOS (System Settings → General → Language & Region, per app
// if wanted); there is no setting of its own. English text in the source is the key, and
// Resources/ko.lproj/Localizable.strings holds the Korean. LocalizationTests fails when a
// text on screen has no Korean, or the table keeps one the source no longer uses.
//
// What programs read stays English: damson-cli replies, logs, and everything damson-crew says.

/// The text in the app's language, or `key` itself when there is no translation. For keys
/// that arrive as values; write `String(localized:)` when the text contains interpolation.
func localized(_ key: String) -> String {
    key.isEmpty ? key : Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}

/// English for a text shown in another language, so that typing "split" in the command
/// palette still finds the command when the menus are Korean.
enum EnglishText {
    private static let byShown: [String: String] = {
        guard let url = Bundle.main.url(forResource: "Localizable", withExtension: "strings"),
              let table = NSDictionary(contentsOf: url) as? [String: String] else { return [:] }
        return Dictionary(table.map { ($0.value, $0.key) }, uniquingKeysWith: { a, b in min(a, b) })
    }()

    /// Empty when `shown` is already English or is not one of the app's own texts.
    static func of(_ shown: String) -> String { byShown[shown] ?? "" }
}
