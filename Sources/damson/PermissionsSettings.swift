import AppKit
import ApplicationServices
import SwiftUI
import UserNotifications

/// The macOS privacy permissions that matter to a terminal, with what damson can find out
/// about each and the nearest thing to "grant" macOS allows.
///
/// macOS charges a program's access to the app that started it, so these are Damson's
/// permissions *and* those of everything run in a pane: `screencapture` in a shell needs
/// Screen Recording on Damson, a script reading `~/Library/Mail` needs Full Disk Access.
/// No app can grant itself any of them. The most a button can do is ask macOS to show its
/// prompt, where one exists, and open the right page of System Settings.
enum AppPermission: String, CaseIterable, Identifiable {
    case notifications, fullDiskAccess, screenRecording, accessibility, automation

    var id: String { rawValue }

    enum Status: Equatable {
        case granted, notGranted
        /// macOS offers no way to ask (Automation is per target app), or the probe could
        /// not tell.
        case unknown
    }

    var title: String {
        switch self {
        case .notifications: return String(localized: "Notifications")
        case .fullDiskAccess: return String(localized: "Full Disk Access")
        case .screenRecording: return String(localized: "Screen Recording")
        case .accessibility: return String(localized: "Accessibility")
        case .automation: return String(localized: "Automation")
        }
    }

    var detail: String {
        switch self {
        case .notifications:
            return String(localized: "Tells you when a long command finishes or an agent needs you.")
        case .fullDiskAccess:
            return String(localized: "Lets commands read protected folders such as Mail, Messages and other apps' data.")
        case .screenRecording:
            return String(localized: "Lets commands such as screencapture see the screen. Takes effect after Damson restarts.")
        case .accessibility:
            return String(localized: "Lets commands control other apps: UI scripting, sending keystrokes and clicks.")
        case .automation:
            return String(localized: "Lets commands send Apple Events (osascript). macOS asks once per target app.")
        }
    }

    /// System Settings deep link for this permission's page.
    private var settingsURL: String {
        let privacy = "x-apple.systempreferences:com.apple.preference.security?"
        switch self {
        case .notifications:
            let id = Bundle.main.bundleIdentifier ?? ""
            return "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)"
        case .fullDiskAccess: return privacy + "Privacy_AllFiles"
        case .screenRecording: return privacy + "Privacy_ScreenCapture"
        case .accessibility: return privacy + "Privacy_Accessibility"
        case .automation: return privacy + "Privacy_Automation"
        }
    }

    @MainActor
    func openSettings() {
        if let url = URL(string: settingsURL), NSWorkspace.shared.open(url) { return }
        // Keep settings reachable if a future macOS version changes its deep links.
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            NSWorkspace.shared.open(app)
        }
    }

    /// Everything except notifications answers synchronously.
    var immediateStatus: Status {
        switch self {
        case .notifications, .automation:
            return .unknown
        case .fullDiskAccess:
            // There is no API for this one. The user's TCC database is readable only with
            // Full Disk Access, so opening it is the probe everyone uses.
            let path = NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db"
            guard FileManager.default.fileExists(atPath: path) else { return .unknown }
            return FileHandle(forReadingAtPath: path) != nil ? .granted : .notGranted
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .notGranted
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .notGranted
        }
    }

    /// Ask macOS for the permission where it has a prompt, and open System Settings where
    /// the user has to flip the switch themselves.
    @MainActor
    func request(then refresh: @escaping () -> Void) {
        switch self {
        case .notifications:
            let center = UNUserNotificationCenter.current()
            center.getNotificationSettings { settings in
                DispatchQueue.main.async {
                    if settings.authorizationStatus == .notDetermined {
                        center.requestAuthorization(options: [.alert, .sound]) { _, _ in
                            DispatchQueue.main.async(execute: refresh)
                        }
                    } else {
                        // Already decided: macOS will not ask twice.
                        self.openSettings()
                    }
                }
            }
        case .screenRecording:
            // Adds Damson to the list (and prompts the first time); the switch is the user's.
            if !CGRequestScreenCaptureAccess() { openSettings() }
        case .accessibility:
            let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            if !AXIsProcessTrustedWithOptions(prompt) { openSettings() }
        case .fullDiskAccess, .automation:
            openSettings()
        }
        refresh()
    }
}

/// Settings → Advanced → Permissions: one row per permission with its current state and a
/// button that gets the user as close to granting it as macOS allows.
struct PermissionsSettingsRows: View {
    @State private var statuses: [AppPermission: AppPermission.Status] = [:]
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        ForEach(AppPermission.allCases) { permission in
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(permission.title)
                    Text(permission.detail).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                statusLabel(statuses[permission] ?? .unknown)
                Button(buttonTitle(permission)) { permission.request(then: refresh) }
            }
        }
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Computer Control helper")
                Text("Damson Computer is a separate app with its own Accessibility and Screen Recording permissions.")
                    .font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Button("Set Up…") { ComputerControlPanel.shared.showPanel() }
        }
        Text("macOS decides these, not Damson: a button asks macOS to prompt where it can and otherwise opens the matching page of System Settings. They cover every program you run in a pane.")
            .font(.caption).foregroundColor(.secondary)
            .onAppear(perform: refresh)
            .onReceive(tick) { _ in refresh() }
    }

    private func buttonTitle(_ permission: AppPermission) -> String {
        switch statuses[permission] ?? .unknown {
        case .granted: return localized("Open Settings…")
        case .notGranted: return localized("Grant…")
        case .unknown: return permission == .notifications ? localized("Grant…") : localized("Open Settings…")
        }
    }

    @ViewBuilder
    private func statusLabel(_ status: AppPermission.Status) -> some View {
        switch status {
        case .granted:
            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundColor(.green).font(.caption)
        case .notGranted:
            Label("Not allowed", systemImage: "xmark.circle").foregroundColor(.orange).font(.caption)
        case .unknown:
            EmptyView()
        }
    }

    private func refresh() {
        for permission in AppPermission.allCases where permission != .notifications {
            statuses[permission] = permission.immediateStatus
        }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let status: AppPermission.Status
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: status = .granted
            default: status = .notGranted
            }
            DispatchQueue.main.async { statuses[.notifications] = status }
        }
    }
}
