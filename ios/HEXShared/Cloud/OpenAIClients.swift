import AVFoundation
import Foundation

/// The parts of OpenAI's HTTP API that other providers copy.
nonisolated enum OpenAIEndpoint {
    /// `base` with `path` after it: a base that already ends in the path (a whole URL pasted
    /// from a provider's docs) is used as it is, and one without a version gets none added.
    static func url(base: String, path: String) -> URL? {
        var base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if base.hasSuffix(path) { return URL(string: base) }
        return URL(string: base + path)
    }

    static func request(_ url: URL, key: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return request
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()
}

/// `POST /audio/transcriptions`, as OpenAI, Groq, SiliconFlow and self-hosted Whisper servers
/// take it: the recording as a 16 kHz WAV file in a multipart form, the text back.
nonisolated enum OpenAITranscription {
    struct Configuration: Sendable {
        var baseURL: String
        var key: String
        var model: String
        var prompt: String
        /// Sent as `language` only when there is exactly one hint; mixed speech sends none.
        var languageHints: [String]

        init(settings: CloudSettings = CloudSettings(), terms: [String] = []) {
            baseURL = settings.speechURL
            key = settings.speechKey
            model = settings.speechModel
            let words = terms.prefix(60).joined(separator: ", ")
            prompt = [settings.speechPrompt, words].filter { !$0.isEmpty }.joined(separator: "\n")
            languageHints = settings.languageHints
        }
    }

    static func transcribe(file url: URL, configuration: Configuration) async throws -> CloudTranscript {
        guard let endpoint = OpenAIEndpoint.url(base: configuration.baseURL, path: "/audio/transcriptions") else {
            throw CloudError("Transcription address isn't a URL")
        }
        let boundary = "hex-\(UUID().uuidString)"
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString).form")
        defer { try? FileManager.default.removeItem(at: body) }
        let seconds = try writeForm(to: body, recording: url, boundary: boundary, configuration: configuration)
        var request = OpenAIEndpoint.request(endpoint, key: configuration.key, timeout: 60 + seconds)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await OpenAIEndpoint.session.upload(for: request, fromFile: body)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw CloudError.http(status, body: data) }
        return try parse(data)
    }

    /// `{"text": …}` (and `language` in the verbose form), or the bare text of `response_format=text`.
    static func parse(_ data: Data) throws -> CloudTranscript {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            guard let text = object["text"] as? String else { throw CloudError("Transcription reply has no text") }
            return CloudTranscript(
                text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                translation: nil,
                language: object["language"] as? String
            )
        }
        guard let text = String(data: data, encoding: .utf8) else { throw CloudError("Transcription reply isn't text") }
        return CloudTranscript(text: text.trimmingCharacters(in: .whitespacesAndNewlines), translation: nil, language: nil)
    }

    /// Writes the form to a file, a second of audio at a time, so the keyboard never holds the
    /// recording in memory. Returns the recording's length in seconds.
    static func writeForm(
        to body: URL,
        recording: URL,
        boundary: String,
        configuration: Configuration
    ) throws -> Double {
        let file = try AVAudioFile(forReading: recording, commonFormat: .pcmFormatInt16, interleaved: true)
        let rate = file.processingFormat.sampleRate
        var downsampler = PCMDownsampler(inputRate: rate)
        let frames = AVAudioFrameCount(rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw CloudError("no audio buffer")
        }
        FileManager.default.createFile(atPath: body.path, contents: nil)
        let handle = try FileHandle(forWritingTo: body)
        defer { try? handle.close() }
        var head = Data()
        func field(_ name: String, _ value: String) {
            head.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        field("model", configuration.model)
        field("response_format", "json")
        if !configuration.prompt.isEmpty { field("prompt", configuration.prompt) }
        if configuration.languageHints.count == 1 { field("language", configuration.languageHints[0]) }
        head.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        try handle.write(contentsOf: head)
        let headerOffset = try handle.offset()
        try handle.write(contentsOf: WAVFile.header(sampleRate: Int(downsampler.outputRate), byteCount: 0))
        var bytes = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: frames)
            guard buffer.frameLength > 0, let samples = buffer.int16ChannelData?[0] else { break }
            let chunk = downsampler.process(Data(bytes: samples, count: Int(buffer.frameLength) * 2))
            bytes += chunk.count
            try handle.write(contentsOf: chunk)
        }
        try handle.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        try handle.seek(toOffset: headerOffset)
        try handle.write(contentsOf: WAVFile.header(sampleRate: Int(downsampler.outputRate), byteCount: bytes))
        return Double(file.length) / rate
    }
}

