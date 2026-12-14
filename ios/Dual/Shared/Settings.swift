import Foundation

/// Pure, Codable settings shared by the app (UI) and the broadcast extension
/// (only the language part matters there). Foundation only.
struct Language: Hashable, Sendable, Identifiable {
 let code: String
 let name: String
 var id: String { code }
 static let auto = Language(code: "auto", name: "自动识别")
 /// Soniox supported-language codes we expose. Kept short on purpose.
 static let all: [Language] = [
  Language(code: "zh", name: "中文"), Language(code: "en", name: "英语"),
  Language(code: "ja", name: "日语"), Language(code: "ko", name: "韩语"),
  Language(code: "es", name: "西班牙语"), Language(code: "fr", name: "法语"),
  Language(code: "de", name: "德语"), Language(code: "ru", name: "俄语"),
  Language(code: "pt", name: "葡萄牙语"), Language(code: "it", name: "意大利语"),
  Language(code: "ar", name: "阿拉伯语"), Language(code: "hi", name: "印地语"),
  Language(code: "th", name: "泰语"), Language(code: "vi", name: "越南语"),
  Language(code: "id", name: "印尼语")
 ]
 static let sources: [Language] = [auto] + all
 static func name(_ code: String) -> String {
  sources.first { $0.code == code }?.name ?? code
 }
}

enum DisplayMode: String, Codable, Sendable, CaseIterable, Identifiable {
 case bilingual, translationOnly, originalOnly
 var id: String { rawValue }
 var title: String {
  switch self { case .bilingual: "双语"; case .translationOnly: "仅译文"; case .originalOnly: "仅原文" }
 }
}

/// The original automatic canvas plus six fixed aspect ratios.
enum PiPShape: String, Codable, Sendable, CaseIterable, Identifiable {
 case classic, strip, wide, cinema, standard, card, square
 var id: String { rawValue }
 var title: String {
  switch self {
  case .classic: "自动"
  case .strip: "长条"
  case .wide: "超宽"
  case .cinema: "影院"
  case .standard: "宽屏"
  case .card: "卡片"
  case .square: "方形"
  }
 }
}

enum CaptionColor: String, Codable, Sendable, CaseIterable, Identifiable {
 case white, yellow, cyan, green, gray, ink, slate
 var id: String { rawValue }
 var title: String {
  switch self { case .white: "白"; case .yellow: "黄"; case .cyan: "青"; case .green: "绿"; case .gray: "灰"; case .ink: "墨黑"; case .slate: "深灰" }
 }
 /// sRGB components 0...1
 var rgb: (Double, Double, Double) {
  switch self {
  case .white: (1, 1, 1)
  case .yellow: (1, 0.86, 0.2)
  case .cyan: (0.45, 0.9, 1)
  case .green: (0.55, 0.95, 0.55)
  case .gray: (0.72, 0.72, 0.74)
  case .ink: (0.04, 0.07, 0.11)
  case .slate: (0.19, 0.25, 0.30)
  }
 }
}

enum CaptionPalette: String, Codable, CaseIterable, Sendable {
 case black = "黑白", gold = "黑金", sky = "浅蓝", mint = "薄荷", blue = "灰蓝", purple = "紫罗兰", orange = "陶橙", forest = "松绿"
 var background: Int {
  switch self {
  case .black, .gold: 0
  case .sky: 0xC5EBFF
  case .mint: 0xD6F4D8
  case .blue: 0x324760
  case .purple: 0x44317D
  case .orange: 0x893819
  case .forest: 0x115949
  }
 }
 var light: Bool { self == .sky || self == .mint }
 var original: CaptionColor { light ? .slate : (self == .black || self == .gold ? .gray : .white) }
 var translation: CaptionColor { light ? .ink : (self == .gold ? .yellow : .white) }
}

enum CaptionWeight: String, Codable, CaseIterable, Sendable {
 case regular = "常规", medium = "中等", semibold = "半粗", bold = "粗体"
}

enum CaptionPosition: String, Codable, Sendable, CaseIterable, Identifiable {
 case top, center, bottom
 var id: String { rawValue }
 var title: String {
  switch self { case .top: "顶部"; case .center: "居中"; case .bottom: "底部" }
 }
}

