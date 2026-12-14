import SwiftUI

@available(iOS 26.0, *)
struct HistoryDetailView: View {
 typealias Row = HistoryEntry.Row
 let entry: HistoryEntry
 let rows: [Row]
 @Environment(HistoryStore.self) private var history
 @Environment(\.captionModel) private var model
 @Environment(\.dismiss) private var dismiss
 @AppStorage("captions.glossary") private var glossary = ""
 @State private var search: String
 @State private var favorites: Bool
 @State private var playback = CaptionPlayback()
 @State private var batch = CaptionBatch()
 @State private var mode = DisplayMode.bilingual
 @State private var revised = true
 @State private var selecting = false
 @State private var selected: Set<Int> = []
 @State private var editing: Row?
 @State private var translating = false
 @State private var scope = CaptionScope.all
 @State private var confirmDelete = false
 @State private var confirmAdopt = false
 @State private var copied = false
 @State private var sharing = false
 @State private var files: [URL] = []
 @State private var showSuggestions = false

 init(entry: HistoryEntry, search: String, favorites: Bool) {
  self.entry = entry
  rows = entry.rows
  _search = State(initialValue: search)
  _favorites = State(initialValue: favorites)
 }

 private var review: CaptionReview { history.reviews[entry.id] ?? CaptionReview() }
 private var visible: [Row] {
  let notes = review
  if search.isEmpty && !favorites && !showSuggestions { return rows }
  return rows.filter {
   notes.matches($0, search: search, favorites: favorites) && (!showSuggestions || notes.edits[$0.id]?.suggestion != nil)
  }
 }
 private var version: [Row]? { revised ? rows.map(review.revised) : nil }
 private var hasSuggestions: Bool { review.edits.values.contains { $0.suggestion != nil } }
 private var failureCount: Int { review.edits.values.filter(\.failed).count }
 private var audio: URL? { history.audioURL(entry) }

 var body: some View {
  VStack(spacing: 0) {
   controls.padding(.horizontal, 16).padding(.vertical, 8)
   if audio != nil { CaptionTransport(playback: playback) }
   if batch.running || !batch.message.isEmpty || failureCount > 0 { progress.padding(.horizontal, 16) }
   if !history.lastError.isEmpty { Text(history.lastError).foregroundStyle(DualTheme.warning) }
   transcript
  }
  .background(DualTheme.background).tint(DualTheme.text)
  .navigationTitle(entry.title).navigationBarTitleDisplayMode(.inline)
  .toolbar { actions }
  .onChange(of: audio, initial: true) { playback.load(audio) }
  .onDisappear { batch.cancel(); playback.stop() }
  .sheet(item: $editing) { row in editor(row) }
  .sheet(isPresented: $translating) {
   TranslationOptions(scope: $scope, glossary: $glossary, selected: selected,
                      rows: rows, review: review, model: model, target: entry.target) {
    translating = false
    start(scope)
   }
  }
  .sheet(isPresented: $sharing) {
   NavigationStack {
    List {
     ForEach(files, id: \.self) { file in
      ShareLink(item: file) { Label("导出 \(file.pathExtension.uppercased())", systemImage: "square.and.arrow.up") }
     }
     if let audio { ShareLink(item: audio) { Label("单独导出音频", systemImage: "waveform") } }
    }.navigationTitle(revised ? "校订版 · \(mode.title)" : "实时版 · \(mode.title)")
     .navigationBarTitleDisplayMode(.inline).toolbar { Button("完成") { sharing = false } }
   }.preferredColorScheme(.dark).presentationDetents([.medium])
  }
  .confirmationDialog("删除字幕、校订和音频？", isPresented: $confirmDelete, titleVisibility: .visible) {
   Button("删除", role: .destructive) { batch.cancel(); history.delete(entry); dismiss() }
  }
  .confirmationDialog("采用整场 AI 建议？手改译文不会被覆盖。", isPresented: $confirmAdopt, titleVisibility: .visible) {
   Button("全部采用") {
    update { notes in for row in rows { notes.adopt(row) } }
    revised = true; showSuggestions = false
   }
  }
  .overlay(alignment: .bottom) {
   if copied {
    Text("已复制").padding(12).background(.regularMaterial, in: Capsule()).padding()
     .task { try? await Task.sleep(for: .seconds(1)); copied = false }
   }
  }
 }

 private var controls: some View {
  VStack(spacing: 8) {
   Picker("显示", selection: $mode) {
    ForEach(DisplayMode.allCases) { Text($0.title).tag($0) }
   }.pickerStyle(.segmented)
   HStack {
    Picker("版本", selection: $revised) {
     Text("实时版").tag(false)
     Text("校订版").tag(true)
    }.pickerStyle(.segmented)
    if entry.ended != nil {
     Button(selecting ? "取消" : "多选") {
      selecting.toggle(); selected.removeAll()
     }.frame(minHeight: 40)
     Button(selecting ? "重译 \(selected.count) 句" : "AI 重译") {
      scope = selecting ? .selected(selected) : .all
      translating = true
     }.buttonStyle(DualQuietButtonStyle()).disabled(batch.running || (selecting && selected.isEmpty))
    }
   }
   if hasSuggestions || showSuggestions {
    HStack {
     Button(showSuggestions ? "显示全部" : "只看 AI 建议") { showSuggestions.toggle() }
     Spacer()
     Button("整场采用") { confirmAdopt = true }.disabled(batch.running || !hasSuggestions)
    }.font(.subheadline).frame(minHeight: 36)
   }
  }
 }

