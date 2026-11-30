import XCTest
@testable import PlaySync

final class UpdateTests: XCTestCase {
    func testVersionOrder() {
        XCTAssertLessThan(ReleaseVersion("v0.5.0-beta")!, ReleaseVersion("0.6.0-beta")!)
        XCTAssertLessThan(ReleaseVersion("0.6.0-beta")!, ReleaseVersion("v0.6.0")!)
        XCTAssertLessThan(ReleaseVersion("0.9.0")!, ReleaseVersion("0.10.0")!)
        XCTAssertNil(ReleaseVersion("nightly"))
    }

    func testReleaseSelection() {
        func release(_ tag: String, beta: Bool = false, draft: Bool = false, host: String = "github.com") -> GitHubRelease {
            GitHubRelease(tag_name: tag, draft: draft, prerelease: beta,
                          html_url: URL(string: "https://\(host)/Manantra/PlaySync/releases/tag/\(tag)")!)
        }
        let releases = [release("v0.5.0-beta", beta: true), release("v0.6.0"),
                        release("v0.7.0-beta", beta: true), release("v2.0.0", draft: true),
                        release("v3.0.0", host: "example.com")]
        let current = ReleaseVersion("0.5.0-beta")!
        XCTAssertEqual(UpdateChecker.newestRelease(releases, after: current, includeBeta: true)?.tag_name, "v0.7.0-beta")
        XCTAssertEqual(UpdateChecker.newestRelease(releases, after: current, includeBeta: false)?.tag_name, "v0.6.0")
        XCTAssertNil(UpdateChecker.newestRelease(releases, after: ReleaseVersion("0.7.0")!, includeBeta: true))
    }

    func testInstallerSelectionAndChecksum() throws {
        let tag = "v0.6.1-beta"
        func asset(_ name: String, host: String = "github.com") -> ReleaseAsset {
            ReleaseAsset(name: name, browser_download_url: URL(string: "https://\(host)/Manantra/PlaySync/releases/download/\(tag)/\(name)")!, size: 100)
        }
        let arm = "PlaySync-0.6.1-arm64.dmg"
        let intel = "PlaySync-0.6.1-x86_64.dmg"
        let release = GitHubRelease(tag_name: tag, draft: false, prerelease: true,
            html_url: URL(string: "https://github.com/Manantra/PlaySync/releases/tag/" + tag)!,
            assets: [asset(arm), asset(arm + ".sha256"), asset(intel, host: "example.com"), asset(intel + ".sha256")])
        XCTAssertEqual(release.installer(arch: "arm64")?.image.name, arm)
        XCTAssertNil(release.installer(arch: "x86_64"))
        let digest = String(repeating: "a", count: 64)
        XCTAssertEqual(UpdateChecker.expectedDigest(Data((digest + "  " + arm + "\n").utf8), filename: arm), digest)
        XCTAssertNil(UpdateChecker.expectedDigest(Data((digest + "  " + intel).utf8), filename: arm))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("abc".utf8).write(to: file)
        XCTAssertEqual(try UpdateChecker.sha256(file), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    func testVerifiedInstallerRejectsChangedOrMissingFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("PlaySync.dmg")
        let link = root.appendingPathComponent("link.dmg")
        try Data("original".utf8).write(to: image)
        let digest = try UpdateChecker.sha256(image)
        XCTAssertTrue(UpdateChecker.verifiedInstaller(image, digest: digest))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: image)
        XCTAssertFalse(UpdateChecker.verifiedInstaller(link, digest: digest))
        try Data("modified".utf8).write(to: image)
        XCTAssertFalse(UpdateChecker.verifiedInstaller(image, digest: digest))
        try FileManager.default.removeItem(at: image)
        XCTAssertFalse(UpdateChecker.verifiedInstaller(image, digest: digest))
    }
}
