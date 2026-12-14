import AVFoundation
import XCTest
@testable import DualKit

@MainActor
final class CaptionReviewTests: XCTestCase {
 private func sample() -> HistoryEntry {
  var entry = HistoryEntry(id: UUID().uuidString, started: Date(), updated: Date(), ended: Date(), source: "en", target: "zh")
  for id in 0..<5 {
   let start = id * 1500
   entry.append([Segment(lane: .original, text: "Line \(id)", start: start, end: start + 1000, approximate: false)])
   if id != 2 {
    entry.append([Segment(lane: .translation, text: "原译 \(id)", start: start + 1100, end: start + 1100, approximate: true)])
   }
  }
  return entry
 }

 func testHistoryEditsAndVersions() throws {
  let entry = sample()
  let rows = entry.rows
  var review = CaptionReview()
  review.edit(rows[0], original: "Corrected", translation: "手改")
  review.edits[0]?.favorite = true
  review.edits[0]?.suggestion = "新译"
  XCTAssertTrue(review.matches(rows[0], search: "corrected", favorites: true))
  XCTAssertTrue(review.matches(rows[0], search: "原译", favorites: false))
  XCTAssertTrue(review.matches(rows[0], search: "新译", favorites: false))
  XCTAssertFalse(review.matches(rows[1], search: "Line", favorites: true))
  XCTAssertEqual(try JSONDecoder().decode(CaptionReview.self, from: JSONEncoder().encode(review)), review)
  XCTAssertFalse(CaptionScope.all.includes(rows[0], review: review))
  XCTAssertTrue(CaptionScope.one(0).includes(rows[0], review: review))
  XCTAssertEqual(rows.filter { CaptionScope.missing.includes($0, review: review) }.map(\.id), [2])
  XCTAssertEqual(rows.filter { CaptionScope.selected([0, 2, 4]).includes($0, review: review) }.map(\.id), [2, 4])
  review.adopt(rows[0])
  XCTAssertEqual(review.revised(rows[0]).translation, "手改")
  review.adopt(rows[0], allowManual: true)
  XCTAssertEqual(review.revised(rows[0]).translation, "新译")
  review.undo(rows[0])
  XCTAssertEqual(review.revised(rows[0]).translation, "手改")
  XCTAssertTrue(review.edits[0]?.manual == true)
  let edited = rows.map(review.revised)
  XCTAssertTrue(entry.srt(.bilingual).contains("Line 0\n原译 0"))
  XCTAssertTrue(entry.srt(.bilingual, using: edited).contains("Corrected\n手改"))
  XCTAssertFalse(entry.plainText(.translationOnly, using: edited).contains("Corrected"))
  XCTAssertFalse(entry.plainText(.originalOnly, using: edited).contains("手改"))
  XCTAssertEqual(entry.srt(.bilingual).components(separatedBy: "\n").filter { $0.contains("-->") },
                 entry.srt(.bilingual, using: edited).components(separatedBy: "\n").filter { $0.contains("-->") })
  review.edit(rows[0], original: "Another edit", translation: "手改")
  XCTAssertNil(review.edits[0]?.suggestion)
 }

 func testPresetsKeepLanguagesAndRestorePreferences() throws {
  let suite = UUID().uuidString
  let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  var settings = AppSettings()
  for preset in CaptionPreset.allCases {
   preset.load(into: &settings, from: defaults)
   settings.style.originalSize = 42
   settings.style.originalWeight = .regular
   settings.style.translationWeight = .bold
   settings.style.apply(.orange)
   let saved = settings
   preset.save(settings, in: defaults)
   settings = AppSettings()
   settings.languages.target = "ja"
   preset.load(into: &settings, from: defaults)
   XCTAssertEqual(saved.style, settings.style)
   XCTAssertEqual(saved.pipShape, settings.pipShape)
   XCTAssertEqual(settings.languages.target, "ja")
  }
 }

