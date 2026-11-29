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
}
