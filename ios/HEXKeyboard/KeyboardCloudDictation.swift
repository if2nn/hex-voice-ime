import Foundation
import Translation

/// The cloud services in the keyboard's dictation: which speech service hears a recording, the
/// language model's cleanup and translation as the pipeline's steps, and the journal.
@MainActor
enum KeyboardCloud {
    struct Heard {
        var text: String
        var language: SpeechLanguage
        var engine: String
        var provider: SpeechProvider
        /// Soniox's translation, made while it transcribed.
        var translation: String?
    }

    struct NothingHeard: NoSpeechError {
        var meansNoSpeech: Bool { true }
    }

    nonisolated private static func log(_ message: String) {
        KeyboardProbeLog.shared.write(message)
    }

    /// Soniox's target for this dictation: Translate is on and Soniox is the translator.
    private static func sonioxTarget(_ settings: CloudSettings) -> String? {
        let translation = DictationTranslationSettings()
        guard settings.translatesWithSoniox, translation.isEnabled else { return nil }
        return Locale.Language(identifier: translation.targetLanguage).minimalIdentifier
    }

    /// A real-time stream for a capture that just started, when Soniox is the speech service.
    static func startStream(sampleRate: Double, terms: [String]) -> SonioxStream? {
        let settings = CloudSettings()
        guard settings.activeSpeechProvider == .soniox else { return nil }
        let configuration = SonioxStream.Configuration(
            settings: settings, terms: terms, translationTarget: sonioxTarget(settings)
        )
        let stream = SonioxStream(configuration: configuration, sampleRate: sampleRate, log: { log($0) })
        stream.start()
        log("soniox: stream opened, model \(configuration.model), \(Int(sampleRate)) Hz in")
        return stream
    }

    /// The recording's words from the chosen service: the live `stream` if it held up, else the
    /// file sent again; a service that fails both ways hands the recording to the iPhone's
    /// own recognition, so a dictation is never lost to the network.
    @available(iOS 26.0, *)
    static func transcribe(
        _ url: URL,
        stream: SonioxStream?,
        hints: [String],
        audioSeconds: Double
    ) async throws -> Heard {
        let settings = CloudSettings()
        let provider = settings.activeSpeechProvider
        guard provider != .onDevice else {
            stream?.cancel()
            return try await onDevice(url, hints: hints, audioSeconds: audioSeconds)
        }
        let started = Date()
        do {
            let transcript: CloudTranscript
            switch provider {
            case .soniox:
                let configuration = SonioxStream.Configuration(
                    settings: settings, terms: hints, translationTarget: sonioxTarget(settings)
                )
                if let stream, let live = try? await stream.finish() {
                    transcript = live
                } else {
                    log("soniox: sending the recording again from its file")
                    transcript = try await SonioxStream.transcribe(file: url, configuration: configuration, log: { log($0) })
                }
            case .openAI:
                transcript = try await OpenAITranscription.transcribe(
                    file: url, configuration: .init(settings: settings, terms: hints)
                )
            case .onDevice:
                throw CloudError("unreachable")
            }
            log(String(
                format: "cloud: %@ heard %d chars in %.2f s for %.1f s of audio",
                provider.rawValue, transcript.text.count, Date().timeIntervalSince(started), audioSeconds
            ))
            guard !transcript.text.isEmpty else { throw NothingHeard() }
            let code = transcript.language ?? settings.languageHints.first ?? "zh"
            return Heard(
                text: transcript.text,
                language: SpeechLanguage(locale: Locale(identifier: code), module: .speech),
                engine: provider == .soniox ? "Soniox \(settings.sonioxModel)" : "OpenAI-compatible \(settings.speechModel)",
                provider: provider,
                translation: transcript.translation
            )
        } catch let error as NothingHeard {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log("cloud: \(provider.rawValue) failed (\(error.localizedDescription)), using this iPhone's recognition")
            CloudStatus.note("\(provider.name): \(error.localizedDescription)")
            do {
                return try await onDevice(url, hints: hints, audioSeconds: audioSeconds)
            } catch let local {
                log("cloud: on-device recognition failed too (\(local.localizedDescription))")
                // What was said isn't lost with the two failures: Journal can try it again.
                if VoiceJournal().keepUnheard(url) {
                    log("cloud: recording kept for Journal to try again")
                    throw CloudError(String(localized: "Not transcribed. The recording is in Hex › Journal."))
                }
                throw error
            }
        }
    }

