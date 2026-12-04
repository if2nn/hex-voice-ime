import Foundation

/// TypeSafe's Jev, a model that answers typed questions with probabilities instead of
/// writing text (`POST /v1/systemone`, docs.typesafe.ai). Hex asks it two things: which
/// nine-key candidate fits what is before the cursor, and whether a word from the journal
/// is a name or term worth keeping in the vocabulary. Off until a key is entered.
nonisolated enum JevClient {
    struct Configuration: Sendable {
        var base: String
        var key: String
        var model: String
    }

    static let defaultBase = "https://api.typesafe.ai"
    static let defaultModel = "jev-latest"
    /// Candidates sent for one rerank.
    static let rerankCount = 8

    // MARK: Candidates

    /// The request that asks which of `candidates` comes next after `context`.
    static func rerankBody(model: String, context: String, pinyin: String, candidates: [String]) -> [String: Any] {
        var criteria: [String: String] = [:]
        for (index, candidate) in candidates.enumerated() { criteria["c\(index)"] = candidate }
        return [
            "model": model,
            "state": ["text_before_cursor": context, "pinyin_typed": pinyin],
            "questions": ["next": [
                "type": "choice",
                "instructions": "A person is typing Chinese with a pinyin keyboard. Which candidate are they most likely typing next, right after text_before_cursor? Each option is the candidate's text.",
                "criteria": criteria,
            ]],
        ]
    }

    /// `candidates` with the likeliest first; equal ones keep their order.
    static func reranked<T>(_ candidates: [T], response: Data) -> [T]? {
        guard let probabilities = answer("next", in: response)?["probabilities"] as? [String: Any] else { return nil }
        let scored = candidates.enumerated().map { index, candidate in
            (candidate, (probabilities["c\(index)"] as? NSNumber)?.doubleValue ?? 0, index)
        }
        return scored.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.2 < $1.2 }.map(\.0)
    }

    static func rerank<T: Sendable>(
        _ candidates: [T],
        text: @Sendable (T) -> String,
        context: String,
        pinyin: String,
        configuration: Configuration,
        timeout: TimeInterval = 0.6,
        session: URLSession = .shared
    ) async -> [T]? {
        let head = Array(candidates.prefix(rerankCount))
        guard head.count > 1 else { return nil }
        let body = rerankBody(model: configuration.model, context: context, pinyin: pinyin, candidates: head.map(text))
        guard let data = try? await send(body, configuration: configuration, timeout: timeout, session: session),
              let ordered = reranked(head, response: data) else { return nil }
        return ordered + candidates.dropFirst(rerankCount)
    }

    // MARK: Vocabulary

    /// One request asking, for each term, whether it is a name or term of the person's own.
    static func termsBody(model: String, terms: [(term: String, sentence: String)]) -> [String: Any] {
        var state: [String: String] = [:]
        var questions: [String: Any] = [:]
        for (index, item) in terms.enumerated() {
            state["sentence_\(index)"] = item.sentence
            questions["t\(index)"] = [
                "type": "noul",
                "instructions": "In sentence_\(index), is 「\(item.term)」 a complete proper noun or specialist term (a person, product, company, place or technical term) that a speech recogniser or pinyin keyboard would not know, and so worth adding to a personal vocabulary? Fragments of ordinary words and common everyday words are not.",
            ]
        }
        return ["model": model, "state": state, "questions": questions]
    }

    static func termProbabilities(count: Int, response: Data) -> [Double?] {
        (0..<count).map { (answer("t\($0)", in: response)?["noul"] as? NSNumber)?.doubleValue }
    }

    static func judge(
        _ terms: [(term: String, sentence: String)],
        configuration: Configuration,
        session: URLSession = .shared
    ) async throws -> [Double?] {
        guard !terms.isEmpty else { return [] }
        let data = try await send(termsBody(model: configuration.model, terms: terms), configuration: configuration, timeout: 30, session: session)
        return termProbabilities(count: terms.count, response: data)
    }

    /// A one-question request, to check the key and address.
    static func check(_ configuration: Configuration, session: URLSession = .shared) async throws {
        let data = try await send(
            termsBody(model: configuration.model, terms: [("Soniox", "我用 Soniox 做语音识别。")]),
            configuration: configuration, timeout: 20, session: session
        )
        guard termProbabilities(count: 1, response: data).first.flatMap({ $0 }) != nil else {
            throw CloudError("Jev: " + String(decoding: data.prefix(200), as: UTF8.self))
        }
    }

    // MARK: Transport

    private static func answer(_ name: String, in response: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
              let answers = object["answers"] as? [String: Any] else { return nil }
        return answers[name] as? [String: Any]
    }

    static func url(base: String) -> URL? {
        var base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix("/v1/systemone") { return URL(string: base) }
        if base.hasSuffix("/v1") { return URL(string: base + "/systemone") }
        return URL(string: base + "/v1/systemone")
    }

    private static func send(
        _ body: [String: Any], configuration: Configuration, timeout: TimeInterval, session: URLSession
    ) async throws -> Data {
        guard let url = url(base: configuration.base) else { throw CloudError("Jev address isn't a URL") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(configuration.key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw CloudError("Jev: " + String(decoding: data.prefix(200), as: UTF8.self))
        }
        return data
    }
}

