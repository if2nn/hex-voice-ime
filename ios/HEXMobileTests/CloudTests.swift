import XCTest
@testable import HEX

/// The cloud speech, language model and journal code that needs no network.
final class CloudTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-tests-\(UUID().uuidString)")
        suite = "cloud-tests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
    }

    // MARK: Soniox tokens

    func testFinalTokensAccumulateAndTheTentativeTailIsReplaced() {
        var tokens = SonioxTokens()
        tokens.apply([
            ["text": "我们", "is_final": true, "language": "zh"],
            ["text": "明天", "is_final": false, "language": "zh"],
        ])
        XCTAssertEqual(tokens.live.settled, "我们")
        XCTAssertEqual(tokens.live.tentative, "明天")
        tokens.apply([
            ["text": "明天 ", "is_final": true, "language": "zh"],
            ["text": "deploy", "is_final": false, "language": "en"],
        ])
        XCTAssertEqual(tokens.live.settled, "我们明天")
        XCTAssertEqual(tokens.transcript.text, "我们明天 deploy", "the tail counts when the stream ends early")
        XCTAssertEqual(tokens.transcript.language, "zh")
        XCTAssertNil(tokens.transcript.translation)
    }

    func testTranslationTokensAreKeptApartAndMarkersDropped() {
        var tokens = SonioxTokens()
        tokens.apply([
            ["text": "你好", "is_final": true, "language": "zh", "translation_status": "original"],
            ["text": "Hello", "is_final": true, "language": "en", "translation_status": "translation"],
            ["text": "<end>", "is_final": true],
        ])
        XCTAssertEqual(tokens.transcript.text, "你好")
        XCTAssertEqual(tokens.transcript.translation, "Hello")
        XCTAssertEqual(tokens.transcript.language, "zh", "the translation's language isn't what was spoken")
    }

    // MARK: Audio

    func testDownsamplerKeepsEverySecondAtSixteenKilohertz() {
        var downsampler = PCMDownsampler(inputRate: 48_000)
        var out = 0
        // 1 s in uneven chunks, as the capture page sends them.
        for frames in [4_096, 4_096, 1_000, 38_808] {
            out += downsampler.process(Data(count: frames * 2)).count / 2
        }
        XCTAssertEqual(out, 16_000)
        XCTAssertEqual(downsampler.outputRate, 16_000)
    }

    func testDownsamplerLeavesSixteenKilohertzAlone() {
        var downsampler = PCMDownsampler(inputRate: 16_000)
        let chunk = Data((0..<200).map { UInt8($0 % 251) })
        XCTAssertEqual(downsampler.process(chunk), chunk)
    }

    func testWAVHeaderIsFortyFourBytesWithTheSizes() {
        let header = WAVFile.header(sampleRate: 16_000, byteCount: 32_000)
        XCTAssertEqual(header.count, 44)
        XCTAssertEqual(String(data: header.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(header.subdata(in: 40..<44).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }, 32_000)
        XCTAssertEqual(header.subdata(in: 24..<28).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }, 16_000)
    }

    // MARK: OpenAI-compatible

    func testEndpointTakesABaseWithOrWithoutThePath() {
        XCTAssertEqual(OpenAIEndpoint.url(base: "https://api.example.com/v1/", path: "/chat/completions")?.absoluteString, "https://api.example.com/v1/chat/completions")
        XCTAssertEqual(OpenAIEndpoint.url(base: "https://api.example.com/v1/chat/completions", path: "/chat/completions")?.absoluteString, "https://api.example.com/v1/chat/completions")
    }

    func testLanguageModelReplyDropsThinkingAndEchoedTags() throws {
        let reply = #"{"choices":[{"message":{"content":"<think>hmm</think>\n<transcript>\n明天四点开会。\n</transcript>"}}]}"#
        let text = CloudPrompts.unwrapped(try LanguageModelClient.parse(Data(reply.utf8)))
        XCTAssertEqual(text, "明天四点开会。")
        XCTAssertThrowsError(try LanguageModelClient.parse(Data(#"{"choices":[{"message":{"content":""}}]}"#.utf8)))
    }

    func testLanguageModelBodyIsDeterministicAndCanOmitTemperature() {
        let body = LanguageModelClient.body(model: "m", system: "s", text: "t")
        XCTAssertEqual(body["temperature"] as? Int, 0)
        XCTAssertNil(LanguageModelClient.body(model: "m", system: "s", text: "t", temperature: false)["temperature"])
        let messages = body["messages"] as? [[String: String]]
        XCTAssertEqual(messages?.map { $0["role"] }, ["system", "user"])
    }

    // MARK: Prompts

    func testPolishPromptsPassTheDictationAsDataAndNeverTranslate() {
        for level in CloudPrompts.PolishLevel.allCases {
            let prompt = CloudPrompts.polish(level)
            XCTAssertTrue(prompt.contains("<transcript>"), "\(level)")
            XCTAssertTrue(prompt.contains("Never translate"), "\(level)")
            XCTAssertTrue(prompt.contains("numbered list"), "\(level)")
            XCTAssertEqual(prompt.contains("Self correction merge"), level != .light, "\(level)")
        }
        XCTAssertEqual(CloudPrompts.transcript("a"), "<transcript>\na\n</transcript>")
        XCTAssertTrue(CloudPrompts.translate.contains("{target_language}"))
    }

    func testTheStyleDecidesTheCleanupAndVerbatimNeverReachesTheModel() {
        let settings = CloudSettings(defaults: defaults)
        settings.modelName = "m"
        XCTAssertNil(settings.polishPrompt(for: .verbatim))
        XCTAssertFalse(settings.polishes(.verbatim))
        for style in [DictationStyle.polished, .casual, .notes] {
            XCTAssertTrue(settings.polishes(style), "\(style)")
            XCTAssertEqual(settings.polishPrompt(for: style), CloudPrompts.polish(for: style))
        }
        XCTAssertTrue(CloudPrompts.polish(for: .notes)?.contains("One point per line") == true)
        XCTAssertFalse(CloudPrompts.polish(for: .polished)?.contains("One point per line") == true)
        settings.setPolishPrompt("mine", for: .casual)
        XCTAssertEqual(settings.polishPrompt(for: .casual), "mine")
        XCTAssertEqual(settings.polishPrompt(for: .polished), CloudPrompts.polish(for: .polished), "each style its own")
        settings.modelName = ""
        XCTAssertFalse(settings.polishes(.polished), "no model: the iPhone's own formatting")
    }

    // MARK: Pinyin

    private func keys(_ pinyin: String) -> [UInt8] {
        pinyin.split(separator: " ").map { PinyinEngine.digits(of: String($0)) }.joined().map { $0 }
    }

    func testNineKeysSpellWordsAndSentences() throws {
        let engine = try XCTUnwrap(PinyinEngine.bundled)
        XCTAssertEqual(PinyinEngine.digits(of: "zhong"), [9, 4, 6, 6, 4])
        let hello = engine.candidates(keys("ni hao"))
        XCTAssertEqual(hello.first?.text, "你好")
        XCTAssertEqual(hello.first?.consumed, 5)
        XCTAssertTrue(engine.candidates(keys("zhong guo")).prefix(3).contains { $0.text == "中国" })
        let sentence = engine.candidates(keys("jin tian xia wu kai hui"))
        XCTAssertEqual(sentence.first?.text, "今天下午开会")
        // The first characters are offered too, taking only their own keys.
        let leading = try XCTUnwrap(sentence.first { $0.text == "今天" })
        XCTAssertEqual(leading.consumed, keys("jin tian").count)
        // A syllable still being typed.
        XCTAssertTrue(engine.candidates(keys("ni ha")).prefix(5).contains { $0.text == "你好" })
        XCTAssertTrue(engine.firstSyllables(keys("ni hao")).contains("ni"))
        // 1 keeps xi and an apart.
        let xian = keys("xi") + [PinyinEngine.separator] + keys("an")
        XCTAssertEqual(engine.candidates(xian).first?.text, "西安")
        XCTAssertTrue(engine.candidates(keys("ni hao"), pinned: "mi").allSatisfy { $0.syllables.first == "mi" })
    }

    func testALongSentenceTypedInOneGoReadsAsItsLikeliestWords() throws {
        let engine = try XCTUnwrap(PinyinEngine.bundled)
        // Each word is judged by the one before it, and a sentence is not cut off at 48 keys.
        for (pinyin, text) in [
            ("wo yi jing ba dai ma ti jiao dao cang ku li le", "我已经把代码提交到仓库里了"),
            ("ni bang wo kan yi xia zhe ge wen jian you mei you wen ti", "你帮我看一下这个文件有没有问题"),
            ("wo men xian ba zhe ge wen ti jie jue le zai shuo bie de", "我们先把这个问题解决了再说别的"),
            ("zhe jian shi qing bi jiao zhao ji xi wang jin tian neng gou chu li wan", "这件事情比较着急希望今天能够处理完"),
        ] {
            XCTAssertEqual(engine.candidates(keys(pinyin)).first?.text, text)
        }
    }

    func testFuzzyPinyinAndWhatWasPickedBefore() throws {
        let engine = try XCTUnwrap(PinyinEngine.bundled)
        // "zong guo" typed for 中国.
        XCTAssertFalse(engine.candidates(keys("zong guo")).prefix(8).contains { $0.text == "中国" })
        XCTAssertTrue(engine.candidates(keys("zong guo"), fuzzy: true).prefix(8).contains { $0.text == "中国" })

        var learned = PinyinEngine.Learned()
        let plain = engine.candidates(keys("shi"))
        let pick = try XCTUnwrap(plain.dropFirst(6).first)
        learned.record(pick.text, syllables: pick.syllables, inDictionary: true)
        learned.record(pick.text, syllables: pick.syllables, inDictionary: true)
        XCTAssertEqual(engine.candidates(keys("shi"), learned: learned).first?.text, pick.text)

        XCTAssertFalse(engine.has("范德彪", syllables: ["fan", "de", "biao"]))
        learned.record("范德彪", syllables: ["fan", "de", "biao"], inDictionary: false)
        XCTAssertEqual(engine.candidates(keys("fan de biao"), learned: learned).first?.text, "范德彪")
        XCTAssertTrue(engine.has("你好", syllables: ["ni", "hao"]))
        XCTAssertFalse(engine.continuations(of: "今天").isEmpty)
    }

    // MARK: Jev

    func testJevOrdersCandidatesAndJudgesTerms() throws {
        let body = JevClient.rerankBody(model: "jev-latest", context: "我今天想去", pinyin: "xi'an", candidates: ["先", "西安"])
        let question = try XCTUnwrap((body["questions"] as? [String: Any])?["next"] as? [String: Any])
        XCTAssertEqual(question["type"] as? String, "choice")
        XCTAssertEqual(question["criteria"] as? [String: String], ["c0": "先", "c1": "西安"])
        let answer = Data(#"{"answers":{"next":{"type":"choice","choice":"c1","probabilities":{"c0":0.2,"c1":0.8}}}}"#.utf8)
        XCTAssertEqual(JevClient.reranked(["先", "西安"], response: answer), ["西安", "先"])
        XCTAssertNil(JevClient.reranked(["先", "西安"], response: Data("{}".utf8)))
        XCTAssertEqual(JevClient.url(base: "https://api.typesafe.ai/")?.absoluteString, "https://api.typesafe.ai/v1/systemone")

        let terms = JevClient.termsBody(model: "jev-latest", terms: [("Soniox", "我用 Soniox")])
        XCTAssertEqual(((terms["questions"] as? [String: Any])?["t0"] as? [String: Any])?["type"] as? String, "noul")
        let judged = Data(#"{"answers":{"t0":{"type":"noul","noul":0.93}}}"#.utf8)
        XCTAssertEqual(JevClient.termProbabilities(count: 2, response: judged), [0.93, nil])
    }

    func testTheJournalsRepeatedWordsAreWhatJevIsAskedAbout() throws {
        let engine = try XCTUnwrap(PinyinEngine.bundled)
        let texts = [
            "今天和范德彪开会。我用 Soniox 做识别",
            "范德彪说 Soniox 不错！今天天气好",
            "明天再找范德彪。今天先这样",
        ]
        let found = VocabularyMiner.candidates(in: texts, known: engine.knows, existing: [])
        XCTAssertEqual(found.map(\.term), ["范德彪", "Soniox"])
        XCTAssertEqual(found.first?.count, 3)
        XCTAssertTrue(VocabularyMiner.candidates(in: texts, known: engine.knows, existing: ["soniox", "范德彪"]).isEmpty)
        XCTAssertEqual(engine.reading(of: "范德彪"), ["fan", "de", "biao"])
    }

    // MARK: Models

    func testAServicesModelsAreSortedByWhatTheyTake() throws {
        let reply = Data(#"{"data":[{"id":"gpt-4o-mini"},{"id":"whisper-1"},{"id":"text-embedding-3-small"},{"id":"FunAudioLLM/SenseVoiceSmall"},{"id":"gpt-4o-transcribe"},{"id":"tts-1"},{"id":"deepseek-chat"}]}"#.utf8)
        let ids = try OpenAIModels.ids(reply)
        XCTAssertEqual(ids.filter { OpenAIModels.kind(of: $0) == .speech }, ["FunAudioLLM/SenseVoiceSmall", "gpt-4o-transcribe", "whisper-1"])
        XCTAssertEqual(ids.filter { OpenAIModels.kind(of: $0) == .language }, ["deepseek-chat", "gpt-4o-mini"])
        XCTAssertEqual(try OpenAIModels.ids(Data(#"{"models":[{"name":"models/gemini-2.5-flash"}]}"#.utf8)), ["gemini-2.5-flash"])
        XCTAssertThrowsError(try OpenAIModels.ids(Data(#"{"error":"no"}"#.utf8)))
    }

    func testReasoningEffortIsSentOnlyWhenChosen() {
        let plain = LanguageModelClient.body(model: "m", system: "s", text: "t")
        XCTAssertNil(plain["reasoning_effort"])
        let low = LanguageModelClient.body(model: "m", system: "s", text: "t", reasoning: .low)
        XCTAssertEqual(low["reasoning_effort"] as? String, "low")
    }

    // MARK: Clipboard

    func testTheClipboardKeepsPinnedItemsAndBoundsTheRest() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = ClipboardStore(file: folder.appendingPathComponent("clipboard.json"))
        let start = date(4, 9)
        store.add("first", at: start)
        store.add("second", at: start.addingTimeInterval(1))
        XCTAssertEqual(store.items().map(\.text), ["second", "first"], "newest first")
        store.add("first", at: start.addingTimeInterval(2))
        XCTAssertEqual(store.items().map(\.text), ["first", "second"], "copied again: to the top, once")
        store.add("  \n", at: start)
        XCTAssertEqual(store.items().count, 2, "nothing to keep")

        let second = try XCTUnwrap(store.items().first { $0.text == "second" })
        store.setPinned(true, id: second.id, at: start.addingTimeInterval(3))
        for index in 0..<(ClipboardStore.historyLimit + 5) {
            store.add("copy \(index)", at: start.addingTimeInterval(10 + Double(index)))
        }
        let items = store.items()
        XCTAssertEqual(items.first?.text, "second", "pinned first")
        XCTAssertEqual(items.filter { !$0.pinned }.count, ClipboardStore.historyLimit)
        XCTAssertFalse(items.contains { $0.text == "first" }, "the oldest unpinned went")
        XCTAssertEqual(store.clearHistory().map(\.text), ["second"])
        XCTAssertEqual(store.remove(id: second.id), [])
    }

    // MARK: Settings

    func testTheBarsPunctuationIsYoursOneKeyAMark() {
        let settings = CloudSettings(defaults: defaults)
        XCTAssertEqual(settings.barPunctuationKeys.prefix(3), ["，", "。", "？"])
        settings.barPunctuation = "。 。，~"
        XCTAssertEqual(settings.barPunctuationKeys, ["。", "，", "~"], "no spaces, no repeats")
        settings.barPunctuation = "  "
        XCTAssertEqual(settings.barPunctuationKeys.first, "，", "none of your own: the built-in ones")
    }

    func testACloudServiceWithoutItsKeyFallsBackToTheIPhone() {
        let settings = CloudSettings(defaults: defaults)
        settings.speechProvider = .soniox
        XCTAssertEqual(settings.activeSpeechProvider, .onDevice)
        settings.sonioxKey = "k"
        XCTAssertEqual(settings.activeSpeechProvider, .soniox)
        XCTAssertEqual(settings.languageHints, ["zh", "en"])
    }

    // MARK: Spacing and kept recordings

    func testAServicesSpacingBetweenChineseAndEnglishStays() {
        let heard = "我们明天 deploy 到 production。"
        XCTAssertEqual(TranscriptFormatter.format(heard, style: .polished, language: "zh", keepsMixedSpacing: true), heard)
        XCTAssertEqual(TranscriptFormatter.format(heard, style: .polished, language: "zh"), "我们明天deploy到production。")
    }

    func testARecordingNothingCouldTranscribeIsKeptAndBounded() throws {
        let journal = journal
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recording = folder.appendingPathComponent("take.wav")
        try Data(count: 10).write(to: recording)
        for second in 0..<(VoiceJournal.unheardLimit + 3) {
            XCTAssertTrue(journal.keepUnheard(recording, at: date(4, 9).addingTimeInterval(Double(second))))
        }
        let kept = journal.unheard()
        XCTAssertEqual(kept.count, VoiceJournal.unheardLimit)
        XCTAssertEqual(kept.first?.at, date(4, 9).addingTimeInterval(Double(VoiceJournal.unheardLimit + 2)), "newest first")
        journal.removeUnheard(kept[0])
        XCTAssertEqual(journal.unheard().count, VoiceJournal.unheardLimit - 1)
        XCTAssertEqual(journal.days(), [], "not a dictation until it has words")
    }

    // MARK: Live captions in the journal

    func testAFinishedCaptionSessionJoinsTheJournalOnce() throws {
        let journal = journal
        let sessions = folder.appendingPathComponent("Sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let done = """
        {"schema":1,"id":"ABC-1","started":"2026-12-04T01:00:00Z","updated":"2026-12-04T01:05:00Z",\
        "ended":"2026-12-04T01:05:00Z","source":"en","target":"zh","lines":[\
        {"lane":"original","text":"Hello there.","startMS":0,"endMS":900,"approximate":false},\
        {"lane":"translation","text":"你好。","startMS":0,"endMS":900,"approximate":true}],\
        "pendingOriginal":"","pendingTranslation":""}
        """
        try Data(done.utf8).write(to: sessions.appendingPathComponent("ABC-1.json"))
        let running = done.replacingOccurrences(of: "ABC-1", with: "ABC-2")
            .replacingOccurrences(of: "\"ended\":\"2026-12-04T01:05:00Z\",", with: "")
        try Data(running.utf8).write(to: sessions.appendingPathComponent("ABC-2.json"))
        let now = ISO8601DateFormatter().date(from: "2026-12-04T01:05:30Z")!

        XCTAssertEqual(DualCaptionsJournal.importSessions(from: sessions, into: journal, now: now), 1, "the running one waits")
        XCTAssertEqual(DualCaptionsJournal.importSessions(from: sessions, into: journal, now: now), 0, "once")
        let entry = try XCTUnwrap(journal.days().flatMap { journal.entries(on: $0) }.first)
        XCTAssertEqual(entry.text, "Hello there.\n你好。")
        XCTAssertEqual(entry.provider, DualCaptionsJournal.provider)
        XCTAssertEqual(entry.steps, ["translated:zh"])
        XCTAssertEqual(DualCaptionsJournal.importSessions(from: sessions, into: journal, now: now.addingTimeInterval(600)), 1, "left unfinished")
    }

    // MARK: App Group

    func testASignedGroupRenamedByTheSigningToolIsUsed() {
        let base = "group.anomaly.hex.mobile"
        XCTAssertEqual(AppGroupID.pick(from: [base], base: base) { _ in true }, base)
        let renamed = "group.anomaly.hex.mobile.ABCDE12345"
        XCTAssertEqual(AppGroupID.pick(from: [renamed], base: base) { $0 == renamed }, renamed)
        XCTAssertEqual(AppGroupID.pick(from: [], base: base) { _ in false }, base, "the simulator has no profile")
        let profile = Data("junk<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict><key>com.apple.security.application-groups</key><array><string>\(renamed)</string></array></dict></dict></plist>junk".utf8)
        XCTAssertEqual(AppGroupID.groups(inProfile: profile), [renamed])
    }

    // MARK: Journal

    private func date(_ day: Int, _ hour: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: 5))!
    }

    private var journal: VoiceJournal {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return VoiceJournal(folder: folder, calendar: calendar)
    }

    func testEntriesAreKeptByLocalDayInTheOrderSpoken() {
        let journal = journal
        journal.append(JournalEntry(id: "a", at: date(3, 23), text: "昨天", raw: nil, provider: "soniox", steps: nil, audio: nil))
        journal.append(JournalEntry(id: "b", at: date(4, 9), text: "早上 standup", raw: "嗯早上 standup", provider: "soniox", steps: ["polished"], audio: nil))
        journal.append(JournalEntry(id: "c", at: date(4, 10), text: "第二条", raw: nil, provider: "openAI", steps: nil, audio: nil))
        XCTAssertEqual(journal.days(), ["2026-12-04", "2026-12-03"])
        XCTAssertEqual(journal.entries(on: "2026-12-04").map(\.id), ["b", "c"])
        XCTAssertEqual(journal.text(on: "2026-12-04"), "[09:05] 早上 standup\n\n[10:05] 第二条")
        XCTAssertTrue(journal.markdown(on: "2026-12-04").contains("> 嗯早上 standup"))
    }

    func testAnEntryCanBeRewrittenAndRemoved() {
        let journal = journal
        journal.append(JournalEntry(id: "a", at: date(4, 9), text: "one", raw: nil, provider: "soniox", steps: nil, audio: nil))
        journal.append(JournalEntry(id: "b", at: date(4, 9), text: "two", raw: nil, provider: "soniox", steps: nil, audio: nil))
        journal.update(id: "a", on: "2026-12-04") { $0.text = "ONE"; $0.raw = "one" }
        XCTAssertEqual(journal.entries(on: "2026-12-04").map(\.text), ["ONE", "two"])
        journal.remove(id: "a", on: "2026-12-04")
        journal.remove(id: "b", on: "2026-12-04")
        XCTAssertEqual(journal.days(), [], "an emptied day is gone")
    }

    func testTheWebhookPayloadHasTheDayItsTextAndEntries() throws {
        let journal = journal
        journal.append(JournalEntry(id: "a", at: date(4, 9), text: "hello", raw: nil, provider: "soniox", steps: nil, audio: "a.wav"))
        let payload = try XCTUnwrap(journal.payload(on: "2026-12-04"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        XCTAssertEqual(object["date"] as? String, "2026-12-04")
        XCTAssertEqual(object["count"] as? Int, 1)
        XCTAssertEqual(object["text"] as? String, "[09:05] hello")
        let entries = try XCTUnwrap(object["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.first?["text"] as? String, "hello")
        XCTAssertNil(entries.first?["audio"], "file names on the iPhone mean nothing to the webhook")
    }

    func testOnlyFinishedDaysNotYetSentInFullAreOwed() {
        let journal = journal
        journal.append(JournalEntry(id: "a", at: date(2, 9), text: "x", raw: nil, provider: "soniox", steps: nil, audio: nil))
        journal.append(JournalEntry(id: "b", at: date(3, 9), text: "y", raw: nil, provider: "soniox", steps: nil, audio: nil))
        journal.append(JournalEntry(id: "c", at: date(4, 9), text: "z", raw: nil, provider: "soniox", steps: nil, audio: nil))
        XCTAssertEqual(journal.daysToPush(now: date(4, 12)), ["2026-12-02", "2026-12-03"], "today isn't finished")
        journal.pushed = ["2026-12-02": 1]
        XCTAssertEqual(journal.daysToPush(now: date(4, 12)), ["2026-12-03"])
        journal.append(JournalEntry(id: "d", at: date(2, 22), text: "late", raw: nil, provider: "field", steps: nil, audio: nil))
        XCTAssertEqual(journal.daysToPush(now: date(4, 12)), ["2026-12-02", "2026-12-03"], "a day that grew is sent again")
    }

    func testOldRecordingsAreDeletedAndTheirTextStays() throws {
        let journal = journal
        let recording = folder.appendingPathComponent("r.wav")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(count: 10).write(to: recording)
        let old = try XCTUnwrap(journal.keepAudio(recording, id: "a", at: date(1, 9)))
        _ = journal.keepAudio(recording, id: "b", at: date(4, 9))
        journal.append(JournalEntry(id: "a", at: date(1, 9), text: "kept", raw: nil, provider: "soniox", steps: nil, audio: old))
        journal.pruneAudio(olderThan: 2, now: date(4, 12))
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.audioFolder(for: "2026-12-01")!.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: journal.audioFolder(for: "2026-12-04")!.appendingPathComponent("b.wav").path))
        XCTAssertEqual(journal.entries(on: "2026-12-01").map(\.text), ["kept"])
    }
}
