import Foundation

/// Where a dictation's audio becomes text.
nonisolated enum SpeechProvider: String, CaseIterable, Identifiable, Sendable {
    /// Soniox's real-time WebSocket API: words arrive while you speak.
    case soniox
    /// Any server with OpenAI's `/audio/transcriptions`: the recording is uploaded once you stop.
    case openAI
    /// Hex's own on-device recognition (Apple Speech or Parakeet).
    case onDevice

    var id: String { rawValue }

    var name: String {
        switch self {
        case .soniox: String(localized: "Soniox (real-time)")
        case .openAI: String(localized: "OpenAI-compatible transcription")
        case .onDevice: String(localized: "On this iPhone (Apple Speech)")
        }
    }
}

/// What turns a dictation into another language.
nonisolated enum TranslationProvider: String, CaseIterable, Identifiable, Sendable {
    /// Soniox translates while it transcribes; only with `SpeechProvider.soniox`.
    case soniox
    /// The language model, after the transcription.
    case languageModel

    var id: String { rawValue }

    var name: String {
        switch self {
        case .soniox: String(localized: "Soniox (real-time)")
        case .languageModel: String(localized: "Language model")
        }
    }
}

/// The cloud services' settings, in the App Group so the keyboard reads what the app saves.
/// API keys are kept here too: a keychain group can't be shared by a build re-signed with a
/// personal team, and the App Group's container is the app's own sandbox.
nonisolated struct CloudSettings: @unchecked Sendable {
    private enum Key {
        static let speechProvider = "cloud.speech.provider"
        static let sonioxKey = "cloud.soniox.key"
        static let sonioxModel = "cloud.soniox.model"
        static let sonioxEndpoint = "cloud.soniox.endpoint"
        static let languageHints = "cloud.speech.languageHints"
        static let speechURL = "cloud.openaiSpeech.url"
        static let speechKey = "cloud.openaiSpeech.key"
        static let speechModel = "cloud.openaiSpeech.model"
        static let speechPrompt = "cloud.openaiSpeech.prompt"
        static let modelURL = "cloud.llm.url"
        static let modelKey = "cloud.llm.key"
        static let modelName = "cloud.llm.model"
        static let reasoning = "cloud.llm.reasoning"
        static let polishPrompt = "cloud.llm.polishPrompt"
        static let translatePrompt = "cloud.llm.translatePrompt"
        static let translationProvider = "cloud.translation.provider"
        static let webhookURL = "cloud.webhook.url"
        static let barPunctuation = "bar.punctuation"
        static let precisePinyin = "pinyin.precise"
        static let pinyinLetters = "pinyin.letters"
        static let returnBreaksLine = "return.breaksLine"
        static let jevKey = "jev.key"
        static let jevURL = "jev.url"
        static let jevModel = "jev.model"
        static let jevReranks = "jev.reranks"
        static let webhookHeader = "cloud.webhook.authorization"
        static let webhookAuto = "cloud.webhook.auto"
        static let keepsAudio = "cloud.journal.keepsAudio"
        static let audioDays = "cloud.journal.audioDays"
    }

    static let defaultSonioxModel = "stt-rt-v6"
    static let defaultSonioxEndpoint = "wss://stt-rt.soniox.com/transcribe-websocket"
    static let defaultSpeechURL = "https://api.openai.com/v1"
    static let defaultSpeechModel = "whisper-1"
    static let defaultModelURL = "https://api.openai.com/v1"
    static let defaultLanguageHints = "zh, en"
    static let defaultAudioDays = 7

    static let defaultTranslatePrompt = CloudPrompts.translate

    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup)) {
        self.defaults = defaults
    }

    // MARK: Kept across reinstalls

    /// The service settings the app also keeps in its keychain: iOS empties the App Group's
    /// container when Hex is deleted, or when a re-signed build gets a different group.
    static let keptKeys = [
        Key.speechProvider, Key.sonioxKey, Key.sonioxModel, Key.sonioxEndpoint, Key.languageHints,
        Key.speechURL, Key.speechKey, Key.speechModel, Key.modelURL, Key.modelKey, Key.modelName,
        Key.reasoning, Key.jevKey, Key.jevURL, Key.jevModel, Key.webhookURL, Key.webhookHeader,
    ]
    private static let seededKey = "cloud.kept.seeded"

    /// Called by the app when it comes forward. A container that has never been seeded takes
    /// what the keychain holds; after that the keychain follows the settings, so a key the
    /// owner clears stays cleared.
    func syncKept(read: () -> [String: String]?, write: ([String: String]) -> Void) {
        guard let defaults else { return }
        if !defaults.bool(forKey: Self.seededKey) {
            for (key, value) in read() ?? [:] where Self.keptKeys.contains(key) && defaults.string(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
            defaults.set(true, forKey: Self.seededKey)
        }
        var kept: [String: String] = [:]
        for key in Self.keptKeys { kept[key] = defaults.string(forKey: key) }
        if kept != read() ?? [:] { write(kept) }
    }

    private func string(_ key: String, default value: String = "") -> String {
        let stored = defaults?.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? value : stored
    }

    private func set(_ value: String, _ key: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { defaults?.removeObject(forKey: key) } else { defaults?.set(trimmed, forKey: key) }
    }

    // MARK: Speech

    var speechProvider: SpeechProvider {
        get { defaults?.string(forKey: Key.speechProvider).flatMap(SpeechProvider.init) ?? .soniox }
        nonmutating set { defaults?.set(newValue.rawValue, forKey: Key.speechProvider) }
    }

    /// The provider a dictation uses: the chosen one once it has what it needs, else on-device,
    /// so the keyboard dictates before any key is entered.
    var activeSpeechProvider: SpeechProvider {
        switch speechProvider {
        case .soniox: sonioxKey.isEmpty ? .onDevice : .soniox
        case .openAI: speechKey.isEmpty && speechURL == Self.defaultSpeechURL ? .onDevice : .openAI
        case .onDevice: .onDevice
        }
    }

    var sonioxKey: String {
        get { string(Key.sonioxKey) }
        nonmutating set { set(newValue, Key.sonioxKey) }
    }

    var sonioxModel: String {
        get { string(Key.sonioxModel, default: Self.defaultSonioxModel) }
        nonmutating set { set(newValue, Key.sonioxModel) }
    }

    var sonioxEndpoint: String {
        get { string(Key.sonioxEndpoint, default: Self.defaultSonioxEndpoint) }
        nonmutating set { set(newValue, Key.sonioxEndpoint) }
    }

    /// Comma-separated language codes the speech is expected in (`zh, en`).
    var languageHintsText: String {
        get { defaults?.string(forKey: Key.languageHints) ?? Self.defaultLanguageHints }
        nonmutating set { defaults?.set(newValue, forKey: Key.languageHints) }
    }

    var languageHints: [String] {
        languageHintsText.split(whereSeparator: { ",， ;".contains($0) })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    var speechURL: String {
        get { string(Key.speechURL, default: Self.defaultSpeechURL) }
        nonmutating set { set(newValue, Key.speechURL) }
    }

    var speechKey: String {
        get { string(Key.speechKey) }
        nonmutating set { set(newValue, Key.speechKey) }
    }

    var speechModel: String {
        get { string(Key.speechModel, default: Self.defaultSpeechModel) }
        nonmutating set { set(newValue, Key.speechModel) }
    }

    /// OpenAI's `prompt`: words and style the transcription should follow.
    var speechPrompt: String {
        get { string(Key.speechPrompt) }
        nonmutating set { set(newValue, Key.speechPrompt) }
    }

    // MARK: Language model

    var modelURL: String {
        get { string(Key.modelURL, default: Self.defaultModelURL) }
        nonmutating set { set(newValue, Key.modelURL) }
    }

    var modelKey: String {
        get { string(Key.modelKey) }
        nonmutating set { set(newValue, Key.modelKey) }
    }

    var modelName: String {
        get { string(Key.modelName) }
        nonmutating set { set(newValue, Key.modelName) }
    }

    var hasLanguageModel: Bool { !modelName.isEmpty && !modelURL.isEmpty }

    /// The language model's system prompt for the bar's `style`: your own, or the built-in
    /// one while yours is empty; nil for Verbatim, which the model never sees. The dictation
    /// reaches it between `<transcript>` tags.
    func polishPrompt(for style: DictationStyle) -> String? {
        guard let builtIn = CloudPrompts.polish(for: style) else { return nil }
        return string(Key.polishPrompt + "." + style.rawValue, default: builtIn)
    }

    func setPolishPrompt(_ prompt: String, for style: DictationStyle) {
        guard let builtIn = CloudPrompts.polish(for: style) else { return }
        set(prompt == builtIn ? "" : prompt, Key.polishPrompt + "." + style.rawValue)
    }

    /// How hard the model thinks, as `reasoning_effort`; `.automatic` sends nothing.
    var reasoning: ReasoningEffort {
        get { ReasoningEffort(rawValue: string(Key.reasoning)) ?? .automatic }
        nonmutating set { set(newValue == .automatic ? "" : newValue.rawValue, Key.reasoning) }
    }

    /// The dictation bar's punctuation keys, the first ones shown first: Chinese and English
    /// marks until you set your own.
    static let defaultBarPunctuation = "，。？！、：,.?!@"
    static let barPunctuationLimit = 12

    /// One key per character, spaces and repeats dropped.
    static func punctuationKeys(_ text: String) -> [String] {
        var seen = Set<Character>()
        return text.filter { !$0.isWhitespace && seen.insert($0).inserted }
            .prefix(barPunctuationLimit).map { String($0) }
    }

    var barPunctuation: String {
        get { string(Key.barPunctuation, default: Self.defaultBarPunctuation) }
        nonmutating set { set(newValue == Self.defaultBarPunctuation ? "" : newValue, Key.barPunctuation) }
    }

    /// The nine-key keyboard hears zh/z, ch/c, sh/s, ang/an, eng/en and ing/in as the same.
    /// On until switched off.
    /// The Chinese keyboard's keys: 26 letters (whole pinyin) rather than the nine phone keys.
    var pinyinLetters: Bool {
        get { defaults?.bool(forKey: Key.pinyinLetters) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Key.pinyinLetters) }
    }

    var fuzzyPinyin: Bool {
        get { !(defaults?.bool(forKey: Key.precisePinyin) ?? false) }
        nonmutating set { defaults?.set(!newValue, forKey: Key.precisePinyin) }
    }

    // MARK: Return

    /// In a field whose return key sends (a chat's), the key sends, blue, and holding it
    /// starts a new line; off, the key starts a new line and holding it sends.
    var returnSends: Bool {
        get { !(defaults?.bool(forKey: Key.returnBreaksLine) ?? false) }
        nonmutating set { defaults?.set(!newValue, forKey: Key.returnBreaksLine) }
    }

    /// A line break a sending field keeps as text: a plain "\n" there is the send itself.
    static let lineBreakInSendingField = "\u{2028}"

    // MARK: Jev

    var jevKey: String {
        get { string(Key.jevKey) }
        nonmutating set { set(newValue, Key.jevKey) }
    }

    var jevURL: String {
        get { string(Key.jevURL, default: JevClient.defaultBase) }
        nonmutating set { set(newValue == JevClient.defaultBase ? "" : newValue, Key.jevURL) }
    }

    var jevModel: String {
        get { string(Key.jevModel, default: JevClient.defaultModel) }
        nonmutating set { set(newValue == JevClient.defaultModel ? "" : newValue, Key.jevModel) }
    }

    /// Nil until a key is entered.
    var jev: JevClient.Configuration? {
        jevKey.isEmpty ? nil : JevClient.Configuration(base: jevURL, key: jevKey, model: jevModel)
    }

    /// The nine-key keyboard sends what is typed, its candidates and the text before the
    /// cursor to Jev to order the candidates. Off until switched on, and only with a key.
    var jevReranks: Bool {
        get { defaults?.bool(forKey: Key.jevReranks) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Key.jevReranks) }
    }

    var barPunctuationKeys: [String] {
        let keys = Self.punctuationKeys(barPunctuation)
        return keys.isEmpty ? Self.punctuationKeys(Self.defaultBarPunctuation) : keys
    }

    /// The model cleans up each dictation in `style` before it is inserted.
    func polishes(_ style: DictationStyle) -> Bool {
        hasLanguageModel && CloudPrompts.level(for: style) != nil
    }

    /// `{language}` stands for the target's English name.
    var translatePrompt: String {
        get { string(Key.translatePrompt, default: Self.defaultTranslatePrompt) }
        nonmutating set { set(newValue == Self.defaultTranslatePrompt ? "" : newValue, Key.translatePrompt) }
    }

    // MARK: Translation

    var translationProvider: TranslationProvider {
        get { defaults?.string(forKey: Key.translationProvider).flatMap(TranslationProvider.init) ?? .languageModel }
        nonmutating set { defaults?.set(newValue.rawValue, forKey: Key.translationProvider) }
    }

    /// Soniox translates this dictation as it transcribes it.
    var translatesWithSoniox: Bool {
        translationProvider == .soniox && activeSpeechProvider == .soniox
    }

    // MARK: Journal

    var webhookURL: String {
        get { string(Key.webhookURL) }
        nonmutating set { set(newValue, Key.webhookURL) }
    }

    /// The webhook request's `Authorization` header, as typed (`Bearer …`); empty sends none.
    var webhookAuthorization: String {
        get { string(Key.webhookHeader) }
        nonmutating set { set(newValue, Key.webhookHeader) }
    }

    /// Finished days are pushed by themselves the next time the app or keyboard opens.
    var webhookAuto: Bool {
        get { defaults?.object(forKey: Key.webhookAuto) as? Bool ?? true }
        nonmutating set { defaults?.set(newValue, forKey: Key.webhookAuto) }
    }

    var keepsAudio: Bool {
        get { defaults?.bool(forKey: Key.keepsAudio) ?? false }
        nonmutating set { defaults?.set(newValue, forKey: Key.keepsAudio) }
    }

    var audioDays: Int {
        get { max(1, defaults?.object(forKey: Key.audioDays) as? Int ?? Self.defaultAudioDays) }
        nonmutating set { defaults?.set(newValue, forKey: Key.audioDays) }
    }
}

