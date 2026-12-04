import XCTest
@testable import HEX

/// The Chinese keyboards over librime and the compiled dictionary the keyboard ships.
@MainActor
final class ChineseKeyboardTests: XCTestCase {
    private func keys(_ pinyin: String) -> [UInt8] {
        pinyin.split(separator: " ").map { PinyinEngine.digits(of: String($0)) }.joined().map { $0 }
    }

    /// Types `pinyin` on the phone keys and returns what the keyboard then offers.
    private func typed(_ pinyin: String, into model: NineKeyModel) -> [String] {
        for key in keys(pinyin) { model.type(key) }
        return model.candidates.map(\.text)
    }

    func testNineKeysSpellWordsAndSentences() throws {
        try XCTSkipIf(RimeEngine.shared == nil, "The compiled dictionary isn't in this build")
        XCTAssertEqual(PinyinEngine.digits(of: "zhong"), [9, 4, 6, 6, 4])
        var entered: [String] = []
        let model = NineKeyModel(keys: .nine, fuzzy: false)
        model.insert = { entered.append($0) }

        XCTAssertEqual(typed("ni hao", into: model).first, "你好")
        XCTAssertEqual(model.composition, "ni'hao")
        XCTAssertTrue(model.readings.contains("ni"))
        XCTAssertTrue(model.readings.contains("mi"))
        // The space bar enters the first candidate; nothing reached the field before it.
        XCTAssertEqual(entered, [])
        model.pickFirst()
        XCTAssertEqual(entered, ["你好"])
        XCTAssertFalse(model.isComposing)

        XCTAssertTrue(typed("zhong guo", into: model).prefix(3).contains("中国"))
        model.clear()
        XCTAssertEqual(typed("jin tian xia wu kai hui", into: model).first, "今天下午开会")
        // The first word alone is offered too: picking it leaves the rest to be read again.
        let leading = try XCTUnwrap(model.candidates.first { $0.text == "今天" })
        model.pick(leading)
        XCTAssertTrue(model.isComposing)
        XCTAssertTrue(model.composition.hasPrefix("今天"))
        XCTAssertEqual(model.candidates.first?.text, "下午开会")
        // Delete takes the pick back before it takes a key.
        model.delete()
        XCTAssertEqual(model.candidates.first?.text, "今天下午开会")
        model.pick(try XCTUnwrap(model.candidates.first))
        XCTAssertEqual(entered.last, "今天下午开会")
        XCTAssertFalse(model.isComposing)

        // A reading settled by hand: 64 as mi, not ni.
        _ = typed("ni hao", into: model)
        model.pin("mi")
        XCTAssertTrue(model.candidates.prefix(5).allSatisfy { $0.reading.hasPrefix("mi") })
        model.clear()
        // 1 keeps xi and an apart.
        for key in keys("xi") + [PinyinEngine.separator] + keys("an") { model.type(key) }
        XCTAssertEqual(model.candidates.first?.text.count, 2)
        XCTAssertTrue(model.candidates.prefix(8).contains { $0.text == "西安" })
        // Return mid-word enters the letters as read.
        model.enterLetters()
        XCTAssertEqual(entered.last, model.candidates.isEmpty ? "yibo" : nil)
        // A mark pressed mid-word enters the word first.
        _ = typed("ni hao", into: model)
        model.enter("，")
        XCTAssertEqual(Array(entered.suffix(2)), ["你好", "，"])
        model.close()
    }

    func testALongSentenceTypedInOneGoReadsAsItsLikeliestWords() throws {
        try XCTSkipIf(RimeEngine.shared == nil, "The compiled dictionary isn't in this build")
        let model = NineKeyModel(keys: .nine, fuzzy: false)
        for (pinyin, text) in [
            ("wo yi jing ba dai ma ti jiao dao cang ku li le", "我已经把代码提交到仓库里了"),
            ("ni bang wo kan yi xia zhe ge wen jian you mei you wen ti", "你帮我看一下这个文件有没有问题"),
            ("wo men xian ba zhe ge wen ti jie jue le zai shuo bie de", "我们先把这个问题解决了再说别的"),
        ] {
            XCTAssertEqual(typed(pinyin, into: model).first, text)
            model.clear()
        }
        model.close()
    }

    func testFuzzyPinyinEnglishAndLettersOnTheChineseKeyboards() throws {
        try XCTSkipIf(RimeEngine.shared == nil, "The compiled dictionary isn't in this build")
        // "zong guo" typed for 中国.
        let plain = NineKeyModel(keys: .nine, fuzzy: false)
        for key in keys("zong guo") { plain.type(key) }
        plain.pin("zong")
        XCTAssertFalse(plain.candidates.prefix(8).contains { $0.text == "中国" })
        plain.close()
        let fuzzy = NineKeyModel(keys: .nine, fuzzy: true)
        for key in keys("zong guo") { fuzzy.type(key) }
        fuzzy.pin("zong")
        XCTAssertTrue(fuzzy.candidates.prefix(8).contains { $0.text == "中国" })
        fuzzy.clear()

        // English the keys spell is offered beside the characters, and entered whole.
        var entered: [String] = []
        fuzzy.insert = { entered.append($0) }
        fuzzy.englishWords = { $0 == [4, 3, 5, 5, 6] ? ["hello"] : [] }
        _ = typed("hello", into: fuzzy)
        XCTAssertEqual(fuzzy.english, ["hello"])
        fuzzy.pickEnglish("hello")
        XCTAssertEqual(entered, ["hello"])
        XCTAssertFalse(fuzzy.isComposing)
        fuzzy.close()

        // The letter keyboard: whole pinyin, initials alone, and English as typed.
        let letters = NineKeyModel(keys: .letters, fuzzy: false)
        for letter in "nihao" { letters.type(letter) }
        XCTAssertEqual(letters.candidates.first?.text, "你好")
        letters.clear()
        for letter in "bzd" { letters.type(letter) }
        XCTAssertTrue(letters.candidates.prefix(3).contains { $0.text == "不知道" })
        letters.clear()
        for letter in "hello" { letters.type(letter) }
        XCTAssertTrue(letters.candidates.prefix(3).contains { $0.text == "hello" })
        letters.close()
    }
}