struct SubtitleStyle: Codable, Sendable, Equatable {
 var fontSize: Double = 30          // points at the 1280-wide PiP canvas scale /2
 var translationColor: CaptionColor = .white
 var originalColor: CaptionColor = .gray
 var backgroundOpacity: Double = 1.0
 var palette: CaptionPalette?
 var originalSize: Double?
 var originalWeight: CaptionWeight?
 var translationWeight: CaptionWeight?
 var lines: Int = 2                  // lines per lane
 var translationFirst: Bool = false  // false: original on top
 var position: CaptionPosition = .bottom

 static let fontRange: ClosedRange<Double> = 18...48
 static let lineRange: ClosedRange<Int> = 1...4
 static let opacityRange: ClosedRange<Double> = 0.3...1.0
 var theme: CaptionPalette { palette ?? .black }
 mutating func apply(_ choice: CaptionPalette) {
  palette = choice
  translationColor = choice.translation
  originalColor = choice.original
 }
 /// Clamps a decoded or user-provided style into supported bounds.
 func normalized() -> SubtitleStyle {
  var s = self
  s.fontSize = min(max(fontSize.isFinite ? fontSize : 30, Self.fontRange.lowerBound), Self.fontRange.upperBound)
  if let size = originalSize { s.originalSize = min(max(size.isFinite ? size : 24, 14), 48) }
  s.lines = min(max(lines, Self.lineRange.lowerBound), Self.lineRange.upperBound)
  s.backgroundOpacity = min(max(backgroundOpacity.isFinite ? backgroundOpacity : 1, Self.opacityRange.lowerBound), Self.opacityRange.upperBound)
  return s
 }
}

struct LanguageSettings: Codable, Sendable, Equatable {
 var source: String = "auto"
 var target: String = "zh"
 func normalized() -> LanguageSettings {
  var l = self
  if !Language.sources.contains(where: { $0.code == source }) { l.source = "auto" }
  if !Language.all.contains(where: { $0.code == target }) { l.target = "zh" }
  return l
 }
 /// No translation is requested when the fixed source already equals the target.
 var translates: Bool { source == "auto" || source != target }
}

struct AppSettings: Codable, Sendable, Equatable {
 var languages = LanguageSettings()
 var display: DisplayMode = .bilingual
 var style = SubtitleStyle()
 var pipShape: PiPShape = .classic
 init() {}
 // Missing keys (settings saved by preview 4 and earlier) keep their defaults
 // instead of resetting everything the user chose.
 private enum CodingKeys: String, CodingKey { case languages, display, style, pipShape }
 init(from decoder: Decoder) throws {
  let c = try decoder.container(keyedBy: CodingKeys.self)
  languages = (try? c.decodeIfPresent(LanguageSettings.self, forKey: .languages)) ?? LanguageSettings()
  display = (try? c.decodeIfPresent(DisplayMode.self, forKey: .display)) ?? .bilingual
  style = (try? c.decodeIfPresent(SubtitleStyle.self, forKey: .style)) ?? SubtitleStyle()
  pipShape = (try? c.decodeIfPresent(PiPShape.self, forKey: .pipShape)) ?? .classic
 }
 func normalized() -> AppSettings {
  var s = self
  s.languages = languages.normalized(); s.style = style.normalized()
  return s
 }
 static func decode(_ data: Data?) -> AppSettings {
  guard let data, data.count < 16_384,
        let value = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
  return value.normalized()
 }
 func encoded() -> Data { (try? JSONEncoder().encode(normalized())) ?? Data() }
}

/// Builds the Soniox start request (no key: the key travels only in the
/// Authorization header). Returned as JSON text so it is Sendable.
enum SonioxConfig {
 static let model = "stt-rt-v6"
 static func dictionary(_ languages: LanguageSettings) -> [String: Any] {
  let l = languages.normalized()
  var hints: [String]
  if l.source == "auto" {
   // Hints only bias recognition; detection still covers other languages.
   hints = [l.target, "en", "zh", "ja"]
  } else {
   hints = [l.source]
  }
  var seen = Set<String>(); hints = hints.filter { seen.insert($0).inserted }
  var config: [String: Any] = [
   "model": model,
   "audio_format": "s16le",
   "sample_rate": 16_000,
   "num_channels": 1,
   "language_hints": hints,
   "enable_language_identification": true,
   "enable_endpoint_detection": true
  ]
  if l.translates {
   config["translation"] = ["type": "one_way", "target_language": l.target]
  }
  return config
 }
 static func json(_ languages: LanguageSettings) -> String {
  let data = (try? JSONSerialization.data(withJSONObject: dictionary(languages), options: [.sortedKeys])) ?? Data()
  return String(decoding: data, as: UTF8.self)
 }
}
