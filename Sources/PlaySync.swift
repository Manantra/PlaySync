// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

struct ConsoleDevice: Decodable, Identifiable {
    let host: String
    let name: String
    let firmware: String
    let available: Bool?
    var id: String { host }
}

struct Presence: Decodable {
    let console: Bool
    let discord: Bool
    let titleID: String?
    let title: String?
    let imageURL: URL?
    let startedAt: TimeInterval?
    let autoPayloadNote: String?
    let activeHost: String?
    let consoleFound: Bool?
    let connectionPhase: String?
    let lastCheck: TimeInterval?
}

@MainActor
final class Session: ObservableObject {
    @Published var presence: Presence?
    @Published var running = false
    @Published var stopping = false
    @Published var error: String?
    @Published var devices: [ConsoleDevice] = []
    @Published var busy = false
    @Published var note: String?
    @Published var lastUpdate: Date?
    @Published private(set) var autoPayloadActive = false
    @Published private(set) var savedConsoles: [String] = []
    @Published private(set) var autoConnectEnabled = false
    @Published private(set) var activeHost: String?
    @Published private(set) var discoveryRunning = false
    @Published private(set) var discoveryFailed = false
    @Published private(set) var discoveryCheckedAt: Date?
    private var discoveryProcess: Process?
    private var discoveryTimer: Timer?
    @Published private(set) var browsing = true
    private var browseAfterStop = false
    private var priorityDirectory: URL?
    var selectedConnectionPending: Bool { running && setupSession && presence?.console != true }
    var selectedConsoleFound: Bool { presence?.console == true || presence?.consoleFound == true }
    var automaticLoadingArmed: Bool { (automaticSession || setupSession) && running }
    var modeTitle: String {
        if stopping { return L10n.text("Disconnecting…") }
        if running {
            if automaticSession { return L10n.text(autoPayloadActive ? "Auto Connect active" : "Auto Connect — monitoring only") }
            if setupSession && presence?.console != true { return L10n.text("Initial connection") }
            return L10n.text("Manual connection")
        }
        if savedConsoles.isEmpty { return L10n.text("Initial setup") }
        return L10n.text(autoConnectEnabled ? "Auto Connect paused" : "Auto Connect off")
    }
    var phaseTitle: String {
        if stopping { return L10n.text("Disconnecting…") }
        if !running {
            if discoveryRunning { return L10n.text("Searching for PS5…") }
            if browsing {
                if discoveryFailed { return L10n.text("Network discovery unavailable") }
                return L10n.text(devices.contains { $0.available != false } ? "PS5 found — select to connect" : "Waiting for a PS5")
            }
            return L10n.text("Connection inactive")
        }
        if presence?.console == true { return L10n.text("PlaySync connected") }
        switch presence?.connectionPhase {
        case "console_found": return L10n.text("Saved PS5 found")
        case "waiting_selected": return L10n.text("Waiting for selected PS5 / ELF loader")
        case "waiting_console": return L10n.text(setupSession ? "Waiting for selected PS5 / ELF loader" : "Waiting for PS5")
        case "checking_loader": return L10n.text("Checking jailbreak / ELF loader…")
        case "waiting_loader": return L10n.text("Waiting for jailbreak / ELF loader")
        case "loading": return L10n.text("Loading payload…")
        case "verifying": return L10n.text("Checking payload…")
        case "paused": return L10n.text("Payload loading paused")
        case "waiting_payload": return L10n.text("Waiting for PlaySync payload")
        default: return L10n.text(setupSession ? "Checking selected PS5 / ELF loader…" : "Searching for PS5…")
        }
    }
    var phaseDetail: String? {
        if !running {
            if browsing {
                if let device = devices.first(where: { $0.available != false }) {
                    return device.name + " · " + device.host + " · " + L10n.text("Reachable")
                }
                return L10n.text(discoveryCheckedAt != nil
                    ? "No PS5 response. Check its power and local network access in System Settings."
                    : "Select a console and connect once to enable Auto Connect.")
            }
            return nil
        }
        if presence?.console == true {
            return activeHost
        }
        if let host = activeHost {
            if selectedConsoleFound {
                return L10n.text("PS5 found") + ": " + host
            }
            return L10n.text("Selected PS5") + ": " + host
        }
        if let message = presence?.autoPayloadNote { return L10n.text(message) }
        return nil
    }
    var consoleTileStatus: String {
        if presence?.console == true { return "Connected" }
        if running {
            if selectedConsoleFound { return "Reachable" }
            return activeHost != nil || setupSession ? "Waiting" : "Searching"
        }
        if discoveryRunning { return "Searching" }
        if browsing, devices.contains(where: { $0.available != false }) { return "Reachable" }
        return "Not connected"
    }
    var checkedAt: Date? {
        if running {
            return presence?.lastCheck.map { Date(timeIntervalSince1970: $0) }
        }
        return discoveryCheckedAt
    }
    private var startupDone = false
    private var shouldRetry = false
    private var settings: (String, Int, String, String)?
    private var pendingRestart: (String, Int, String, String, Bool)?
    private let automaticConnection = AutomaticConnection()
    private var suppressAutomaticLoading = false
    private var automaticSession = false
    private var setupSession = false
    private var wasConnectedManually = false
    private var worker: Process?
    private var output: Pipe?
    private var pending = Data()
    private var generation = UUID()

