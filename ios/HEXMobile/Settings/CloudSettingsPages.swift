import SwiftUI

// MARK: - Rows

/// A labelled text field in a settings card; `secret` hides a key until tapped.
private struct CloudFieldRow: View {
    let title: String
    var prompt = ""
    var secret = false
    @Binding var text: String
    @State private var reveals = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(HexTheme.textMuted)
            HStack(spacing: 8) {
                Group {
                    if secret && !reveals {
                        SecureField(prompt, text: $text)
                    } else {
                        TextField(prompt, text: $text)
                    }
                }
                .font(.body)
                .foregroundStyle(HexTheme.textBase)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(secret ? .asciiCapable : .default)
                if secret {
                    Button {
                        reveals.toggle()
                    } label: {
                        Image(systemName: reveals ? "eye.slash" : "eye")
                            .foregroundStyle(HexTheme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(reveals ? String(localized: "Hide") : String(localized: "Show"))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
}

/// The model's name, with the service's own list to pick from: fetched once the address and
/// key are in, and again when either changes.
private struct CloudModelRow: View {
    let prompt: String
    let kind: OpenAIModels.Kind
    let base: String
    let key: String
    @Binding var model: String
    @State private var models: [String] = []
    @State private var note: String?
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                CloudFieldRow(title: String(localized: "Model"), prompt: prompt, text: $model)
                if loading {
                    ProgressView().controlSize(.small).padding(.trailing, 16)
                } else if !models.isEmpty {
                    Menu {
                        Picker(String(localized: "Model"), selection: $model) {
                            ForEach(models, id: \.self) { Text($0).tag($0) }
                        }
                    } label: {
                        Label(String(localized: "Choose"), systemImage: "chevron.up.chevron.down")
                            .font(.subheadline)
                            .padding(.trailing, 16)
                    }
                }
            }
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(HexTheme.textMuted)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }
        }
        .task(id: base + "\n" + key) {
            models = []
            note = nil
            guard !key.isEmpty else { return }
            // Still typing: wait for the address and key to settle.
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            loading = true
            defer { loading = false }
            do {
                let found = try await OpenAIModels.list(base: base, key: key, kind: kind)
                guard !Task.isCancelled else { return }
                models = found
                note = found.isEmpty
                    ? String(localized: "The service lists no model of this kind by name. Type the model's name and run the check below.")
                    : String(localized: "\(found.count) models found by name. The check below confirms the one you pick works.")
            } catch {
                guard !Task.isCancelled else { return }
                note = String(localized: "Couldn't fetch the model list (\(error.localizedDescription)). Type the model's name.")
            }
        }
    }
}

/// A multi-line prompt editor with a button back to the built-in text.
private struct CloudPromptRow: View {
    let title: String
    let builtIn: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(HexTheme.textMuted)
                Spacer()
                if text != builtIn {
                    Button(String(localized: "Use built-in")) { text = builtIn }
                        .font(.footnote)
                }
            }
            TextEditor(text: $text)
                .font(.footnote.monospaced())
                .foregroundStyle(HexTheme.textBase)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 140, maxHeight: 260)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// A button that runs a check and shows what came back under it.
private struct CloudCheckRow: View {
    let title: String
    let run: () async throws -> String
    @State private var running = false
    @State private var result: String?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                running = true
                result = nil
                Task {
                    do {
                        result = try await run()
                        failed = false
                    } catch {
                        result = error.localizedDescription
                        failed = true
                    }
                    running = false
                }
            } label: {
                HStack {
                    Text(title)
                    Spacer()
                    if running { ProgressView().controlSize(.small) }
                }
            }
            .disabled(running)
            if let result {
                Text(result)
                    .font(.footnote)
                    .foregroundStyle(failed ? Color.red : HexTheme.textMuted)
                    .textSelection(.enabled)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct CloudNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(HexTheme.textMuted)
            .padding(.horizontal, 16)
            .padding(.bottom, 2)
    }
}

private extension SpeechProvider {
    var label: String {
        switch self {
        case .soniox: "Soniox"
        case .openAI: String(localized: "OpenAI-compatible")
        case .onDevice: String(localized: "On this iPhone")
        }
    }
}

