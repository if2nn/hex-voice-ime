import Foundation

/// Only closed sessions are editable. Their source rows never change or get
/// renumbered by a search, an edit, or the result of a translation request.
struct CaptionReview: Codable, Equatable, Sendable {
 typealias Row = HistoryEntry.Row
 struct Change: Codable, Equatable, Sendable {
  var original: String?
  var translation: String?
  var manual = false
  var favorite = false
  var suggestion: String?
  var previous: String?
  var wasManual = false
  var failed = false
 }
 var edits: [Int: Change] = [:]

 func revised(_ row: Row) -> Row {
  guard let edit = edits[row.id] else { return row }
  var copy = row
  copy.original = edit.original ?? row.original
  copy.translation = edit.translation ?? row.translation
  return copy
 }

 func matches(_ row: Row, search: String, favorites: Bool) -> Bool {
  let edit = edits[row.id]
  if favorites && edit?.favorite != true { return false }
  if search.isEmpty { return true }
  return [row.original, row.translation, edit?.original, edit?.translation, edit?.suggestion]
   .contains { $0?.localizedStandardContains(search) == true }
 }

 mutating func edit(_ row: Row, original: String, translation: String) {
  var change = edits[row.id] ?? Change()
  if original != revised(row).original {
   change.original = original == row.original ? nil : original
   change.suggestion = nil
   change.failed = false
  }
  if translation != revised(row).translation {
   change.previous = revised(row).translation
   change.wasManual = change.manual
   change.translation = translation
   change.manual = true
  }
  edits[row.id] = change
 }

 mutating func adopt(_ row: Row, allowManual: Bool = false) {
  guard var change = edits[row.id], let suggestion = change.suggestion, allowManual || !change.manual else { return }
  change.previous = revised(row).translation
  change.wasManual = change.manual
  change.translation = suggestion
  change.suggestion = nil
  change.manual = false
  edits[row.id] = change
 }

 mutating func undo(_ row: Row) {
  guard var change = edits[row.id], let old = change.previous else { return }
  if !change.manual { change.suggestion = change.translation }
  change.translation = old == row.translation ? nil : old
  change.manual = change.wasManual
  change.previous = nil
  edits[row.id] = change
 }
}
