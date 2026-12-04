import AVFoundation
import SwiftUI
import ReplayKit
import Observation
import UIKit

/// Hex's colours and shapes (`HexTheme`), which this module can't import: the captions' pages
/// are drawn as the app's own settings pages are.
enum DualTheme {
 static let background = Color(red: 0x0A / 255.0, green: 0x0B / 255.0, blue: 0x0D / 255.0)
 static let card = Color(red: 0x11 / 255.0, green: 0x13 / 255.0, blue: 0x16 / 255.0)
 static let control = Color(red: 0x20 / 255.0, green: 0x23 / 255.0, blue: 0x29 / 255.0)
 static let text = Color.white.opacity(0.94)
 static let muted = Color.white.opacity(0.56)
 static let divider = Color.white.opacity(0.06)
 static let contrast = Color.white.opacity(0.96)
 static let onContrast = Color(red: 0x0A / 255.0, green: 0x0B / 255.0, blue: 0x0D / 255.0)
 static let warning = Color(red: 0xFF / 255.0, green: 0x95 / 255.0, blue: 0x00 / 255.0)
 static let cardRadius: CGFloat = 18
 static let margin: CGFloat = 16
}

/// Live captions and screen-audio transcription (Dual), as a page of the Hex app: pushed from
/// its home screen like the settings pages, with the Soniox key the keyboard uses.
@available(iOS 26.0, *)
public struct DualCaptionsPage: View {
 @State private var settings = SettingsStore()
 @State private var history = HistoryStore()
 @State private var pip = CaptionPiP()
 private static let installed: Void = Diagnostics.install()
 public init() { Self.installed }
 public var body: some View {
  LiveView()
   .environment(settings)
   .environment(history)
   .environment(pip)
   .onAppear {
    settings.refreshKey()
    pip.settings = settings.settings
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--ui-testing-seed-history") { history.seedForUITests() }
    if ProcessInfo.processInfo.arguments.contains("--ui-testing-seed-caption") { pip.enableCaptionFixture() }
    #endif
    history.refresh()
   }
   .onChange(of: settings.settings) { _, value in
    settings.persist()
    pip.settings = value.normalized()
   }
   .onChange(of: pip.phase) { _, phase in if phase != .running { history.refresh() } }
 }
}

// MARK: - Page pieces

struct DualHeader: View {
 let title: String
 var body: some View {
  Text(title).font(.subheadline.weight(.medium)).foregroundStyle(DualTheme.muted)
   .padding(.leading, 16).padding(.top, 12)
 }
}

struct DualDivider: View {
 var body: some View { Rectangle().fill(DualTheme.divider).frame(height: 1).padding(.leading, 16) }
}

/// A settings row: its name, then its control.
struct DualRow<Content: View>: View {
 let title: String
 @ViewBuilder var content: Content
 var body: some View {
  HStack(spacing: 12) {
   Text(title).foregroundStyle(DualTheme.text)
   Spacer(minLength: 8)
   content
  }
  .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 46)
 }
}

struct DualNote: View {
 let text: String
 var body: some View {
  Text(text).font(.footnote).foregroundStyle(DualTheme.muted)
   .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.bottom, 10)
 }
}

struct DualLinkLabel: View {
 let title: String
 let icon: String
 var body: some View {
  HStack(spacing: 12) {
   Image(systemName: icon).font(.system(size: 16)).foregroundStyle(DualTheme.muted).frame(width: 22)
   Text(title).foregroundStyle(DualTheme.text)
   Spacer()
   Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(DualTheme.muted)
  }
  .padding(.horizontal, 16).frame(minHeight: 50).contentShape(Rectangle())
 }
}

/// The page's one filled button, as Hex's own.
struct DualPrimaryButtonStyle: ButtonStyle {
 @Environment(\.isEnabled) private var enabled
 func makeBody(configuration: Configuration) -> some View {
  configuration.label
   .font(.body.weight(.semibold)).foregroundStyle(DualTheme.onContrast)
   .frame(maxWidth: .infinity).padding(.vertical, 13)
   .background(DualTheme.contrast.opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35), in: Capsule())
 }
}

