// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

struct ConsoleDevice: Decodable, Identifiable {
    let host: String
    let name: String
    let firmware: String
    var id: String { host }
}

struct ToolReply: Decodable {
    let message: String?
    let error: String?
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
    var automaticLoadingArmed: Bool { automaticSession && running }
    private var startupDone = false
    private var shouldRetry = false
    private var settings: (String, Int, String, String)?
    private var pendingRestart: (String, Int, String, String, Bool)?
    private let automaticConnection = AutomaticConnection()
    private var suppressAutomaticLoading = false
    private var automaticSession = false
    private var wasConnectedManually = false
    private var worker: Process?
    private var output: Pipe?
    private var pending = Data()
    private var generation = UUID()

    func start(host: String, interval: Int, applicationID: String, socket: String, recovering: Bool = false, automatic: Bool = false) {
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
        shouldRetry = true
        automaticSession = automatic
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
        let automaticPayload = automatic && !suppressAutomaticLoading
        let bundledPayload = Bundle.main.url(forResource: "PlaySync", withExtension: "elf")
        if automatic {
            for saved in savedConsoles {
                process.arguments! += ["--saved-console", saved]
            }
        }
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
                            self.start(host: host, interval: interval, applicationID: id, socket: socket, recovering: true, automatic: self.automaticSession)
                        }
                    }
                }
                self.stopping = false
                if AppDelegate.shared?.waitingToQuit == true {
                    NSApp.reply(toApplicationShouldTerminate: true)
                } else if let (host, interval, id, socket, automatic) = restart {
                    self.start(host: host, interval: interval, applicationID: id, socket: socket, automatic: automatic)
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
        if autoConnectEnabled { startAutomatic() }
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

    func preferConsole(_ host: String) {
        guard !running, !stopping, !busy else { return }
        automaticConnection.prefer(host)
        refreshSavedConsoles()
    }

    func removeConsole(_ host: String) {
        guard !running, !stopping, !busy else { return }
        automaticConnection.remove(host)
        refreshSavedConsoles()
    }

    func startSaved(host: String) {
        let defaults = UserDefaults.standard
        start(host: host, interval: defaults.object(forKey: "interval") as? Int ?? 5,
              applicationID: defaults.string(forKey: "applicationID") ?? "1576723980004491444",
              socket: defaults.string(forKey: "discordSocket") ?? "")
    }

    func scan(connect: Bool = false) {
        runTool(["discover"]) { data in
            if let found = try? JSONDecoder().decode([ConsoleDevice].self, from: data) {
                self.devices = found
                self.note = found.isEmpty ? L10n.text("No PS5 found. Enter its IP address manually.") : nil
                if found.count == 1, let device = found.first {
                    UserDefaults.standard.set(device.host, forKey: "host")
                    if connect && !self.running { self.startSaved(host: device.host) }
                }
            } else {
                self.error = L10n.text("Discovery failed.")
            }
        }
    }

    func loadPayload(host: String) {
        guard !automaticLoadingArmed, !busy else { return }
        let url: URL
        if let bundled = Bundle.main.url(forResource: "PlaySync", withExtension: "elf") {
            url = bundled
        } else {
            let picker = NSOpenPanel()
            picker.title = L10n.text("Choose the PlaySync PS5 payload")
            picker.canChooseFiles = true
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = false
            guard picker.runModal() == .OK, let selected = picker.url else { return }
            guard selected.pathExtension.lowercased() == "elf" else {
                error = L10n.text("Choose the PlaySync ELF payload.")
                return
            }
            url = selected
        }
        runTool(["deploy", host, url.path]) { data in
            guard let result = try? JSONDecoder().decode(ToolReply.self, from: data) else {
                self.error = L10n.text("Payload loader returned an invalid response.")
                return
            }
            self.error = result.error.map { L10n.text($0) }
            self.note = result.message.map { L10n.text($0) }
            if result.error == nil && !self.running { self.startSaved(host: host) }
        }
    }

    private func runTool(_ args: [String], completion: @escaping (Data) -> Void) {
        guard !busy, let executable = Bundle.main.url(forAuxiliaryExecutable: "presence-worker") else { return }
        busy = true
        error = nil
        note = nil
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = args
        process.standardOutput = pipe
        process.terminationHandler = { [weak self] _ in
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            DispatchQueue.main.async {
                self?.busy = false
                completion(data)
            }
        }
        do { try process.run() }
        catch {
            busy = false
            self.error = error.localizedDescription
        }
    }

    private func consume(_ data: Data) {
        pending.append(data)
        while let end = pending.firstIndex(of: 10) {
            let line = Data(pending[..<end])
            pending.removeSubrange(...end)
            if let value = try? JSONDecoder().decode(Presence.self, from: line) {
                presence = value
                if automaticSession {
                    activeHost = value.activeHost
                } else if value.console, let host = settings?.0,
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
            Button(L10n.text("Disconnect")) { session.stop() }.disabled(session.stopping)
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
    @AppStorage("host") private var host = ""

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

            if let host = session.activeHost, session.presence?.console == true {
                Text(host).font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
            if let message = session.presence?.autoPayloadNote, session.presence?.console != true {
                Text(L10n.text(message))
                    .font(.caption2).foregroundStyle(.secondary)
                    .lineLimit(2).help(L10n.text(message))
            }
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
                    Text(session.stopping ? L10n.text("Disconnecting…") :
                         session.running ? (session.presence == nil ? L10n.text("Connecting…") : L10n.text("Monitoring")) : L10n.text("Disconnected"))
                        .font(.caption.weight(.medium))
                    Text(L10n.format("Version %@", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button(session.running ? L10n.text("Disconnect") : L10n.text("Connect")) {
                    if session.running { session.stop() }
                    else if session.autoConnectEnabled { session.startAutomatic() }
                    else if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        openWindow(id: "settings")
                    } else {
                        session.startSaved(host: host.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)
                .disabled(session.stopping || session.busy)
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
                    Text(L10n.text(connected ? "Connected" : "Offline"))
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
                                Text(device.host + " · " + device.firmware).foregroundStyle(.secondary)
                            }.font(.callout)
                        }.buttonStyle(.plain)
                    }
                }
                HStack {
                    Button(L10n.text("Load Payload…")) { confirmLoad = true }
                        .disabled(host.isEmpty || session.busy || session.automaticLoadingArmed || session.presence?.console == true)
                    if session.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Text(L10n.text(Bundle.main.url(forResource: "PlaySync", withExtension: "elf") != nil ? "Bundled payload" : "Choose payload file"))
                        .font(.caption).foregroundStyle(.secondary)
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
                        .help(L10n.text("Make preferred"))
                        .disabled(index == 0 || session.running || session.stopping || session.busy)
                        Button { removeHost = saved } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .help(L10n.text("Forget console"))
                        .disabled(session.running || session.stopping || session.busy)
                    }
                }
                if session.running && !session.savedConsoles.isEmpty {
                    Text(L10n.text("Disconnect to manage saved consoles."))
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
                if let message = session.presence?.autoPayloadNote {
                    Text(L10n.text(message)).font(.caption).foregroundStyle(.secondary)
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

            if let last = session.lastUpdate, session.running {
                HStack {
                    Text(L10n.text("Last response"))
                    Spacer()
                    Text(last, style: .time).monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary)
            }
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
            HStack {
                Text(session.stopping ? L10n.text("Disconnecting…") :
                     session.running ? (session.presence == nil ? L10n.text("Connecting…") : L10n.text("Monitoring")) : L10n.text("Disconnected"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(session.running ? L10n.text("Disconnect") : L10n.text("Connect")) {
                    if session.running { session.stop() }
                    else {
                        session.start(host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                                      interval: interval, applicationID: applicationID, socket: socket)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(session.stopping || session.busy)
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
        .confirmationDialog(L10n.text("Load the payload onto your PS5?"), isPresented: $confirmLoad, titleVisibility: .visible) {
            Button(L10n.text("Load Payload")) { session.loadPayload(host: host.trimmingCharacters(in: .whitespacesAndNewlines)) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("Only load it on your own jailbroken console. Firmware compatibility is not guaranteed. An incompatible payload may crash the console."))
        }
    }

    private func sectionTitle(_ key: String) -> some View {
        Text(L10n.text(key))
            .font(.caption2.weight(.semibold))
            .tracking(1.1)
            .foregroundStyle(.secondary)
    }

}
