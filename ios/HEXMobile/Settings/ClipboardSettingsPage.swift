import SwiftUI
import UIKit

/// The keyboard's clipboard panel, from the app: add text to keep, pin, copy and remove.
struct ClipboardSettingsPage: View {
    @State private var items = ClipboardStore().items()
    @State private var draft = ""
    @State private var confirmsClear = false

    private let store = ClipboardStore()

    var body: some View {
        SettingsPageScaffold(title: "Clipboard") {
            SettingsCard {
                HStack(alignment: .bottom, spacing: 8) {
                    TextField(String(localized: "Text to keep pinned"), text: $draft, axis: .vertical)
                        .lineLimit(1...5)
                    Button(String(localized: "Add")) {
                        store.add(draft)
                        if let added = store.items().first(where: { $0.text == draft }) {
                            store.setPinned(true, id: added.id)
                        }
                        draft = ""
                        items = store.items()
                    }
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
            Text("What you copy joins this list when the Hex keyboard opens; the keyboard\u{2019}s clipboard button shows it. Pinned items stay until you remove them, the rest keep the newest \(ClipboardStore.historyLimit). To stop iOS asking each time, set Settings › Apps › Hex › Paste from Other Apps to Allow.")
                .font(.footnote)
                .foregroundStyle(HexTheme.textMuted)
                .padding(.horizontal, 4)

            section(String(localized: "Pinned"), items.filter(\.pinned))
            section(String(localized: "Recent"), items.filter { !$0.pinned })

            if items.contains(where: { !$0.pinned }) {
                SettingsCard {
                    Button(String(localized: "Clear recent"), role: .destructive) { confirmsClear = true }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .confirmationDialog(String(localized: "Clear recent"), isPresented: $confirmsClear) {
                    Button(String(localized: "Clear recent"), role: .destructive) { items = store.clearHistory() }
                }
            }
        }
        .onAppear { items = store.items() }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [ClipboardItem]) -> some View {
        if !rows.isEmpty {
            SettingsSectionHeader(title: LocalizedStringKey(title))
            SettingsCard {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { SettingsDivider() }
                    HStack(spacing: 4) {
                        Text(item.text.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.subheadline)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        rowButton("doc.on.doc", label: "Copy") { UIPasteboard.general.string = item.text }
                        rowButton(item.pinned ? "pin.fill" : "pin", label: item.pinned ? "Unpin" : "Pin") {
                            items = store.setPinned(!item.pinned, id: item.id)
                        }
                        rowButton("trash", label: "Remove") { items = store.remove(id: item.id) }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 6)
                    .padding(.vertical, 8)
                }
            }
        }
    }

    private func rowButton(_ symbol: String, label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(HexTheme.textMuted)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
