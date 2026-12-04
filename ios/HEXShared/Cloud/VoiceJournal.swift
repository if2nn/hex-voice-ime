import Foundation

/// One dictation the keyboard inserted.
nonisolated struct JournalEntry: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var at: Date
    /// What was inserted.
    var text: String
    /// What the speech service heard, when cleanup or translation changed it.
    var raw: String?
    /// The speech service (`soniox`, `openAI`, `onDevice`).
    var provider: String
    /// `polished`, `translated:<language>`, or both, in the order they ran.
    var steps: [String]?
    /// The kept recording's file name in the day's audio folder.
    var audio: String?
}

/// Everything dictated through the keyboard, kept on the iPhone by day: one JSON Lines file per
/// local calendar day in the App Group, which the keyboard appends to and the app reads,
/// exports and pushes to a webhook. The only place dictated text is stored.
nonisolated struct VoiceJournal: @unchecked Sendable {
    let folder: URL?
    private let calendar: Calendar

    init(
        folder: URL? = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)?
            .appendingPathComponent("journal", isDirectory: true),
        calendar: Calendar = .current
    ) {
        self.folder = folder
        self.calendar = calendar
    }

    // MARK: Days

    /// `2026-12-04`, in the iPhone's time zone.
    func day(of date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func file(for day: String) -> URL? {
        folder?.appendingPathComponent("\(day).jsonl")
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Days with entries, newest first.
    func days() -> [String] {
        guard let folder,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return [] }
        return names.filter { $0.hasSuffix(".jsonl") }.map { String($0.dropLast(6)) }.sorted(by: >)
    }

    func entries(on day: String) -> [JournalEntry] {
        guard let file = file(for: day), let data = try? Data(contentsOf: file) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? Self.decoder.decode(JournalEntry.self, from: $0) }
    }

    // MARK: Writing

    func append(_ entry: JournalEntry) {
        guard let folder, let file = file(for: day(of: entry.at)),
              var line = try? Self.encoder.encode(entry) else { return }
        line.append(UInt8(ascii: "\n"))
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: file) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            try? handle.close()
        } else {
            try? line.write(to: file, options: .atomic)
        }
    }

    /// Rewrites one entry (the keyboard's Polish and Translate change the last one's text).
    func update(id: String, on day: String, _ change: (inout JournalEntry) -> Void) {
        guard let file = file(for: day) else { return }
        var all = entries(on: day)
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[index])
        write(all, to: file)
    }

    func remove(id: String, on day: String) {
        guard let file = file(for: day) else { return }
        let all = entries(on: day)
        if let audio = all.first(where: { $0.id == id })?.audio, let url = audioFolder(for: day)?.appendingPathComponent(audio) {
            try? FileManager.default.removeItem(at: url)
        }
        write(all.filter { $0.id != id }, to: file)
    }

    func removeDay(_ day: String) {
        if let file = file(for: day) { try? FileManager.default.removeItem(at: file) }
        if let audio = audioFolder(for: day) { try? FileManager.default.removeItem(at: audio) }
        var pushed = self.pushed
        pushed[day] = nil
        self.pushed = pushed
    }

    private func write(_ entries: [JournalEntry], to file: URL) {
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return
        }
        var data = Data()
        for entry in entries {
            guard let line = try? Self.encoder.encode(entry) else { continue }
            data.append(line)
            data.append(UInt8(ascii: "\n"))
        }
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Recordings

    func audioFolder(for day: String) -> URL? {
        folder?.appendingPathComponent("audio", isDirectory: true).appendingPathComponent(day, isDirectory: true)
    }

    /// Keeps a dictation's recording with its day and returns its file name.
    func keepAudio(_ recording: URL, id: String, at date: Date) -> String? {
        guard let folder = audioFolder(for: day(of: date)) else { return nil }
        let name = "\(id).wav"
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: recording, to: folder.appendingPathComponent(name))
            return name
        } catch {
            return nil
        }
    }

    /// Deletes recordings from days older than `days` days; the text stays.
    func pruneAudio(olderThan days: Int, now: Date = Date()) {
        guard let root = folder?.appendingPathComponent("audio", isDirectory: true),
              let names = try? FileManager.default.contentsOfDirectory(atPath: root.path),
              let cutoff = calendar.date(byAdding: .day, value: -days, to: now) else { return }
        let oldest = day(of: cutoff)
        for name in names where name < oldest {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
    }

    // MARK: Recordings nothing could transcribe

    /// A recording no service and no on-device recognition could turn into text: kept, whatever
    /// Keep recordings says, so Journal can try it again. Named by the second it was kept.
    struct Unheard: Identifiable, Equatable, Sendable {
        let url: URL
        let at: Date
        var id: String { url.lastPathComponent }
    }

    static let unheardLimit = 20

    private var unheardFolder: URL? { folder?.appendingPathComponent("unheard", isDirectory: true) }

    @discardableResult
    func keepUnheard(_ recording: URL, at date: Date = Date()) -> Bool {
        guard let unheardFolder else { return false }
        do {
            try FileManager.default.createDirectory(at: unheardFolder, withIntermediateDirectories: true)
            let name = "\(Int(date.timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).wav"
            try FileManager.default.copyItem(at: recording, to: unheardFolder.appendingPathComponent(name))
        } catch {
            return false
        }
        // Bounded: the oldest go once there are more than the limit.
        for old in unheard().dropFirst(Self.unheardLimit) { removeUnheard(old) }
        return true
    }

    /// Newest first.
    func unheard() -> [Unheard] {
        guard let unheardFolder,
              let names = try? FileManager.default.contentsOfDirectory(atPath: unheardFolder.path) else { return [] }
        return names.filter { $0.hasSuffix(".wav") }.sorted(by: >).compactMap { name in
            guard let seconds = name.split(separator: "-").first.flatMap({ TimeInterval($0) }) else { return nil }
            return Unheard(url: unheardFolder.appendingPathComponent(name), at: Date(timeIntervalSince1970: seconds))
        }
    }

    func removeUnheard(_ recording: Unheard) {
        try? FileManager.default.removeItem(at: recording.url)
    }

    // MARK: Export

    private static func time(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// The day as plain text: one dictation per paragraph, each under its time.
    func text(on day: String) -> String {
        entries(on: day).map { "[\(Self.time($0.at, calendar: calendar))] \($0.text)" }.joined(separator: "\n\n")
    }

    func markdown(on day: String) -> String {
        let entries = entries(on: day)
        var lines = ["# \(day)", "", "\(entries.count) dictations", ""]
        for entry in entries {
            lines.append("## \(Self.time(entry.at, calendar: calendar))")
            lines.append("")
            lines.append(entry.text)
            if let raw = entry.raw, raw != entry.text {
                lines.append("")
                lines.append("> " + raw.replacingOccurrences(of: "\n", with: "\n> "))
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// What the webhook receives, also the JSON export.
    func payload(on day: String) -> Data? {
        struct Payload: Encodable {
            let date: String
            let count: Int
            let text: String
            let entries: [JournalEntry]
        }
        let entries = entries(on: day).map { entry in
            var entry = entry
            entry.audio = nil
            return entry
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(Payload(date: day, count: entries.count, text: text(on: day), entries: entries))
    }

    /// The day written to a temporary file for the share sheet.
    func exportFile(on day: String, format: ExportFormat) -> URL? {
        let data: Data? = switch format {
        case .text: Data(text(on: day).utf8)
        case .markdown: Data(markdown(on: day).utf8)
        case .json: payload(on: day)
        }
        guard let data else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dictations-\(day).\(format.rawValue)")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    enum ExportFormat: String, CaseIterable, Sendable {
        case text = "txt"
        case markdown = "md"
        case json
    }

    // MARK: Webhook

    /// How many entries of each day the webhook last received.
    var pushed: [String: Int] {
        get {
            guard let url = folder?.appendingPathComponent("pushed.json"), let data = try? Data(contentsOf: url) else { return [:] }
            return (try? JSONDecoder().decode([String: Int].self, from: data)) ?? [:]
        }
        nonmutating set {
            guard let folder, let data = try? JSONEncoder().encode(newValue) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appendingPathComponent("pushed.json"), options: .atomic)
        }
    }

    /// Finished days (before `now`'s) the webhook hasn't received in full, oldest first.
    func daysToPush(now: Date = Date()) -> [String] {
        let today = day(of: now)
        let pushed = self.pushed
        return days().filter { $0 < today && pushed[$0] != entries(on: $0).count }.sorted()
    }

    /// Sends one day to the webhook and remembers it went.
    func push(_ day: String, settings: CloudSettings = CloudSettings()) async throws {
        guard let url = URL(string: settings.webhookURL), url.scheme?.hasPrefix("http") == true else {
            throw CloudError("Webhook address isn't an http(s) URL")
        }
        let count = entries(on: day).count
        guard count > 0, let body = payload(on: day) else { throw CloudError("Nothing dictated on \(day)") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !settings.webhookAuthorization.isEmpty {
            request.setValue(settings.webhookAuthorization, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await OpenAIEndpoint.session.upload(for: request, from: body)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw CloudError.http(status, body: data) }
        var pushed = self.pushed
        pushed[day] = count
        self.pushed = pushed
    }

    /// Pushes every finished day still owed, while the switch is on and a webhook is set.
    /// Returns the days that went; stops at the first that fails, to try again next time.
    @discardableResult
    func pushPending(settings: CloudSettings = CloudSettings(), now: Date = Date()) async -> [String] {
        guard settings.webhookAuto, !settings.webhookURL.isEmpty else { return [] }
        var sent: [String] = []
        for day in daysToPush(now: now) {
            do {
                try await push(day, settings: settings)
                sent.append(day)
            } catch {
                break
            }
        }
        return sent
    }
}
