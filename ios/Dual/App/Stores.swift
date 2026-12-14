import Foundation
import Observation

/// App settings and the Soniox key. The key lives only in the Keychain;
/// settings (no secrets) are mirrored to the shared container for the extension.
@MainActor @Observable
final class SettingsStore {
 private static let defaultsKey = "LiveSubs.settings.v1"
 /// Views call persist() from onChange; no property observers under @Observable.
 var settings: AppSettings
 var hasKey = false

 init() {
  settings = AppSettings.decode(UserDefaults.standard.data(forKey: Self.defaultsKey))
  hasKey = !Store.key().isEmpty
  Store.saveSharedSettings(settings)
 }
 func persist() {
  settings = settings.normalized()
  UserDefaults.standard.set(settings.encoded(), forKey: Self.defaultsKey)
  Store.saveSharedSettings(settings)
 }
 /// The key is the one Hex's Speech service page keeps: looked up again whenever the page shows.
 func refreshKey() { hasKey = !Store.key().isEmpty }
}

/// Caption history kept inside the app (Application Support/History).
/// Sessions written by the extension are imported from the shared container;
/// deleting removes both copies and remembers the id so it is never re-imported.
@MainActor @Observable
final class HistoryStore {
 var entries: [HistoryEntry] = []
 private(set) var reviews: [String: CaptionReview] = [:]
 var lastError = ""
 private static let deletedKey = "LiveSubs.history.deleted"
 private let fm = FileManager.default

 private var directory: URL? {
  guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
  let dir = base.appendingPathComponent("History", isDirectory: true)
  try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
 }
 private var deleted: Set<String> {
  get { Set(UserDefaults.standard.stringArray(forKey: Self.deletedKey) ?? []) }
  set { UserDefaults.standard.set(Array(newValue.suffix(2000)), forKey: Self.deletedKey) }
 }

 func refresh() {
  importShared()
  guard let dir = directory else { return }
  let urls = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
  let gone = deleted
  entries = urls.filter { $0.pathExtension == "json" }
   .compactMap { try? Data(contentsOf: $0) }
   .compactMap(HistoryEntry.decode)
   .filter { !gone.contains($0.id) && !$0.isEmpty }
   .sorted { $0.started > $1.started }
  for entry in entries where reviews[entry.id] == nil {
   let file = dir.appendingPathComponent(entry.id + ".review")
   guard fm.fileExists(atPath: file.path) else { continue }
   do { reviews[entry.id] = try JSONDecoder().decode(CaptionReview.self, from: Data(contentsOf: file)) }
   catch { lastError = "校订记录读取失败" }
  }
 }

 @discardableResult
 func save(_ review: CaptionReview, for entry: HistoryEntry) -> Bool {
  guard entry.ended != nil, let dir = directory, entries.contains(where: { $0.id == entry.id }) else { return false }
  let file = dir.appendingPathComponent(entry.id + ".review")
  do {
   try JSONEncoder().encode(review).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
   reviews[entry.id] = review
   return true
  } catch {
   lastError = "校订保存失败，请检查存储空间"
   return false
  }
 }