private extension TranslationProvider {
    var label: String {
        switch self {
        case .soniox: String(localized: "Soniox (as you speak)")
        case .languageModel: String(localized: "Language model")
        }
    }
}

// MARK: - Speech service

/// Settings › Speech service: who turns the keyboard's recording into words, and its key.
struct SpeechServiceSettingsPage: View {
    private let settings = CloudSettings()
    @State private var provider = CloudSettings().speechProvider
    @State private var sonioxKey = CloudSettings().sonioxKey
    @State private var sonioxModel = CloudSettings().sonioxModel
    @State private var sonioxEndpoint = CloudSettings().sonioxEndpoint
    @State private var hints = CloudSettings().languageHintsText
    @State private var speechURL = CloudSettings().speechURL
    @State private var speechKey = CloudSettings().speechKey
    @State private var speechModel = CloudSettings().speechModel
    @State private var speechPrompt = CloudSettings().speechPrompt

    var body: some View {
        SettingsPageScaffold(title: "Speech service") {
            SettingsCard {
                SettingsSegments(items: SpeechProvider.allCases, selected: provider, label: \.label) {
                    provider = $0
                    settings.speechProvider = $0
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            switch provider {
            case .soniox:
                CloudNote(text: String(localized: "Audio goes to Soniox while you speak, and the words appear as it hears them. Without a key the keyboard uses this iPhone's recognition."))
                SettingsCard {
                    CloudFieldRow(title: String(localized: "API key"), secret: true, text: $sonioxKey)
                    SettingsDivider()
                    CloudFieldRow(title: String(localized: "Model"), prompt: CloudSettings.defaultSonioxModel, text: $sonioxModel)
                    SettingsDivider()
                    CloudFieldRow(title: String(localized: "Languages you speak (codes, most used first)"), prompt: CloudSettings.defaultLanguageHints, text: $hints)
                    SettingsDivider()
                    CloudFieldRow(title: String(localized: "Address"), prompt: CloudSettings.defaultSonioxEndpoint, text: $sonioxEndpoint)
                }
                SettingsCard {
                    CloudCheckRow(title: String(localized: "Check the connection")) {
                        try await CloudChecks.soniox()
                    }
                }
            case .openAI:
                CloudNote(text: String(localized: "The recording is uploaded when you stop, to any service with OpenAI's /audio/transcriptions (OpenAI, Groq, SiliconFlow, your own Whisper server). Words appear after you stop."))
                SettingsCard {
                    CloudFieldRow(title: String(localized: "Address"), prompt: CloudSettings.defaultSpeechURL, text: $speechURL)
                    SettingsDivider()
                    CloudFieldRow(title: String(localized: "API key"), secret: true, text: $speechKey)
                    SettingsDivider()
                    CloudModelRow(
                        prompt: CloudSettings.defaultSpeechModel,
                        kind: .speech,
                        base: speechURL.isEmpty ? CloudSettings.defaultSpeechURL : speechURL,
                        key: speechKey,
                        model: $speechModel
                    )
                    SettingsDivider()
                    CloudFieldRow(title: String(localized: "Languages you speak (codes, most used first)"), prompt: CloudSettings.defaultLanguageHints, text: $hints)
                    SettingsDivider()
                    CloudFieldRow(title: String(localized: "Hint for the model (optional)"), text: $speechPrompt)
                }
                SettingsCard {
                    CloudCheckRow(title: String(localized: "Check the connection")) {
                        try await CloudChecks.transcription()
                    }
                }
            case .onDevice:
                CloudNote(text: String(localized: "Nothing leaves this iPhone. Choose the speech model in Dictation."))
            }
            if let failure = CloudStatus.last() {
                SettingsSectionHeader(title: "Last problem")
                SettingsCard {
                    Text("\(failure.at.formatted(date: .abbreviated, time: .shortened))  \(failure.message)")
                        .font(.footnote)
                        .foregroundStyle(HexTheme.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
            }
            // The keyboard's own log (recording, connections, errors; never what was said).
            if let log = CloudChecks.keyboardLog {
                SettingsSectionHeader(title: "Keyboard log")
                SettingsCard {
                    ShareLink(item: log) {
                        Label(String(localized: "Share the keyboard's log"), systemImage: "square.and.arrow.up")
                            .font(.subheadline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
            }
        }
        .onChange(of: sonioxKey) { _, value in settings.sonioxKey = value }
        .onChange(of: sonioxModel) { _, value in settings.sonioxModel = value }
        .onChange(of: sonioxEndpoint) { _, value in settings.sonioxEndpoint = value }
        .onChange(of: hints) { _, value in settings.languageHintsText = value }
        .onChange(of: speechURL) { _, value in settings.speechURL = value }
        .onChange(of: speechKey) { _, value in settings.speechKey = value }
        .onChange(of: speechModel) { _, value in settings.speechModel = value }
        .onChange(of: speechPrompt) { _, value in settings.speechPrompt = value }
    }
}

// MARK: - Language model

/// Settings › Language model: the OpenAI-compatible model behind Polish, Translate and Edit by
/// voice, and what each is told.
struct LanguageModelSettingsPage: View {
    /// The styles the model cleans up, each with its own prompt.
    static let styles = DictationStyle.offered.filter { CloudPrompts.level(for: $0) != nil }
    private let settings = CloudSettings()
    @State private var url = CloudSettings().modelURL
    @State private var key = CloudSettings().modelKey
    @State private var model = CloudSettings().modelName
    @State private var reasoning = CloudSettings().reasoning
    @State private var polishPrompts = Dictionary(uniqueKeysWithValues: LanguageModelSettingsPage.styles.map { ($0, CloudSettings().polishPrompt(for: $0) ?? "") })
    @State private var translator = CloudSettings().translationProvider
    @State private var translatePrompt = CloudSettings().translatePrompt
    @State private var showsPrompts = false

    var body: some View {
        SettingsPageScaffold(title: "Language model") {
            CloudNote(text: String(localized: "Any service with OpenAI's /chat/completions. The text you polish, translate or edit is sent to it."))
            SettingsCard {
                CloudFieldRow(title: String(localized: "Address"), prompt: CloudSettings.defaultModelURL, text: $url)
                SettingsDivider()
                CloudFieldRow(title: String(localized: "API key"), secret: true, text: $key)
                SettingsDivider()
                CloudModelRow(
                    prompt: "gpt-4o-mini",
                    kind: .language,
                    base: url.isEmpty ? CloudSettings.defaultModelURL : url,
                    key: key,
                    model: $model
                )
                SettingsDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Thinking")
                        .font(.footnote)
                        .foregroundStyle(HexTheme.textMuted)
                    SettingsSegments(items: ReasoningEffort.allCases, selected: reasoning, label: \.label) {
                        reasoning = $0
                        settings.reasoning = $0
                    }
                    Text("Cleanup is quickest with the least thinking. A model without this setting is asked again without it.")
                        .font(.footnote)
                        .foregroundStyle(HexTheme.textMuted)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            SettingsCard {
                CloudCheckRow(title: String(localized: "Try Polish on a sample")) {
                    try await LanguageModelClient.polish("嗯那个我们明天下午三点开会不对是四点然后 deadline 是周五")
                }
            }

            CloudNote(text: String(localized: "The keyboard's style decides the cleanup: Polished, Casual and Notes go through this model, Verbatim is inserted as heard. The ✦ button changes the last dictation as you tell it."))

            SettingsSectionHeader(title: "Translate")
            SettingsCard {
                SettingsSegments(items: TranslationProvider.allCases, selected: translator, label: \.label) {
                    translator = $0
                    settings.translationProvider = $0
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                CloudNote(text: String(localized: "Soniox translates only while Soniox is the speech service; otherwise the language model does. Pick the language in the keyboard's language row."))
                    .padding(.bottom, 8)
            }

            SettingsCard {
                Button {
                    showsPrompts.toggle()
                } label: {
                    SettingsLinkLabel(
                        title: String(localized: "Prompts"),
                        icon: "text.quote",
                        trailingIcon: showsPrompts ? "chevron.up" : "chevron.down"
                    )
                }
                .buttonStyle(.plain)
                if showsPrompts {
                    SettingsDivider()
                    ForEach(Self.styles, id: \.self) { style in
                        CloudPromptRow(
                            title: style.label,
                            builtIn: CloudPrompts.polish(for: style) ?? "",
                            text: Binding(
                                get: { polishPrompts[style] ?? "" },
                                set: { polishPrompts[style] = $0; settings.setPolishPrompt($0, for: style) }
                            )
                        )
                        SettingsDivider()
                    }
                    CloudPromptRow(title: String(localized: "Translate ({target_language} is the language)"), builtIn: CloudPrompts.translate, text: $translatePrompt)
                }
            }
        }
        .onChange(of: url) { _, value in settings.modelURL = value }
        .onChange(of: key) { _, value in settings.modelKey = value }
        .onChange(of: model) { _, value in settings.modelName = value }
        .onChange(of: translatePrompt) { _, value in settings.translatePrompt = value }
    }
}

// MARK: - Journal

/// Settings › Journal: what the keyboard dictated, by day, with export, the webhook and
/// kept recordings.
struct JournalSettingsPage: View {
    private let settings = CloudSettings()
    private let journal = VoiceJournal()
    @State private var days: [String] = []
    @State private var unheard: [VoiceJournal.Unheard] = []
    @State private var webhookURL = CloudSettings().webhookURL
    @State private var webhookAuthorization = CloudSettings().webhookAuthorization
    @State private var webhookAuto = CloudSettings().webhookAuto
    @State private var keepsAudio = CloudSettings().keepsAudio
    @State private var audioDays = CloudSettings().audioDays

    var body: some View {
        SettingsPageScaffold(title: "Journal") {
            CloudNote(text: String(localized: "Everything you dictate with the keyboard is kept on this iPhone, by day."))
            SettingsCard {
                if days.isEmpty {
                    Text("Nothing dictated yet")
                        .foregroundStyle(HexTheme.textMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }
                ForEach(Array(days.enumerated()), id: \.element) { index, day in
                    if index > 0 { SettingsDivider() }
                    NavigationLink {
                        JournalDayPage(day: day, journal: journal) { reload() }
                    } label: {
                        SettingsLinkLabel(title: "\(day)  ·  \(journal.entries(on: day).count)", icon: "calendar")
                    }
                    .buttonStyle(.plain)
                }
            }

            if !unheard.isEmpty {
                SettingsSectionHeader(title: "Not transcribed")
                CloudNote(text: String(localized: "Recordings no service could transcribe. Transcribe again copies the words and adds them to the journal."))
                SettingsCard {
                    ForEach(Array(unheard.enumerated()), id: \.element.id) { index, recording in
                        if index > 0 { SettingsDivider() }
                        CloudCheckRow(title: recording.at.formatted(date: .abbreviated, time: .shortened) + "  ·  " + String(localized: "Transcribe again")) {
                            let text = try await CloudChecks.retry(recording, journal: journal)
                            reload()
                            return text
                        }
                        .contextMenu {
                            Button(String(localized: "Delete"), role: .destructive) {
                                journal.removeUnheard(recording)
                                reload()
                            }
                        }
                    }
                }
            }

            SettingsSectionHeader(title: "Webhook")
            SettingsCard {
                CloudFieldRow(title: String(localized: "Address"), prompt: "https://", text: $webhookURL)
                SettingsDivider()
                CloudFieldRow(title: String(localized: "Authorization header (optional)"), prompt: "Bearer …", secret: true, text: $webhookAuthorization)
                SettingsDivider()
                SettingsToggleRow(
                    title: String(localized: "Send each finished day"),
                    detail: String(localized: "Sent the next time you open the app or use the keyboard, not at a set hour"),
                    isOn: $webhookAuto
                )
                SettingsDivider()
                CloudCheckRow(title: String(localized: "Send today now")) {
                    let today = journal.day(of: Date())
                    FeatureUsage.webhook.count()
                    try await journal.push(today)
                    return String(localized: "Sent \(journal.entries(on: today).count) dictations")
                }
            }

            SettingsSectionHeader(title: "Recordings")
            SettingsCard {
                SettingsToggleRow(
                    title: String(localized: "Keep recordings"),
                    detail: String(localized: "About 2 MB a minute; off keeps the text only"),
                    isOn: $keepsAudio
                )
                if keepsAudio {
                    SettingsDivider()
                    Stepper(value: $audioDays, in: 1...90) {
                        Text("Delete after \(audioDays) days")
                            .foregroundStyle(HexTheme.textBase)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
        .onAppear { reload() }
        .onChange(of: webhookURL) { _, value in settings.webhookURL = value }
        .onChange(of: webhookAuthorization) { _, value in settings.webhookAuthorization = value }
        .onChange(of: webhookAuto) { _, value in settings.webhookAuto = value }
        .onChange(of: keepsAudio) { _, value in settings.keepsAudio = value }
        .onChange(of: audioDays) { _, value in settings.audioDays = value }
    }

    private func reload() {
        days = journal.days()
        unheard = journal.unheard()
    }
}

/// One day's dictations, with its export and its webhook push.
private struct JournalDayPage: View {
    let day: String
    let journal: VoiceJournal
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [JournalEntry] = []
    @State private var confirmsDelete = false

    var body: some View {
        SettingsPageScaffold(title: LocalizedStringKey(day)) {
            SettingsCard {
                HStack(spacing: 0) {
                    ForEach(VoiceJournal.ExportFormat.allCases, id: \.self) { format in
                        if let url = journal.exportFile(on: day, format: format) {
                            ShareLink(item: url) {
                                Label(format.rawValue.uppercased(), systemImage: "square.and.arrow.up")
                                    .font(.subheadline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                            }
                            .simultaneousGesture(TapGesture().onEnded { FeatureUsage.journalExport.count() })
                        }
                    }
                }
                SettingsDivider()
                CloudCheckRow(title: String(localized: "Send to the webhook")) {
                    FeatureUsage.webhook.count()
                    try await journal.push(day)
                    return String(localized: "Sent \(entries.count) dictations")
                }
            }
            SettingsCard {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { SettingsDivider() }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.at.formatted(date: .omitted, time: .shortened) + "  ·  " + CloudChecks.provider(entry.provider) + (entry.steps.map { "  ·  " + CloudChecks.steps($0) } ?? ""))
                            .font(.caption)
                            .foregroundStyle(HexTheme.textMuted)
                        Text(entry.text)
                            .foregroundStyle(HexTheme.textBase)
                            .textSelection(.enabled)
                        if let raw = entry.raw, raw != entry.text {
                            Text(raw)
                                .font(.footnote)
                                .foregroundStyle(HexTheme.textMuted)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .contextMenu {
                        Button(String(localized: "Copy")) { UIPasteboard.general.string = entry.text }
                        Button(String(localized: "Delete"), role: .destructive) {
                            journal.remove(id: entry.id, on: day)
                            reload()
                        }
                    }
                }
            }
            Button(String(localized: "Delete this day"), role: .destructive) { confirmsDelete = true }
                .padding(.horizontal, 16)
                .confirmationDialog(String(localized: "Delete this day's dictations and recordings?"), isPresented: $confirmsDelete, titleVisibility: .visible) {
                    Button(String(localized: "Delete"), role: .destructive) {
                        journal.removeDay(day)
                        changed()
                        dismiss()
                    }
                }
        }
        .onAppear { reload() }
    }

    private func reload() {
        entries = journal.entries(on: day)
        changed()
    }
}

// MARK: - Checks

/// The settings pages' connection checks: a second of silence to the speech service, which
/// proves the address, key and model without a microphone.
enum CloudChecks {
    private static func silence() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-check.wav")
        let samples = 16_000
        var data = WAVFile.header(sampleRate: 16_000, byteCount: samples * 2)
        data.append(Data(count: samples * 2))
        try data.write(to: url, options: .atomic)
        return url
    }

    @MainActor
    static func soniox() async throws -> String {
        guard !CloudSettings().sonioxKey.isEmpty else { throw CloudError(String(localized: "Enter the API key first")) }
        _ = try await SonioxStream.transcribe(file: silence(), configuration: .init())
        return String(localized: "Connected: Soniox accepted the key and model")
    }

    /// A kept recording through the chosen speech service; its words go to today's journal.
    static func retry(_ recording: VoiceJournal.Unheard, journal: VoiceJournal) async throws -> String {
        let settings = CloudSettings()
        let transcript: CloudTranscript
        switch settings.activeSpeechProvider {
        case .soniox:
            transcript = try await SonioxStream.transcribe(file: recording.url, configuration: .init())
        case .openAI:
            transcript = try await OpenAITranscription.transcribe(file: recording.url, configuration: .init(settings: settings, terms: []))
        case .onDevice:
            throw CloudError(String(localized: "Set a speech service first"))
        }
        guard !transcript.text.isEmpty else { throw CloudError(String(localized: "No speech in this recording")) }
        journal.append(JournalEntry(
            id: UUID().uuidString, at: recording.at, text: transcript.text, raw: nil,
            provider: settings.activeSpeechProvider.rawValue, steps: ["retried"], audio: nil
        ))
        journal.removeUnheard(recording)
        await MainActor.run { UIPasteboard.general.string = transcript.text }
        return String(localized: "Copied") + ": " + transcript.text
    }

    static var keyboardLog: URL? {
        let url = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)?
            .appendingPathComponent("keyboard-capture-probe.log")
        return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    /// `polished, translated:en` as words.
    static func steps(_ steps: [String]) -> String {
        steps.map { step in
            if step == "polished" { return String(localized: "Polish") }
            if step == "edited" { return String(localized: "Edit by voice") }
            if step == "retried" { return String(localized: "Transcribed again") }
            if step.hasPrefix("translated:") { return String(localized: "Translate") + " → " + step.dropFirst("translated:".count) }
            return step
        }.joined(separator: ", ")
    }

    static func provider(_ id: String) -> String {
        id == DualCaptionsJournal.provider ? String(localized: "Live captions") : SpeechProvider(rawValue: id)?.name ?? id
    }

    static func transcription() async throws -> String {
        _ = try await OpenAITranscription.transcribe(file: silence(), configuration: .init(settings: CloudSettings(), terms: []))
        return String(localized: "Connected: the service accepted the recording")
    }
}

extension ReasoningEffort {
    var label: String {
        switch self {
        case .automatic: String(localized: "Default")
        case .minimal: String(localized: "Minimal")
        case .low: String(localized: "Low")
        case .medium: String(localized: "Medium")
        case .high: String(localized: "High")
        }
    }
}

// MARK: - Chinese keyboard

/// The nine-key keyboard's page: fuzzy pinyin, and Jev (TypeSafe) to order its candidates
/// and to find the journal's names and terms for the vocabulary.
struct PinyinSettingsPage: View {
    @State private var fuzzy = CloudSettings().fuzzyPinyin
    @State private var key = CloudSettings().jevKey
    @State private var address = CloudSettings().jevURL
    @State private var model = CloudSettings().jevModel
    @State private var reranks = CloudSettings().jevReranks
    @State private var learnedCount = PinyinLearnedStore().load().phrases.count
    @State private var terms = CustomVocabularySettings().terms

    /// Jev's probability from which a word joins the vocabulary.
    static let termThreshold = 0.7

    var body: some View {
        SettingsPageScaffold(title: "Chinese keyboard") {
            CloudNote(text: String(localized: "The 拼 key on the dictation bar opens the Chinese nine-key keyboard; its microphone key brings the bar back and 英 the English keyboard."))
            SettingsCard {
                SettingsToggleRow(
                    title: String(localized: "Fuzzy pinyin"),
                    detail: String(localized: "z/zh, c/ch, s/sh, an/ang, en/eng and in/ing count as the same"),
                    isOn: $fuzzy
                )
            }

            SettingsSectionHeader(title: "Jev (TypeSafe)")
            SettingsCard {
                CloudFieldRow(title: String(localized: "API key"), secret: true, text: $key)
                SettingsDivider()
                CloudFieldRow(title: String(localized: "Address"), prompt: JevClient.defaultBase, text: $address)
                SettingsDivider()
                CloudFieldRow(title: String(localized: "Model"), prompt: JevClient.defaultModel, text: $model)
                SettingsDivider()
                CloudCheckRow(title: String(localized: "Try it")) {
                    guard let jev = CloudSettings().jev else { throw CloudError(String(localized: "Enter a key first")) }
                    try await JevClient.check(jev)
                    return String(localized: "Jev answered")
                }
            }
            SettingsCard {
                SettingsToggleRow(
                    title: String(localized: "Order candidates with Jev"),
                    detail: String(localized: "Sends the pinyin you type, its candidates and the 40 characters before the cursor to TypeSafe. Candidates show at once in the keyboard’s own order and reorder when Jev answers."),
                    isOn: $reranks
                )
                .disabled(key.isEmpty)
            }

            SettingsSectionHeader(title: "Vocabulary")
            SettingsCard {
                CloudCheckRow(title: String(localized: "Find names and terms in the journal")) {
                    let added = try await Self.learnFromJournal()
                    terms = CustomVocabularySettings().terms
                    learnedCount = PinyinLearnedStore().load().phrases.count
                    return added.isEmpty ? String(localized: "Nothing new found") : String(localized: "Added: \(added.joined(separator: "、"))")
                }
            }
            CloudNote(text: String(localized: "Words the last 30 days of the journal keep saying are sent to Jev with the sentence they were in; the ones it takes for names or terms join the vocabulary, for dictation and for the nine-key keyboard. \(terms.count) terms in the vocabulary, \(learnedCount) phrases the keyboard learned."))
            if !terms.isEmpty {
                SettingsCard {
                    ForEach(Array(terms.enumerated()), id: \.offset) { index, term in
                        if index > 0 { SettingsDivider() }
                        HStack {
                            Text(term).foregroundStyle(HexTheme.textBase)
                            Spacer()
                            Button {
                                var all = CustomVocabularySettings().terms
                                all.removeAll { $0 == term }
                                CustomVocabularySettings().terms = all
                                terms = all
                            } label: {
                                Image(systemName: "xmark").foregroundStyle(HexTheme.textMuted)
                            }
                            .accessibilityLabel(String(localized: "Remove"))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                    }
                }
            }
        }
        .onChange(of: fuzzy) { CloudSettings().fuzzyPinyin = fuzzy }
        .onChange(of: key) {
            CloudSettings().jevKey = key
            if key.isEmpty { reranks = false }
        }
        .onChange(of: address) { CloudSettings().jevURL = address }
        .onChange(of: model) { CloudSettings().jevModel = model }
        .onChange(of: reranks) { CloudSettings().jevReranks = reranks }
    }

    /// Asks Jev about the journal's repeated words and keeps the ones it takes for names
    /// or terms; returns what was added.
    static func learnFromJournal(
        journal: VoiceJournal = VoiceJournal(),
        vocabulary: CustomVocabularySettings = CustomVocabularySettings(),
        store: PinyinLearnedStore = PinyinLearnedStore(),
        engine: PinyinEngine? = .bundled,
        session: URLSession = .shared
    ) async throws -> [String] {
        guard let jev = CloudSettings().jev else { throw CloudError(String(localized: "Enter a key first")) }
        let texts = journal.days().suffix(30).flatMap { journal.entries(on: $0).map(\.text) }
        let found = VocabularyMiner.candidates(in: texts, known: { engine?.knows($0) ?? false }, existing: vocabulary.terms)
        guard !found.isEmpty else { return [] }
        FeatureUsage.jevWords.count()
        let answers = try await JevClient.judge(found.map { ($0.term, $0.sentence) }, configuration: jev, session: session)
        let added = zip(found, answers).filter { ($0.1 ?? 0) >= termThreshold }.map(\.0.term)
        guard !added.isEmpty else { return [] }
        vocabulary.terms = vocabulary.terms + added
        vocabulary.isEnabled = true
        var learned = store.load()
        for term in added {
            guard let reading = engine?.reading(of: term), !(engine?.has(term, syllables: reading) ?? true) else { continue }
            learned.record(term, syllables: reading, inDictionary: false)
        }
        store.save(learned)
        return added
    }
}