struct DualQuietButtonStyle: ButtonStyle {
 func makeBody(configuration: Configuration) -> some View {
  configuration.label
   .font(.subheadline).foregroundStyle(DualTheme.text)
   .padding(.horizontal, 12).padding(.vertical, 8)
   .background(DualTheme.control.opacity(configuration.isPressed ? 0.6 : 1), in: Capsule())
 }
}

// MARK: - Live

@available(iOS 26.0, *)
struct LiveView: View {
 @Environment(CaptionPiP.self) private var pip
 @Environment(SettingsStore.self) private var settings
 @Environment(HistoryStore.self) private var history
 var body: some View {
  @Bindable var store = settings
  ScrollView {
   VStack(alignment: .leading, spacing: 16) {
    VideoSurface(pip: pip)
     .aspectRatio(CGFloat(CaptionCanvas.aspect(for: settings.settings)), contentMode: .fit)
     .frame(maxWidth: .infinity)
     .background(Color.black)
     .clipShape(RoundedRectangle(cornerRadius: DualTheme.cardRadius, style: .continuous))
     .accessibilityIdentifier("pip.preview")
    #if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
     Text(pip.frameLabel).font(.caption2.monospaced()).foregroundStyle(DualTheme.muted).accessibilityIdentifier("pip.frame.size")
    }
    #endif

    SectionCard {
     VStack(alignment: .leading, spacing: 10) {
      if pip.phase == .stopped || pip.phase == .stale {
       Label(pip.phase == .stopped ? "录屏已停止，字幕不会再更新" : "录屏信号中断", systemImage: "exclamationmark.triangle.fill")
        .font(.subheadline).foregroundStyle(DualTheme.warning)
        .accessibilityIdentifier("broadcast.stopped.banner")
      }
      Button { pip.oneTapStart() } label: {
       Label(pip.phase == .running ? "开启悬浮字幕" : (pip.phase == .stopped || pip.phase == .stale ? "重新开始" : "开始"), systemImage: "play.fill")
      }
      .buttonStyle(DualPrimaryButtonStyle())
      .disabled(!settings.hasKey)
      .accessibilityIdentifier("start.oneTap")
      if !settings.hasKey {
       Text("还没有 Soniox Key：回到首页，在「语音识别服务」里填一次，键盘和字幕共用。")
        .font(.footnote).foregroundStyle(DualTheme.warning).accessibilityIdentifier("start.needsKey")
      }
      HStack(spacing: 8) {
       Button("只开悬浮字幕") { pip.arm(); pip.startPictureInPicture() }.accessibilityIdentifier("pip.start")
       Button("关闭悬浮字幕") { pip.stopAll() }.accessibilityIdentifier("pip.stop")
       Spacer()
       BroadcastPicker(launcher: pip.launcher).frame(width: 40, height: 40).accessibilityIdentifier("broadcast.picker")
      }
      .buttonStyle(DualQuietButtonStyle())
      Text(pip.status).font(.footnote.weight(.medium)).foregroundStyle(DualTheme.text).accessibilityIdentifier("pip.status")
      Text(pip.captureStatus).font(.caption).foregroundStyle(DualTheme.muted).accessibilityIdentifier("capture.status")
     }
     .padding(16)
    }
    Text("点「开始」后，在系统录屏面板里选「Hex 字幕」并点「开始直播」（iOS 要求这一步由你点）。麦克风保持关闭。受版权保护的视频，系统可能给录屏静音。")
     .font(.footnote).foregroundStyle(DualTheme.muted).padding(.horizontal, 4)

    DualHeader(title: "语言")
    SectionCard {
     DualRow(title: "源语言") {
      Picker("源语言", selection: $store.settings.languages.source) {
       ForEach(Language.sources) { Text($0.name).tag($0.code) }
      }.accessibilityIdentifier("settings.source")
     }
     DualDivider()
     DualRow(title: "目标语言") {
      Picker("目标语言", selection: $store.settings.languages.target) {
       ForEach(Language.all) { Text($0.name).tag($0.code) }
      }.accessibilityIdentifier("settings.target")
     }
     DualNote(text: "下一次开始录屏时生效。源语言与目标语言相同时只转写不翻译。")
    }

    DualHeader(title: "显示")
    SectionCard {
     Picker("模式", selection: $store.settings.display) {
      ForEach(DisplayMode.allCases) { Text($0.title).tag($0) }
     }.pickerStyle(.segmented).padding(.horizontal, 12).padding(.vertical, 10).accessibilityIdentifier("settings.display")
     DualDivider()
     Picker("悬浮窗形状", selection: $store.settings.pipShape) {
      ForEach(PiPShape.allCases) { Text($0.title).tag($0) }
     }.pickerStyle(.segmented).padding(.horizontal, 12).padding(.vertical, 10).accessibilityIdentifier("settings.pipShape")
     DualNote(text: store.settings.pipShape == .strip ? "长条：宽而扁的字幕条，约两行双语。" : "经典：高度随字号与行数变化。")
    }

    DualHeader(title: "字幕样式")
    StyleSection()

    DualHeader(title: "录音")
    SessionAudioSection().environment(history)

    SectionCard {
     NavigationLink { HistoryListView().environment(history) } label: { DualLinkLabel(title: "字幕记录", icon: "clock.arrow.circlepath") }
      .buttonStyle(.plain)
     DualDivider()
     NavigationLink { DiagnosticsView() } label: { DualLinkLabel(title: "诊断", icon: "stethoscope") }
      .buttonStyle(.plain)
    }
    Text("每次字幕结束后，文字也会进当天的每日记录，随导出和 webhook 一起走。")
     .font(.footnote).foregroundStyle(DualTheme.muted).padding(.horizontal, 4)
   }
   .padding(.horizontal, DualTheme.margin).padding(.vertical, 12)
  }
  .background(DualTheme.background)
  .tint(DualTheme.text)
  .navigationTitle("同传字幕").navigationBarTitleDisplayMode(.inline)
 }
}

