import Foundation
import Rime

/// librime (BSD-3-Clause) behind the Chinese keyboards: Wanxiang's dictionary (CC BY 4.0),
/// compiled ahead of time and read in place from the keyboard's bundle; what the person
/// picks is learned into a user dictionary in the App Group, which never leaves the iPhone.
/// One per process: librime is set up once.
@MainActor
final class RimeEngine {
    struct Candidate: Equatable, Sendable {
        var text: String
        /// Its pinyin, syllables apart by spaces; empty where librime gives none.
        var reading: String
        /// Where it is in librime's list, for `select`.
        var index: Int
    }

    enum Schema: String {
        case nineKey = "hex_t9"
        case nineKeyFuzzy = "hex_t9_fuzzy"
        case pinyin = "hex_pinyin"
        case pinyinFuzzy = "hex_pinyin_fuzzy"
    }

    /// Nil where the dictionary isn't in this build.
    static let shared: RimeEngine? = RimeEngine()

    private let api: RimeApi
    private var session: RimeSessionId = 0
    private var schema: Schema?

    /// The compiled dictionary: in the keyboard's own bundle, or the keyboard inside the app's.
    static var dataDirectory: URL? {
        let places = [Bundle.main.resourceURL, Bundle.main.builtInPlugInsURL?.appendingPathComponent("HEXKeyboard.appex")]
        return places.compactMap { $0?.appendingPathComponent("Rime/data") }
            .first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("build/default.yaml").path) }
    }

    private static let grammar = "hex-zh-hans.gram"

    private init?(data: URL? = RimeEngine.dataDirectory) {
        guard let data, let pointer = rime_get_api() else { return nil }
        api = pointer.pointee
        let files = FileManager.default
        let user = (files.containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)
            ?? files.temporaryDirectory).appendingPathComponent("Rime", isDirectory: true)
        try? files.createDirectory(at: user, withIntermediateDirectories: true)
        // The grammar is read from the user's folder: a copy goes there, again when a release changes it.
        let grammar = data.appendingPathComponent(Self.grammar), copy = user.appendingPathComponent(Self.grammar)
        let size = { (url: URL) in (try? files.attributesOfItem(atPath: url.path)[.size]) as? Int }
        if let shipped = size(grammar), size(copy) != shipped {
            try? files.removeItem(at: copy)
            try? files.copyItem(at: grammar, to: copy)
        }
        var traits = RimeTraits()
        traits.data_size = Int32(MemoryLayout<RimeTraits>.size - MemoryLayout<Int32>.size)
        let built = data.appendingPathComponent("build").path
        // librime keeps the pointers: these strings live as long as the process.
        traits.shared_data_dir = UnsafePointer(strdup(data.path))
        traits.user_data_dir = UnsafePointer(strdup(user.path))
        traits.prebuilt_data_dir = UnsafePointer(strdup(built))
        traits.staging_dir = UnsafePointer(strdup(built))
        traits.app_name = UnsafePointer(strdup("rime.hex"))
        traits.distribution_name = UnsafePointer(strdup("Hex"))
        traits.distribution_code_name = UnsafePointer(strdup("hex"))
        traits.distribution_version = UnsafePointer(strdup("2"))
        traits.min_log_level = 3
        traits.log_dir = UnsafePointer(strdup(""))
        api.setup?(&traits)
        api.initialize?(&traits)
    }

    /// Starts over on `schema`; false where it can't be read.
    @discardableResult
    func use(_ schema: Schema) -> Bool {
        if session == 0 || api.find_session?(session) == 0 { session = api.create_session?() ?? 0 }
        guard session != 0 else { return false }
        if self.schema != schema {
            guard api.select_schema?(session, schema.rawValue) != 0 else { return false }
            self.schema = schema
        }
        api.clear_composition?(session)
        return true
    }

    /// The keys typed and not yet entered, as typed.
    var input: String {
        guard session != 0, let text = api.get_input?(session) else { return "" }
        return String(cString: text)
    }

    func setInput(_ text: String) {
        guard session != 0 else { return }
        api.set_input?(session, text)
    }

    /// A key by its X11 keysym: a letter or digit's ASCII, 0xff08 for backspace.
    func press(_ keysym: Int32) {
        guard session != 0 else { return }
        _ = api.process_key?(session, keysym, 0)
    }

    func clear() {
        guard session != 0 else { return }
        api.clear_composition?(session)
    }

    /// The characters already picked of what is being typed, and how much of `input` they took.
    func picked() -> (text: String, consumed: Int) {
        guard session != 0 else { return ("", 0) }
        var context = RimeContext()
        context.data_size = Int32(MemoryLayout<RimeContext>.size - MemoryLayout<Int32>.size)
        guard api.get_context?(session, &context) != 0 else { return ("", 0) }
        defer { _ = api.free_context?(&context) }
        guard let preedit = context.composition.preedit else { return ("", 0) }
        let bytes = Array(String(cString: preedit).utf8)
        let start = min(max(0, Int(context.composition.sel_start)), bytes.count)
        let rest = bytes[start...].filter { $0 != UInt8(ascii: " ") }.count
        return (String(decoding: bytes[..<start], as: UTF8.self), max(0, input.utf8.count - rest))
    }

    func candidates(limit: Int = 80) -> [Candidate] {
        guard session != 0 else { return [] }
        var iterator = RimeCandidateListIterator()
        guard api.candidate_list_begin?(session, &iterator) != 0 else { return [] }
        defer { api.candidate_list_end?(&iterator) }
        var found: [Candidate] = []
        while found.count < limit, api.candidate_list_next?(&iterator) != 0 {
            guard let text = iterator.candidate.text else { continue }
            found.append(Candidate(
                text: String(cString: text),
                reading: iterator.candidate.comment.map { String(cString: $0) } ?? "",
                index: Int(iterator.index)
            ))
        }
        return found
    }

    /// Picks a candidate; what is left of the keys stays to be converted.
    func select(_ index: Int) {
        guard session != 0 else { return }
        _ = api.select_candidate?(session, index)
    }

    /// Enters everything typed as its first candidates read it.
    func commitAll() {
        guard session != 0 else { return }
        _ = api.commit_composition?(session)
    }

    /// The text librime entered since the last call, to go into the field.
    func takeCommit() -> String? {
        guard session != 0 else { return nil }
        var commit = RimeCommit()
        commit.data_size = Int32(MemoryLayout<RimeCommit>.size - MemoryLayout<Int32>.size)
        guard api.get_commit?(session, &commit) != 0 else { return nil }
        defer { _ = api.free_commit?(&commit) }
        return commit.text.map { String(cString: $0) }
    }

    /// Writes what was learned to disk: the keyboard is going away.
    func sync() {
        guard session != 0 else { return }
        api.destroy_session?(session)
        session = 0
        schema = nil
    }
}
