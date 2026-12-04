import XCTest
@testable import HEX

final class KeptSettingsTests: XCTestCase {
    func testAFreshContainerTakesTheKeychainsKeysAndAClearedKeyStaysCleared() throws {
        let name = "kept-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var chain: [String: String]? = ["cloud.soniox.key": "abc", "unrelated": "x"]
        let settings = CloudSettings(defaults: defaults)

        settings.syncKept(read: { chain }, write: { chain = $0 })
        XCTAssertEqual(settings.sonioxKey, "abc", "a new container is filled from the keychain")
        XCTAssertNil(defaults.string(forKey: "unrelated"))
        XCTAssertEqual(chain, ["cloud.soniox.key": "abc"])

        settings.sonioxKey = "def"
        settings.syncKept(read: { chain }, write: { chain = $0 })
        XCTAssertEqual(chain?["cloud.soniox.key"], "def", "the keychain follows the settings")

        settings.sonioxKey = ""
        settings.syncKept(read: { chain }, write: { chain = $0 })
        XCTAssertEqual(settings.sonioxKey, "", "a key the owner cleared is not brought back")
        XCTAssertNil(chain?["cloud.soniox.key"])
    }

    func testTheKeychainRoundTrips() {
        let before = KeptSettings.read()
        KeptSettings.write(["cloud.soniox.key": "round-trip"])
        XCTAssertEqual(KeptSettings.read()?["cloud.soniox.key"], "round-trip")
        KeptSettings.write(before ?? [:])
    }
}
