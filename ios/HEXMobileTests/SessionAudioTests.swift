import AVFoundation
import XCTest
@testable import DualKit

final class SessionAudioTests: XCTestCase {
 func testWrittenPCMBecomesPlayableAAC() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let pcm = dir.appendingPathComponent("a.pcm"), m4a = dir.appendingPathComponent("a.m4a")
  let writer = try XCTUnwrap(SessionAudioWriter(url: pcm))
  // Three seconds of a 440 Hz tone, in the 100 ms chunks the extension sends.
  for chunk in 0..<30 {
   let samples = (0..<1_600).map { Int16(8_000 * sin(Double(chunk * 1_600 + $0) * 2 * .pi * 440 / 16_000)) }
   writer.append(samples.withUnsafeBufferPointer { Data(buffer: $0) })
  }
  writer.close()
  XCTAssertEqual(SessionAudio.bytes(in: dir), 96_000)
  XCTAssertTrue(SessionAudio.compress(pcm: pcm, to: m4a))
  XCTAssertFalse(FileManager.default.fileExists(atPath: pcm.path))
  let file = try AVAudioFile(forReading: m4a)
  XCTAssertEqual(Double(file.length) / file.fileFormat.sampleRate, 3, accuracy: 0.2)
  XCTAssertLessThan(SessionAudio.bytes(in: dir), 40_000)
  SessionAudio.prune(in: dir, olderThan: 7, now: Date().addingTimeInterval(8 * 86_400))
  XCTAssertEqual(SessionAudio.files(in: dir).count, 0)
 }

 func testAudioIsNotKeptUntilSwitchedOn() {
  let defaults = UserDefaults(suiteName: UUID().uuidString)
  XCTAssertFalse(SessionAudio.keeps(defaults))
  defaults?.set(true, forKey: SessionAudio.keepsKey)
  XCTAssertTrue(SessionAudio.keeps(defaults))
 }
}