/// Words the journal keeps saying that may be names or terms: the ones Jev is asked about.
nonisolated enum VocabularyMiner {
    struct Found: Equatable, Sendable {
        var term: String
        var sentence: String
        var count: Int
    }

    /// Latin words with a capital or a digit said twice or more, and runs of two to four
    /// Chinese characters said three times or more that `isKnown` doesn't know, the most
    /// said first. A run inside a longer one said as often is dropped.
    static func candidates(in texts: [String], known isKnown: (String) -> Bool, existing: [String], limit: Int = 40) -> [Found] {
        var counts: [String: Int] = [:]
        var sentences: [String: String] = [:]
        func note(_ term: String, _ sentence: String) {
            counts[term, default: 0] += 1
            if sentences[term] == nil { sentences[term] = String(sentence.prefix(120)) }
        }
        for text in texts {
            for sentence in text.split(whereSeparator: { "。！？!?\n；;".contains($0) }).map(String.init) {
                var latin = "", han: [Character] = []
                func flush() {
                    if latin.count >= 2, latin.contains(where: { $0.isUppercase || $0.isNumber }),
                       latin.contains(where: \.isLetter) { note(latin, sentence) }
                    latin = ""
                    if han.count >= 2 {
                        for size in 2...4 where han.count >= size {
                            for start in 0...(han.count - size) { note(String(han[start..<start + size]), sentence) }
                        }
                    }
                    han = []
                }
                for character in sentence {
                    let isHan = character.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
                    if isHan {
                        if !latin.isEmpty { flush() }
                        han.append(character)
                    } else if character.isASCII, character.isLetter || character.isNumber {
                        if !han.isEmpty { flush() }
                        latin.append(character)
                    } else {
                        flush()
                    }
                }
                flush()
            }
        }
        let have = Set(existing.map { $0.lowercased() })
        let kept = counts.filter { term, count in
            guard !have.contains(term.lowercased()) else { return false }
            let isHan = term.unicodeScalars.first.map { (0x4E00...0x9FFF).contains($0.value) } ?? false
            return isHan ? count >= 3 && !isKnown(term) : count >= 2
        }
        let terms = kept.keys.filter { term in
            // Against everything counted, so a piece of a term already in the vocabulary stays out.
            !counts.contains { other, count in other.count > term.count && other.contains(term) && count >= kept[term]! }
        }
        return terms.sorted { kept[$0]! != kept[$1]! ? kept[$0]! > kept[$1]! : $0 < $1 }.prefix(limit).map {
            Found(term: $0, sentence: sentences[$0] ?? "", count: kept[$0]!)
        }
    }
}
