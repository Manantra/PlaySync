import XCTest
@testable import PlaySync

final class AutomaticConnectionTests: XCTestCase {
    func testOnlySuccessfulConfiguredHostIsRemembered() {
        let suite = "PlaySyncTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var policy = AutomaticConnection(defaults: defaults)
        let host = "192.168.1.50"
        defaults.set(host, forKey: "host")
        XCTAssertFalse(policy.enabled(for: host))
        XCTAssertFalse(policy.verified(for: host))
        policy.setEnabled(true, for: host)
        XCTAssertTrue(policy.enabled(for: host))
        XCTAssertFalse(policy.verified(for: host))
        policy.recordSuccess(for: "192.168.1.51")
        XCTAssertFalse(policy.verified(for: "192.168.1.51"))
        policy.recordSuccess(for: host)
        XCTAssertTrue(policy.verified(for: host))
        XCTAssertTrue(AutomaticConnection(defaults: defaults).verified(for: host))
        policy.setEnabled(false, for: host)
        XCTAssertFalse(policy.enabled(for: host))
        XCTAssertTrue(policy.verified(for: host))
        policy.setEnabled(true, for: host)
        policy.invalidateIfChanged(to: "192.168.1.51")
        XCTAssertFalse(policy.enabled(for: host))
        XCTAssertFalse(policy.verified(for: host))
    }

    func testLegacyMonitoringDoesNotAuthorizeDeployment() {
        let suite = "PlaySyncTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = "192.168.1.50"
        defaults.set(true, forKey: "autoConnect")
        defaults.set(host, forKey: "host")
        let policy = AutomaticConnection(defaults: defaults)
        policy.migrateLegacy(for: host)
        XCTAssertFalse(policy.enabled(for: host))
        XCTAssertFalse(policy.verified(for: host))
        defaults.set(host, forKey: "automaticPayloadHost")
        policy.migrateLegacy(for: host)
        XCTAssertFalse(policy.enabled(for: host))
    }

    func testExplicitLegacyPermissionIsPreservedButRequiresVerification() {
        let suite = "PlaySyncTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = "10.1.2.3"
        defaults.set(host, forKey: "host")
        defaults.set(host, forKey: "automaticPayloadHost")
        let policy = AutomaticConnection(defaults: defaults)
        policy.migrateLegacy(for: host)
        XCTAssertTrue(policy.enabled(for: host))
        XCTAssertFalse(policy.verified(for: host))
        XCTAssertFalse(policy.enabled(for: "127.0.0.1"))
    }

    func testPrivateAddressValidation() {
        for host in ["10.0.0.1", "172.16.0.1", "172.31.0.1", "192.168.178.38"] {
            XCTAssertTrue(AutomaticConnection.privateAddress(host))
        }
        for host in ["", "127.0.0.1", "8.8.8.8", "172.15.0.1", "172.32.0.1",
                     "192.168.001.1", "192.168.1.256", "192.168.1"] {
            XCTAssertFalse(AutomaticConnection.privateAddress(host))
        }
    }
}