/// A cloud call that didn't work, in words for the diagnostics log and the app. Never carries
/// dictated text.
nonisolated struct CloudError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    /// `status` and the start of the server's own explanation.
    static func http(_ status: Int, body: Data) -> CloudError {
        var detail = String(data: body.prefix(300), encoding: .utf8) ?? ""
        if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            if let error = object["error"] as? [String: Any], let message = error["message"] as? String {
                detail = message
            } else if let message = object["error"] as? String ?? object["message"] as? String {
                detail = message
            }
        }
        return CloudError("HTTP \(status) \(detail.prefix(200))")
    }
}

/// The last cloud call that failed, for the app's diagnostics: which service and why, never
/// what was said.
/// What the language model did with the dictation being inserted: the keyboard says so in
/// its bar, so text that went through the model is told from text that didn't.
nonisolated enum ModelOutcome {
    private static let key = "cloud.modelOutcome"

    static func note(ran: Bool, message: String, defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup)) {
        defaults?.set(["ran": ran, "message": message, "at": Date().timeIntervalSince1970], forKey: key)
    }

    /// The outcome noted in the last minute, once.
    static func take(now: Date = Date(), defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup)) -> (ran: Bool, message: String)? {
        guard let value = defaults?.dictionary(forKey: key), let message = value["message"] as? String,
              let ran = value["ran"] as? Bool, let at = value["at"] as? Double else { return nil }
        defaults?.removeObject(forKey: key)
        return now.timeIntervalSince1970 - at < 60 ? (ran, message) : nil
    }
}

nonisolated enum CloudStatus {
    private static let key = "cloud.lastFailure"

    static func note(_ message: String, defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup)) {
        defaults?.set(["message": message, "at": Date().timeIntervalSince1970], forKey: key)
    }

    static func last(defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup)) -> (message: String, at: Date)? {
        guard let value = defaults?.dictionary(forKey: key), let message = value["message"] as? String,
              let at = value["at"] as? Double else { return nil }
        return (message, Date(timeIntervalSince1970: at))
    }
}