    func start(host: String, interval: Int, applicationID: String, socket: String, recovering: Bool = false, automatic: Bool = false, setup: Bool = false) {
        guard worker == nil, !busy else { return }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber }
            && UInt8($0) != nil && ($0.count == 1 || $0.first != "0")
        }) else {
            error = L10n.text("Enter a valid IPv4 address.")
            return
        }
        guard !applicationID.isEmpty, applicationID.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            error = L10n.text("Enter a numeric Discord application ID.")
            return
        }
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "presence-worker") else {
            error = L10n.text("The presence worker is missing. Build the app with scripts/build.sh.")
            return
        }
        guard !automatic || (autoConnectEnabled && !savedConsoles.isEmpty) else { return }
        if automatic {
            do {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PlaySync-" + UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                do { try JSONEncoder().encode(savedConsoles).write(to: folder.appendingPathComponent("priority.json"), options: .atomic) }
                catch { try? FileManager.default.removeItem(at: folder); throw error }
                priorityDirectory = folder
            } catch {
                self.error = L10n.text("Could not save console priority.")
                return
            }
        }
        browsing = false
        browseAfterStop = false
        cancelDiscovery()
        shouldRetry = true
        automaticSession = automatic
        setupSession = setup
        wasConnectedManually = false
        activeHost = automatic ? nil : host
        if !recovering { suppressAutomaticLoading = false }
        settings = (host, interval, applicationID, socket)
        let process = Process()
        let pipe = Pipe()
        let token = UUID()
        generation = token
        pending = Data()
        presence = nil
        lastUpdate = nil
        error = nil
        process.executableURL = executable
        process.arguments = [host, "--interval", String(interval), "--application-id", applicationID]
        if !socket.isEmpty { process.arguments! += ["--discord", socket] }
        let automaticPayload = (automatic || setup) && !suppressAutomaticLoading
        let bundledPayload = Bundle.main.url(forResource: "PlaySync", withExtension: "elf")
        if automatic {
            for saved in savedConsoles {
                process.arguments! += ["--saved-console", saved]
            }
            if let folder = priorityDirectory {
                process.arguments! += ["--priority-file", folder.appendingPathComponent("priority.json").path]
            }
        }
        if setup { process.arguments! += ["--setup-console"] }
        if automaticPayload, let bundledPayload {
            process.arguments! += ["--auto-payload", bundledPayload.path]
        }
        process.standardOutput = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self, self.generation == token, !self.stopping else { return }
                self.consume(data)
            }
        }
        process.terminationHandler = { [weak self] process in
            DispatchQueue.main.async {
                guard let self, self.generation == token else { return }
                self.output?.fileHandleForReading.readabilityHandler = nil
                self.output = nil
                self.worker = nil
                self.cleanupPriority()
                self.running = false
                let wasAutomatic = self.autoPayloadActive
                self.autoPayloadActive = false
                self.presence = nil
                self.activeHost = nil
                let restart = self.pendingRestart
                self.pendingRestart = nil
                if !self.stopping {
                    // After an unexpected exit, a transmission may have
                    // been interrupted. Recover monitoring, not ELF loading.
                    if wasAutomatic { self.suppressAutomaticLoading = true }
                    self.error = L10n.format("Connection worker exited (%d). Retrying…", process.terminationStatus)
                    if self.shouldRetry {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                            guard let self, self.shouldRetry, self.generation == token,
                                  let (host, interval, id, socket) = self.settings else { return }
                            self.start(host: host, interval: interval, applicationID: id, socket: socket, recovering: true, automatic: self.automaticSession, setup: self.setupSession)
                        }
                    }
                }
                self.stopping = false
                if AppDelegate.shared?.waitingToQuit == true {
                    NSApp.reply(toApplicationShouldTerminate: true)
                } else if let (host, interval, id, socket, automatic) = restart {
                    self.start(host: host, interval: interval, applicationID: id, socket: socket, automatic: automatic)
                } else if self.browseAfterStop {
                    self.browseAfterStop = false
                    self.browsing = true
                    self.discoverForSetup(force: true)
                }
            }
        }
        do {
            try process.run()
            worker = process
            output = pipe
            running = true
            autoPayloadActive = automaticPayload && bundledPayload != nil
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            cleanupPriority()
            browsing = true
            self.error = error.localizedDescription
        }
    }

    private func refreshSavedConsoles() {
        savedConsoles = automaticConnection.savedHosts
        autoConnectEnabled = automaticConnection.enabled
    }

    func startup() {
        guard !startupDone else { return }
        startupDone = true
        automaticConnection.migrateLegacy()
        refreshSavedConsoles()
        browsing = !autoConnectEnabled
        if autoConnectEnabled { startAutomatic() }
        else { discoverForSetup() }
        discoveryTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.discoverForSetup() }
        }
    }

    func startAutomatic() {
        guard autoConnectEnabled, let host = savedConsoles.first else { return }
        let defaults = UserDefaults.standard
        start(host: host, interval: defaults.object(forKey: "interval") as? Int ?? 5,
              applicationID: defaults.string(forKey: "applicationID") ?? "1576723980004491444",
              socket: defaults.string(forKey: "discordSocket") ?? "", automatic: true)
    }

    func setAutomaticConnection(_ enabled: Bool) {
        guard !busy, !stopping else { return }
        if enabled {
            guard !savedConsoles.isEmpty,
                  Bundle.main.url(forResource: "PlaySync", withExtension: "elf") != nil else { return }
        }
        automaticConnection.setEnabled(enabled)
        refreshSavedConsoles()
        if running, let settings {
            if enabled && !automaticSession {
                // A connected manual session is not preempted by a newly
                // enabled policy; apply the policy when that session is lost.
                if presence?.console == true { return }
                stop()
                pendingRestart = (savedConsoles[0], settings.1, settings.2, settings.3, true)
            } else if !enabled && automaticSession {
                let connectedHost = presence?.console == true ? activeHost : nil
                stop()
                if let connectedHost {
                    UserDefaults.standard.set(connectedHost, forKey: "host")
                    pendingRestart = (connectedHost, settings.1, settings.2, settings.3, false)
                }
            }
        } else if enabled {
            startAutomatic()
        } else {
            shouldRetry = false
        }
    }

    private func cleanupPriority() {
        if let folder = priorityDirectory { try? FileManager.default.removeItem(at: folder) }
        priorityDirectory = nil
    }

    func preferConsole(_ host: String) {
        guard savedConsoles.contains(host), !stopping, !busy else { return }
        let order = [host] + savedConsoles.filter { $0 != host }
        if let folder = priorityDirectory {
            do {
                try JSONEncoder().encode(order).write(to: folder.appendingPathComponent("priority.json"), options: .atomic)
            } catch {
                self.error = L10n.text("Could not save console priority.")
                return
            }
        }
        automaticConnection.prefer(host)
        refreshSavedConsoles()
    }

    private func cancelDiscovery() {
        if let process = discoveryProcess, process.isRunning { process.terminate() }
        discoveryProcess = nil
        discoveryRunning = false
        devices = []
    }

    func cancelConnection() {
        browseAfterStop = true
        stop()
        if !running {
            browseAfterStop = false
            browsing = true
            discoverForSetup(force: true)
        }
    }

    func removeConsole(_ host: String) {
        guard !running, !stopping, !busy else { return }
        automaticConnection.remove(host)
        refreshSavedConsoles()
    }

    func discoverForSetup(force: Bool = false) {
        guard !running, !stopping, !busy, !discoveryRunning,
              force || browsing,
              let executable = Bundle.main.url(forAuxiliaryExecutable: "presence-worker") else { return }
        let process = Process()
        let pipe = Pipe()
        discoveryRunning = true
        discoveryProcess = process
        process.executableURL = executable
        process.arguments = ["discover"]
        if let configured = UserDefaults.standard.string(forKey: "host"),
           AutomaticConnection.privateAddress(configured) {
            process.arguments! += [configured]
        }
        process.standardOutput = pipe
        process.terminationHandler = { [weak self] process in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async {
                guard let self, self.discoveryProcess === process else { return }
                self.discoveryProcess = nil
                self.discoveryRunning = false
                guard !self.running else { return }
                self.discoveryCheckedAt = Date()
                if let found = try? JSONDecoder().decode([ConsoleDevice].self, from: data) {
                    self.devices = found
                    self.discoveryFailed = false
                    self.note = nil
                } else {
                    self.devices = []
                    self.discoveryFailed = true
                    self.note = L10n.text("Discovery failed.")
                }
            }
        }
        do { try process.run() }
        catch {
            discoveryRunning = false
            discoveryProcess = nil
            discoveryFailed = true
            discoveryCheckedAt = Date()
            note = L10n.text("Discovery failed.")
        }
    }

    func scan() {
        browsing = true
        discoverForSetup(force: true)
    }

    func setupConsole(host: String) {
        guard !running, !stopping, !busy else { return }
        guard AutomaticConnection.privateAddress(host) else {
            error = L10n.text("Enter a valid private IPv4 address.")
            return
        }
        let defaults = UserDefaults.standard
        defaults.set(host, forKey: "host")
        start(host: host, interval: defaults.object(forKey: "interval") as? Int ?? 5,
              applicationID: defaults.string(forKey: "applicationID") ?? "1576723980004491444",
              socket: defaults.string(forKey: "discordSocket") ?? "", setup: true)
    }

    private func consume(_ data: Data) {
        pending.append(data)
        while let end = pending.firstIndex(of: 10) {
            let line = Data(pending[..<end])
            pending.removeSubrange(...end)
            if let value = try? JSONDecoder().decode(Presence.self, from: line) {
                presence = value
                if automaticSession { activeHost = value.activeHost }
                else if setupSession { activeHost = value.activeHost ?? settings?.0 }
                if !automaticSession, value.console, let host = settings?.0,
                          !savedConsoles.contains(host) {
                    if automaticConnection.recordSuccess(for: host) {
                        refreshSavedConsoles()
                    }
                }
                // A manual session selected explicitly stays active until
                // connection loss, even if Auto Connect is enabled meanwhile.
                if !automaticSession, autoConnectEnabled,
                   let settings, savedConsoles.contains(settings.0),
                   value.console == false, wasConnectedManually {
                    wasConnectedManually = false
                    stop()
                    pendingRestart = (savedConsoles[0], settings.1, settings.2, settings.3, true)
                    return
                }
                if !automaticSession && value.console { wasConnectedManually = true }
                lastUpdate = Date()
                error = nil
            }
        }
        if pending.count > 1_048_576 { pending.removeAll() }
    }

    func stop() {
        pendingRestart = nil
        shouldRetry = false
        guard let worker, !stopping else { return }
        stopping = true
        presence = nil
        worker.terminate()
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            guard let self, self.generation == token, self.stopping,
                  let process = self.worker, process.isRunning else { return }
            kill(process.processIdentifier, SIGKILL)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?
    let session = Session()
    let updates = UpdateChecker()
    let loginItem = LoginItem()
    var waitingToQuit = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        session.startup()
        if UserDefaults.standard.bool(forKey: "automaticUpdateChecks") {
            Task { await updates.check() }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard session.running else { session.stop(); return .terminateNow }
        waitingToQuit = true
        session.stop()
        return .terminateLater
    }
}

