import Foundation
import NaturalLanguage

/// What a clipboard item is, for the panel's filters.
nonisolated enum ClipboardKind: String, CaseIterable, Sendable {
    case link, number, email, text
}

/// Reading a clipboard item: what it is, the numbers in it, its words, and other ways to paste it.
nonisolated enum ClipboardText {
    static func kind(of text: String) -> ClipboardKind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if matches(trimmed, #"^[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#) { return .email }
        if matches(trimmed, #"https?://\S+"#) || matches(trimmed, #"^(www\.)?[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}(/\S*)?$"#) {
            return .link
        }
        if matches(trimmed, #"^[+(]?\d[\d\s().,-]{2,}$"#) || !numbers(in: trimmed).isEmpty && trimmed.count <= 120 { return .number }
        return .text
    }

    /// Verification codes, phone numbers and order numbers in `text`: runs of four or more
    /// digits (spaces and dashes inside a phone number allowed), longest sensible first; none
    /// when the text is just that number.
    static func numbers(in text: String) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"(?<![\d.])\+?\d(?:[\d]|[ -](?=\d)){3,23}(?![\d.]*\d)"#) else { return [] }
        let source = trimmed as NSString
        var found: [String] = []
        for match in regex.matches(in: trimmed, range: NSRange(location: 0, length: source.length)) {
            let value = source.substring(with: match.range)
            let digits = value.filter(\.isNumber)
            guard digits.count >= 4, value != trimmed, !found.contains(value) else { continue }
            // A year in a date is not a code.
            if digits.count == 4, matches(source.substring(from: match.range.location), #"^(19|20)\d\d\s*[年/.-]"#) { continue }
            found.append(value)
        }
        return Array(found.prefix(3))
    }

    static func links(in text: String) -> [String] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        return detector.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
            .compactMap { $0.url?.scheme == "mailto" ? nil : (text as NSString).substring(with: $0.range) }
    }

    /// A verification code's message, or one word that reads like a password or a key.
    static func isSensitive(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if matches(trimmed, #"^\d{4,8}$"#) { return true }
        if matches(trimmed, #"(验证码|校验码|动态码|verification code|passcode|one-time|OTP)"#, caseless: true),
           matches(trimmed, #"(?<!\d)\d{4,8}(?!\d)"#) { return true }
        guard !trimmed.contains(where: \.isWhitespace), (8...128).contains(trimmed.count), links(in: trimmed).isEmpty,
              !matches(trimmed, #"@.+\."#) else { return false }
        let classes = [
            trimmed.contains(where: \.isLowercase), trimmed.contains(where: \.isUppercase),
            trimmed.contains(where: \.isNumber), trimmed.contains { $0.isPunctuation || $0.isSymbol },
        ].filter { $0 }.count
        return classes >= 3 && trimmed.allSatisfy(\.isASCII)
    }

    enum Split: String, CaseIterable, Sendable {
        case words, sentences, lines
    }

    /// `text` in pieces to pick from: words (Chinese by word, as the system segments it),
    /// sentences (cut after each ending mark or comma) or lines. Punctuation and spaces
    /// between words are pieces of their own only where they are marks worth typing.
    static func split(_ text: String, by split: Split) -> [String] {
        let text = String(text.prefix(2_000))
        switch split {
        case .lines:
            return text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        case .sentences:
            var pieces: [String] = []
            var current = ""
            let ends: Set<Character> = ["。", "！", "？", "；", "，", "、", ".", "!", "?", ";", ",", "\n"]
            let characters = Array(text)
            for (index, character) in characters.enumerated() {
                if character != "\n" { current.append(character) }
                // A dot inside a number or a word (3.5, a.com) is not an ending.
                let inside = (character == "." || character == ",") && index + 1 < characters.count && !characters[index + 1].isWhitespace
                if ends.contains(character), !inside {
                    let piece = current.trimmingCharacters(in: .whitespaces)
                    if !piece.isEmpty { pieces.append(piece) }
                    current = ""
                }
            }
            let rest = current.trimmingCharacters(in: .whitespaces)
            if !rest.isEmpty { pieces.append(rest) }
            return pieces
        case .words:
            let tokenizer = NLTokenizer(unit: .word)
            tokenizer.string = text
            var pieces: [String] = []
            var cursor = text.startIndex
            let between = { (range: Range<String.Index>) in
                for character in text[range] where !character.isWhitespace { pieces.append(String(character)) }
            }
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                between(cursor..<range.lowerBound)
                pieces.append(String(text[range]))
                cursor = range.upperBound
                return true
            }
            between(cursor..<text.endIndex)
            return pieces
        }
    }

    /// Picked pieces as one text: lines on lines, Latin words spaced, the rest run together.
    static func join(_ pieces: [String], by split: Split) -> String {
        if split == .lines { return pieces.joined(separator: "\n") }
        var joined = ""
        for piece in pieces {
            if let last = joined.last, let first = piece.first,
               (last.isASCII && (last.isLetter || last.isNumber) || ".,!?;:".contains(last)) && first.isASCII && (first.isLetter || first.isNumber) {
                joined.append(" ")
            }
            joined.append(piece)
        }
        return joined
    }

    enum Variant: String, CaseIterable, Sendable {
        case trimmed, oneLine, upper, lower, digits
    }

    static func variant(_ variant: Variant, of text: String) -> String {
        switch variant {
        case .trimmed: text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .oneLine:
            text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
        case .upper: text.uppercased()
        case .lower: text.lowercased()
        case .digits: text.filter(\.isNumber)
        }
    }

    private static func matches(_ text: String, _ pattern: String, caseless: Bool = false) -> Bool {
        text.range(of: pattern, options: caseless ? [.regularExpression, .caseInsensitive] : .regularExpression) != nil
    }
}
