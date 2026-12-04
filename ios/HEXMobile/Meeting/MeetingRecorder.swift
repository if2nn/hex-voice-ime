import ActivityKit
@preconcurrency import AVFoundation
import DualKit
import SwiftUI
import UserNotifications

/// A long recording made in Hex itself (a meeting): the microphone stays open in the
/// background, Soniox transcribes as it goes, and the audio and the words are written to
/// disk every few seconds, so a recording iOS ends early is still there the next time Hex
/// opens. The keyboard's own dictation is separate and unchanged.
@MainActor @Observable
final class MeetingRecorder {
    static let shared = MeetingRecorder()

    nonisolated struct Saved: Codable, Sendable {
        var id: String
        var startedAt: Date
        var savedAt: Date
        var text: String
    }

    enum Phase: Equatable { case idle, recording, paused, finishing }

    private(set) var phase: Phase = .idle
    private(set) var startedAt: Date?
    /// The words settled so far, then the ones Soniox may still change.
    private(set) var settled = ""
    private(set) var tentative = ""
    private(set) var problem: String?
    /// Why this recording has no Live Activity (Dynamic Island, Lock Screen card), when it has none.
    private(set) var activityProblem: String?
    /// A recording that ended without Stop (iOS ended Hex), found at launch and kept.
    private(set) var recovered: Saved?

    @ObservationIgnored private var id = ""
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var writer: SessionAudioWriter?
    @ObservationIgnored private var stream: SonioxStream?
    @ObservationIgnored private var streamStartedAt = Date()
    @ObservationIgnored private var segments: [String] = []
    @ObservationIgnored private var saver: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var activityID: String?
    @ObservationIgnored private var reconnects = 0
    @ObservationIgnored private var tone: Task<Void, Never>?

    var isActive: Bool { phase == .recording || phase == .paused }
    var text: String { [settled, tentative].filter { !$0.isEmpty }.joined(separator: " ") }

