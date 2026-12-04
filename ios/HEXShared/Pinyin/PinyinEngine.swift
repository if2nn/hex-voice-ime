import Foundation

/// The nine-key pinyin keyboard's dictionary and lookup: digits in (2–9 as on a phone's
/// keys, 1 between syllables), Chinese out. The dictionary is the Android Open Source
/// Project's PinyinIME word list (Apache-2.0), packed by `scripts/build-pinyin-dict.py`,
/// whose header describes the file.
///
/// Its entries are sorted by their syllables, so the entries that start with some
/// syllables are one range of them, narrowed a syllable at a time by binary search: a
/// trie that takes no memory beyond the file. Fuzzy pinyin (zh/z, ch/c, sh/s, ang/an,
/// eng/en, ing/in heard as the same) is that again over a second order of the entries,
/// sorted by the syllables' fuzzy classes.
nonisolated final class PinyinEngine: @unchecked Sendable {
    struct Candidate: Equatable, Sendable {
        var text: String
        /// The syllables it is read with, for the marked text and for learning.
        var syllables: [String]
        /// How many of the typed keys it takes; the rest stay to be converted.
        var consumed: Int
    }

    /// What the person picked before: a count for a word, which lifts it, and the phrases
    /// they put together, which become words.
    struct Learned: Codable, Equatable, Sendable {
        var counts: [String: Int] = [:]
        var phrases: [Phrase] = []

        struct Phrase: Codable, Equatable, Sendable {
            var text: String
            var syllables: [String]
        }

        static let phraseLimit = 600

        static func key(_ text: String, _ syllables: [String]) -> String {
            text + "|" + syllables.joined(separator: " ")
        }

        mutating func record(_ text: String, syllables: [String], inDictionary: Bool) {
            counts[Self.key(text, syllables), default: 0] += 1
            guard !inDictionary, text.count > 1, text.count == syllables.count,
                  !phrases.contains(where: { $0.text == text }) else { return }
            phrases.append(Phrase(text: text, syllables: syllables))
            if phrases.count > Self.phraseLimit { phrases.removeFirst(phrases.count - Self.phraseLimit) }
        }
    }

    static let separator: UInt8 = 1
    private static let keys: [Character: UInt8] = {
        var map: [Character: UInt8] = [:]
        for (digit, letters) in ["abc", "def", "ghi", "jkl", "mno", "pqrs", "tuv", "wxyz"].enumerated() {
            for letter in letters { map[letter] = UInt8(digit + 2) }
        }
        return map
    }()

    static func digits(of syllable: String) -> [UInt8] { syllable.compactMap { keys[$0] } }

    private let syllables: [String]
    private let classOf: [UInt16]
    private let starts: [UInt32]
    private let weights: [Float]
    private let fuzzyOrder: [UInt32]
    private let units: [UInt16]
    private let chars: [UInt16]
    private let syllableID: [String: UInt16]
    /// Syllables by the keys that type them, and by every shorter run of keys that starts them.
    private let exact: [[UInt8]: [UInt16]]
    private let partial: [[UInt8]: [UInt16]]
    private var count: Int { starts.count - 1 }

    static let bundled: PinyinEngine? = {
        for bundle in [Bundle.main, Bundle(for: PinyinEngine.self)] {
            if let url = bundle.url(forResource: "pinyin", withExtension: "bin"), let engine = PinyinEngine(url: url) {
                return engine
            }
        }
        return nil
    }()

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), data.count > 20,
              data.prefix(4) == Data("HXPY".utf8) else { return nil }
        func word(_ index: Int) -> Int {
            Int(data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4 + index * 4, as: UInt32.self) })
        }
        guard word(0) == 1 else { return nil }
        let syllableCount = word(1), entryCount = word(2), unitCount = word(3)
        var offset = 20
        func array<T>(_ type: T.Type, _ count: Int) -> [T]? {
            let size = count * MemoryLayout<T>.stride
            guard offset + size <= data.count else { return nil }
            defer { offset += size }
            return data.withUnsafeBytes { raw in
                Array(UnsafeRawBufferPointer(rebasing: raw[offset..<offset + size]).bindMemory(to: T.self))
            }
        }
        var names: [String] = []
        for _ in 0..<syllableCount {
            guard offset + 8 <= data.count else { return nil }
            names.append(String(decoding: data[offset..<offset + 8].prefix { $0 != 0 }, as: UTF8.self))
            offset += 8
        }
        guard let classOf = array(UInt16.self, syllableCount) else { return nil }
        if offset % 4 != 0 { offset += 4 - offset % 4 }
        guard let starts = array(UInt32.self, entryCount + 1), let weights = array(Float.self, entryCount),
              let fuzzyOrder = array(UInt32.self, entryCount), let units = array(UInt16.self, unitCount),
              let chars = array(UInt16.self, unitCount) else { return nil }
        self.syllables = names
        self.classOf = classOf
        self.starts = starts
        self.weights = weights
        self.fuzzyOrder = fuzzyOrder
        self.units = units
        self.chars = chars
        syllableID = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, UInt16($0)) })
        var exact: [[UInt8]: [UInt16]] = [:], partial: [[UInt8]: [UInt16]] = [:]
        for (id, name) in names.enumerated() {
            let keys = Self.digits(of: name)
            exact[keys, default: []].append(UInt16(id))
            for length in 1..<keys.count { partial[Array(keys.prefix(length)), default: []].append(UInt16(id)) }
        }
        self.exact = exact
        self.partial = partial
    }

    // MARK: - The dictionary as a trie

    private func entry(_ position: Int, fuzzy: Bool) -> Int { fuzzy ? Int(fuzzyOrder[position]) : position }
    private func length(_ entry: Int) -> Int { Int(starts[entry + 1] - starts[entry]) }
    private func key(_ entry: Int, _ depth: Int, fuzzy: Bool) -> UInt16 {
        let unit = units[Int(starts[entry]) + depth]
        return fuzzy ? classOf[Int(unit)] : unit
    }
    private func text(_ entry: Int) -> String {
        String(decoding: chars[Int(starts[entry])..<Int(starts[entry + 1])], as: UTF16.self)
    }
    private func reading(_ entry: Int) -> [String] {
        units[Int(starts[entry])..<Int(starts[entry + 1])].map { syllables[Int($0)] }
    }

    /// Within `range` (entries that share their first `depth` syllables): the ones that end
    /// there, which come first, and the ones that go on with `syllable`.
    private func step(_ range: Range<Int>, depth: Int, syllable: UInt16, fuzzy: Bool) -> Range<Int> {
        let wanted = fuzzy ? classOf[Int(syllable)] : syllable
        func bound(_ passes: (UInt16) -> Bool) -> Int {
            var low = range.lowerBound, high = range.upperBound
            while low < high {
                let middle = (low + high) / 2
                let item = entry(middle, fuzzy: fuzzy)
                if length(item) <= depth || passes(key(item, depth, fuzzy: fuzzy)) { low = middle + 1 } else { high = middle }
            }
            return low
        }
        return bound { $0 < wanted }..<bound { $0 <= wanted }
    }

    /// The entries of `range` that are exactly `depth` syllables long: the range's first ones.
    private func ending(_ range: Range<Int>, depth: Int, fuzzy: Bool) -> Range<Int> {
        var low = range.lowerBound, high = range.upperBound
        while low < high {
            let middle = (low + high) / 2
            if length(entry(middle, fuzzy: fuzzy)) <= depth { low = middle + 1 } else { high = middle }
        }
        return range.lowerBound..<low
    }

    // MARK: - Typed keys to words

    private struct Edge {
        var end: Int
        var syllable: UInt16
        /// The keys so far only start this syllable.
        var partial: Bool
    }

    /// The syllables the keys from `start` can be read as. A syllable still being typed
    /// counts only at the end of the keys.
    private func edges(_ keys: [UInt8], from start: Int) -> [Edge] {
        var found: [Edge] = []
        var end = start
        while end < keys.count, end - start < 6, keys[end] != Self.separator {
            end += 1
            let run = Array(keys[start..<end])
            // A separator after the syllable is passed over with it.
            let next = end < keys.count && keys[end] == Self.separator ? end + 1 : end
            for syllable in exact[run] ?? [] { found.append(Edge(end: next, syllable: syllable, partial: false)) }
            if end == keys.count {
                for syllable in partial[run] ?? [] { found.append(Edge(end: end, syllable: syllable, partial: true)) }
            }
        }
        return found
    }

    private struct Match {
        var start: Int
        var end: Int
        var entry: Int
        var score: Float
        var partial: Bool
    }

    private static let partialCost: Float = 4
    private static let perRange = 12

    /// Every word the keys spell from `start`, the best few of each reading.
    private func matches(_ keys: [UInt8], from start: Int, fuzzy: Bool, learned: Learned, pinned: UInt16?, into found: inout [Match]) {
        func walk(_ position: Int, _ range: Range<Int>, _ depth: Int) {
            guard depth < 8 else { return }
            for edge in edges(keys, from: position) {
                if depth == 0, let pinned, edge.syllable != pinned { continue }
                let next = step(range, depth: depth, syllable: edge.syllable, fuzzy: fuzzy)
                guard !next.isEmpty else { continue }
                let whole = ending(next, depth: depth + 1, fuzzy: fuzzy)
                // Most used first within one reading; fuzzy readings mix, so look further.
                for position in whole.prefix(fuzzy ? Self.perRange * 3 : Self.perRange) {
                    let item = entry(position, fuzzy: fuzzy)
                    var score = weights[item] - (edge.partial ? Self.partialCost : 0)
                    if !learned.counts.isEmpty, let count = learned.counts[Learned.key(text(item), reading(item))] {
                        score += 3 + 2 * log(Float(count) + 1)
                    }
                    found.append(Match(start: start, end: edge.end, entry: item, score: score, partial: edge.partial))
                }
                if !edge.partial, whole.count < next.count { walk(edge.end, next, depth + 1) }
            }
        }
        walk(start, 0..<count, 0)
    }

    /// Where the keys from `start` have been read as `reading`, if they can be.
    private func end(of reading: [UInt16], in keys: [UInt8], from start: Int, fuzzy: Bool) -> Int? {
        guard let first = reading.first else { return start }
        for edge in edges(keys, from: start) where !edge.partial {
            let same = fuzzy ? classOf[Int(edge.syllable)] == classOf[Int(first)] : edge.syllable == first
            if same, let end = end(of: Array(reading.dropFirst()), in: keys, from: edge.end, fuzzy: fuzzy) { return end }
        }
        return nil
    }

    /// The first syllables the keys can start with, likeliest first: the nine-key
    /// keyboard's side column, where a tap settles which one was meant.
    func firstSyllables(_ keys: [UInt8]) -> [String] {
        var seen = Set<UInt16>()
        let found = edges(keys, from: 0).filter { seen.insert($0.syllable).inserted }
        // Longer readings first, whole syllables before ones still being typed.
        return found.sorted {
            if $0.partial != $1.partial { return !$0.partial }
            if $0.end != $1.end { return $0.end > $1.end }
            return top($0.syllable) > top($1.syllable)
        }.map { syllables[Int($0.syllable)] }
    }

    /// How much the syllable's most used character is used.
    private func top(_ syllable: UInt16) -> Float {
        let range = step(0..<count, depth: 0, syllable: syllable, fuzzy: false)
        return ending(range, depth: 1, fuzzy: false).first.map { weights[$0] } ?? 0
    }

    /// What the keys can mean, best first: a whole sentence when they make more than one
    /// word, the words that take all the keys, then the words that take the first of them.
    func candidates(
        _ keys: [UInt8],
        fuzzy: Bool = false,
        learned: Learned = Learned(),
        pinned: String? = nil,
        limit: Int = 60
    ) -> [Candidate] {
        guard !keys.isEmpty, keys.count <= 48 else { return [] }
        let pinnedID = pinned.flatMap { syllableID[$0] }
        var first: [Match] = []
        matches(keys, from: 0, fuzzy: fuzzy, learned: learned, pinned: pinnedID, into: &first)

        var result: [Candidate] = []
        var seen = Set<String>()
        func add(_ candidate: Candidate) {
            guard result.count < limit, seen.insert(candidate.text).inserted else { return }
            result.append(candidate)
        }

        // The person's own phrases come before the dictionary's words.
        for phrase in learned.phrases.reversed() {
            let ids = phrase.syllables.compactMap { syllableID[$0] }
            guard ids.count == phrase.syllables.count, pinnedID == nil || ids.first == pinnedID,
                  end(of: ids, in: keys, from: 0, fuzzy: fuzzy) == keys.count else { continue }
            add(Candidate(text: phrase.text, syllables: phrase.syllables, consumed: keys.count))
        }

        let whole = first.filter { $0.end == keys.count }.sorted { $0.score > $1.score }
        let sentence = sentence(keys, first: first, fuzzy: fuzzy, learned: learned)
        // Words that take every key come before a sentence made of several, unless they
        // only guess at a syllable still being typed and there are none.
        if whole.isEmpty, let sentence { add(sentence) }
        for match in whole {
            add(Candidate(text: text(match.entry), syllables: reading(match.entry), consumed: match.end))
        }
        if !whole.isEmpty, let sentence { add(sentence) }
        let leading = first.filter { $0.end < keys.count }.sorted {
            $0.end != $1.end ? $0.end > $1.end : $0.score > $1.score
        }
        for match in leading {
            add(Candidate(text: text(match.entry), syllables: reading(match.entry), consumed: match.end))
        }
        return result
    }

    /// More than any word's weight, so a sentence of fewer words wins.
    private static let wordCost: Float = 20

    /// The likeliest words that together take all the keys, when that is more than one word.
    private func sentence(_ keys: [UInt8], first: [Match], fuzzy: Bool, learned: Learned) -> Candidate? {
        var best: [(score: Float, match: Match?)?] = Array(repeating: nil, count: keys.count + 1)
        best[0] = (0, nil)
        for start in 0..<keys.count {
            guard let here = best[start] else { continue }
            var found: [Match] = []
            if start == 0 { found = first } else { matches(keys, from: start, fuzzy: fuzzy, learned: learned, pinned: nil, into: &found) }
            for match in found {
                // Longer words read better than the same keys as single characters.
                let score = here.score + match.score - Self.wordCost
                if best[match.end].map({ score > $0.score }) ?? true { best[match.end] = (score, match) }
            }
        }
        var words: [Match] = []
        var position = keys.count
        while position > 0, let match = best[position]?.match {
            words.append(match)
            position = match.start
        }
        guard position == 0, words.count > 1 else { return nil }
        words.reverse()
        return Candidate(
            text: words.map { text($0.entry) }.joined(),
            syllables: words.flatMap { reading($0.entry) },
            consumed: keys.count
        )
    }

    /// Whether the dictionary has `text` read as `syllables`.
    func has(_ text: String, syllables: [String]) -> Bool {
        var range = 0..<count
        for (depth, name) in syllables.enumerated() {
            guard let id = syllableID[name] else { return false }
            range = step(range, depth: depth, syllable: id, fuzzy: false)
        }
        return ending(range, depth: syllables.count, fuzzy: false).contains { self.text($0) == text }
    }

    /// Whether any reading of `text` is a word of the dictionary.
    func knows(_ text: String) -> Bool {
        cache.lock.withLock {
            if cache.words == nil { cache.words = Set((0..<count).map { self.text($0) }) }
            return cache.words?.contains(text) ?? false
        }
    }

    /// Built on first use, by the app only: the keyboard never asks for them.
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var words: Set<String>?
        var readings: [Character: String]?
    }

    private let cache = Cache()

    /// `text` read a character at a time, each as it is most often read; nil when a
    /// character isn't in the dictionary.
    func reading(of text: String) -> [String]? {
        var result: [String] = []
        for character in text {
            guard let syllable = commonReadings()[character] else { return nil }
            result.append(syllable)
        }
        return result
    }

    private func commonReadings() -> [Character: String] {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if let readings = cache.readings { return readings }
        var best: [Character: (Float, UInt16)] = [:]
        for item in 0..<count where length(item) == 1 {
            guard let character = text(item).first else { continue }
            if best[character].map({ weights[item] > $0.0 }) ?? true { best[character] = (weights[item], units[Int(starts[item])]) }
        }
        let readings = best.mapValues { syllables[Int($0.1)] }
        cache.readings = readings
        return readings
    }

    /// What often follows `text`: the rest of the dictionary's words that begin with its
    /// last characters, most used first.
    func continuations(of text: String, limit: Int = 12) -> [String] {
        let tail = Array(text.utf16.suffix(3))
        guard !tail.isEmpty else { return [] }
        var found: [(String, Float)] = []
        for take in stride(from: tail.count, through: 1, by: -1) {
            let head = Array(tail.suffix(take))
            for item in 0..<count where length(item) > take {
                let start = Int(starts[item])
                if chars[start..<start + take].elementsEqual(head) {
                    let rest = String(decoding: chars[start + take..<Int(starts[item + 1])], as: UTF16.self)
                    found.append((rest, weights[item] + Float(take) * 8))
                }
            }
        }
        var seen = Set<String>()
        return found.sorted { $0.1 > $1.1 }.map(\.0).filter { seen.insert($0).inserted }.prefix(limit).map { $0 }
    }
}
