import AVFoundation
import Foundation

/// What a cloud speech service heard.
nonisolated struct CloudTranscript: Equatable, Sendable {
    var text: String
    /// The service's own translation (Soniox's real-time translation), when asked for.
    var translation: String?
    /// The language most of it was in, as the service names it (`zh`).
    var language: String?
}

/// Soniox's responses as one transcript. Every response carries the tokens that became final
/// since the last one, then the whole non-final tail again; a translation's tokens come in the
/// same list, marked.
nonisolated struct SonioxTokens: Sendable {
    private(set) var finalText = ""
    private(set) var tentativeText = ""
    private(set) var finalTranslation = ""
    private(set) var tentativeTranslation = ""
    private var languages: [String: Int] = [:]

    /// The response's tokens (`tokens` in its JSON).
    mutating func apply(_ tokens: [[String: Any]]) {
        tentativeText = ""
        tentativeTranslation = ""
        for token in tokens {
            guard let text = token["text"] as? String, !Self.isMarker(text) else { continue }
            let isFinal = token["is_final"] as? Bool ?? false
            if token["translation_status"] as? String == "translation" {
                if isFinal { finalTranslation += text } else { tentativeTranslation += text }
            } else {
                if isFinal {
                    finalText += text
                    if let language = token["language"] as? String { languages[language, default: 0] += text.count }
                } else {
                    tentativeText += text
                }
            }
        }
    }

    /// `<end>` and `<fin>`: where Soniox marks an endpoint or a finalization, not words.
    static func isMarker(_ text: String) -> Bool {
        text.hasPrefix("<") && text.hasSuffix(">") && text.count <= 6
    }

    var live: LiveTranscript {
        LiveTranscript(
            settled: finalText.trimmingCharacters(in: .whitespacesAndNewlines),
            tentative: tentativeText.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    /// Everything heard, the tail included: after the stream ends every token is final, and a
    /// stream that broke still gives what it had.
    var transcript: CloudTranscript {
        let translation = (finalTranslation + tentativeTranslation).trimmingCharacters(in: .whitespacesAndNewlines)
        return CloudTranscript(
            text: (finalText + tentativeText).trimmingCharacters(in: .whitespacesAndNewlines),
            translation: translation.isEmpty ? nil : translation,
            language: languages.max { $0.value < $1.value }?.key
        )
    }
}

/// One dictation's Soniox real-time session: opened as the capture starts, fed each chunk as
/// it arrives (at 16 kHz), and asked for the whole transcript once the capture stops. Nothing
/// it does can lose audio: the recording file is the dictation, and a stream that fails is
/// replaced by `transcribe(file:)` over the file.
@MainActor
final class SonioxStream {
    nonisolated struct Configuration: Sendable {
        var endpoint: String
        var key: String
        var model: String
        var languageHints: [String]
        var terms: [String]
        /// Soniox translates into this language as it transcribes; nil only transcribes.
        var translationTarget: String?

        init(settings: CloudSettings = CloudSettings(), terms: [String] = [], translationTarget: String? = nil) {
            endpoint = settings.sonioxEndpoint
            key = settings.sonioxKey
            model = settings.sonioxModel
            languageHints = settings.languageHints
            self.terms = terms
            self.translationTarget = translationTarget
        }

        /// The stream's first message.
        func startMessage(sampleRate: Int) -> [String: Any] {
            var message: [String: Any] = [
                "model": model,
                "audio_format": "pcm_s16le",
                "sample_rate": sampleRate,
                "num_channels": 1,
                "enable_language_identification": true,
            ]
            if !languageHints.isEmpty { message["language_hints"] = languageHints }
            if !terms.isEmpty { message["context"] = ["terms": Array(terms.prefix(200))] }
            if let translationTarget {
                message["translation"] = ["type": "one_way", "target_language": translationTarget]
            }
            return message
        }
    }

    /// Unsent audio past this (a minute of it) means the network isn't keeping up: the stream
    /// gives up and the recording is transcribed from its file instead.
    static let maximumPendingBytes = 16_000 * 2 * 60

    /// The words so far, for the keyboard's preview.
    var onLive: ((LiveTranscript) -> Void)?
    private let configuration: Configuration
    private var downsampler: PCMDownsampler
    private var socket: URLSessionWebSocketTask?
    private let session: URLSession
    private var outbox: [URLSessionWebSocketTask.Message] = []
    private var pendingBytes = 0
    private var sending = false
    private var tokens = SonioxTokens()
    private var failure: CloudError?
    private var finished = false
    private var ended = false
    private var waiter: CheckedContinuation<Void, Never>?
    private let log: @Sendable (String) -> Void
    private let startedAt = Date()
    private var firstWordsAt: Date?
    private var connected = false

    init(configuration: Configuration, sampleRate: Double, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.configuration = configuration
        self.log = log
        downsampler = PCMDownsampler(inputRate: sampleRate)
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.timeoutIntervalForRequest = 15
        sessionConfiguration.waitsForConnectivity = false
        session = URLSession(configuration: sessionConfiguration)
    }

    func start() {
        guard socket == nil, failure == nil else { return }
        guard let url = URL(string: configuration.endpoint), ["ws", "wss"].contains(url.scheme?.lowercased() ?? "") else {
            fail(CloudError("Soniox address isn't a ws:// or wss:// URL"))
            return
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(configuration.key)", forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 4 * 1_048_576
        self.socket = socket
        socket.resume()
        let message = configuration.startMessage(sampleRate: Int(downsampler.outputRate))
        if let data = try? JSONSerialization.data(withJSONObject: message), let text = String(data: data, encoding: .utf8) {
            outbox.append(.string(text))
        }
        pump()
        Task { [weak self] in await self?.receive(from: socket) }
    }

    /// A chunk of the capture's 16-bit mono PCM, at the rate given to `init`.
    func append(_ pcm: Data) {
        guard failure == nil, !ended else { return }
        let data = downsampler.process(pcm)
        guard !data.isEmpty else { return }
        pendingBytes += data.count
        guard pendingBytes <= Self.maximumPendingBytes else {
            fail(CloudError("Soniox: the network didn't keep up with the audio"))
            return
        }
        // Chunks waiting behind a slow send go out as one frame.
        if case .data(let last)? = outbox.last, last.count + data.count < 256 * 1024 {
            outbox[outbox.count - 1] = .data(last + data)
        } else {
            outbox.append(.data(data))
        }
        pump()
    }

    /// Ends the stream and waits for Soniox to finish the words still in flight: at most
    /// `patience` seconds, after which what was heard so far is thrown away with an error so
    /// the recording is transcribed from its file.
    func finish(patience: TimeInterval = 12) async throws -> CloudTranscript {
        if !ended {
            ended = true
            // An empty text frame ends the stream.
            outbox.append(.string(""))
            pump()
        }
        if failure == nil, !finished {
            let timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(patience))
                guard !Task.isCancelled else { return }
                self?.fail(CloudError("Soniox didn't finish within \(Int(patience)) s"))
            }
            await withCheckedContinuation { waiter = $0 }
            timeout.cancel()
        }
        close()
        if let failure { throw failure }
        log(String(
            format: "soniox: finished %.1f s after start, first words %@",
            Date().timeIntervalSince(startedAt),
            firstWordsAt.map { String(format: "%.1f s", $0.timeIntervalSince(startedAt)) } ?? "none"
        ))
        return tokens.transcript
    }

    /// Drops the stream: a cancelled dictation.
    func cancel() {
        ended = true
        onLive = nil
        if failure == nil, !finished { failure = CloudError("cancelled") }
        close()
        wake()
    }

    var hasFailed: Bool { failure != nil }

    private func close() {
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        session.invalidateAndCancel()
        outbox = []
    }

    private func wake() {
        waiter?.resume()
        waiter = nil
    }

    private func fail(_ error: CloudError) {
        guard failure == nil, !finished else { return }
        failure = error
        log("soniox: failed (\(error.message))")
        close()
        wake()
    }

    private func pump() {
        guard !sending, let socket, !outbox.isEmpty else { return }
        sending = true
        Task { [weak self] in
            while let self, self.socket === socket, !self.outbox.isEmpty {
                let message = self.outbox.removeFirst()
                if case .data(let data) = message { self.pendingBytes -= data.count }
                do {
                    try await socket.send(message)
                    if !self.connected {
                        // The first send returns once the connection is made.
                        self.connected = true
                        self.log("soniox: connected \(Int(Date().timeIntervalSince(self.startedAt) * 1000)) ms after opening")
                    }
                } catch {
                    self.fail(CloudError("Soniox send: \(Self.describe(error))"))
                    break
                }
            }
            self?.sending = false
        }
    }

    private func receive(from socket: URLSessionWebSocketTask) async {
        while self.socket === socket {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await socket.receive()
            } catch {
                if !finished { fail(CloudError("Soniox connection: \(Self.describe(error))")) }
                return
            }
            let data: Data = switch message {
            case .string(let text): Data(text.utf8)
            case .data(let data): data
            @unknown default: Data()
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            if let code = object["error_code"] {
                let type = object["error_type"] as? String ?? ""
                let detail = object["error_message"] as? String ?? ""
                fail(CloudError("Soniox \(code) \(type) \(detail.prefix(160))"))
                return
            }
            if let list = object["tokens"] as? [[String: Any]] {
                tokens.apply(list)
                let live = tokens.live
                if firstWordsAt == nil, !live.isEmpty { firstWordsAt = Date() }
                if !ended { onLive?(live) }
            }
            if object["finished"] as? Bool == true {
                finished = true
                wake()
                return
            }
        }
    }

    private static func describe(_ error: any Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code) \(error.localizedDescription.prefix(120))"
    }

    /// A recording's transcript from its file: for a dictation whose live stream failed, and
    /// for one left by a keyboard that iOS ended.
    static func transcribe(
        file url: URL,
        configuration: Configuration,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> CloudTranscript {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true)
        let rate = file.processingFormat.sampleRate
        let stream = SonioxStream(configuration: configuration, sampleRate: rate, log: log)
        stream.start()
        let frames = AVAudioFrameCount(rate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else {
            throw CloudError("no audio buffer")
        }
        while file.framePosition < file.length, !stream.hasFailed {
            try file.read(into: buffer, frameCount: frames)
            guard buffer.frameLength > 0, let samples = buffer.int16ChannelData?[0] else { break }
            stream.append(Data(bytes: samples, count: Int(buffer.frameLength) * 2))
            // A second of audio at a time, so the unsent audio stays small on a slow network.
            while stream.pendingBytes > 16_000 * 2 * 5, !stream.hasFailed {
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        let seconds = Double(file.length) / rate
        return try await stream.finish(patience: 20 + seconds)
    }
}