/// The caption style's rows, with a preview above them.
@available(iOS 26.0, *)
struct StyleSection: View {
 @Environment(SettingsStore.self) private var settings
 var body: some View {
  @Bindable var store = settings
  SectionCard {
   StylePreview(settings: store.settings)
    .clipShape(UnevenRoundedRectangle(topLeadingRadius: DualTheme.cardRadius, topTrailingRadius: DualTheme.cardRadius))
   VStack(alignment: .leading, spacing: 2) {
    Text("字号 \(Int(store.settings.style.fontSize))").foregroundStyle(DualTheme.text)
    Slider(value: $store.settings.style.fontSize, in: SubtitleStyle.fontRange, step: 1)
     .accessibilityIdentifier("settings.fontSize")
   }.padding(.horizontal, 16).padding(.vertical, 8)
   DualDivider()
   Stepper("每种文字最多 \(store.settings.style.lines) 行", value: $store.settings.style.lines, in: SubtitleStyle.lineRange)
    .foregroundStyle(DualTheme.text).padding(.horizontal, 16).padding(.vertical, 8)
    .accessibilityIdentifier("settings.lines")
   DualDivider()
   DualRow(title: "译文颜色") {
    Picker("译文颜色", selection: $store.settings.style.translationColor) {
     ForEach(CaptionColor.allCases) { Text($0.title).tag($0) }
    }.accessibilityIdentifier("settings.translationColor")
   }
   DualDivider()
   DualRow(title: "原文颜色") {
    Picker("原文颜色", selection: $store.settings.style.originalColor) {
     ForEach(CaptionColor.allCases) { Text($0.title).tag($0) }
    }.accessibilityIdentifier("settings.originalColor")
   }
   DualDivider()
   Toggle("译文在上", isOn: $store.settings.style.translationFirst)
    .foregroundStyle(DualTheme.text).padding(.horizontal, 16).padding(.vertical, 8)
    .accessibilityIdentifier("settings.order")
   DualDivider()
   Picker("位置", selection: $store.settings.style.position) {
    ForEach(CaptionPosition.allCases) { Text($0.title).tag($0) }
   }.pickerStyle(.segmented).padding(.horizontal, 12).padding(.vertical, 10).accessibilityIdentifier("settings.position")
  }
 }
}

@available(iOS 26.0, *)
struct VideoSurface: UIViewRepresentable {
 let pip: CaptionPiP
 func makeUIView(context: Context) -> Surface {
  let v = Surface(); v.backgroundColor = .black; v.pip = pip
  return v
 }
 func updateUIView(_ uiView: Surface, context: Context) {}
 final class Surface: UIView {
  var pip: CaptionPiP?
  override func didMoveToWindow() {
   super.didMoveToWindow()
   if window != nil { pip?.attach(to: self) }
  }
  override func layoutSubviews() {
   super.layoutSubviews()
   pip?.layer.frame = bounds
  }
 }
}