    nonisolated private static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: KeyboardBridge.appGroup)?
            .appendingPathComponent("Meetings", isDirectory: true)
    }
    nonisolated private static var stateURL: URL? { folder?.appendingPathComponent("current.json") }
    nonisolated private static func pcmURL(_ id: String) -> URL? { folder?.appendingPathComponent(id + ".pcm") }

    // MARK: Start and stop

    func start() async {
        guard phase == .idle else { return }
        problem = nil
        guard CloudSettings().activeSpeechProvider == .soniox, !CloudSettings().sonioxKey.isEmpty else {
            problem = String(localized: "Meeting recording needs Soniox: add its key in Speech service.")
            return
        }
        guard await AVAudioApplication.requestRecordPermission() else {
            problem = String(localized: "Allow the microphone for Hex in Settings.")
            return
        }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        FeatureUsage.meeting.count()
        id = UUID().uuidString
        guard let url = Self.pcmURL(id), let writer = SessionAudioWriter(url: url) else {
            problem = String(localized: "Couldn\u{2019}t create the recording file.")
            return
        }
        self.writer = writer
        segments = []
        settled = ""
        tentative = ""
        reconnects = 0
        let began = Date()
        startedAt = began
        do {
            try openMicrophone()
        } catch {
            writer.close()
            try? FileManager.default.removeItem(at: url)
            problem = String(localized: "Couldn\u{2019}t open the microphone: \(error.localizedDescription)")
            startedAt = nil
            return
        }
        phase = .recording
        openStream()
        observe()
        save()
        saver = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                self?.tick()
            }
        }
        startActivity(began)
    }

    /// Ends the recording: the words go to today's journal with the audio beside them.
    func stop() async {
        guard isActive else { return }
        phase = .finishing
        saver?.cancel()
        closeMicrophone()
        if let stream {
            self.stream = nil
            if let transcript = try? await stream.finish(patience: 8), !transcript.text.isEmpty {
                tentative = ""
                segments.append(transcript.text)
            } else {
                commitLive()
            }
        }
        settled = segments.joined(separator: "\n")
        tentative = ""
        writer?.close()
        writer = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        let saved = Saved(id: id, startedAt: startedAt ?? Date(), savedAt: Date(), text: settled)
        await Self.file(saved, interrupted: false)
        endActivity()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        startedAt = nil
        phase = .idle
    }

    /// At launch: a recording that never reached Stop is filed as it was last saved.
    func recoverIfNeeded() async {
        guard phase == .idle, let url = Self.stateURL, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder.meeting.decode(Saved.self, from: data) else { return }
        await Self.file(saved, interrupted: true)
        recovered = saved
    }

    func dismissRecovered() { recovered = nil }

    // MARK: Microphone

    private func openMicrophone() throws {
        #if DEBUG
        // UI tests on a machine with no audio input: a quiet tone stands in for the microphone.
        if ProcessInfo.processInfo.arguments.contains("--ui-testing-meeting-tone") {
            let writer = self.writer
            tone = Task { @MainActor [weak self] in
                var phase = 0.0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    var samples = [Int16](repeating: 0, count: 1_600)
                    for index in samples.indices {
                        samples[index] = Int16(2_000 * sin(phase))
                        phase += 2 * .pi * 440 / SessionAudio.sampleRate
                    }
                    let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }
                    writer?.append(data)
                    self?.stream?.append(data)
                }
            }
            return
        }
        #endif
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .defaultToSpeaker, .mixWithOthers])
        try session.setActive(true)
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: SessionAudio.sampleRate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw CloudError("no microphone input")
        }
        Self.tap(input, format: format, target: target, converter: converter, writer: writer)
        engine.prepare()
        try engine.start()
        self.engine = engine
    }

    /// Installed from outside the main actor: the tap's block runs on the audio thread.
    nonisolated private static func tap(
        _ input: AVAudioInputNode, format: AVAudioFormat, target: AVAudioFormat,
        converter: AVAudioConverter, writer: SessionAudioWriter?
    ) {
        input.installTap(onBus: 0, bufferSize: 4_800, format: format) { buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * SessionAudio.sampleRate / format.sampleRate) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buffer
            }
            guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData?[0] else { return }
            let data = Data(bytes: samples, count: Int(output.frameLength) * 2)
            // The file first: it is the recording, whatever the network does.
            writer?.append(data)
            Task { @MainActor in MeetingRecorder.shared.stream?.append(data) }
        }
    }

    private func closeMicrophone() {
        tone?.cancel()
        tone = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue
            Task { @MainActor in MeetingRecorder.shared.interrupted(began: began) }
        })
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                MeetingRecorder.shared.save()
                MeetingRecorder.notify(String(localized: "Meeting recording stopped"), String(localized: "Hex was closed. What was recorded is kept; open Hex to see it."))
            }
        })
    }

    /// A call or another app took the microphone, or gave it back.
    private func interrupted(began: Bool) {
        guard isActive else { return }
        if began {
            closeMicrophone()
            phase = .paused
            updateActivity()
            Self.notify(String(localized: "Meeting recording paused"), String(localized: "Another app is using the microphone. Recording resumes when it is free."))
        } else {
            resume()
        }
    }

    private func resume() {
        guard phase == .paused else { return }
        do {
            try openMicrophone()
            phase = .recording
            updateActivity()
        } catch {
            problem = String(localized: "Couldn\u{2019}t open the microphone: \(error.localizedDescription)")
        }
    }

    // MARK: Soniox

    private func openStream() {
        let stream = SonioxStream(
            configuration: .init(settings: CloudSettings(), terms: CustomVocabularySettings().terms),
            sampleRate: SessionAudio.sampleRate
        )
        stream.onLive = { [weak self] live in
            guard let self, self.stream === stream else { return }
            self.settled = (self.segments + [live.settled]).filter { !$0.isEmpty }.joined(separator: "\n")
            self.tentative = live.tentative
        }
        stream.start()
        self.stream = stream
        streamStartedAt = Date()
    }

    /// What the current stream heard becomes a kept segment.
    private func commitLive() {
        let heard = [settled.components(separatedBy: "\n").dropFirst(segments.count).joined(separator: "\n"), tentative]
            .filter { !$0.isEmpty }.joined(separator: " ")
        if !heard.isEmpty { segments.append(heard) }
        settled = segments.joined(separator: "\n")
        tentative = ""
    }

    /// Every five seconds: saves, retries the paused microphone, and replaces a Soniox
    /// stream that failed or has run for half an hour. The audio file goes on regardless.
    private func tick() {
        guard isActive else { return }
        save()
        if phase == .paused { resume() }
        guard let stream else { return }
        if stream.hasFailed {
            reconnects += 1
            commitLive()
            stream.cancel()
            openStream()
        } else if Date().timeIntervalSince(streamStartedAt) > 1_800 {
            let old = stream
            commitLive()
            openStream()
            Task { _ = try? await old.finish(patience: 5) }
        }
    }

    // MARK: Disk

    private func save() {
        guard let url = Self.stateURL, let startedAt else { return }
        let saved = Saved(id: id, startedAt: startedAt, savedAt: Date(), text: text)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder.meeting.encode(saved).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Moves a recording into the journal: its words as the day's entry, its audio as AAC.
    nonisolated static func file(_ saved: Saved, interrupted: Bool, journal: VoiceJournal = VoiceJournal()) async {
        var audio: String?
        let day = journal.day(of: saved.startedAt)
        if let pcm = pcmURL(saved.id), FileManager.default.fileExists(atPath: pcm.path), let folder = journal.audioFolder(for: day) {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = "meeting-\(saved.id).m4a"
            if SessionAudio.compress(pcm: pcm, to: folder.appendingPathComponent(name)) { audio = name }
        }
        let minutes = max(1, Int(saved.savedAt.timeIntervalSince(saved.startedAt) / 60))
        var text = saved.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { text = String(localized: "(Nothing was transcribed)") }
        if interrupted { text += "\n" + String(localized: "[Recording was cut off after about \(minutes) min]") }
        journal.append(JournalEntry(
            id: "meeting-" + saved.id, at: saved.startedAt, text: text, raw: nil,
            provider: "meeting", steps: ["meeting:\(minutes)min"], audio: audio
        ))
        if let url = stateURL { try? FileManager.default.removeItem(at: url) }
    }

    nonisolated private static func notify(_ title: String, _ body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Live Activity

    private func activityState() -> HexDictationActivityAttributes.ContentState {
        .init(
            stage: .recording, startedAt: startedAt ?? Date(),
            subtitle: phase == .paused ? String(localized: "Meeting recording paused") : String(localized: "Meeting recording")
        )
    }

    private func startActivity(_ began: Date) {
        activityProblem = nil
        // The card is drawn by Hex's widget extension: a signing tool that left it out leaves no card.
        let widgets = Bundle.main.builtInPlugInsURL?.appendingPathComponent("HEXWidgets.appex")
        guard let widgets, FileManager.default.fileExists(atPath: widgets.path) else {
            activityProblem = String(localized: "No Live Activity: this install has no Hex widget extension. Reinstall with app extensions kept.")
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            activityProblem = String(localized: "No Live Activity: turn on Live Activities in Settings › Hex.")
            return
        }
        do {
            activityID = try Activity.request(
                attributes: HexDictationActivityAttributes(sessionID: id),
                content: ActivityContent(state: activityState(), staleDate: nil), pushType: nil
            ).id
        } catch {
            activityProblem = String(localized: "No Live Activity: \(error.localizedDescription)")
        }
    }

    private func updateActivity() {
        guard let activityID else { return }
        let state = activityState()
        Task.detached {
            for activity in Activity<HexDictationActivityAttributes>.activities where activity.id == activityID {
                await activity.update(ActivityContent(state: state, staleDate: nil))
            }
        }
    }

    private func endActivity() {
        guard let activityID else { return }
        self.activityID = nil
        let state = HexDictationActivityAttributes.ContentState(stage: .copied, startedAt: Date(), subtitle: String(localized: "Saved to the journal"))
        Task.detached {
            for activity in Activity<HexDictationActivityAttributes>.activities where activity.id == activityID {
                await activity.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .immediate)
            }
        }
    }
}

