import SwiftUI
import AVFoundation

@MainActor @Observable
final class CaptionPlayback {
 private var player: AVAudioPlayer?
 private(set) var playing = false
 private(set) var duration: Double = 0
 private(set) var error = ""
 var position: Double = 0
 var rate: Float = 1 { didSet { player?.rate = rate } }
 private(set) var loop: Range<Double>?
 private var timer: Task<Void, Never>?

 func load(_ url: URL?) {
  stop()
  player = nil
  duration = 0
  position = 0
  guard let url else { return }
  do {
   let audio = try AVAudioPlayer(contentsOf: url)
   audio.enableRate = true
   audio.rate = rate
   duration = audio.duration
   player = audio
   error = ""
  } catch { self.error = "无法读取这段录音" }
 }

 func play(_ row: HistoryEntry.Row, in entry: HistoryEntry, repeatLine: Bool) {
  let start = Double(entry.playbackMS(row.startMS)) / 1000
  let end = Double(entry.playbackMS(row.endMS)) / 1000
  guard start < duration else { error = "这句不在已保存的音频内"; return }
  seek(start)
  if repeatLine { loop = start..<min(duration, max(start + 0.25, end)) }
  play()
 }

 func seek(_ value: Double) {
  loop = nil
  position = min(duration, max(0, value))
  player?.currentTime = position
 }

 func play() {
  guard let player else { return }
  do {
   try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
   try AVAudioSession.sharedInstance().setActive(true)
   if position >= duration { seek(0) }
   guard player.play() else { throw CocoaError(.fileReadUnknown) }
   error = ""
   playing = true
   timer?.cancel()
   timer = Task { [weak self] in
    while !Task.isCancelled {
     try? await Task.sleep(for: .milliseconds(45))
     guard !Task.isCancelled, let self, self.playing else { return }
     if let loop = self.loop, player.currentTime >= loop.upperBound || !player.isPlaying {
      player.currentTime = loop.lowerBound
      if !player.isPlaying && !player.play() { self.stop(); return }
     } else if !player.isPlaying {
      self.stop(); self.seek(0); return
     }
     self.position = player.currentTime
    }
   }
  } catch { self.error = "无法播放录音，请检查音频输出" }
 }

 func stop() {
  player?.pause()
  timer?.cancel()
  playing = false
  loop = nil
 }
}

struct CaptionTransport: View {
 @Bindable var playback: CaptionPlayback
 @State private var dragging = false
 @State private var draft = 0.0
 var body: some View {
  VStack {
   HStack {
    Button {
     if playback.playing { playback.stop() } else { playback.play() }
    } label: {
     Image(systemName: playback.playing ? "pause.fill" : "play.fill").frame(width: 32, height: 44)
    }.accessibilityLabel(playback.playing ? "暂停" : "播放")
    Text(HistoryEntry.clock(Int(playback.position * 1000))).font(.caption.monospacedDigit())
    Slider(value: Binding(get: { dragging ? draft : playback.position }, set: { draft = $0 }),
           in: 0...max(0.01, playback.duration)) { editing in
     if editing { draft = playback.position } else { playback.seek(draft) }
     dragging = editing
    }.accessibilityLabel("音频进度")
    Text(HistoryEntry.clock(Int(playback.duration * 1000))).font(.caption.monospacedDigit())
    Picker("速度", selection: $playback.rate) {
     ForEach([Float(0.5), 0.75, 1, 1.25, 1.5], id: \.self) { speed in
      Text("\(speed.formatted())×").tag(speed)
     }
    }.labelsHidden()
   }
   if playback.loop != nil { Button("退出单句循环") { playback.seek(playback.position) } }
   if !playback.error.isEmpty { Text(playback.error).foregroundStyle(DualTheme.warning) }
  }.padding(.horizontal, 12).buttonStyle(.plain)
 }
}
