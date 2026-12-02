import XCTest
@testable import PlaySync

final class AutomaticConnectionTests: XCTestCase {
    func testSavedConsoleLifecycleAndPriority() {
        let suite = "PlaySyncTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let policy = AutomaticConnection(defaults: defaults)
        let first = "192.168.1.50", second = "192.168.1.51"
        defaults.set(first, forKey: "host")
        policy.setEnabled(true)
        XCTAssertFalse(policy.enabled)
        XCTAssertTrue(policy.savedHosts.isEmpty)
        XCTAssertFalse(policy.recordSuccess(for: second))
        XCTAssertTrue(policy.recordSuccess(for: first))
        policy.setEnabled(true)
        XCTAssertTrue(policy.enabled)
        defaults.set(second, forKey: "host")
        XCTAssertTrue(policy.recordSuccess(for: second))
        XCTAssertTrue(policy.recordSuccess(for: second))
        XCTAssertEqual(policy.savedHosts, [first, second])
        policy.prefer(second)
        XCTAssertEqual(policy.savedHosts, [second, first])
        XCTAssertEqual(AutomaticConnection(defaults: defaults).savedHosts, [second, first])
        policy.remove(second)
        XCTAssertEqual(policy.savedHosts, [first])
        XCTAssertEqual(defaults.string(forKey: "host"), first)
        XCTAssertTrue(policy.enabled)
        policy.remove(first)
        XCTAssertTrue(policy.savedHosts.isEmpty)
        XCTAssertFalse(policy.enabled)
        XCTAssertEqual(defaults.string(forKey: "host"), "")
    }

    func testLegacyMonitoringDoesNotAuthorizeDeployment() {
        let suite = "PlaySyncTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "autoConnect")
        defaults.set("192.168.1.50", forKey: "host")
        defaults.set("192.168.1.50", forKey: "automaticPayloadHost")
        let policy = AutomaticConnection(defaults: defaults)
        policy.migrateLegacy()
        XCTAssertFalse(policy.enabled)
        XCTAssertTrue(policy.savedHosts.isEmpty)
    }

    func testPreviouslyVerifiedConsoleMigratesOnce() {
        let suite = "PlaySyncTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let host = "10.1.2.3"
        defaults.set(host, forKey: AutomaticConnection.verifiedKey)
        defaults.set(host, forKey: AutomaticConnection.authorizedKey)
        let policy = AutomaticConnection(defaults: defaults)
        policy.migrateLegacy()
        XCTAssertEqual(policy.savedHosts, [host])
        XCTAssertTrue(policy.enabled)
        policy.remove(host)
        policy.migrateLegacy()
        XCTAssertTrue(policy.savedHosts.isEmpty)
        XCTAssertFalse(policy.enabled)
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
