import XCTest
@testable import HEX

@MainActor
final class EnglishNineKeyTests: XCTestCase {
    func testDigitsSpellEnglishWords() throws {
        let english = EnglishNineKey(model: try XCTUnwrap(TypingDecoderModel.bundled("en")))
        let started = Date()
        XCTAssertEqual(english.words(for: [4, 3, 5, 5, 6]).first, "hello")
        XCTAssertEqual(english.words(for: [8, 4, 4, 7]).first, "this")
        XCTAssertTrue(english.words(for: [6, 5]).contains("ok"))
        // A prefix completes: 43556 is hello, 4355 starts it.
        XCTAssertTrue(english.words(for: [9, 3, 2, 8, 4, 3]).contains("weather"))
        XCTAssertEqual(english.words(for: [2, 1, 3]), [])
        XCTAssertLessThanOrEqual(english.words(for: [2]).count, 4)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2)
    }
}
