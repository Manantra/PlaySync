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
    private var startupDone = false
    private var shouldRetry = false
    private var settings: (String, Int, String, String)?
    private var worker: Process?
    private var output: Pipe?
    private var pending = Data()
    private var generation = UUID()

    func start(host: String, interval: Int, applicationID: String, socket: String) {
        guard worker == nil else { return }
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
        shouldRetry = true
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
                self.presence = nil
                if !self.stopping {
                    self.error = L10n.format("Connection worker exited (%d). Retrying…", process.terminationStatus)
                    if self.shouldRetry {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                            guard let self, self.shouldRetry, self.generation == token,
                                  let (host, interval, id, socket) = self.settings else { return }
                            self.start(host: host, interval: interval, applicationID: id, socket: socket)
                        }
                    }
                }
                self.stopping = false
                if AppDelegate.shared?.waitingToQuit == true {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
        }
        do {
            try process.run()
            worker = process
            output = pipe
            running = true
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            self.error = error.localizedDescription
        }
    }

    func startup() {
        guard !startupDone else { return }
        startupDone = true
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "autoConnect") == nil || defaults.bool(forKey: "autoConnect") else { return }
        let host = defaults.string(forKey: "host") ?? ""
        if !host.isEmpty {
            startSaved(host: host)
        } else {
            scan(connect: true)
        }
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
                lastUpdate = Date()
                error = nil
            }
        }
        if pending.count > 1_048_576 { pending.removeAll() }
    }

    func stop() {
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
            ScrollView {
                ContentView(session: delegate.session, updates: delegate.updates, loginItem: delegate.loginItem)
                    .frame(maxWidth: 480)
                    .padding(22)
                    .frame(maxWidth: .infinity)
            }
            .frame(minWidth: 524, minHeight: 360)
        }
        .defaultSize(width: 524, height: 680)
        .windowResizability(.contentMinSize)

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

struct ContentView: View {
    @ObservedObject var session: Session
    @ObservedObject var updates: UpdateChecker
    @ObservedObject var loginItem: LoginItem
    @AppStorage("automaticUpdateChecks") private var automaticUpdateChecks = false
    @AppStorage("host") private var host = ""
    @AppStorage("interval") private var interval = 5
    @AppStorage("applicationID") private var applicationID = "1576723980004491444"
    @AppStorage("discordSocket") private var socket = ""
    @AppStorage("autoConnect") private var autoConnect = true
    @State private var advanced = false
    @State private var confirmLoad = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("PlaySync").font(.headline)
                Spacer()
                Text(L10n.format("Version %@", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("NOW PLAYING")
                HStack(spacing: 18) {
                    artwork
                    VStack(alignment: .leading, spacing: 6) {
                        Text(session.presence?.title ?? L10n.text(session.presence?.console == true ? "No game running" : "Ready to play"))
                            .font(.title2.weight(.semibold))
                            .lineLimit(2)
                        if let id = session.presence?.titleID {
                            Text(id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        } else {
                            Text(L10n.text("PlayStation activity for Discord")).font(.callout).foregroundStyle(.secondary)
                        }
                        if let start = session.presence?.startedAt {
                            Label {
                                Text(Date(timeIntervalSince1970: start), style: .timer)
                                    .font(.system(.body, design: .monospaced))
                            } icon: {
                                Image(systemName: "clock").foregroundStyle(.secondary)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(LinearGradient(colors: [Color.indigo.opacity(0.19), Color.cyan.opacity(0.06)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.secondary.opacity(0.15)) }

            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("CONNECTIONS")
                HStack(spacing: 10) {
                    status("PlayStation", icon: "gamecontroller", connected: session.presence?.console == true)
                    status("Discord", icon: "bubble.left.and.bubble.right", connected: session.presence?.discord == true)
                }
                if let last = session.lastUpdate, session.running {
                    HStack {
                        Text(L10n.text("Last response"))
                        Spacer()
                        Text(last, style: .time).monospacedDigit()
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }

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
                        .disabled(host.isEmpty || session.busy || session.presence?.console == true)
                    if session.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    Text(L10n.text(Bundle.main.url(forResource: "PlaySync", withExtension: "elf") != nil ? "Bundled payload" : "Choose payload file"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(14)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

            DisclosureGroup(L10n.text("Settings"), isExpanded: $advanced) {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle(L10n.text("Connect automatically on launch"), isOn: $autoConnect)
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
                }.padding(.top, 10)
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
                .disabled(session.stopping)
            }
        }
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loginItem.refresh() }
        .confirmationDialog(L10n.text("Load the payload onto your PS5?"), isPresented: $confirmLoad, titleVisibility: .visible) {
            Button(L10n.text("Load Payload")) { session.loadPayload(host: host.trimmingCharacters(in: .whitespacesAndNewlines)) }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("Only load it on your own jailbroken console. Firmware compatibility is not guaranteed. An incompatible payload may crash the console."))
        }
    }

    private var artwork: some View {
        GameArtwork(url: session.presence?.imageURL)
    }

    private func sectionTitle(_ key: String) -> some View {
        Text(L10n.text(key))
            .font(.caption2.weight(.semibold))
            .tracking(1.1)
            .foregroundStyle(.secondary)
    }

    private func status(_ name: String, icon: String, connected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(.title3).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.callout.weight(.medium))
                HStack(spacing: 5) {
                    Circle().fill(connected ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 7, height: 7)
                    Text(L10n.text(connected ? "Connected" : "Offline"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}
