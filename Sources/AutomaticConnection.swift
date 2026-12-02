// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A configured address is not proof of a successful PlaySync connection.
/// Automatic payload loading is separately authorized for that address.
struct AutomaticConnection {
    let defaults: UserDefaults

    static let authorizedKey = "automaticConnectionHost"
    static let verifiedKey = "verifiedConsoleHost"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func privateAddress(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber }
            && ($0.count == 1 || $0.first != "0")
        }) else { return false }
        let bytes = parts.compactMap { UInt8($0) }
        guard bytes.count == 4 else { return false }
        return bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
            || (bytes[0] == 192 && bytes[1] == 168)
    }

    static let savedKey = "savedConsoleHosts"
    static let autoConnectKey = "savedConsoleAutoConnect"

    var savedHosts: [String] {
        let values = defaults.stringArray(forKey: Self.savedKey) ?? []
        var result: [String] = []
        for value in values where Self.privateAddress(value) && !result.contains(value) {
            if result.count < 16 { result.append(value) }
        }
        return result
    }

    var enabled: Bool {
        !savedHosts.isEmpty && defaults.bool(forKey: Self.autoConnectKey)
    }

    func setEnabled(_ enabled: Bool) {
        defaults.set(enabled && !savedHosts.isEmpty, forKey: Self.autoConnectKey)
    }

    @discardableResult
    func recordSuccess(for host: String) -> Bool {
        guard Self.privateAddress(host),
              defaults.string(forKey: "host")?.trimmingCharacters(in: .whitespacesAndNewlines) == host else { return false }
        let hosts = savedHosts
        if hosts.contains(host) { return true }
        guard hosts.count < 16 else { return false }
        defaults.set(hosts + [host], forKey: Self.savedKey)
        return true
    }

    func prefer(_ host: String) {
        let hosts = savedHosts
        guard hosts.contains(host) else { return }
        defaults.set([host] + hosts.filter { $0 != host }, forKey: Self.savedKey)
    }

    func remove(_ host: String) {
        let hosts = savedHosts.filter { $0 != host }
        defaults.set(hosts, forKey: Self.savedKey)
        if hosts.isEmpty { setEnabled(false) }
        if defaults.string(forKey: "host") == host {
            defaults.set(hosts.first ?? "", forKey: "host")
        }
    }

    /// Migrate only a previously successful connection, not a typed IP.
    /// Preserve automatic loading only if it was explicitly authorized.
    func migrateLegacy() {
        guard !defaults.bool(forKey: "savedConsoleMigrationDone") else { return }
        defaults.set(true, forKey: "savedConsoleMigrationDone")
        if let verified = defaults.string(forKey: Self.verifiedKey),
           Self.privateAddress(verified), savedHosts.isEmpty {
            defaults.set([verified], forKey: Self.savedKey)
            if defaults.string(forKey: Self.authorizedKey) == verified {
                setEnabled(true)
            }
        }
    }
}
