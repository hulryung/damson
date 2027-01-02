import AppKit
import DamsonComputer

/// Only observes/manages the separate desktop helper; the terminal never hosts
/// accessibility execution or owns the machine-wide input lease.
@MainActor
final class ComputerControlPanel: NSWindowController {
    static let shared = ComputerControlPanel()
    private let status = NSTextField(wrappingLabelWithString: String(localized: "Checking computer helper…"))
    private var timer: Timer?
    private var loading = false
    private var observedHelperURL: URL?

    private var helperURL: URL {
        observedHelperURL ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/Damson Computer.app")
    }

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 560),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = String(localized: "Computer Control")
        super.init(window: window)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        status.font = .systemFont(ofSize: 14)
        stack.addArrangedSubview(status)
        let note = NSTextField(wrappingLabelWithString: String(localized: "One task can control the desktop at a time. Moving the mouse or typing stops an active session. Resume explicitly when you are ready."))
        note.textColor = .secondaryLabelColor
        stack.addArrangedSubview(note)
        let controls = NSStackView()
        for (title, action) in [(localized("Start Helper"), #selector(startHelper)), (localized("Stop"), #selector(stop)),
                                (localized("Resume"), #selector(resume)), (localized("Set Up Permissions…"), #selector(permissions))] {
            controls.addArrangedSubview(NSButton(title: title, target: self, action: action))
        }
        stack.addArrangedSubview(controls)
        let permissionTitle = NSTextField(labelWithString: String(localized: "macOS Permissions"))
        permissionTitle.font = .boldSystemFont(ofSize: 13)
        stack.addArrangedSubview(permissionTitle)
        let settings = NSStackView()
        settings.addArrangedSubview(NSButton(title: String(localized: "Accessibility Settings…"), target: self, action: #selector(openAccessibility)))
        settings.addArrangedSubview(NSButton(title: String(localized: "Screen Recording Settings…"), target: self, action: #selector(openScreenRecording)))
        stack.addArrangedSubview(settings)
        let permissionHelp = NSTextField(wrappingLabelWithString: String(localized: "Use Set Up Permissions to request access from the helper and add it to macOS settings. The setup window shows the exact helper path and can copy it for the + dialog."))
        permissionHelp.textColor = .secondaryLabelColor
        stack.addArrangedSubview(permissionHelp)
        let files = NSStackView()
        files.addArrangedSubview(NSButton(title: String(localized: "Show Helper in Finder"), target: self, action: #selector(showHelper)))
        files.addArrangedSubview(NSButton(title: String(localized: "Show Session Logs"), target: self, action: #selector(showLogs)))
        stack.addArrangedSubview(files)
        window.contentView?.addSubview(stack)
        if let content = window.contentView {
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
                stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24),
                stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24),
                status.widthAnchor.constraint(equalTo: stack.widthAnchor),
                note.widthAnchor.constraint(equalTo: stack.widthAnchor),
                permissionHelp.widthAnchor.constraint(equalTo: stack.widthAnchor)
            ])
        }
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    @objc func showPanel() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        refresh()
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.window?.isVisible == true else { return }
                    self.refresh()
                }
            }
        }
    }

    @objc private func startHelper() {
        let helper = helperURL
        guard FileManager.default.fileExists(atPath: helper.path) else {
            status.stringValue = String(localized: "The helper is not bundled in this build. Use scripts/build-app.sh to build the complete app.")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.openApplication(at: helper, configuration: config) { [weak self] _, error in
            Task { @MainActor [weak self] in
                if let error { self?.status.stringValue = error.localizedDescription } else { self?.refresh() }
            }
        }
    }

    @objc private func stop() { send("stop") }
    @objc private func resume() { send("resume") }
    @objc private func permissions() { send("setup-permissions") }
    @objc private func openAccessibility() { openSettings(.accessibility) }
    @objc private func openScreenRecording() { openSettings(.screenRecording) }
    private func openSettings(_ destination: ComputerPrivacySettings) {
        send("setup-permissions", arguments: ["section": destination.rawValue])
    }
    @objc private func showHelper() {
        let helper = helperURL
        guard FileManager.default.fileExists(atPath: helper.path) else {
            let alert = NSAlert()
            alert.messageText = String(localized: "Computer helper is not installed")
            alert.informativeText = String(localized: "Use a Damson build that includes Damson Computer.")
            alert.runModal()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([helper])
    }
    @objc private func showLogs() { NSWorkspace.shared.open(ComputerPaths.artifacts) }

    private func send(_ command: String, arguments: [String: String] = [:]) {
        Task {
            let error = await Task.detached { () -> String? in
                do {
                    let data = try ComputerTransport.call(ComputerRequest(command: command, arguments: arguments))
                    let result = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    if result?["ok"] as? Bool != true { return String(data: data, encoding: .utf8) }
                    return nil
                } catch { return String(describing: error) }
            }.value
            if let error { status.stringValue = error } else { refresh() }
        }
    }

    private func refresh() {
        guard !loading else { return }
        loading = true
        Task {
            let snapshot = await Task.detached { () -> (String, URL?) in
                do {
                    let data = try ComputerTransport.call(ComputerRequest(command: "status"))
                    let response = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    guard let result = response?["result"] as? [String: Any] else { return (String(localized: "Invalid helper response."), nil) }
                    let permissions = result["permissions"] as? [String: Any] ?? [:]
                    let access = permissions["accessibility"] as? Bool == true ? String(localized: "allowed") : String(localized: "needed")
                    let screen = permissions["screenRecording"] as? Bool == true ? String(localized: "allowed") : String(localized: "needed")
                    let state: String
                    if result["paused"] as? Bool == true {
                        let interrupted = (result["pauseReason"] as? String)?.hasPrefix("external_input:") == true
                        state = interrupted ? String(localized: "Paused — mouse or keyboard activity interrupted the task.")
                            : String(localized: "Paused — desktop control is stopped.")
                    } else if let session = result["session"] as? [String: Any] {
                        state = String(localized: "In use: \(String(describing: session["owner"] ?? ""))") + "\n"
                            + String(localized: "Target app PID: \(String(describing: session["pid"] ?? ""))")
                    } else { state = String(localized: "Ready — no task owns the desktop.") }
                    let path = permissions["helperPath"] as? String
                    let url = path.map { URL(fileURLWithPath: $0) }
                    let lines = [state, "", String(localized: "Accessibility: \(access)"), String(localized: "Screen Recording: \(screen)"),
                                 "", String(localized: "Helper: \(path ?? String(localized: "unknown"))")]
                    return (lines.joined(separator: "\n"), url)
                } catch { return (String(localized: "Helper is stopped or unavailable.") + "\n" + String(localized: "Start Helper to enable computer control."), nil) }
            }.value
            status.stringValue = snapshot.0
            if let url = snapshot.1 { observedHelperURL = url }
            loading = false
        }
    }
}
