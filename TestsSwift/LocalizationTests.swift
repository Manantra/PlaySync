import XCTest
@testable import PlaySync

final class LocalizationTests: XCTestCase {
    func testBothTranslations() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let localization = root.appendingPathComponent("Localization")
        let english = try XCTUnwrap(Bundle(path: localization.appendingPathComponent("en.lproj").path))
        let german = try XCTUnwrap(Bundle(path: localization.appendingPathComponent("de.lproj").path))
        XCTAssertEqual(L10n.text("Connect", bundle: english), "Connect")
        XCTAssertEqual(L10n.text("Connect", bundle: german), "Verbinden")
        XCTAssertEqual(L10n.text("Not a translation key", bundle: german), "Not a translation key")
        func entries(_ language: String) throws -> [String: String] {
            let url = localization.appendingPathComponent(language + ".lproj/Localizable.strings")
            let data = try Data(contentsOf: url)
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: String])
        }
        XCTAssertEqual(Set(try entries("en").keys), Set(try entries("de").keys))
    }
}
