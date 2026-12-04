import AVFoundation
import Foundation

/// The audio of a captioning session or a meeting, kept beside its text. It is written as
/// raw 16 kHz mono 16-bit PCM while recording, which survives the process being ended at
/// any moment, and turned into AAC (about 15 MB an hour) by the app afterwards.
public final class SessionAudioWriter: @unchecked Sendable {
 private let handle: FileHandle
 public let url: URL

 public init?(url: URL) {
  let fm = FileManager.default
  try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  if !fm.fileExists(atPath: url.path) {
   guard fm.createFile(atPath: url.path, contents: nil,
                       attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]) else { return nil }
  }
  guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
  _ = try? handle.seekToEnd()
  self.handle = handle
  self.url = url
 }

 /// Little-endian 16-bit mono samples at `SessionAudio.sampleRate`.
 public func append(_ pcm: Data) { try? handle.write(contentsOf: pcm) }
 public func close() { try? handle.close() }
}

public enum SessionAudio {
 public static let sampleRate: Double = 16_000
 public static let keepsKey = "sessionAudio.on"
 public static let daysKey = "sessionAudio.days"
 public static let defaultDays = 30

 /// Audio is kept only once it is switched on in the app (Hex never keeps captured audio
 /// by default); the broadcast extension reads the choice from the group.
 public static func keeps(_ defaults: UserDefaults?) -> Bool { defaults?.bool(forKey: keepsKey) ?? false }
 public static func days(_ defaults: UserDefaults?) -> Int {
  let days = defaults?.integer(forKey: daysKey) ?? 0
  return days > 0 ? days : defaultDays
 }

 /// Turns the PCM at `pcm` into AAC at `m4a` and removes the PCM. False leaves both as they were.
 @discardableResult
 public static func compress(pcm: URL, to m4a: URL) -> Bool {
  guard let input = try? FileHandle(forReadingFrom: pcm),
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true) else { return false }
  defer { try? input.close() }
  let partial = m4a.appendingPathExtension("part")
  try? FileManager.default.removeItem(at: partial)
  let settings: [String: Any] = [
   AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
  ]
  do {
   // Scoped so the file is closed, and so finished, before it is moved into place.
   do {
    let output = try AVAudioFile(forWriting: partial, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
    let frames = 16_000
    while let data = try input.read(upToCount: frames * 2), data.count >= 2 {
     let count = data.count / 2
     guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
           let samples = buffer.int16ChannelData?[0] else { return false }
     data.withUnsafeBytes { raw in
      samples.update(from: raw.bindMemory(to: Int16.self).baseAddress!, count: count)
     }
     buffer.frameLength = AVAudioFrameCount(count)
     try output.write(from: buffer)
    }
   }
   try? FileManager.default.removeItem(at: m4a)
   try FileManager.default.moveItem(at: partial, to: m4a)
   try? FileManager.default.removeItem(at: pcm)
   return true
  } catch {
   try? FileManager.default.removeItem(at: partial)
   return false
  }
 }

 /// Removes the audio in `directory` older than `days`; the text beside it stays.
 public static func prune(in directory: URL, olderThan days: Int, now: Date = Date()) {
  let fm = FileManager.default
  let limit = now.addingTimeInterval(-Double(days) * 86_400)
  for url in files(in: directory) {
   let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
   if modified < limit { try? fm.removeItem(at: url) }
  }
 }

 public static func files(in directory: URL) -> [URL] {
  ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? [])
   .filter { ["m4a", "pcm"].contains($0.pathExtension) }
 }

 public static func bytes(in directory: URL) -> Int {
  files(in: directory).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
 }

 public static func removeAll(in directory: URL) {
  for url in files(in: directory) { try? FileManager.default.removeItem(at: url) }
 }
}