 private func importShared() {
  guard let shared = Store.sessionsDirectory, let dir = directory,
        let urls = try? fm.contentsOfDirectory(at: shared, includingPropertiesForKeys: nil) else { return }
  let gone = deleted
  for url in urls where url.pathExtension == "json" {
   guard let data = try? Data(contentsOf: url), let entry = HistoryEntry.decode(data), !gone.contains(entry.id) else { continue }
   let target = dir.appendingPathComponent(entry.id + ".json")
   if let existing = (try? Data(contentsOf: target)).flatMap(HistoryEntry.decode),
      existing.updated > entry.updated || (existing.updated == entry.updated && (existing.ended != nil || entry.ended == nil)) { continue }
   do { try data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
   catch { lastError = "历史记录导入失败" }
  }
  // Audio the extension kept: compressed into the app's copy once its session has ended.
  for url in urls where url.pathExtension == "pcm" {
   let id = url.deletingPathExtension().lastPathComponent
   if gone.contains(id) { try? fm.removeItem(at: url); continue }
   let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
   let ended = (try? Data(contentsOf: dir.appendingPathComponent(id + ".json"))).flatMap(HistoryEntry.decode)?.ended
   guard ended != nil || Date().timeIntervalSince(modified) > 120, !compressing.contains(id) else { continue }
   compressing.insert(id)
   let target = dir.appendingPathComponent(id + ".m4a")
   Task.detached(priority: .utility) {
    SessionAudio.compress(pcm: url, to: target)
    await MainActor.run { self.compressing.remove(id); self.audioRevision += 1 }
   }
  }
  SessionAudio.prune(in: dir, olderThan: SessionAudio.days(Self.groupDefaults))
 }

 private var compressing: Set<String> = []
 /// Bumped when a session's audio becomes playable.
 var audioRevision = 0
 static var groupDefaults: UserDefaults? { SharedSigning.resolved.flatMap { UserDefaults(suiteName: $0.group) } }

 /// The session's audio, if it was kept and hasn't been cleared.
 func audioURL(_ entry: HistoryEntry) -> URL? {
  _ = audioRevision
  guard let url = directory?.appendingPathComponent(entry.id + ".m4a"), fm.fileExists(atPath: url.path) else { return nil }
  return url
 }
 var audioBytes: Int { _ = audioRevision; return directory.map(SessionAudio.bytes) ?? 0 }
 func clearAudio() {
  if let dir = directory { SessionAudio.removeAll(in: dir) }
  if let shared = Store.sessionsDirectory { SessionAudio.removeAll(in: shared) }
  audioRevision += 1
 }

 func delete(_ entry: HistoryEntry) {
  reviews.removeValue(forKey: entry.id)
  var gone = deleted; gone.insert(entry.id); deleted = gone
  if let dir = directory { try? fm.removeItem(at: dir.appendingPathComponent(entry.id + ".json")) }
  if let shared = Store.sessionsDirectory { try? fm.removeItem(at: shared.appendingPathComponent(entry.id + ".json")) }
  for dir in [directory, Store.sessionsDirectory].compactMap({ $0 }) {
   for ext in ["m4a", "pcm", "review"] { try? fm.removeItem(at: dir.appendingPathComponent(entry.id + "." + ext)) }
  }
  entries.removeAll { $0.id == entry.id }
  Diagnostics.record("history.deleted")
 }

 /// Writes an export file into the app's temporary directory for sharing.
 func exportFile(_ entry: HistoryEntry, mode: DisplayMode, srt: Bool, version: [HistoryEntry.Row]? = nil) -> URL? {
  let label = version == nil ? "实时版" : "校订版"
  let name = "\(mode.title)-\(label)-\(entry.id.prefix(8))-" + entry.title.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: " ", with: "_") + (srt ? ".srt" : ".txt")
  let url = fm.temporaryDirectory.appendingPathComponent(name)
  do {
   try (srt ? entry.srt(mode, using: version) : entry.plainText(mode, using: version)).write(to: url, atomically: true, encoding: .utf8)
   return url
  } catch { lastError = "导出失败"; return nil }
 }

 #if DEBUG
 /// UI-test fixture only (Debug builds with --ui-testing-seed-history).
 func seedForUITests() {
  guard let dir = directory else { return }
  var entry = HistoryEntry(id: "UITEST-0001", started: Date(timeIntervalSince1970: 1_800_000_000),
   updated: Date(timeIntervalSince1970: 1_800_000_100), source: "en", target: "zh")
  entry.append([
   Segment(lane: .original, text: "Hello everyone, welcome back.", start: 0, end: 1800, approximate: false),
   Segment(lane: .translation, text: "大家好，欢迎回来。", start: 2000, end: 2000, approximate: true),
   Segment(lane: .original, text: "Today we talk about rivers.", start: 2500, end: 4200, approximate: false),
   Segment(lane: .translation, text: "今天我们聊聊河流。", start: 4400, end: 4400, approximate: true),
   Segment(lane: .original, text: "How far does the water travel?", start: 5000, end: 7200, approximate: false)
  ])
  entry.ended = Date(timeIntervalSince1970: 1_800_000_100)
  var gone = deleted; gone.remove(entry.id); deleted = gone
  if let data = entry.encoded() { try? data.write(to: dir.appendingPathComponent(entry.id + ".json"), options: .atomic) }
  let pcm = dir.appendingPathComponent(entry.id + ".pcm")
  let audio = dir.appendingPathComponent(entry.id + ".m4a")
  if !fm.fileExists(atPath: audio.path), let writer = SessionAudioWriter(url: pcm) {
   writer.append(Data(count: 8 * 32_000))
   writer.close()
   SessionAudio.compress(pcm: pcm, to: audio)
  }
 }
 #endif
}
