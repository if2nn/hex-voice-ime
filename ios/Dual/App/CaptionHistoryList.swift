import SwiftUI

@available(iOS 26.0, *)
struct HistoryListView: View {
 @Environment(HistoryStore.self) private var history
 @Environment(\.captionModel) private var model
 @State private var search = ""
 @State private var favorites = false

 private var filtered: [HistoryEntry] {
  guard !search.isEmpty || favorites else { return history.entries }
  return history.entries.filter { entry in
   let review = history.reviews[entry.id] ?? CaptionReview()
   return entry.rows.contains { review.matches($0, search: search, favorites: favorites) }
  }
 }

 var body: some View {
  let results = filtered
  List {
   if !history.lastError.isEmpty { Text(history.lastError).foregroundStyle(DualTheme.warning) }
   if results.isEmpty {
    ContentUnavailableView(history.entries.isEmpty ? "还没有字幕记录" : "没有匹配的字幕", systemImage: "text.bubble")
     .accessibilityIdentifier("history.empty")
   }
   ForEach(results) { entry in
    NavigationLink {
     HistoryDetailView(entry: entry, search: search, favorites: favorites)
      .environment(history).environment(\.captionModel, model)
    } label: {
     VStack(alignment: .leading, spacing: 6) {
      HStack {
       Text(entry.title).font(.headline)
       if history.reviews[entry.id]?.edits.values.contains(where: \.favorite) == true {
        Image(systemName: "star.fill").foregroundStyle(.yellow)
       }
      }
      let languages = Language.name(entry.source) + " → " + Language.name(entry.target)
      Text(languages + " · " + HistoryEntry.clock(entry.durationMS) + (entry.ended == nil ? " · 未结束" : ""))
       .font(.caption).foregroundStyle(DualTheme.muted)
      Text(preview(entry)).font(.callout).lineLimit(2)
     }.foregroundStyle(DualTheme.text)
    }.listRowBackground(DualTheme.card).accessibilityIdentifier("history.row")
     .deleteDisabled(entry.ended == nil)
   }.onDelete { offsets in offsets.map { results[$0] }.forEach(history.delete) }
  }
  .scrollContentBackground(.hidden).background(DualTheme.background)
  .navigationTitle("字幕记录").navigationBarTitleDisplayMode(.inline)
  .searchable(text: $search, prompt: "搜索原文、译文和 AI 建议")
  .toolbar { Button { favorites.toggle() } label: {
   Image(systemName: favorites ? "star.fill" : "star")
  }.accessibilityLabel(favorites ? "显示全部" : "只看收藏") }
  .refreshable { history.refresh() }.onAppear { history.refresh() }
 }

 private func preview(_ entry: HistoryEntry) -> String {
  let review = history.reviews[entry.id] ?? CaptionReview()
  guard let row = entry.rows.last(where: { review.matches($0, search: search, favorites: favorites) }) else { return entry.preview }
  let revised = review.revised(row)
  return revised.translation.isEmpty ? revised.original : revised.translation
 }
}
