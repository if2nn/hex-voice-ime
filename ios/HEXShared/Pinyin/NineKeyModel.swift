import Foundation
import Combine

/// What the nine-key keyboard remembers of the person's picks, a file in the App Group. It
/// never leaves the iPhone and is in no log.
nonisolated struct PinyinLearnedStore {
    let file: URL?

    init(file: URL? = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)?
        .appendingPathComponent("pinyin-learned.json")) {
        self.file = file
    }

    func load() -> PinyinEngine.Learned {
        guard let file, let data = try? Data(contentsOf: file),
              let learned = try? JSONDecoder().decode(PinyinEngine.Learned.self, from: data) else { return .init() }
        return learned
    }

    func save(_ learned: PinyinEngine.Learned) {
        guard let file, let data = try? JSONEncoder().encode(learned) else { return }
        try? data.write(to: file, options: .atomic)
    }
}

/// The nine-key keyboard's state: the keys typed and not yet turned into Chinese, what they
/// can mean, and what was picked of them so far. The text field sees nothing until a pick
/// takes the last of the keys; what is being typed shows in the keyboard's own strip.
@MainActor
final class NineKeyModel: ObservableObject {
    struct Pick: Equatable {
        var text: String
        var syllables: [String]
        var keys: [UInt8]
    }

    @Published private(set) var keys: [UInt8] = []
    @Published private(set) var picks: [Pick] = []
    @Published private(set) var candidates: [PinyinEngine.Candidate] = []
    /// The first syllable's readings while typing.
    @Published private(set) var readings: [String] = []
    /// What may follow the text just entered, offered while nothing is being typed.
    @Published private(set) var continuations: [String] = []
    @Published private(set) var pinned: String?
    @Published var showsNumbers = false
    /// English words the keys also spell, offered among the characters.
    @Published private(set) var english: [String] = []
    /// Finds them; nil until the English word list is read.
    var englishWords: (([UInt8]) -> [String])?

    var insert: (String) -> Void = { _ in }
    var deleteBackward: () -> Void = {}
    /// Reorders candidates by what is before the cursor (a cloud model); nil keeps them.
    var rerank: (([PinyinEngine.Candidate], [UInt8]) async -> [PinyinEngine.Candidate]?)?

    private let engine: PinyinEngine?
    private let store: PinyinLearnedStore
    private var learned: PinyinEngine.Learned
    var fuzzy: Bool
    private var rerankTask: Task<Void, Never>?

    init(engine: PinyinEngine? = .bundled, store: PinyinLearnedStore = .init(), fuzzy: Bool = true) {
        self.engine = engine
        self.store = store
        self.fuzzy = fuzzy
        learned = store.load()
    }

    var isComposing: Bool { !keys.isEmpty || !picks.isEmpty }

    /// What is being typed, as the strip shows it: the characters picked, then the pinyin of
    /// the rest as the first candidate reads it.
    var composition: String {
        guard isComposing else { return "" }
        var remaining = keys[...]
        var parts: [String] = []
        for syllable in candidates.first?.syllables ?? [] {
            if remaining.first == PinyinEngine.separator { remaining = remaining.dropFirst() }
            guard !remaining.isEmpty else { break }
            let typed = min(syllable.count, remaining.prefix { $0 != PinyinEngine.separator }.count)
            parts.append(String(syllable.prefix(typed)))
            remaining = remaining.dropFirst(typed)
        }
        if !remaining.isEmpty { parts.append(remaining.map { String($0) }.joined()) }
        return picks.map(\.text).joined() + parts.joined(separator: "'")
    }

    func type(_ key: UInt8) {
        guard keys.count < PinyinEngine.longest else { return }
        // A separator only between syllables.
        if key == PinyinEngine.separator, keys.isEmpty || keys.last == PinyinEngine.separator { return }
        keys.append(key)
        pinned = nil
        refresh()
    }

    /// Takes back the last key, then the last pick, then a character of the field.
    func delete() {
        if !keys.isEmpty {
            keys.removeLast()
        } else if let last = picks.popLast() {
            keys = last.keys
        } else {
            deleteBackward()
            continuations = []
            return
        }
        pinned = nil
        refresh()
    }

    func clear() {
        keys = []
        picks = []
        pinned = nil
        refresh()
    }

    func pin(_ reading: String) {
        pinned = pinned == reading ? nil : reading
        refresh()
    }

    func pick(_ candidate: PinyinEngine.Candidate) {
        let taken = Array(keys.prefix(candidate.consumed))
        picks.append(Pick(text: candidate.text, syllables: candidate.syllables, keys: taken))
        keys.removeFirst(min(candidate.consumed, keys.count))
        pinned = nil
        if keys.isEmpty { commit() } else { refresh() }
    }

    /// Enters the first candidate for everything typed: the space bar, and a punctuation key
    /// pressed mid-word.
    func pickFirst() {
        var guardCount = 0
        while !keys.isEmpty, guardCount < 20, let first = candidates.first {
            pick(first)
            guardCount += 1
        }
        if isComposing { enterLetters() }
    }

    /// Enters what is typed as it reads, letters and all: the return key mid-word.
    func enterLetters() {
        let text = composition.replacingOccurrences(of: "'", with: "")
        clear()
        if !text.isEmpty { insert(text) }
    }

    /// Enters an English word for the keys typed, in place of their characters.
    func pickEnglish(_ word: String) {
        clear()
        insert(word)
        continuations = []
    }

    func insertContinuation(_ text: String) {
        insert(text)
        continuations = engine?.continuations(of: text) ?? []
    }

    /// Text that goes straight to the field (a punctuation mark, a digit, a space), after
    /// whatever was being typed.
    func enter(_ text: String) {
        if isComposing { pickFirst() }
        insert(text)
        continuations = []
    }

    private func commit() {
        let text = picks.map(\.text).joined()
        let syllables = picks.flatMap(\.syllables)
        for pick in picks {
            learned.record(pick.text, syllables: pick.syllables,
                           inDictionary: engine?.has(pick.text, syllables: pick.syllables) ?? true)
        }
        if picks.count > 1 {
            learned.record(text, syllables: syllables, inDictionary: engine?.has(text, syllables: syllables) ?? true)
        }
        store.save(learned)
        picks = []
        candidates = []
        readings = []
        insert(text)
        continuations = engine?.continuations(of: text) ?? []
    }

    private func refresh() {
        rerankTask?.cancel()
        // English is offered for a whole run of keys, before any of it is picked as Chinese.
        english = picks.isEmpty ? (englishWords?(keys) ?? []) : []
        guard let engine, !keys.isEmpty else {
            candidates = []
            readings = []
            return
        }
        continuations = []
        candidates = engine.candidates(keys, fuzzy: fuzzy, learned: learned, pinned: pinned)
        readings = engine.firstSyllables(keys)
        guard let rerank, candidates.count > 1 else { return }
        let asked = keys, shown = candidates
        rerankTask = Task { [weak self] in
            guard let ordered = await rerank(shown, asked), !Task.isCancelled,
                  let self, self.keys == asked else { return }
            self.candidates = ordered
        }
    }
}