    @available(iOS 26.0, *)
    private static func onDevice(_ url: URL, hints: [String], audioSeconds: Double) async throws -> Heard {
        let (text, language, engine) = try await KeyboardTranscription.transcribe(url, hints: hints, audioSeconds: audioSeconds)
        return Heard(text: text, language: language, engine: engine, provider: .onDevice, translation: nil)
    }

    /// The pipeline's translation step: Soniox's translation when it made one, else the
    /// language model; nil (Apple's on-device translation) when neither is set up.
    static func translationEngine(for heard: Heard) -> TranslationEngine? {
        let settings = CloudSettings()
        guard heard.translation != nil || settings.hasLanguageModel else { return nil }
        let ready = heard.translation
        return TranslationEngine(
            status: { _, _ in .installed },
            translate: { text, _, target in
                if let ready { return ready }
                return try await LanguageModelClient.translate(text, to: target.minimalIdentifier, settings: settings)
            }
        )
    }

    /// The language Translate should treat the dictation as spoken in. Cloud services hear
    /// mixed speech, so theirs is never "already the target": the translator decides.
    static func translationSource(for heard: Heard) -> Locale.Language {
        heard.provider == .onDevice ? heard.language.locale.language : Locale.Language(identifier: "mul")
    }

    /// The pipeline's cleanup step: the language model's, in every style but Verbatim, once a
    /// model is set. A failed cleanup keeps the words as heard.
    static func refine(style: DictationStyle, polished: @escaping @MainActor (Bool) -> Void) -> ((String) async -> String)? {
        let settings = CloudSettings()
        guard settings.polishes(style) else {
            // A model's style with no model: said, never passed off as tidied.
            if style.usesLanguageModel {
                ModelOutcome.note(ran: false, message: String(localized: "No language model set up: inserted as recognised"))
            }
            return nil
        }
        return { text in
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
            do {
                let result = try await LanguageModelClient.polish(text, style: style, settings: settings)
                await polished(true)
                ModelOutcome.note(ran: true, message: String(localized: "\(style.label) by \(settings.modelName)"))
                return result
            } catch {
                log("cloud: polish failed (\(error.localizedDescription)), kept as heard")
                CloudStatus.note("Polish: \(error.localizedDescription)")
                ModelOutcome.note(ran: false, message: String(localized: "Language model failed: inserted as recognised"))
                return text
            }
        }
    }

    /// Writes a finished dictation to the journal, with its recording while Keep recordings is on.
    static func journal(
        id: String,
        text: String,
        heard: Heard,
        polished: Bool,
        translated: Bool,
        recording: URL?
    ) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let settings = CloudSettings()
        let journal = VoiceJournal()
        let now = Date()
        var steps: [String] = []
        if polished { steps.append("polished") }
        if translated { steps.append("translated:\(DictationTranslationSettings().targetLanguage)") }
        var audio: String?
        if settings.keepsAudio, let recording {
            audio = journal.keepAudio(recording, id: id, at: now)
            journal.pruneAudio(olderThan: settings.audioDays, now: now)
        }
        journal.append(JournalEntry(
            id: id,
            at: now,
            text: text,
            raw: heard.text == text ? nil : heard.text,
            provider: heard.provider.rawValue,
            steps: steps.isEmpty ? nil : steps,
            audio: audio
        ))
    }
}