 private var progress: some View {
  VStack(alignment: .leading) {
   if batch.running {
    HStack {
     Text("重译 \(batch.finished)/\(batch.total)").monospacedDigit()
     ProgressView(value: Double(batch.finished), total: Double(batch.total))
     Button("取消") { batch.cancel() }
    }
   } else {
    HStack {
     Text(batch.message).foregroundStyle(DualTheme.muted)
     Spacer()
     if failureCount > 0 { Button("重试 \(failureCount) 句") { scope = .retry; translating = true } }
    }
   }
  }.font(.footnote).frame(minHeight: 36)
 }

 private var transcript: some View {
  List {
   if entry.ended == nil {
    Text("实时字幕由 Soniox 生成。录屏结束后重新打开记录，即可校订和重译。")
   }
   let results = visible
   if results.isEmpty { Text("没有匹配的字幕").foregroundStyle(DualTheme.muted) }
   ForEach(results) { row in
    line(row).listRowBackground(DualTheme.card)
   }
   if !entry.pendingOriginal.isEmpty || !entry.pendingTranslation.isEmpty {
    Text("未确认尾句：" + [entry.pendingOriginal, entry.pendingTranslation].filter { !$0.isEmpty }.joined(separator: " / "))
     .font(.caption).foregroundStyle(DualTheme.muted)
   }
  }.scrollContentBackground(.hidden).listStyle(.insetGrouped).buttonStyle(.plain)
   .searchable(text: $search, prompt: "在字幕中查找")
   .accessibilityIdentifier("history.detail")
 }

 private func line(_ row: Row) -> some View {
  let current = revised ? review.revised(row) : row
  let change = review.edits[row.id]
  return VStack(alignment: .leading, spacing: 4) {
   HStack(spacing: 12) {
    if selecting {
     Button { toggle(row) } label: {
      Image(systemName: selected.contains(row.id) ? "checkmark.circle.fill" : "circle").frame(width: 30, height: 40)
     }.accessibilityLabel("选择第 \(row.id + 1) 句")
    }
    Button { playback.play(row, in: entry, repeatLine: false) } label: {
     HStack {
      if audio != nil { Image(systemName: "play.fill") }
      Text(HistoryEntry.clock(row.startMS)).monospacedDigit()
     }.font(.caption).frame(minHeight: 40).contentShape(Rectangle())
    }.disabled(audio == nil)
    if change?.failed == true { Text("重译失败").foregroundStyle(DualTheme.warning) }
    if change?.manual == true && revised { Text("手改") }
    Spacer()
    if entry.ended != nil {
     Button { update { $0.edits[row.id, default: .init()].favorite.toggle() } } label: {
      Image(systemName: change?.favorite == true ? "star.fill" : "star")
       .foregroundStyle(change?.favorite == true ? .yellow : DualTheme.muted).frame(width: 40, height: 40)
     }.accessibilityLabel(change?.favorite == true ? "取消收藏" : "收藏")
    }
   }.font(.caption).foregroundStyle(DualTheme.muted)
   Button {
    if selecting { toggle(row) } else { editing = row }
   } label: {
    VStack(alignment: .leading, spacing: 6) {
     if mode != .translationOnly && !current.original.isEmpty {
      Text(current.original).foregroundStyle(mode == .bilingual ? DualTheme.muted : DualTheme.text)
     }
     if mode != .originalOnly { Text(current.translation.isEmpty ? "暂无译文" : current.translation).fontWeight(.medium) }
     if mode == .originalOnly && current.original.isEmpty { Text("未配对译文") }
     if let suggestion = change?.suggestion, revised || showSuggestions {
      Text("AI 建议 · " + suggestion).font(.callout).foregroundStyle(.mint)
     }
    }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
   }.disabled(entry.ended == nil)
  }
 }

 @ToolbarContentBuilder private var actions: some ToolbarContent {
  ToolbarItemGroup(placement: .topBarTrailing) {
   Button { favorites.toggle() } label: { Image(systemName: favorites ? "star.fill" : "star") }
    .accessibilityLabel(favorites ? "显示全部" : "只看收藏")
   Menu {
    Button("复制整场", systemImage: "doc.on.doc") {
     UIPasteboard.general.string = entry.plainText(mode, using: version); copied = true
    }
    Button("导出整场", systemImage: "square.and.arrow.up") {
     let export = version
     files = [false, true].compactMap { history.exportFile(entry, mode: mode, srt: $0, version: export) }
     sharing = !files.isEmpty || audio != nil
    }
    Button("删除记录", systemImage: "trash", role: .destructive) { confirmDelete = true }.disabled(entry.ended == nil)
   } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("字幕操作")
  }
 }

 private func toggle(_ row: Row) {
  if !selected.insert(row.id).inserted { selected.remove(row.id) }
 }

 private func start(_ scope: CaptionScope) {
  guard let model else { return }
  revised = true
  selecting = false; selected.removeAll()
  batch.start(entry: entry, scope: scope, glossary: glossary, model: model, history: history)
 }

 @discardableResult private func update(_ change: (inout CaptionReview) -> Void) -> Bool {
  var notes = review
  change(&notes)
  return history.save(notes, for: entry)
 }

 private func editor(_ row: Row) -> some View {
  CaptionEditor(row: row, review: review, model: model, running: batch.running, audio: audio != nil,
                save: { notes, translate in
   var current = review
   current.edits[row.id] = notes.edits[row.id]
   guard history.save(current, for: entry) else { return false }
   editing = nil; revised = true
   if translate { start(.one(row.id)) }
   return true
  }, replay: { looping in
   editing = nil
   playback.play(row, in: entry, repeatLine: looping)
  })
 }
}