@available(iOS 26.0, *)
struct BroadcastPicker: UIViewRepresentable {
 let launcher: BroadcastLauncher
 func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
  let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
  v.preferredExtension = SharedSigning.broadcastIdentifier
  v.showsMicrophoneButton = false
  launcher.picker = v
  return v
 }
 func updateUIView(_ uiView: RPSystemBroadcastPickerView, context: Context) { launcher.picker = uiView }
}

/// Content-layer card. Per the HIG Materials guidance, Liquid Glass is kept for
/// controls and navigation (glass buttons, tab bar, toolbars); content sits on
/// a standard grouped background, not on glass.
@available(iOS 26.0, *)
struct SectionCard<Content: View>: View {
 @ViewBuilder var content: Content
 var body: some View {
  VStack(alignment: .leading, spacing: 0) { content }
   .frame(maxWidth: .infinity, alignment: .leading)
   .background(DualTheme.card, in: RoundedRectangle(cornerRadius: DualTheme.cardRadius, style: .continuous))
 }
}

// MARK: - Session audio

/// Whether captions keep their audio, for how long, and how much is kept now.
@available(iOS 26.0, *)
struct SessionAudioSection: View {
 @Environment(HistoryStore.self) private var history
 @State private var keeps = SessionAudio.keeps(HistoryStore.groupDefaults)
 @State private var days = SessionAudio.days(HistoryStore.groupDefaults)
 @State private var confirmClear = false
 var body: some View {
  SectionCard {
   Toggle("保存字幕的原始音频", isOn: $keeps)
    .padding(.horizontal, 12).padding(.vertical, 10).accessibilityIdentifier("settings.audio.keep")
    .onChange(of: keeps) { _, on in HistoryStore.groupDefaults?.set(on, forKey: SessionAudio.keepsKey) }
   DualDivider()
   Picker("保留", selection: $days) {
    ForEach([7, 30, 90, 365], id: \.self) { Text("\($0) 天").tag($0) }
   }
   .pickerStyle(.segmented).padding(.horizontal, 12).padding(.vertical, 10).accessibilityIdentifier("settings.audio.days")
   .onChange(of: days) { _, value in HistoryStore.groupDefaults?.set(value, forKey: SessionAudio.daysKey); history.refresh() }
   DualDivider()
   Button(role: .destructive) { confirmClear = true } label: {
    HStack {
     Text("清空音频")
     Spacer()
     Text(ByteCountFormatter.string(fromByteCount: Int64(history.audioBytes), countStyle: .file)).foregroundStyle(DualTheme.muted)
    }.padding(.horizontal, 12).padding(.vertical, 12).contentShape(Rectangle())
   }
   .buttonStyle(.plain).disabled(history.audioBytes == 0).accessibilityIdentifier("settings.audio.clear")
   DualNote(text: "默认不保存。打开后，下一次录屏起音频和字幕存在一起，可在字幕记录里回放和导出；约 15 MB/小时。过期只删音频，文字保留。")
  }
  .confirmationDialog("清空所有已保存的音频？文字记录保留。", isPresented: $confirmClear, titleVisibility: .visible) {
   Button("清空", role: .destructive) { history.clearAudio() }
  }
 }
}

/// Plays one session's audio.
@available(iOS 26.0, *)
struct SessionAudioPlayer: View {
 let url: URL
 @State private var player: AVAudioPlayer?
 @State private var playing = false
 @State private var position: Double = 0
 private let tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
 var body: some View {
  HStack(spacing: 12) {
   Button {
    guard let player else { return }
    if player.isPlaying { player.pause() } else {
     try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
     try? AVAudioSession.sharedInstance().setActive(true)
     player.play()
    }
    playing = player.isPlaying
   } label: { Image(systemName: playing ? "pause.fill" : "play.fill").font(.title3).frame(width: 32, height: 32) }
    .buttonStyle(.plain).accessibilityIdentifier("history.audio.play").accessibilityLabel(playing ? "暂停" : "播放")
   Slider(value: $position, in: 0...max(player?.duration ?? 1, 1)) { editing in
    if !editing { player?.currentTime = position }
   }.accessibilityIdentifier("history.audio.slider")
   Text(HistoryEntry.clock(Int((player?.duration ?? 0) * 1000))).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
  }
  .onAppear { player = try? AVAudioPlayer(contentsOf: url); player?.prepareToPlay() }
  .onDisappear { player?.stop() }
  .onReceive(tick) { _ in
   guard let player else { return }
   if player.isPlaying { position = player.currentTime }
   playing = player.isPlaying
  }
 }
}

