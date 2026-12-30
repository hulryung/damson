import Foundation

/// F1–F12 as xterm sends them: `ESC O P`…`S` for F1–F4, `CSI n ~` from F5 on, and the
/// modifier as a second parameter when one is held.
public struct FunctionKey: Equatable, Sendable {
    /// 1…12.
    public let number: Int

    /// macOS virtual key codes, F1 first. They follow no order.
    private static let keyCodes: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
    /// The `~` parameter of F5…F12. 16 and 22 are gaps inherited from the VT220 keyboard.
    private static let parameters = [15, 17, 18, 19, 20, 21, 23, 24]

    public init?(keyCode: UInt16) {
        guard let index = Self.keyCodes.firstIndex(of: keyCode) else { return nil }
        number = index + 1
    }

    public func sequence(shift: Bool, option: Bool, control: Bool) -> [UInt8] {
        let modifier = 1 + (shift ? 1 : 0) + (option ? 2 : 0) + (control ? 4 : 0)
        let text: String
        if number <= 4 {
            let final = ["P", "Q", "R", "S"][number - 1]
            text = modifier == 1 ? "\u{1B}O\(final)" : "\u{1B}[1;\(modifier)\(final)"
        } else {
            let parameter = Self.parameters[number - 5]
            text = modifier == 1 ? "\u{1B}[\(parameter)~" : "\u{1B}[\(parameter);\(modifier)~"
        }
        return Array(text.utf8)
    }
}
