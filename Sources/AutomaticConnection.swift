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

    func enabled(for host: String) -> Bool {
        Self.privateAddress(host) && defaults.string(forKey: Self.authorizedKey) == host
    }

    func verified(for host: String) -> Bool {
        Self.privateAddress(host) && defaults.string(forKey: Self.verifiedKey) == host
    }

    mutating func setEnabled(_ enabled: Bool, for host: String) {
        if enabled && Self.privateAddress(host) {
            defaults.set(host, forKey: Self.authorizedKey)
        } else {
            defaults.removeObject(forKey: Self.authorizedKey)
        }
    }

    func recordSuccess(for host: String) {
        guard Self.privateAddress(host),
              defaults.string(forKey: "host")?.trimmingCharacters(in: .whitespacesAndNewlines) == host else { return }
        defaults.set(host, forKey: Self.verifiedKey)
    }

    func invalidateIfChanged(to host: String) {
        for key in [Self.authorizedKey, Self.verifiedKey] {
            if let previous = defaults.string(forKey: key), previous != host {
                defaults.removeObject(forKey: key)
            }
        }
    }

    /// Preserve previous explicit permission, never silently turn legacy
    /// read-only connection monitoring into permission to send an ELF.
    func migrateLegacy(for host: String) {
        guard !defaults.bool(forKey: "automaticConnectionMigrated") else { return }
        defaults.set(true, forKey: "automaticConnectionMigrated")
        let oldConnect = defaults.object(forKey: "autoConnect") == nil || defaults.bool(forKey: "autoConnect")
        if oldConnect, Self.privateAddress(host),
           defaults.string(forKey: "automaticPayloadHost") == host,
           defaults.object(forKey: Self.authorizedKey) == nil {
            defaults.set(host, forKey: Self.authorizedKey)
        }
    }
}
