import XCTest
@testable import PlaySync

final class ArtworkTests: XCTestCase {
    func testArtworkRequest() throws {
        let request = try XCTUnwrap(ArtworkLoader.request(for: URL(string: "https://example.com/icon.webp")!))
        XCTAssertTrue(request.value(forHTTPHeaderField: "User-Agent")!.hasPrefix("PlaySync/"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "image/*")
        XCTAssertNil(ArtworkLoader.request(for: URL(string: "http://example.com/icon.webp")!))
        XCTAssertNil(ArtworkLoader.request(for: URL(string: "https://user@example.com/icon.webp")!))
    }

    func testDecode() throws {
        XCTAssertNil(ArtworkLoader.decode(Data("<html>Forbidden</html>".utf8)))
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jV9sAAAAASUVORK5CYII="))
        XCTAssertNotNil(ArtworkLoader.decode(png))
    }

    func testLiveArtworkWhenRequested() async throws {
        guard let value = ProcessInfo.processInfo.environment["PLAYSYNC_TEST_ARTWORK_URL"] else {
            throw XCTSkip("Optional live artwork check")
        }
        let image = try await ArtworkLoader.load(try XCTUnwrap(URL(string: value)))
        XCTAssertGreaterThan(image.size.width, 0)
    }
}