 func testRenderedFramesUseSelectedSizeAndBackground() throws {
  let renderer = CaptionRenderer()
  renderer.screenScale = 1
  var settings = AppSettings()
  for shape in PiPShape.allCases {
   settings.pipShape = shape
   for palette in CaptionPalette.allCases {
    settings.style.apply(palette)
    let buffer = try XCTUnwrap(renderer.render(.init(original: "Hello", translated: "早上好", notice: "", settings: settings)))
    XCTAssertEqual(CVPixelBufferGetWidth(buffer), 480)
    XCTAssertEqual(CVPixelBufferGetHeight(buffer), Int(CaptionCanvas.pointHeight(for: settings)) / 2 * 2)
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    let rgb = CVPixelBufferGetBaseAddress(buffer)!.load(as: UInt32.self) & 0xFFFFFF
    CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
    XCTAssertEqual(Int(rgb), palette.background)
   }
  }
 }

 private func waitFor(_ batch: CaptionBatch) async throws {
  for _ in 0..<300 where batch.running { try await Task.sleep(for: .milliseconds(10)) }
  XCTAssertFalse(batch.running)
 }

 func testBatchOrderMissingRetryAndCancel() async throws {
  let entry = sample()
  let store = HistoryStore()
  store.entries = [entry]
  defer { store.delete(entry) }
  let batch = CaptionBatch()
  let model = CaptionModel(name: "Stub") { prompt, text in
   let data = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
   let source = data["sentence"] as! String
   guard data["terms"] as? String == "river = 河流", prompt.contains("中文") else { throw CancellationError() }
   if source == "Line 1" { return "" }
   if source == "Line 0" { try await Task.sleep(for: .milliseconds(90)) }
   if source == "Line 2" {
    XCTAssertEqual(data["previous"] as? [String], ["Line 0", "Line 1"])
    XCTAssertEqual(data["next"] as? [String], ["Line 3", "Line 4"])
   }
   return "译文 " + source
  }
  var live = entry; live.ended = nil
  batch.start(entry: live, scope: .all, glossary: "", model: model, history: store)
  XCTAssertFalse(batch.running)
  batch.start(entry: entry, scope: .all, glossary: "river = 河流", model: model, history: store)
  try await waitFor(batch)
  XCTAssertEqual(batch.finished, 5)
  var review = try XCTUnwrap(store.reviews[entry.id])
  XCTAssertEqual(review.edits[2]?.suggestion, "译文 Line 2")
  XCTAssertEqual(review.edits[0]?.suggestion, "译文 Line 0")
  XCTAssertEqual(review.edits[1]?.failed, true)
  XCTAssertEqual(review.revised(entry.rows[1]).translation, "原译 1")
  let retry = CaptionModel(name: "Retry") { _, _ in "成功" }
  batch.start(entry: entry, scope: .retry, glossary: "", model: retry, history: store)
  try await waitFor(batch)
  XCTAssertEqual(batch.total, 1)
  review = try XCTUnwrap(store.reviews[entry.id])
  XCTAssertEqual(review.edits[1]?.suggestion, "成功")
  XCTAssertFalse(review.edits[1]!.failed)
  batch.start(entry: entry, scope: .one(0), glossary: "river = 河流", model: model, history: store)
  batch.cancel()
  try await Task.sleep(for: .milliseconds(120))
  XCTAssertEqual(store.reviews[entry.id], review)
  batch.start(entry: entry, scope: .one(0), glossary: "river = 河流", model: model, history: store)
  review.edit(entry.rows[0], original: "Corrected", translation: "手改")
  XCTAssertTrue(store.save(review, for: entry))
  try await waitFor(batch)
  XCTAssertEqual(store.reviews[entry.id], review)
 }

 func testAudioClockFollowsStoredPCMDespitePauseAndReconnect() throws {
  var entry = sample()
  XCTAssertEqual(entry.playbackMS(2400), 2400)
  entry.audioTimeline = [.init(captionMS: 300, audioMS: 200), .init(captionMS: 6000, audioMS: 4000)]
  let restored = try XCTUnwrap(HistoryEntry.decode(try XCTUnwrap(entry.encoded())))
  XCTAssertEqual(restored.playbackMS(1200), 1100)
  XCTAssertEqual(restored.playbackMS(6500), 4500)
 }
}
