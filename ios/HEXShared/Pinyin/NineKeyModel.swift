import Foundation
import Combine

/// The Chinese keyboards' state: the keys typed and not yet turned into Chinese, what they
/// can mean, and what was picked of them so far. librime holds all of it (`RimeEngine`);
/// this is what the keys and the candidate row see. The text field sees nothing until the
/// last of the keys is picked; what is being typed shows in the keyboard's own row.
@MainActor
final class NineKeyModel: ObservableObject {
    enum Keys { case nine, letters }

    /// What is being typed: the characters picked, then the pinyin of the rest as the first
    /// candidate reads it.
    @Published private(set) var composition = ""
    @Published private(set) var candidates: [RimeEngine.Candidate] = []
    /// What the next syllable's keys can read as: the nine-key keyboard's side column.
    @Published private(set) var readings: [String] = []
    @Published var showsNumbers = false
    /// English words the keys also spell, offered among the characters.
    @Published private(set) var english: [String] = []
    /// Finds them; nil until the English word list is read.
    var englishWords: (([UInt8]) -> [String])?

    var insert: (String) -> Void = { _ in }
    var deleteBackward: () -> Void = {}
    /// Reorders candidates by what is before the cursor (a cloud model); nil keeps them.
    var rerank: (([RimeEngine.Candidate], String) async -> [RimeEngine.Candidate]?)?

    private let engine: RimeEngine?
    private let table: PinyinEngine?
    private let keys: Keys
    private var rerankTask: Task<Void, Never>?
    private static let longest = 80
    private static let backspace: Int32 = 0xff08

    init(keys: Keys = .nine, fuzzy: Bool = true, engine: RimeEngine? = .shared, table: PinyinEngine? = .bundled) {
        self.engine = engine
        self.table = table
        self.keys = keys
        switch keys {
        case .nine: engine?.use(fuzzy ? .nineKeyFuzzy : .nineKey)
        case .letters: engine?.use(fuzzy ? .pinyinFuzzy : .pinyin)
        }
    }

    var isComposing: Bool { !composition.isEmpty }

    /// A phone key: 2–9, or 1 between syllables.
    func type(_ key: UInt8) {
        guard key >= 1, key <= 9 else { return }
        type(key == PinyinEngine.separator ? "'" : Character(String(key)))
    }

    /// A letter, a phone key's digit, or ' between syllables.
    func type(_ character: Character) {
        guard let engine, let value = character.asciiValue, engine.input.count < Self.longest else { return }
        if character == "'", engine.input.isEmpty || engine.input.hasSuffix("'") { return }
        engine.press(Int32(value))
        settle()
    }

    /// Takes back the last pick, then the last key, then a character of the field.
    func delete() {
        guard let engine, isComposing else {
            deleteBackward()
            return
        }
        engine.press(Self.backspace)
        settle()
    }

    func clear() {
        engine?.clear()
        settle()
    }

    /// Settles how the next syllable reads: its keys become the reading's letters.
    func pin(_ reading: String) {
        guard let engine, let run = nextRun(), reading.count <= run.digits.count else { return }
        var input = Array(engine.input)
        input.replaceSubrange(run.start..<run.start + reading.count, with: Array(reading))
        engine.setInput(String(input))
        settle()
    }

    func pick(_ candidate: RimeEngine.Candidate) {
        engine?.select(candidate.index)
        settle()
    }

    /// Enters the first candidate for everything typed: the space bar, and a punctuation key
    /// pressed mid-word.
    func pickFirst() {
        guard let engine, isComposing else { return }
        engine.commitAll()
        settle()
        if isComposing { enterLetters() }
    }

    /// Enters what is typed as it reads, letters and all: the return key mid-word.
    func enterLetters() {
        guard isComposing else { return }
        let text = composition.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: " ", with: "")
        clear()
        // Phone keys nothing reads as are not text.
        let entered = keys == .nine ? text.filter { !$0.isNumber } : text
        if !entered.isEmpty { insert(entered) }
    }

    /// Enters an English word for the keys typed, in place of their characters.
    func pickEnglish(_ word: String) {
        clear()
        insert(word)
    }

    /// Text that goes straight to the field (a punctuation mark, a digit, a space), after
    /// whatever was being typed.
    func enter(_ text: String) {
        if isComposing { pickFirst() }
        insert(text)
    }

    /// The keyboard is going away: what was learned goes to disk.
    func close() {
        rerankTask?.cancel()
        engine?.sync()
    }

    /// The next keys still to be read, after what was picked and any reading settled by hand.
    private func nextRun() -> (start: Int, digits: [UInt8])? {
        guard keys == .nine, let engine else { return nil }
        let input = Array(engine.input)
        var start = min(engine.picked().consumed, input.count)
        while start < input.count, !input[start].isNumber { start += 1 }
        let digits = input[start...].prefix { $0.isNumber }.compactMap { $0.wholeNumberValue.map(UInt8.init) }
        return digits.isEmpty ? nil : (start, digits)
    }

    /// Enters what librime finished, then shows what is left.
    private func settle() {
        rerankTask?.cancel()
        guard let engine else { return }
        if let text = engine.takeCommit(), !text.isEmpty { insert(text) }
        let input = engine.input
        guard !input.isEmpty else {
            composition = ""
            candidates = []
            readings = []
            english = []
            return
        }
        let picked = engine.picked()
        candidates = engine.candidates()
        let rest = String(input.dropFirst(picked.consumed))
        let reading = candidates.first.map { $0.reading.replacingOccurrences(of: " ", with: "'") } ?? ""
        composition = picked.text + (reading.isEmpty ? rest : reading)
        if let run = nextRun() {
            var seen = Set<String>()
            readings = (table?.firstSyllables(run.digits) ?? [])
                .map { String($0.prefix(run.digits.count)) }
                .filter { seen.insert($0).inserted }
        } else {
            readings = []
        }
        // English is offered for a whole run of phone keys, before any of it is picked as Chinese.
        let digits = input.compactMap { $0.wholeNumberValue.map(UInt8.init) }
        english = keys == .nine && picked.consumed == 0 && digits.count == input.count ? (englishWords?(digits) ?? []) : []
        guard let rerank, candidates.count > 1 else { return }
        let asked = input, shown = candidates, pinyin = composition
        rerankTask = Task { [weak self] in
            guard let ordered = await rerank(shown, pinyin), !Task.isCancelled,
                  let self, self.engine?.input == asked else { return }
            self.candidates = ordered
        }
    }
}
