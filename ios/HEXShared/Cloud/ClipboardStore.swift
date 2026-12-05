import Foundation

/// A piece of text the keyboard's clipboard panel keeps: what was copied, newest first, and
/// the ones you pinned, which stay until you remove them.
nonisolated struct ClipboardItem: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var text: String
    var at: Date
    var pinned: Bool
    /// A pinned item's own title, shown above its text.
    var name: String?
    /// The group a pinned item is filed under (addresses, replies…).
    var group: String?
    /// When the item goes on its own: a code or a password-like copy, a few minutes on.
    var expires: Date?
}

/// The clipboard panel's history, a file in the App Group so the keyboard and the app share
/// it. It never leaves the iPhone and is in no log.
nonisolated struct ClipboardStore {
    /// Unpinned items kept; pinned ones don't count.
    static let historyLimit = 200
    static let pinnedLimit = 200
    /// Longer copies are kept to this many characters.
    static let textLimit = 20_000
    /// How long a code or password-like copy stays, where Settings › Clipboard asks for that.
    static let sensitiveLife: TimeInterval = 600

    static let retentionChoices = [1, 7, 30, 0]

    let file: URL?
    let defaults: UserDefaults?

    init(
        file: URL? = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)?
            .appendingPathComponent("clipboard.json"),
        defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup)
    ) {
        self.file = file
        self.defaults = defaults
    }

    /// Days an unpinned item is kept; 0 keeps it until the list is full.
    var retentionDays: Int {
        get { defaults?.object(forKey: "clipboard.retentionDays") as? Int ?? 30 }
        nonmutating set { defaults?.set(newValue, forKey: "clipboard.retentionDays") }
    }

    /// Nothing copied joins the list while this is on.
    var isPaused: Bool {
        get { defaults?.bool(forKey: "clipboard.paused") ?? false }
        nonmutating set { defaults?.set(newValue, forKey: "clipboard.paused") }
    }

    /// Codes and password-like copies go after `sensitiveLife`.
    var expiresSensitive: Bool {
        get { defaults?.object(forKey: "clipboard.expiresSensitive") as? Bool ?? true }
        nonmutating set { defaults?.set(newValue, forKey: "clipboard.expiresSensitive") }
    }

    /// Pinned first, then the rest, each newest first; what has run out its time is left out.
    func items(now: Date = Date()) -> [ClipboardItem] {
        guard let file, let data = try? Data(contentsOf: file),
              let items = try? JSONDecoder().decode([ClipboardItem].self, from: data) else { return [] }
        return Self.ordered(live(items, now: now))
    }

    private func live(_ items: [ClipboardItem], now: Date) -> [ClipboardItem] {
        let days = retentionDays
        return items.filter { item in
            if item.pinned { return true }
            if let expires = item.expires, expires <= now { return false }
            return days <= 0 || now.timeIntervalSince(item.at) < Double(days) * 86_400
        }
    }

    static func ordered(_ items: [ClipboardItem]) -> [ClipboardItem] {
        items.filter(\.pinned).sorted { $0.at > $1.at } + items.filter { !$0.pinned }.sorted { $0.at > $1.at }
    }

    /// The groups pinned items are filed under, in the order they were first used.
    static func groups(in items: [ClipboardItem]) -> [String] {
        var seen: [String] = []
        for group in items.sorted(by: { $0.at < $1.at }).compactMap(\.group) where !group.isEmpty && !seen.contains(group) {
            seen.append(group)
        }
        return seen
    }

    /// Keeps `text` as the newest item; text already kept moves to the top and stays pinned.
    /// `copied` is text read from the pasteboard, which a pause leaves out.
    @discardableResult
    func add(_ text: String, at date: Date = Date(), copied: Bool = false) -> [ClipboardItem] {
        let text = String(text.prefix(Self.textLimit))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !(copied && isPaused) else { return items(now: date) }
        var all = items(now: date)
        if let index = all.firstIndex(where: { $0.text == text }) {
            // A pinned item keeps its place among the pinned.
            if !all[index].pinned { all[index].at = date }
        } else {
            var item = ClipboardItem(id: UUID().uuidString, text: text, at: date, pinned: false)
            if copied, expiresSensitive, ClipboardText.isSensitive(text) {
                item.expires = date.addingTimeInterval(Self.sensitiveLife)
            }
            all.append(item)
        }
        return save(all)
    }

    @discardableResult
    func setPinned(_ pinned: Bool, id: String, at date: Date = Date()) -> [ClipboardItem] {
        var all = items(now: date)
        guard let index = all.firstIndex(where: { $0.id == id }) else { return all }
        all[index].pinned = pinned
        all[index].at = date
        if pinned { all[index].expires = nil } else { all[index].name = nil; all[index].group = nil }
        return save(all)
    }

    /// Changes an item's text, and a pinned item's title and group (empty clears them).
    @discardableResult
    func update(id: String, text: String, name: String?, group: String?) -> [ClipboardItem] {
        var all = items()
        guard let index = all.firstIndex(where: { $0.id == id }) else { return all }
        let text = String(text.prefix(Self.textLimit))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return all }
        all[index].text = text
        let clean = { (value: String?) -> String? in
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        all[index].name = all[index].pinned ? clean(name) : nil
        all[index].group = all[index].pinned ? clean(group) : nil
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