@main
struct PlaySync: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("PlaySync", id: "main") {
            CompactView(session: delegate.session, updates: delegate.updates)
                .padding(16)
                .frame(width: 364)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window(L10n.text("Settings"), id: "settings") {
            ScrollView {
                PreferencesView(session: delegate.session, updates: delegate.updates, loginItem: delegate.loginItem)
                    .frame(maxWidth: 430)
                    .padding(18)
                    .frame(maxWidth: .infinity)
            }
            .frame(minWidth: 400, minHeight: 300)
        }
        .defaultSize(width: 466, height: 520)
        .windowResizability(.contentMinSize)
        .keyboardShortcut(",", modifiers: .command)

        MenuBarExtra {
            MenuContent(session: delegate.session, updates: delegate.updates)
        } label: {
            MenuLabel(session: delegate.session)
        }
    }
}

struct MenuLabel: View {
    @ObservedObject var session: Session
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: session.presence?.titleID == nil ? "gamecontroller" : "gamecontroller.fill")
            Text("PlaySync").font(.system(size: 11, weight: .semibold, design: .rounded))
        }
    }
}

struct MenuContent: View {
    @ObservedObject var session: Session
    @ObservedObject var updates: UpdateChecker
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Text(session.presence?.title ?? (session.running ? L10n.text("Waiting for game") : L10n.text("Not connected")))
        Button(L10n.text("Open PlaySync")) {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }
        Button(L10n.text("Settings")) {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "settings")
        }
        if session.running {
            Button(L10n.text(session.presence?.console == true ? "Disconnect" : "Cancel")) { session.cancelConnection() }.disabled(session.stopping)
        }
        Divider()
        Button(updates.checking ? L10n.text("Checking for Updates…") : L10n.text("Check for Updates…")) {
            Task { await updates.check() }
        }.disabled(updates.checking)
        if let release = updates.available {
            Button(updates.downloading ? L10n.text("Downloading…") : L10n.format("Download %@", release.tag_name)) {
                Task { await updates.download() }
            }.disabled(updates.downloading)
        }
        if let message = updates.message { Text(message) }
        if updates.downloaded != nil {
            Button(L10n.text("Open verified installer")) { updates.openInstaller() }
            Button(L10n.text("Show verified installer in Finder")) { updates.openDownloaded() }
        }
        Button(L10n.text("Quit PlaySync")) { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

struct CompactView: View {
    @ObservedObject var session: Session
    @ObservedObject var updates: UpdateChecker
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(L10n.text("NOW PLAYING"))
                    .font(.caption2.weight(.semibold))
                    .tracking(1)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    openWindow(id: "settings")
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.borderless)
                .help(L10n.text("Settings"))
                .accessibilityLabel(L10n.text("Settings"))
            }

            HStack(spacing: 12) {
                GameArtwork(url: session.presence?.imageURL, size: 72)
                VStack(alignment: .leading, spacing: 5) {
                    Text(session.presence?.title ?? L10n.text(session.presence?.console == true ? "No game running" : "Ready to play"))
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let start = session.presence?.startedAt {
                        Label {
                            Text(Date(timeIntervalSince1970: start), style: .timer)
                                .monospacedDigit()
                        } icon: {
                            Image(systemName: "clock")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    } else {
                        Text(L10n.text("PlayStation activity for Discord"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if let id = session.presence?.titleID {
                        Text(id).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 13)
                    .fill(LinearGradient(colors: [.indigo.opacity(0.16), .cyan.opacity(0.04)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.07)) }

            HStack(spacing: 8) {
                connection("PlayStation", icon: "gamecontroller", connected: session.presence?.console == true)
                connection("Discord", icon: "bubble.left.and.bubble.right", connected: session.presence?.discord == true)
            }

            ConnectionStatusView(session: session)
            if let error = session.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red)
                    .lineLimit(2).help(error)
            }
            if let release = updates.available {
                Button {
                    openWindow(id: "settings")
                } label: {
                    Label(L10n.format("Update available: %@", release.tag_name), systemImage: "arrow.down.circle")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }
            Divider()
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.format("Version %@", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button(L10n.text(session.savedConsoles.isEmpty ? "Set up PS5…" : "Connection settings…")) {
                    openWindow(id: "settings")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                if session.selectedConnectionPending {
                    Button(L10n.text("Cancel")) { session.cancelConnection() }
                        .disabled(session.stopping)
                }
            }
        }
    }

    private func connection(_ name: String, icon: String, connected: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.caption.weight(.medium))
                HStack(spacing: 4) {
                    Circle().fill(connected ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 6, height: 6)
                    Text(L10n.text(connected ? "Connected" : name == "PlayStation" ? session.consoleTileStatus : "Offline"))
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
    }
}

struct ConnectionStatusView: View {
    @ObservedObject var session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if session.running && session.presence?.console != true &&
                    session.presence?.connectionPhase != "paused" || session.discoveryRunning || session.stopping {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: session.presence?.console == true ? "checkmark.circle.fill" :
                          session.presence?.connectionPhase == "paused" ? "exclamationmark.triangle.fill" : "info.circle")
                        .foregroundStyle(session.presence?.console == true ? Color.green : Color.secondary)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.phaseTitle).font(.caption.weight(.semibold))
                    Text(session.modeTitle).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            if let detail = session.phaseDetail {
                Text(detail).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if session.presence?.connectionPhase == "paused", let message = session.presence?.autoPayloadNote {
                Text(L10n.text(message)).font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let checked = session.checkedAt {
                HStack(spacing: 4) {
                    Text(L10n.text("Last check")).foregroundStyle(.secondary)
                    Text(checked, format: .dateTime.hour().minute().second()).monospacedDigit()
                }.font(.caption2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct PreferencesView: View {
    @ObservedObject var session: Session
    @ObservedObject var updates: UpdateChecker
    @ObservedObject var loginItem: LoginItem
    @AppStorage("automaticUpdateChecks") private var automaticUpdateChecks = false
    @AppStorage("host") private var host = ""
    @AppStorage("interval") private var interval = 5
    @AppStorage("applicationID") private var applicationID = "1576723980004491444"
    @AppStorage("discordSocket") private var socket = ""
    @State private var confirmLoad = false
    @State private var confirmAutoLoad = false

    private var configuredHost: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    @State private var removeHost: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("CONSOLE")
                if !session.running {
                Text(L10n.text("Console IP address")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField("192.168.1.50", text: $host)
                        .textFieldStyle(.roundedBorder)
                        .disabled(session.running)
                    Button(L10n.text("Find PS5")) { session.scan() }
                        .disabled(session.running || session.busy)
                }
                if !session.devices.isEmpty && !session.running {
                    ForEach(session.devices) { device in
                        Button { host = device.host } label: {
                            HStack {
                                Image(systemName: "gamecontroller")
                                Text(device.name)
                                Spacer()
                                Text(device.host + " · " + device.firmware + (device.available == false ? " · " + L10n.text("Standby") : "")).foregroundStyle(.secondary)
                            }.font(.callout)
                        }.buttonStyle(.plain)
                    }
                }
                if session.discoveryRunning {
                    HStack { ProgressView().controlSize(.small); Text(L10n.text("Searching for PS5…")).font(.caption) }
                }
                if !session.running {
                    Button(L10n.text("Connect to selected PS5…")) { confirmLoad = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(!AutomaticConnection.privateAddress(configuredHost) || session.busy || session.stopping)
                    Text(L10n.text("Connect once. PlaySync waits for the loader and saves the console after a successful connection."))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                } else if let selected = session.activeHost {
                    Label(L10n.text("Selected PS5") + ": " + selected, systemImage: "gamecontroller")
                        .font(.callout)
                }
                Divider()
                sectionTitle("SAVED CONSOLES")
                if session.savedConsoles.isEmpty {
                    Text(L10n.text("Connect successfully once to save your PS5."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(session.savedConsoles.enumerated()), id: \.element) { index, saved in
                    HStack(spacing: 8) {
                        Image(systemName: "gamecontroller")
                            .foregroundStyle(.secondary)
                        Button { host = saved } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(saved).font(.callout.monospaced())
                                Text(index == 0 ? L10n.text("Preferred console") : L10n.format("Priority %d", index + 1))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(session.running || session.stopping || session.busy)
                        Spacer()
                        if session.activeHost == saved && session.presence?.console == true {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                .accessibilityLabel(L10n.text("Connected"))
                        }
                        Button { session.preferConsole(saved) } label: {
                            Image(systemName: index == 0 ? "star.fill" : "star")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(index == 0 ? Color.yellow : Color.secondary)
                        .accessibilityLabel(L10n.text(index == 0 ? "Preferred console" : "Make preferred") + ": " + saved)
                        .help(L10n.text(index == 0 ? "Preferred console" : "Make preferred"))
                        .disabled(session.stopping || session.busy)
                        Button { removeHost = saved } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help(L10n.text("Forget console"))
                        .disabled(session.running || session.stopping || session.busy)
                    }
                }
                if session.running && !session.savedConsoles.isEmpty {
                    Text(L10n.text("Priority changes apply to the next connection. Disconnect to remove a console."))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Toggle("Auto Connect", isOn: Binding(
                    get: { session.autoConnectEnabled },
                    set: { enabled in
                        if enabled { confirmAutoLoad = true }
                        else { session.setAutomaticConnection(false) }
                    }
                ))
                .disabled(session.savedConsoles.isEmpty || session.stopping || session.busy || Bundle.main.url(forResource: "PlaySync", withExtension: "elf") == nil)
                Text(L10n.text("Connects to one saved PS5 at a time, in priority order. Waits for the compatible ELF loader and loads the payload if needed."))
                    .font(.caption2).foregroundStyle(.secondary)
                ConnectionStatusView(session: session)
                if !session.running && session.discoveryCheckedAt != nil && session.devices.isEmpty && session.savedConsoles.isEmpty {
                    Text(L10n.text("Allow PlaySync under System Settings → Privacy & Security → Local Network if discovery does not work."))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if session.running {
                    Button(L10n.text(session.presence?.console == true ? "Disconnect" : "Cancel")) { session.cancelConnection() }
                        .disabled(session.stopping || session.busy)
                } else if session.autoConnectEnabled {
                    Button(L10n.text("Resume Auto Connect")) { session.startAutomatic() }
                        .disabled(session.busy || session.stopping)
                }
            }.padding(14)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("PREFERENCES")
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(L10n.text("Open at Login"), isOn: Binding(
                        get: { loginItem.status == .enabled || loginItem.status == .requiresApproval },
                        set: { loginItem.setEnabled($0) }
                    ))
                    if loginItem.status == .requiresApproval {
                        Button(L10n.text("Approve in System Settings…")) { loginItem.openSettings() }
                    }
                    if let message = loginItem.message {
                        Text(message).font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle(L10n.text("Automatically check for updates"), isOn: $automaticUpdateChecks)
                    Button(updates.checking ? L10n.text("Checking for Updates…") : L10n.text("Check for Updates…")) {
                        Task { await updates.check() }
                    }.disabled(updates.checking || updates.downloading)
                    DisclosureGroup(L10n.text("Advanced")) {
                        VStack(alignment: .leading, spacing: 8) {
                            Stepper(L10n.format("Refresh every %d seconds", interval), value: $interval, in: 2...30)
                            TextField(L10n.text("Discord application ID"), text: $applicationID)
                            TextField(L10n.text("Custom IPC socket (optional)"), text: $socket)
                        }.padding(.top, 6).disabled(session.running)
                    }
                }
            }
            .padding(14)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

            if let release = updates.available {
                Button(updates.downloading ? L10n.text("Downloading…") : L10n.format("Download %@", release.tag_name)) {
                    Task { await updates.download() }
                }.disabled(updates.downloading)
            }
            if let message = updates.message { Text(message).font(.caption).foregroundStyle(.secondary) }
            if updates.downloaded != nil {
                VStack(alignment: .leading, spacing: 8) {
                    Button(L10n.text("Open verified installer")) { updates.openInstaller() }
                    Button(L10n.text("Show verified installer in Finder")) { updates.openDownloaded() }
                }
            }
            if let note = session.note { Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary) }
            if let error = session.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
            }
        }
        .onAppear { loginItem.refresh() }
        .alert(L10n.text("Enable automatic connection?"), isPresented: $confirmAutoLoad) {
            Button(L10n.text("Enable")) {
                session.setAutomaticConnection(true)
            }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("PlaySync will search only your saved PS5 addresses and may load its bundled payload when a compatible ELF loader is ready. Only enable this for your own consoles on a trusted local network. Firmware 11.40 is hardware-tested; other versions are experimental. Incompatible payloads may crash the console."))
        }
        .confirmationDialog(L10n.text("Forget saved console?"), isPresented: Binding(
            get: { removeHost != nil },
            set: { if !$0 { removeHost = nil } }
        ), titleVisibility: .visible) {
            Button(L10n.text("Forget console"), role: .destructive) {
                if let saved = removeHost { session.removeConsole(saved) }
                removeHost = nil
            }
            Button(L10n.text("Cancel"), role: .cancel) { removeHost = nil }
        } message: {
            Text(removeHost ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loginItem.refresh() }
        .confirmationDialog(L10n.text("Connect to this PS5?"), isPresented: $confirmLoad, titleVisibility: .visible) {
            Button(L10n.text("Connect")) { session.setupConsole(host: configuredHost) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("PlaySync will wait for this PS5 and load its bundled payload once the compatible ELF loader is ready, if needed. Only connect to your own console. Incompatible payloads may crash the console."))
        }
    }

    private func sectionTitle(_ key: String) -> some View {
        Text(L10n.text(key))
            .font(.caption2.weight(.semibold))
            .tracking(1.1)
            .foregroundStyle(.secondary)
    }

}
