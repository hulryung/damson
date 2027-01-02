import AppKit
import UniformTypeIdentifiers

/// Opens a link clicked in the terminal.
///
/// A link's address comes from program output, and with OSC 8 the text on screen need not
/// match it. Handing it to macOS unchecked would let one click launch an app or run a script,
/// so only addresses that open as a document or a page go straight through.
enum LinkOpener {
    enum Decision: Equatable {
        case open
        /// Another app's own scheme (`vscode:`, `ssh:`…): the user sees the address first.
        case confirm
        /// A local file that would run rather than open: show it in Finder instead.
        case reveal
    }

    static func open(_ url: URL) {
        // Judge and open the same file: a link's target, not its harmless-looking name.
        let target = url.isFileURL ? url.resolvingSymlinksInPath() : url
        switch decision(for: target, handler: handlerBundleID) {
        case .open:
            if !NSWorkspace.shared.open(target) { NSSound.beep() }
        case .confirm:
            if confirm(target), !NSWorkspace.shared.open(target) { NSSound.beep() }
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting([target])
        }
    }

    /// `handler` gives the bundle id of the app a file would open in.
    static func decision(for url: URL, handler: (URL) -> String?) -> Decision {
        guard url.isFileURL else {
            return ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? .open : .confirm
        }
        let file = url.resolvingSymlinksInPath()
        if runnableExtensions.contains(file.pathExtension.lowercased()) { return .reveal }
        let values = try? file.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey, .isPackageKey])
        if let type = values?.contentType, runnableTypes.contains(where: type.conforms(to:)) { return .reveal }
        if values?.isDirectory == true, values?.isPackage != true { return .open }
        // Whatever the type, a file that opens in a terminal is a file that runs.
        if let id = handler(file)?.lowercased(), terminals.contains(id) { return .reveal }
        return .open
    }

    private static let runnableTypes: [UTType] = [.application, .unixExecutable, .systemPreferencesPane]

    /// Kinds macOS runs, installs, or follows elsewhere when opened.
    private static let runnableExtensions: Set<String> = [
        "app", "command", "tool", "terminal", "workflow", "action", "shortcut",
        "scpt", "scptd", "applescript", "pkg", "mpkg", "prefpane", "mobileconfig", "jar", "jnlp",
        "inetloc", "fileloc", "webloc", "url", "saver", "service", "osax", "kext",
    ]

    private static let terminals: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "com.github.wez.wezterm", "org.alacritty", "dev.warp.warp-stable",
    ]

    private static func handlerBundleID(_ url: URL) -> String? {
        NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    private static func confirm(_ url: URL) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Open this link in another app?")
        // `absoluteString` is percent-encoded, so nothing in it can hide or reorder text.
        let address = url.absoluteString
        alert.informativeText = address.count > 300 ? address.prefix(300) + "…" : address
        alert.addButton(withTitle: String(localized: "Open"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
