import Foundation

/// English words by the nine-key digits that spell them, from the English typing model the
/// full keyboard already ships: the Chinese keyboard offers them beside its characters, so
/// an English word needs no change of keyboard.
nonisolated final class EnglishNineKey: @unchecked Sendable {
    private static let width = 12
    private var keys: [UInt64] = []
    private var words: [UInt32] = []
    private let model: TypingDecoderModel

    /// Reads every plain a–z word of `model` once; some tens of milliseconds, off the main thread.
    init(model: TypingDecoderModel) {
        self.model = model
        var digit = [UInt8](repeating: 0, count: model.characters.count)
        for (code, character) in model.characters.enumerated() {
            if let value = character.asciiValue, value >= 97, value <= 122 {
                digit[code] = PinyinEngine.digits(of: String(character)).first ?? 0
            }
        }
        var entries: [(UInt64, UInt32)] = []
        entries.reserveCapacity(model.wordCount)
        for index in 0..<model.wordCount {
            let length = model.length(index)
            guard length > 0, length <= Self.width else { continue }
            var key: UInt64 = 0
            var plain = true
            for depth in 0..<length {
                let value = digit[model.byte(index, depth)]
                if value == 0 { plain = false; break }
                key = key * 10 + UInt64(value)
            }
            guard plain else { continue }
            for _ in length..<Self.width { key *= 10 }
            entries.append((key, UInt32(index)))
        }
        entries.sort { $0.0 < $1.0 }
        keys = entries.map(\.0)
        words = entries.map(\.1)
    }

    /// The likeliest words `digits` (2…9) spell, then the likeliest that start with them.
    func words(for digits: [UInt8], limit: Int = 4) -> [String] {
        guard !digits.isEmpty, digits.count <= Self.width, digits.allSatisfy({ $0 >= 2 && $0 <= 9 }) else { return [] }
        var low: UInt64 = 0
        for value in digits { low = low * 10 + UInt64(value) }
        var span: UInt64 = 1
        for _ in digits.count..<Self.width { low *= 10; span *= 10 }
        let from = lowerBound(low), to = lowerBound(low + span)
        guard from < to else { return [] }
        var exact: [(Double, Int)] = []
        var longer: [(Double, Int)] = []
        // A one- or two-digit prefix starts thousands of words: only whole words then.
        let completes = to - from <= 4_000
        for at in from..<to {
            let index = Int(words[at])
            if keys[at] == low, model.length(index) == digits.count {
                exact.append((model.unigramCost(index), index))
            } else if completes {
                longer.append((model.unigramCost(index), index))
            }
        }
        exact.sort { $0.0 < $1.0 }
        longer.sort { $0.0 < $1.0 }
        return (exact.prefix(limit) + longer.prefix(max(0, limit - exact.count))).prefix(limit).map { model.word($0.1) }
    }

    private func lowerBound(_ key: UInt64) -> Int {
        var low = 0, high = keys.count
        while low < high {
            let middle = (low + high) / 2
            if keys[middle] < key { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
