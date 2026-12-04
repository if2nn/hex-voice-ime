import DualKit
import SwiftUI

/// Home's way into live captions (Dual): the other apps' sound, transcribed and translated
/// by Soniox in a floating caption window. The keyboard has no part in it.
struct DualCaptionsCard: View {
    @State private var showsCaptions = false

    var body: some View {
        if #available(iOS 26.0, *) {
            SettingsCard {
                Button {
                    showsCaptions = true
                } label: {
                    SettingsLinkLabel(title: String(localized: "Live captions"), icon: "captions.bubble")
                }
                .buttonStyle(.plain)
            }
            .fullScreenCover(isPresented: $showsCaptions, onDismiss: { DualCaptionsJournal.importSessions() }) {
                DualRootView()
                    .overlay(alignment: .topTrailing) {
                        Button {
                            showsCaptions = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title2)
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(.white)
                                .padding(12)
                        }
                        .accessibilityLabel(String(localized: "Close"))
                    }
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
