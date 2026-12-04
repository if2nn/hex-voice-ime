import Foundation
import Security

enum Store {
 static var root: URL? { SharedSigning.resolved?.root }
 private static func query(group: String?, local: Bool = false) -> [String: Any] {
  var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
   kSecAttrService as String: local ? "LiveSubs.Private" : "LiveSubs",
   kSecAttrAccount as String: "Soniox"]
  if let group = group { q[kSecAttrAccessGroup as String] = group }
  return q
 }
 private static func read(_ query: [String: Any]) -> String {
  var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
  var result: CFTypeRef?
  guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
  return String(decoding: data, as: UTF8.self)
 }
 private static func write(_ key: String, query q: [String: Any]) -> OSStatus {
  let update: [String: Any] = [kSecValueData as String: Data(key.utf8),
   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
  var status = SecItemUpdate(q as CFDictionary, update as CFDictionary)
  if status == errSecItemNotFound {
   status = SecItemAdd(q.merging(update) { _, value in value } as CFDictionary, nil)
   if status == errSecDuplicateItem { status = SecItemUpdate(q as CFDictionary, update as CFDictionary) }
  }
  return status
 }
 // Credential is returned only to the caller, never serialized in IPC.
 struct KeyReadResult {
  let value: String
  let status: OSStatus
  var success: Bool { status == errSecSuccess && !value.isEmpty }
 }
 /// The Soniox key Hex's keyboard uses (Hex › Speech service), in the App Group's settings.
 private static let sharedKeyName = "cloud.soniox.key"
 private static var sharedDefaults: UserDefaults? {
  SharedSigning.resolved.flatMap { UserDefaults(suiteName: $0.group) }
 }
 static func keyReadResult() -> KeyReadResult {
  let value = key()
  return KeyReadResult(value: value, status: value.isEmpty ? errSecItemNotFound : errSecSuccess)
 }
 static func key() -> String {
  (sharedDefaults?.string(forKey: sharedKeyName) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
 }
 static var saveScopeDescription: String {
  sharedDefaults == nil ? "共享容器不可用" : "与 Hex 键盘共用"
 }
 static func save(_ raw: String) throws {
  let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !key.isEmpty else { throw NSError(domain: "LiveSubs", code: 2, userInfo: [NSLocalizedDescriptionKey: "API Key 不能为空"]) }
  guard !SharedSigning.isExtension else { throw NSError(domain: "LiveSubs", code: 3, userInfo: [NSLocalizedDescriptionKey: "请在主 App 保存 Key"]) }
  guard let defaults = sharedDefaults else {
   throw NSError(domain: "LiveSubs", code: 4, userInfo: [NSLocalizedDescriptionKey: "共享容器不可用，无法保存 Key"])
  }
  defaults.set(key, forKey: sharedKeyName)
 }
 static func publish(_ c: Caption) {
  guard let root = root, let data = try? JSONEncoder().encode(c) else { return }
  try? data.write(to: root.appendingPathComponent("caption.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
 }
 /// Settings mirrored into the shared container so the extension can read the
 /// languages chosen in the app. Contains no credential.
 static func saveSharedSettings(_ settings: AppSettings) {
  guard let root = root else { return }
  let url = root.appendingPathComponent("Config/settings.json")
  try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try? settings.encoded().write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
 }
 static func sharedSettings() -> AppSettings {
  guard let root = root else { return AppSettings() }
  return AppSettings.decode(try? Data(contentsOf: root.appendingPathComponent("Config/settings.json")))
 }
 static var sessionsDirectory: URL? { root?.appendingPathComponent("Sessions", isDirectory: true) }
 static func writeHistory(_ entry: HistoryEntry) -> Bool {
  guard let dir = sessionsDirectory, HistoryEntry.safeID(entry.id), let data = entry.encoded() else { return false }
  do {
   try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
   try data.write(to: dir.appendingPathComponent(entry.id + ".json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
   return true
  } catch { return false }
 }
 static func read() -> Caption? {
  guard let root = root, let data = try? Data(contentsOf: root.appendingPathComponent("caption.json")) else { return nil }
  return try? JSONDecoder().decode(Caption.self, from: data)
 }
}
