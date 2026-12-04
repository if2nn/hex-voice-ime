import Foundation

/// A piece of text the keyboard's clipboard panel keeps: what was copied, newest first, and
/// the ones you pinned, which stay until you remove them.
nonisolated struct ClipboardItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var text: String
    var at: Date
    var pinned: Bool
}

/// The clipboard panel's history, a file in the App Group so the keyboard and the app share
/// it. It never leaves the iPhone and is in no log.
nonisolated struct ClipboardStore {
    /// Unpinned items kept; pinned ones don't count.
    static let historyLimit = 50
    static let pinnedLimit = 100
    /// Longer copies are kept to this many characters.
    static let textLimit = 20_000

    let file: URL?

    init(file: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)?
        .appendingPathComponent("clipboard.json")) {
        self.file = file
    }

    /// Pinned first, then the rest, each newest first.
    func items() -> [ClipboardItem] {
        guard let file, let data = try? Data(contentsOf: file),
              let items = try? JSONDecoder().decode([ClipboardItem].self, from: data) else { return [] }
        return Self.ordered(items)
    }

    static func ordered(_ items: [ClipboardItem]) -> [ClipboardItem] {
        items.filter(\.pinned).sorted { $0.at > $1.at } + items.filter { !$0.pinned }.sorted { $0.at > $1.at }
    }

    /// Keeps `text` as the newest item; text already kept moves to the top and stays pinned.
    @discardableResult
    func add(_ text: String, at date: Date = Date()) -> [ClipboardItem] {
        let text = String(text.prefix(Self.textLimit))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return items() }
        var all = items()
        if let index = all.firstIndex(where: { $0.text == text }) {
            // A pinned item keeps its place among the pinned.
            if !all[index].pinned { all[index].at = date }
        } else {
            all.append(ClipboardItem(id: UUID().uuidString, text: text, at: date, pinned: false))
        }
        return save(all)
    }

    @discardableResult
    func setPinned(_ pinned: Bool, id: String, at date: Date = Date()) -> [ClipboardItem] {
        var all = items()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return all }
        all[index].pinned = pinned
        all[index].at = date
        return save(all)
    }

    @discardableResult
    func remove(id: String) -> [ClipboardItem] {
        save(items().filter { $0.id != id })
    }

    /// Removes what isn't pinned.
    @discardableResult
    func clearHistory() -> [ClipboardItem] {
        save(items().filter(\.pinned))
    }

    private func save(_ items: [ClipboardItem]) -> [ClipboardItem] {
        let ordered = Self.ordered(items)
        let kept = Array(ordered.filter(\.pinned).prefix(Self.pinnedLimit))
            + Array(ordered.filter { !$0.pinned }.prefix(Self.historyLimit))
        if let file, let data = try? JSONEncoder().encode(kept) {
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        return kept
    }
}