/// `POST /chat/completions`: the language model that cleans up or translates a dictation.
nonisolated enum LanguageModelClient {
    struct Configuration: Sendable {
        var baseURL: String
        var key: String
        var model: String

        init(settings: CloudSettings = CloudSettings()) {
            baseURL = settings.modelURL
            key = settings.modelKey
            model = settings.modelName
        }
    }

    /// Temperature 0: these are transforms of the text, and a warmer model drifts into
    /// translating or answering it. `temperature` is left out for a model that refuses it.
    static func body(model: String, system: String, text: String, temperature: Bool = true) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "stream": false,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": text],
            ],
        ]
        if !temperature { body["temperature"] = nil }
        return body
    }

    /// The reply's text: `choices[0].message.content`, as a string or as a list of text parts,
    /// without a reasoning model's `<think>` block.
    static func parse(_ data: Data) throws -> String {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            throw CloudError("Language model reply has no message")
        }
        var text = ""
        if let content = message["content"] as? String {
            text = content
        } else if let parts = message["content"] as? [[String: Any]] {
            text = parts.compactMap { $0["text"] as? String }.joined()
        }
        if let open = text.range(of: "<think>"), let close = text.range(of: "</think>"), open.lowerBound < close.lowerBound {
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw CloudError("Language model reply is empty") }
        return text
    }

    static func complete(system: String, text: String, configuration: Configuration) async throws -> String {
        guard !configuration.model.isEmpty else { throw CloudError("No language model is set up in the app") }
        guard let endpoint = OpenAIEndpoint.url(base: configuration.baseURL, path: "/chat/completions") else {
            throw CloudError("Language model address isn't a URL")
        }
        var request = OpenAIEndpoint.request(endpoint, key: configuration.key, timeout: 45)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(
            withJSONObject: body(model: configuration.model, system: system, text: text)
        )
        var (data, response) = try await OpenAIEndpoint.session.data(for: request)
        var status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Some models take only their default temperature and say so with a 400.
        if status == 400, String(data: data.prefix(2000), encoding: .utf8)?.contains("temperature") == true {
            request.httpBody = try JSONSerialization.data(
                withJSONObject: body(model: configuration.model, system: system, text: text, temperature: false)
            )
            (data, response) = try await OpenAIEndpoint.session.data(for: request)
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
        }
        guard (200..<300).contains(status) else { throw CloudError.http(status, body: data) }
        return CloudPrompts.unwrapped(try parse(data))
    }

    /// `text` cleaned up as the bar's `style` asks; unchanged in Verbatim.
    static func polish(
        _ text: String,
        style: DictationStyle = .polished,
        settings: CloudSettings = CloudSettings()
    ) async throws -> String {
        guard let prompt = settings.polishPrompt(for: style) else { return text }
        return try await complete(
            system: prompt,
            text: CloudPrompts.transcript(text),
            configuration: Configuration(settings: settings)
        )
    }

    /// `text` changed as `instruction` (what the person said) asks.
    static func edit(_ text: String, instruction: String, settings: CloudSettings = CloudSettings()) async throws -> String {
        try await complete(
            system: CloudPrompts.edit,
            text: CloudPrompts.draft(text, instruction: instruction),
            configuration: Configuration(settings: settings)
        )
    }

    /// `target` is a BCP 47 code (`en`, `zh-TW`); the prompt names it in English.
    static func translate(_ text: String, to target: String, settings: CloudSettings = CloudSettings()) async throws -> String {
        let name = Locale(identifier: "en").localizedString(forIdentifier: target) ?? target
        let system = settings.translatePrompt.replacingOccurrences(of: "{target_language}", with: "\(name) (\(target))")
        return try await complete(system: system, text: text, configuration: Configuration(settings: settings))
    }
}
