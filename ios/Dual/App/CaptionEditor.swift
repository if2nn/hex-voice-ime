import SwiftUI

struct CaptionEditor: View {
 let row: HistoryEntry.Row
 let review: CaptionReview
 let model: CaptionModel?
 let running: Bool
 let audio: Bool
 let save: (CaptionReview, Bool) -> Bool
 let replay: (Bool) -> Void
 @Environment(\.dismiss) private var dismiss
 @State private var original = ""
 @State private var translation = ""
 @State private var loaded = false
 @State private var notice = ""
 @State private var confirmManual = false

 private var current: HistoryEntry.Row { review.revised(row) }
 private var change: CaptionReview.Change? { review.edits[row.id] }
 private var changed: Bool { original != current.original || translation != current.translation }
 private var empty: Bool { original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

 var body: some View {
  NavigationStack {
   Form {
    if audio {
     Section {
      HStack {
       Button("从这句播放", systemImage: "play.fill") { replay(false) }
       Spacer()
       Button("单句循环", systemImage: "repeat.1") { replay(true) }
      }.buttonStyle(.borderless).disabled(changed)
     }.listRowBackground(DualTheme.card)
    }
    Section("修改原文") {
     TextField("原文", text: $original, axis: .vertical).lineLimit(2...8)
     if original != row.original { Button("恢复识别原文") { original = row.original } }
    }.listRowBackground(DualTheme.card)
    Section("编辑译文") {
     TextField("译文", text: $translation, axis: .vertical).lineLimit(2...8)
     if change?.previous != nil {
      Button("撤销上次译文修改", systemImage: "arrow.uturn.backward") {
       var notes = review; notes.undo(row); commit(notes)
      }.disabled(changed)
     }
    }.listRowBackground(DualTheme.card)
    Section("对照") {
     HStack(alignment: .top, spacing: 14) {
      comparison("Soniox", text: row.translation)
      Divider()
      comparison("AI 建议", text: change?.suggestion ?? "")
     }
     if change?.suggestion != nil {
      Button("采用 AI 译文") {
       if change?.manual == true { confirmManual = true } else { adopt() }
      }.disabled(changed || running)
     }
    }.listRowBackground(DualTheme.card)
    Section {
     Button(changed ? "保存修改并重译本句" : "AI 重译本句", systemImage: "sparkles") {
      submit(translate: true)
     }.disabled(model == nil || running || empty)
     Text(model.map { "发送本句、前后各两句和术语表至 \($0.name)，不发送音频。新译文需手动采用。" }
          ?? "请先在 Hex 首页配置大语言模型。").font(.footnote).foregroundStyle(DualTheme.muted)
    }.listRowBackground(DualTheme.card)
    Section {
     Button(change?.favorite == true ? "取消收藏" : "收藏本句", systemImage: "star") {
      var notes = review; notes.edits[row.id, default: .init()].favorite.toggle(); commit(notes)
     }.disabled(changed)
     HStack {
      ForEach(DisplayMode.allCases) { mode in
       Button("复制" + mode.title.replacingOccurrences(of: "仅", with: "")) {
        let parts = [mode == .translationOnly ? "" : original, mode == .originalOnly ? "" : translation]
        UIPasteboard.general.string = parts.filter { !$0.isEmpty }.joined(separator: "\n")
        notice = "已复制"
       }.frame(maxWidth: .infinity)
      }
     }.buttonStyle(.borderless).font(.subheadline)
    }.listRowBackground(DualTheme.card)
   }
   .scrollContentBackground(.hidden).background(DualTheme.background)
   .navigationTitle("校订 · " + HistoryEntry.clock(row.startMS)).navigationBarTitleDisplayMode(.inline)
   .toolbar {
    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
    ToolbarItem(placement: .confirmationAction) {
     Button("保存") { submit(translate: false) }.disabled(!changed || (empty && !row.original.isEmpty))
    }
   }
   .safeAreaInset(edge: .bottom) {
    if !notice.isEmpty { Text(notice).padding().background(.regularMaterial, in: Capsule()) }
   }
   .confirmationDialog("替换手改译文？", isPresented: $confirmManual, titleVisibility: .visible) {
    Button("替换") { adopt() }
   }
   .onAppear {
    guard !loaded else { return }
    original = current.original; translation = current.translation; loaded = true
   }
  }.interactiveDismissDisabled(changed).preferredColorScheme(.dark).tint(DualTheme.text)
 }

 private func comparison(_ label: String, text: String) -> some View {
  VStack(alignment: .leading, spacing: 6) {
   Text(label).font(.caption).foregroundStyle(DualTheme.muted)
   Text(text.isEmpty ? "暂无" : text).textSelection(.enabled)
  }.frame(maxWidth: .infinity, alignment: .leading)
 }

 private func adopt() {
  var notes = review; notes.adopt(row, allowManual: true); commit(notes)
 }
 private func submit(translate: Bool) {
  var notes = review
  notes.edit(row, original: original.trimmingCharacters(in: .whitespacesAndNewlines),
             translation: translation.trimmingCharacters(in: .whitespacesAndNewlines))
  commit(notes, translate: translate)
 }
 private func commit(_ notes: CaptionReview, translate: Bool = false) {
  if !save(notes, translate) { notice = "保存失败，请检查存储空间" }
 }
}

struct TranslationOptions: View {
 @Binding var scope: CaptionScope
 @Binding var glossary: String
 let selected: Set<Int>
 let rows: [HistoryEntry.Row]
 let review: CaptionReview
 let model: CaptionModel?
 let target: String
 let start: () -> Void
 @Environment(\.dismiss) private var dismiss

 var body: some View {
  let count = rows.lazy.filter { scope.includes($0, review: review) }.count
  NavigationStack {
   Form {
    Section("范围") {
     Picker("重译范围", selection: $scope) {
      Text("整场").tag(CaptionScope.all)
      if !selected.isEmpty { Text("选中句子").tag(CaptionScope.selected(selected)) }
      Text("只补漏译").tag(CaptionScope.missing)
      Text("只重试失败句").tag(CaptionScope.retry)
     }.pickerStyle(.inline).labelsHidden()
     Text("自动跳过手改译文。只生成建议，确认采用后才会改动校订版。").font(.footnote).foregroundStyle(DualTheme.muted)
    }.listRowBackground(DualTheme.card)
    Section("术语表 · 保存在本机") {
     TextField("每行一条，例如 Apple = 苹果公司", text: $glossary, axis: .vertical).lineLimit(3...8)
      .onChange(of: glossary) { if glossary.count > 4000 { glossary = String(glossary.prefix(4000)) } }
    }.listRowBackground(DualTheme.card)
    Section {
     if let model {
      Text("\(model.name) → \(Language.name(target))").font(.headline)
      Text("每句单独请求，附前后各两句和术语表，不发送录音。模型服务可能计费。离开记录将取消未完成的请求。")
       .font(.footnote).foregroundStyle(DualTheme.muted)
     } else {
      Text("请先回到 Hex 首页配置大语言模型。").foregroundStyle(DualTheme.warning)
     }
    }.listRowBackground(DualTheme.card)
   }.scrollContentBackground(.hidden).background(DualTheme.background)
    .navigationTitle("AI 重译").navigationBarTitleDisplayMode(.inline)
    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
    .safeAreaInset(edge: .bottom) {
     Button(count == 0 ? "没有可重译的句子" : "开始重译 \(count) 句", action: start)
      .buttonStyle(DualPrimaryButtonStyle()).disabled(count == 0 || model == nil).padding()
    }
  }.preferredColorScheme(.dark).tint(DualTheme.text)
 }
}