private extension JSONEncoder {
    static var meeting: JSONEncoder { let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; return encoder }
}
private extension JSONDecoder {
    static var meeting: JSONDecoder { let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder }
}

/// Home › Meeting recording.
struct MeetingRecorderPage: View {
    @State private var recorder = MeetingRecorder.shared

    var body: some View {
        SettingsPageScaffold(title: "Meeting recording") {
            if let recovered = recorder.recovered {
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("The last recording was cut off after about \(max(1, Int(recovered.savedAt.timeIntervalSince(recovered.startedAt) / 60))) min. What was recorded is in the journal, with its audio.")
                            .foregroundStyle(HexTheme.textBase)
                        Button("OK") { recorder.dismissRecovered() }
                    }
                    .padding(14)
                }
            }
            SettingsCard {
                VStack(spacing: 14) {
                    if let startedAt = recorder.startedAt, recorder.isActive {
                        Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
                            .font(.system(size: 40, weight: .medium).monospacedDigit())
                            .foregroundStyle(HexTheme.textBase)
                            .accessibilityIdentifier("meeting.timer")
                        Text(recorder.phase == .paused ? "Paused: another app has the microphone" : "Recording")
                            .foregroundStyle(HexTheme.textMuted)
                    }
                    Button {
                        Task { if recorder.isActive { await recorder.stop() } else { await recorder.start() } }
                    } label: {
                        Text(recorder.isActive ? "Stop and save" : (recorder.phase == .finishing ? "Saving…" : "Start recording"))
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(recorder.isActive ? .red : HexTheme.agentBlue)
                    .disabled(recorder.phase == .finishing)
                    .accessibilityIdentifier("meeting.toggle")
                    if let problem = recorder.problem {
                        Text(problem).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("meeting.problem")
                    }
                    if recorder.isActive, let problem = recorder.activityProblem {
                        Text(problem).font(.footnote).foregroundStyle(.orange).accessibilityIdentifier("meeting.activity-problem")
                    }
                }
                .padding(14)
            }
            if !recorder.text.isEmpty {
                SettingsCard {
                    ScrollView {
                        (Text(recorder.settled).foregroundStyle(HexTheme.textBase)
                            + Text(recorder.tentative.isEmpty ? "" : " " + recorder.tentative).foregroundStyle(HexTheme.textMuted))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    }
                    .frame(maxHeight: 320)
                    .defaultScrollAnchor(.bottom)
                    .accessibilityIdentifier("meeting.text")
                }
            }
            Text("Recording goes on while you use other apps or lock the iPhone, and is shown in the Dynamic Island and on the Lock Screen, where it can be stopped. The orange microphone dot stays on, and it uses about as much battery as a phone call. A call or another app using the microphone pauses it. If iOS closes Hex, recording stops and can\u{2019}t restart by itself: what was recorded up to then is kept and filed in the journal the next time Hex opens. The audio is saved with the journal entry (about 15 MB an hour).")
                .font(.footnote)
                .foregroundStyle(HexTheme.textMuted)
                .padding(.horizontal, 4)
        }
        .task { await recorder.recoverIfNeeded() }
    }
}
