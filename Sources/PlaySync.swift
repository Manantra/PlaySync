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
            error = "Enter a valid IPv4 address."
            return
        }
        guard !applicationID.isEmpty, applicationID.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            error = "Enter a numeric Discord application ID."
            return
        }
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "presence-worker") else {
            error = "The presence worker is missing. Build the app with scripts/build.sh."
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
                    self.error = "Connection worker exited (\(process.terminationStatus)). Retrying…"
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
        guard defaults.object(forKey: "autoConnect") as? Bool ?? true else { return }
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
                self.note = found.isEmpty ? "No PS5 found. Enter its IP address manually." : nil
                if found.count == 1, let device = found.first {
                    UserDefaults.standard.set(device.host, forKey: "host")
                    if connect && !self.running { self.startSaved(host: device.host) }
                }
            } else {
                self.error = "Discovery failed."
            }
        }
    }

    func loadPayload(host: String) {
        let url: URL
        if let bundled = Bundle.main.url(forResource: "PlaySync", withExtension: "elf") {
            url = bundled
        } else {
            let picker = NSOpenPanel()
            picker.title = "Choose the PlaySync PS5 payload"
            picker.canChooseFiles = true
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = false
            guard picker.runModal() == .OK, let selected = picker.url else { return }
            guard selected.pathExtension.lowercased() == "elf" else {
                error = "Choose the PlaySync ELF payload."
                return
            }
            url = selected
        }
        runTool(["deploy", host, url.path]) { data in
            guard let result = try? JSONDecoder().decode(ToolReply.self, from: data) else {
                self.error = "Payload loader returned an invalid response."
                return
            }
            self.error = result.error
            self.note = result.message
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
            ContentView(session: delegate.session, updates: delegate.updates, loginItem: delegate.loginItem)
                .frame(width: 420)
                .padding(24)
        }
        .windowResizability(.contentSize)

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
        Text(session.presence?.title ?? (session.running ? "Waiting for game" : "Not connected"))
        Button("Open PlaySync") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "main")
        }
        if session.running {
            Button("Disconnect") { session.stop() }.disabled(session.stopping)
        }
        Divider()
        Button(updates.checking ? "Checking for Updates…" : "Check for Updates…") {
            Task { await updates.check() }
        }.disabled(updates.checking)
        if let release = updates.available {
            Button(updates.downloading ? "Downloading…" : "Download " + release.tag_name) {
                Task { await updates.download() }
            }.disabled(updates.downloading)
        }
        if let message = updates.message { Text(message) }
        if updates.downloaded != nil { Button("Show verified installer in Finder") { updates.openDownloaded() } }
        Button("Quit PlaySync") { NSApp.terminate(nil) }.keyboardShortcut("q")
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
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                artwork
                VStack(alignment: .leading, spacing: 5) {
                    Text(session.presence?.title ?? "PlaySync")
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                    if let id = session.presence?.titleID {
                        Text(id).font(.caption.monospaced()).foregroundStyle(.secondary)
                    } else {
                        Text("PlayStation activity for Discord").foregroundStyle(.secondary)
                    }
                    if let start = session.presence?.startedAt {
                        Text(Date(timeIntervalSince1970: start), style: .timer)
                            .font(.system(.body, design: .monospaced))
                    }
                }
                Spacer(minLength: 0)
            }
            Divider()
            HStack(spacing: 20) {
                status("PlayStation", connected: session.presence?.console == true)
                status("Discord", connected: session.presence?.discord == true)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Console IP address").font(.subheadline.weight(.medium))
                HStack {
                    TextField("192.168.1.50", text: $host)
                        .textFieldStyle(.roundedBorder)
                        .disabled(session.running)
                    Button("Find PS5") { session.scan() }.disabled(session.running || session.busy)
                }
                if !session.devices.isEmpty && !session.running {
                    ForEach(session.devices) { device in
                        Button { host = device.host } label: {
                            HStack {
                                Text(device.name)
                                Spacer()
                                Text(device.host + " · " + device.firmware).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack {
                    Button("Load Payload…") { confirmLoad = true }
                        .disabled(host.isEmpty || session.busy || session.presence?.console == true)
                    if session.busy { ProgressView().controlSize(.small) }
                }
                Toggle("Connect automatically on launch", isOn: $autoConnect)
                Toggle("Open at Login", isOn: Binding(
                    get: { loginItem.status == .enabled || loginItem.status == .requiresApproval },
                    set: { loginItem.setEnabled($0) }
                ))
                if loginItem.status == .requiresApproval {
                    Button("Approve in System Settings…") { loginItem.openSettings() }
                }
                if let message = loginItem.message {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Automatically check for updates", isOn: $automaticUpdateChecks)
                if let release = updates.available {
                    Button(updates.downloading ? "Downloading…" : "Download " + release.tag_name) {
                Task { await updates.download() }
            }.disabled(updates.downloading)
                }
                if let message = updates.message { Text(message).font(.caption).foregroundStyle(.secondary) }
                if updates.downloaded != nil { Button("Show verified installer in Finder") { updates.openDownloaded() } }
                DisclosureGroup("Advanced", isExpanded: $advanced) {
                    VStack(alignment: .leading, spacing: 10) {
                        Stepper("Refresh every \(interval) seconds", value: $interval, in: 2...30)
                        TextField("Discord application ID", text: $applicationID)
                        TextField("Custom IPC socket (optional)", text: $socket)
                    }
                    .padding(.top, 8)
                    .disabled(session.running)
                }
            }
            if let note = session.note { Text(note).font(.callout).foregroundStyle(.secondary) }
            if let error = session.error {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Text(session.stopping ? "Disconnecting…" :
                     session.running ? (session.presence == nil ? "Connecting…" : "Monitoring") : "Disconnected")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(session.running ? "Disconnect" : "Connect") {
                    if session.running { session.stop() }
                    else {
                        session.start(host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                                      interval: interval, applicationID: applicationID, socket: socket)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(session.stopping)
            }
        }
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in loginItem.refresh() }
        .confirmationDialog("Load the payload onto your PS5?", isPresented: $confirmLoad, titleVisibility: .visible) {
            Button("Load Payload") { session.loadPayload(host: host.trimmingCharacters(in: .whitespacesAndNewlines)) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only load it on your own jailbroken console. Firmware compatibility is not guaranteed. An incompatible payload may crash the console.")
        }
    }

    private var artwork: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(.quaternary)
            Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit().padding(4)
            if let url = session.presence?.imageURL, url.scheme == "https" {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: { Color.clear }
            }
        }
        .frame(width: 78, height: 78)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func status(_ name: String, connected: Bool) -> some View {
        HStack(spacing: 6) {
            Circle().fill(connected ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 8, height: 8)
            Text(name).font(.callout)
            Text(connected ? "Connected" : "Offline")
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