// MARK: - History

@available(iOS 26.0, *)
struct HistoryListView: View {
 private static func subtitle(_ entry: HistoryEntry) -> String {
  let languages = Language.name(entry.source) + " → " + Language.name(entry.target)
  let state = entry.ended == nil ? " · 进行中" : ""
  return languages + " · " + HistoryEntry.clock(entry.durationMS) + state
 }
 @Environment(HistoryStore.self) private var history
 var body: some View {
  Group {
   if history.entries.isEmpty {
    ContentUnavailableView("还没有字幕记录", systemImage: "text.bubble",
     description: Text("每次录屏的完整字幕会自动保存在这里。"))
     .accessibilityIdentifier("history.empty")
   } else {
    List {
     ForEach(history.entries) { entry in
      NavigationLink { HistoryDetailView(entry: entry).environment(history) } label: {
       VStack(alignment: .leading, spacing: 4) {
        Text(entry.title).font(.headline).foregroundStyle(DualTheme.text)
        Text(Self.subtitle(entry)).font(.caption).foregroundStyle(DualTheme.muted)
        if !entry.preview.isEmpty { Text(entry.preview).font(.callout).foregroundStyle(DualTheme.text).lineLimit(2) }
       }
      }
      .listRowBackground(DualTheme.card)
      .accessibilityIdentifier("history.row")
     }
     .onDelete { offsets in offsets.map { history.entries[$0] }.forEach(history.delete) }
    }
    .scrollContentBackground(.hidden)
   }
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(DualTheme.background)
  .navigationTitle("字幕记录").navigationBarTitleDisplayMode(.inline)
  .refreshable { history.refresh() }
  .onAppear { history.refresh() }
 }
}

@available(iOS 26.0, *)
struct HistoryDetailView: View {
 let entry: HistoryEntry
 @Environment(HistoryStore.self) private var history
 @Environment(\.dismiss) private var dismiss
 @State private var mode: DisplayMode = .bilingual
 @State private var confirmDelete = false
 @State private var copied = false
 @State private var exports: [URL] = []
 var body: some View {
  List {
   Section {
    Picker("显示", selection: $mode) {
     ForEach(DisplayMode.allCases) { Text($0.title).tag($0) }
    }.pickerStyle(.segmented).accessibilityIdentifier("history.mode")
   }
   if let audio = history.audioURL(entry) {
    Section { SessionAudioPlayer(url: audio) }
   }
   Section {
    ForEach(entry.rows) { row in
     VStack(alignment: .leading, spacing: 4) {
      Text(HistoryEntry.clock(row.startMS)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      if mode != .translationOnly && !row.original.isEmpty { Text(row.original).foregroundStyle(.secondary) }
      if mode != .originalOnly && !row.translation.isEmpty { Text(row.translation).font(.body.weight(.medium)) }
     }
     .textSelection(.enabled)
    }
    if !entry.pendingOriginal.isEmpty || !entry.pendingTranslation.isEmpty {
     Text("未确认尾句：" + [entry.pendingOriginal, entry.pendingTranslation].filter { !$0.isEmpty }.joined(separator: " / "))
      .font(.caption).foregroundStyle(.secondary)
    }
   }
  }
  .accessibilityIdentifier("history.detail")
  .navigationTitle(entry.title)
  .toolbar {
   ToolbarItemGroup(placement: .topBarTrailing) {
    Button { UIPasteboard.general.string = entry.plainText(mode); copied = true } label: {
     Image(systemName: copied ? "checkmark" : "doc.on.doc")
    }.accessibilityIdentifier("history.copy").accessibilityLabel("复制")
    ShareLink(items: exports) { Image(systemName: "square.and.arrow.up") }
     .disabled(exports.isEmpty)
     .accessibilityIdentifier("history.share").accessibilityLabel("分享")
    Button(role: .destructive) { confirmDelete = true } label: { Image(systemName: "trash") }
     .accessibilityIdentifier("history.delete").accessibilityLabel("删除记录")
   }
  }
  // Export files are written once per display mode, not on every body pass.
  .task(id: mode) {
   exports = [history.exportFile(entry, mode: mode, srt: false), history.exportFile(entry, mode: mode, srt: true), history.audioURL(entry)].compactMap { $0 }
  }
  .confirmationDialog("删除这条字幕记录？", isPresented: $confirmDelete, titleVisibility: .visible) {
   Button("删除", role: .destructive) { history.delete(entry); dismiss() }.accessibilityIdentifier("history.delete.confirm")
  }
  .overlay(alignment: .bottom) {
   if copied {
    Text("已复制").font(.callout).padding(.horizontal, 14).padding(.vertical, 8)
     .background(.regularMaterial, in: Capsule()).padding(.bottom, 24).accessibilityIdentifier("history.copied")
   }
  }
 }
}

// MARK: - Style preview

/// SwiftUI preview of the caption style over a sample picture.
@available(iOS 26.0, *)
struct StylePreview: View {
 let settings: AppSettings
 private func color(_ c: CaptionColor) -> Color { let (r, g, b) = c.rgb; return Color(red: r, green: g, blue: b) }
 var body: some View {
  let s = settings.style.normalized()
  let original = Text("This is what the speaker said.").font(.system(size: s.fontSize * 0.55 * (settings.display == .originalOnly ? 1.28 : 1), weight: .medium)).foregroundStyle(color(s.originalColor))
  let translated = Text("这是说话人刚才说的话。").font(.system(size: s.fontSize * 0.7, weight: .semibold)).foregroundStyle(color(s.translationColor))
  ZStack(alignment: s.position == .top ? .top : (s.position == .center ? .center : .bottom)) {
   LinearGradient(colors: [.indigo, .teal, .orange.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
   VStack(spacing: 4) {
    switch settings.display {
    case .originalOnly: original
    case .translationOnly: translated
    case .bilingual:
     if s.translationFirst { translated; original } else { original; translated }
    }
   }
   .multilineTextAlignment(.center).lineLimit(s.lines)
   .padding(.horizontal, 12).padding(.vertical, 8)
   .background(Color.black.opacity(s.backgroundOpacity), in: RoundedRectangle(cornerRadius: 8))
   .padding(10)
  }
  .frame(height: 150)
  .accessibilityIdentifier("settings.preview")
 }
}

// MARK: - Diagnostics

@available(iOS 26.0, *)
struct DiagnosticsView: View {
 @State private var text = ""
 @State private var share: URL?
 @State private var message = ""
 private func reload() {
  text = Diagnostics.previousSessionSummary + "\n\n" + SharedSigning.diagnosticText + "\n\n" + CaptureIPC.diagnosticText
 }
 var body: some View {
  Group {
   ScrollView {
    VStack(alignment: .leading, spacing: 14) {
     HStack {
      Button("刷新") { reload() }.buttonStyle(DualQuietButtonStyle())
      Button("复制") { UIPasteboard.general.string = text; message = "已复制" }.buttonStyle(DualQuietButtonStyle()).accessibilityIdentifier("diag.copy")
      Button("导出") {
       if let url = Diagnostics.exportURL { share = url } else { message = "诊断日志暂时无法读取" }
      }.buttonStyle(DualQuietButtonStyle()).accessibilityIdentifier("diag.export")
      if let share { ShareLink(item: share) { Image(systemName: "square.and.arrow.up") } }
     }
     if !message.isEmpty { Text(message).font(.caption) }
     Text(text).font(.system(.caption2, design: .monospaced)).foregroundStyle(DualTheme.text).textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("diag.text")
     Text("诊断只含固定事件名、计数、音频格式和电平，不含 Key、字幕原文或音频。").font(.caption2).foregroundStyle(DualTheme.muted)
    }.padding(20)
   }
   .background(DualTheme.background)
   .navigationTitle("诊断").navigationBarTitleDisplayMode(.inline)
   .onAppear { reload() }
  }
 }
}
