import AppKit
import Sparkle

/// Sparkle auto-update wrapper.
///
/// Behavior:
///   - Automatic background checks are **off until the user agrees**. A launch asks while no
///     choice is stored; "Automatic Updates" in Settings changes it later (UserDefaults
///     "damson.autoUpdate", unset = not asked yet, treated as false).
///   - The "Check for Updates…" menu always performs a manual check regardless of the automatic setting.
///   - New version found → dialog → download → EdDSA signature verification → install.
///   - OTA check/download **failures are silently ignored with no dialog** (SilentErrorUserDriver).
///     The "update available" / "you're up to date" flows are kept as-is.
///
/// Assumptions:
///   - Both `SUFeedURL` and `SUPublicEDKey` are set in Info.plist.
///   - The .app must be signed with a Developer ID to clear the install step.
///   - (SUPublicEDKey is currently a placeholder, so real OTA works only after a key is issued.)
///
/// Why SPUUpdater is used directly instead of SPUStandardUpdaterController: suppressing the
/// failure dialog requires injecting a custom user driver, but the controller builds its own
/// standard driver internally and doesn't allow injection.
final class DamsonUpdater: NSObject, ObservableObject {
    static let shared = DamsonUpdater()

    /// Whether a manual check can be performed right now (false in dev builds and while a
    /// check is already in progress). Drives the enabled state of the Settings
    /// "Check for Updates…" button; kept in sync with Sparkle via KVO.
    @Published private(set) var canCheckForUpdates: Bool = false

    private let userDriver: SilentErrorUserDriver
    private var updater: SPUUpdater!
    private var canCheckObservation: NSKeyValueObservation?

    /// Dev builds never run the updater: a dev .app silently replacing itself
    /// with the release feed's build would clobber the local dev install (and
    /// dev builds are ad-hoc signed, so the install step would fail anyway).
    private let updatesEnabled = !BuildInfo.isDevBuild

    private override init() {
        let host = Bundle.main
        self.userDriver = SilentErrorUserDriver(hostBundle: host, delegate: nil)
        super.init()
        // Delegate = self so the app learns an update relaunch is coming — that's what
        // arms the session-keeper handoff (see applicationWillTerminate). Requires
        // constructing the updater after super.init, hence the implicitly-unwrapped var.
        self.updater = SPUUpdater(
            hostBundle: host,
            applicationBundle: host,
            userDriver: userDriver,
            delegate: self
        )
        guard updatesEnabled else {
            NSLog("Damson: dev build — Sparkle updater not started")
            return
        }
        do {
            try updater.start()
        } catch {
            // Updater start failures (missing signature, missing Info.plist keys, etc.) are
            // also silently ignored — only OTA is disabled, with no effect on app behavior.
            NSLog("Damson: Sparkle updater failed to start: \(error.localizedDescription)")
        }
        // Apply the saved setting (default false) to automatic checks.
        applyAutomaticChecksSetting()
        // Mirror Sparkle's canCheckForUpdates into our @Published property so SwiftUI
        // re-evaluates the button's enabled state when a check starts/finishes.
        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            guard let self else { return }
            self.canCheckForUpdates = self.updatesEnabled && updater.canCheckForUpdates
        }
    }

    /// Entry point invoked by the menu action (checks immediately, regardless of the automatic setting).
    @objc func checkForUpdates(_ sender: Any?) {
        guard updatesEnabled else { return }
        updater.checkForUpdates()
    }

    /// Whether the "Check for Updates…" menu item is enabled (disabled while a check is in progress
    /// and always in dev builds, where the updater never starts).
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        updatesEnabled && updater.canCheckForUpdates
    }

    /// Menu target — DamsonUpdater itself receives the `checkForUpdates:` action.
    var target: AnyObject { self }

    /// Asks, as a sheet on `window`, whether to check for updates automatically — only while
    /// the user has never chosen. The answer is the setting itself, so quitting without
    /// answering asks again next launch, and a choice made in Settings is never questioned.
    func askAboutAutomaticChecks(on window: NSWindow) {
        guard updatesEnabled, window.attachedSheet == nil,
              UserDefaults.standard.object(forKey: Self.autoUpdateKey) == nil else { return }
        let alert = NSAlert()
        alert.messageText = String(localized: "Check for updates automatically?")
        alert.informativeText = localized("Damson can look for a new version once a day and tell you when there is one. "
            + "Nothing is installed until you agree. You can change this in Settings ▸ Advanced.")
        alert.addButton(withTitle: String(localized: "Check Automatically"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        // The sheet can appear while the user is already typing a command; Return or Esc
        // meant for the shell must not answer it.
        alert.buttons.forEach { $0.keyEquivalent = "" }
        alert.window.preventsApplicationTerminationWhenModal = false
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn || response == .alertSecondButtonReturn,
                  UserDefaults.standard.object(forKey: Self.autoUpdateKey) == nil else { return }
            UserDefaults.standard.set(response == .alertFirstButtonReturn, forKey: Self.autoUpdateKey)
            self?.applyAutomaticChecksSetting()
        }
    }

    private static let autoUpdateKey = "damson.autoUpdate"

    /// Applies UserDefaults("damson.autoUpdate", default false) to the Sparkle updater.
    /// Also called when Settings change.
    func applyAutomaticChecksSetting() {
        guard updatesEnabled else { return }
        let enabled = UserDefaults.standard.bool(forKey: Self.autoUpdateKey)
        updater.automaticallyChecksForUpdates = enabled
    }
}

extension DamsonUpdater: SPUUpdaterDelegate {
    /// Both hooks fire before Sparkle asks the app to terminate for the install; either
    /// one arming the flag is enough (setting it twice is harmless). The flag makes the
    /// coming termination a "restart-type" one: no quit dialog, and — when the keep
    /// setting is on — the sessions are handed to the keeper so they survive the update.
    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        (NSApp.delegate as? DamsonAppDelegate)?.updateRelaunchPending = true
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        (NSApp.delegate as? DamsonAppDelegate)?.updateRelaunchPending = true
    }
}

/// Standard Sparkle UI, but OTA check/download failures are swallowed with no
/// error dialog. Product decision: update failures (unreachable feed, signature
/// issues during the pre-activation period, etc.) must never interrupt the user
/// with an alert. "Update available" and "you're up to date" flows are unchanged
/// — only the error path is silenced.
private final class SilentErrorUserDriver: SPUStandardUserDriver {
    override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        NSLog("Damson: suppressed Sparkle updater error: \(error.localizedDescription)")
        acknowledgement()
    }
}
