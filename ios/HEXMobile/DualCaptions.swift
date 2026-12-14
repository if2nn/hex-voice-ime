import DualKit
import SwiftUI

/// Live captions (Dual) as one of the home screen's pages.
struct DualCaptionsSettingsPage: View {
    private var captionModel: CaptionModel? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-caption-model") {
            return CaptionModel(name: "本地测试模型") { _, text in
                try await Task.sleep(for: .seconds(1))
                let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
                let sentence = object?["sentence"] as? String ?? ""
                if sentence.contains("Hello") { return "各位好，欢迎再次收看。" }
                if sentence.contains("Today") { return "今天的主题是河流。" }
                return "水流途经多远？"
            }
        }
        #endif
        let settings = CloudSettings()
        guard settings.hasLanguageModel else { return nil }
        let config = LanguageModelClient.Configuration(settings: settings)
        return CaptionModel(name: config.model) { system, text in
            try await LanguageModelClient.complete(system: system, text: text, configuration: config)
        }
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            DualCaptionsPage(model: captionModel)
                .toolbarBackground(HexTheme.bgDeep, for: .navigationBar)
                .onDisappear { DualCaptionsJournal.importSessions() }
        } else {
            SettingsPageScaffold(title: "Live captions") {
                Text("Live captions need iOS 26 or later.")
                    .foregroundStyle(HexTheme.textMuted)
            }
        }
    }
}

/// The caption sessions the broadcast extension saved, as entries of the daily journal, so
/// the day's export and webhook carry them with the dictations.
nonisolated enum DualCaptionsJournal {
    struct Session: Decodable {
        struct Line: Decodable {
            let lane: String
            let text: String
        }
        let id: String
        let started: Date
        let updated: Date
        let ended: Date?
        let target: String
        let lines: [Line]
    }

    static let provider = "captions"

    /// A session's text: each original sentence, its translation on the next line.
    static func text(_ session: Session) -> String {
        session.lines.map(\.text).joined(separator: "\n")
    }

    /// A finished session (or one not written to for two minutes) that isn't in the journal.
    static func entry(for session: Session, now: Date = Date()) -> JournalEntry? {
        guard session.ended != nil || now.timeIntervalSince(session.updated) > 120 else { return nil }
        let text = text(session)
        guard !text.isEmpty else { return nil }
        let translated = session.lines.contains { $0.lane == "translation" }
        return JournalEntry(
            id: "captions-" + session.id, at: session.started, text: text, raw: nil,
            provider: provider, steps: translated ? ["translated:" + session.target] : nil, audio: nil
        )
    }

    @discardableResult
    static func importSessions(
        from folder: URL? = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)?
            .appendingPathComponent("Sessions", isDirectory: true),
        into journal: VoiceJournal = VoiceJournal(),
        now: Date = Date()
    ) -> Int {
        guard let folder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return 0 }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var added = 0
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file), data.count <= 8_000_000,
                  let session = try? decoder.decode(Session.self, from: data),
                  let entry = entry(for: session, now: now) else { continue }
            let day = journal.day(of: entry.at)
            guard !journal.entries(on: day).contains(where: { $0.id == entry.id }) else { continue }
            journal.append(entry)
            added += 1
        }
        return added
    }
}
