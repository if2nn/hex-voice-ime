@testable import HEX
import XCTest

final class ClipboardTests: XCTestCase {
    private func store() -> ClipboardStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return ClipboardStore(file: folder.appendingPathComponent("clipboard.json"), defaults: UserDefaults(suiteName: UUID().uuidString))
    }

    func testKindsAndNumbers() {
        XCTAssertEqual(ClipboardText.kind(of: "https://example.com/a?b=1"), .link)
        XCTAssertEqual(ClipboardText.kind(of: "看这个 https://example.com 不错"), .link)
        XCTAssertEqual(ClipboardText.kind(of: "example.com"), .link)
        XCTAssertEqual(ClipboardText.kind(of: "a.b@example.com"), .email)
        XCTAssertEqual(ClipboardText.kind(of: "138 0013 8000"), .number)
        XCTAssertEqual(ClipboardText.kind(of: "【银行】您的验证码是 482913，5 分钟内有效"), .number)
        XCTAssertEqual(ClipboardText.kind(of: "今天下午三点开会"), .text)
        XCTAssertEqual(ClipboardText.numbers(in: "【银行】您的验证码是 482913，5 分钟内有效"), ["482913"])
        XCTAssertEqual(ClipboardText.numbers(in: "电话 138-0013-8000，单号 SF1234567890"), ["138-0013-8000", "1234567890"])
        XCTAssertEqual(ClipboardText.numbers(in: "482913"), [])
        XCTAssertEqual(ClipboardText.numbers(in: "2026年12月5日见，价格 3.5 元"), [])
    }

    func testSensitive() {
        XCTAssertTrue(ClipboardText.isSensitive("482913"))
        XCTAssertTrue(ClipboardText.isSensitive("您的验证码是 482913"))
        XCTAssertTrue(ClipboardText.isSensitive("Xk9#mPq2$vL8"))
        XCTAssertFalse(ClipboardText.isSensitive("今天下午三点开会"))
        XCTAssertFalse(ClipboardText.isSensitive("https://Example.com/A1?b=2"))
        XCTAssertFalse(ClipboardText.isSensitive("hello world"))
    }

    func testSplitAndJoin() {
        let words = ClipboardText.split("今天下午三点在会议室开会，记得带电脑。", by: .words)
        XCTAssertTrue(words.contains("今天"))
        XCTAssertTrue(words.contains("，"))
        XCTAssertEqual(words.joined(), "今天下午三点在会议室开会，记得带电脑。")
        let english = ClipboardText.split("Send the report, please.", by: .words)
        XCTAssertEqual(english, ["Send", "the", "report", ",", "please", "."])
        XCTAssertEqual(ClipboardText.join(["Send", "the", "report"], by: .words), "Send the report")
        XCTAssertEqual(ClipboardText.join(["今天", "开会"], by: .words), "今天开会")
        XCTAssertEqual(
            ClipboardText.split("第一句。第二句，价格 3.5 元！\n第三行", by: .sentences),
            ["第一句。", "第二句，", "价格 3.5 元！", "第三行"]
        )
        XCTAssertEqual(ClipboardText.split("a\n\n b \nc", by: .lines), ["a", "b", "c"])
        XCTAssertEqual(ClipboardText.join(["a", "c"], by: .lines), "a\nc")
    }

    func testVariants() {
        XCTAssertEqual(ClipboardText.variant(.trimmed, of: "  a b \n"), "a b")
        XCTAssertEqual(ClipboardText.variant(.oneLine, of: "a\n b\n\nc"), "a b c")
        XCTAssertEqual(ClipboardText.variant(.upper, of: "abc"), "ABC")
        XCTAssertEqual(ClipboardText.variant(.digits, of: "138-0013-8000"), "13800138000")
    }

    func testRetentionPauseAndExpiringCodes() {
        let store = store()
        let now = Date()
        store.add("old", at: now.addingTimeInterval(-8 * 86_400))
        store.add("new", at: now)
        store.retentionDays = 7
        XCTAssertEqual(store.items(now: now).map(\.text), ["new"])
        store.retentionDays = 0
        store.add("482913", at: now, copied: true)
        XCTAssertNotNil(store.items(now: now).first { $0.text == "482913" }?.expires)
        XCTAssertNil(store.items(now: now.addingTimeInterval(601)).first { $0.text == "482913" })
        store.add("typed 482913", at: now)
        XCTAssertNil(store.items(now: now).first { $0.text == "typed 482913" }?.expires)
        store.isPaused = true
        store.add("while paused", at: now, copied: true)
        XCTAssertFalse(store.items(now: now).contains { $0.text == "while paused" })
    }

    func testNamesGroupsAndLimits() {
        let store = store()
        store.retentionDays = 0
        let id = store.add("上海市浦东新区 1 号")[0].id
        store.setPinned(true, id: id)
        var items = store.update(id: id, text: "上海市浦东新区 2 号", name: "家", group: "地址")
        XCTAssertEqual(items[0].text, "上海市浦东新区 2 号")
        XCTAssertEqual(items[0].name, "家")
        XCTAssertEqual(ClipboardStore.groups(in: items), ["地址"])
        items = store.setPinned(false, id: id)
        XCTAssertNil(items[0].group)
        for index in 0..<(ClipboardStore.historyLimit + 5) { store.add("item \(index)", at: Date().addingTimeInterval(Double(index))) }
        XCTAssertEqual(store.items().filter { !$0.pinned }.count, 200)
    }

    func testOldFilesStillRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("clipboard.json")
        let old = #"[{"id":"1","text":"kept","at":\#(Date().timeIntervalSinceReferenceDate),"pinned":true}]"#
        try Data(old.utf8).write(to: file)
        XCTAssertEqual(ClipboardStore(file: file, defaults: nil).items().map(\.text), ["kept"])
    }
}
