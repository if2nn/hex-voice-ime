import SwiftUI
import UIKit

/// The keyboard's clipboard, from the app: search it, add text to keep, change an item, give
/// a pinned one a title and a group, and say how long the rest is kept.
struct ClipboardSettingsPage: View {
    @State private var items = ClipboardStore().items()
    @State private var draft = ""
    @State private var query = ""
    @State private var confirmsClear = false
    @State private var editing: ClipboardItem?
    @State private var retention = ClipboardStore().retentionDays
    @State private var paused = ClipboardStore().isPaused
    @State private var expiresSensitive = ClipboardStore().expiresSensitive

    private let store = ClipboardStore()

    private var found: [ClipboardItem] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.text.localizedCaseInsensitiveContains(query) || ($0.name ?? "").localizedCaseInsensitiveContains(query)
                || ($0.group ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        SettingsPageScaffold(title: "Clipboard") {
            SettingsCard {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(HexTheme.textMuted)
                    TextField("搜索剪贴板", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("clipboard-search")
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(HexTheme.textMuted) }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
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

            let pinned = found.filter(\.pinned)
            section("未分组的置顶", pinned.filter { $0.group == nil })
            ForEach(ClipboardStore.groups(in: pinned), id: \.self) { group in
                section(group, pinned.filter { $0.group == group })
            }
            section("最近", found.filter { !$0.pinned })
            if found.isEmpty, !query.isEmpty {
                Text("没有找到「\(query)」").font(.footnote).foregroundStyle(HexTheme.textMuted).padding(.horizontal, 4)
            }

            SettingsSectionHeader(title: "保留和隐私")
            SettingsCard {
                HStack {
                    Text("最近内容保留").frame(maxWidth: .infinity, alignment: .leading)
                    Picker("最近内容保留", selection: $retention) {
                        ForEach(ClipboardStore.retentionChoices, id: \.self) { days in
                            Text(days == 0 ? "一直保留" : "\(days) 天").tag(days)
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("clipboard-retention")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                SettingsDivider()
                SettingsToggleRow(
                    title: "验证码和密码 10 分钟后删除",
                    detail: "复制的内容看起来是验证码或密码时，10 分钟后自动从列表里去掉；置顶的不受影响",
                    isOn: $expiresSensitive
                )
                SettingsDivider()
                SettingsToggleRow(title: "暂停记录", detail: "打开后复制的内容不再进入列表，已有的不变", isOn: $paused)
            }
            .onChange(of: retention) { _, days in
                store.retentionDays = days
                items = store.items()
            }
            .onChange(of: expiresSensitive) { _, on in store.expiresSensitive = on }
            .onChange(of: paused) { _, on in store.isPaused = on }

            Text("iOS 不允许后台读取剪贴板：只有 Hex 键盘弹出时，当时剪贴板里的那一条才会记进来。置顶的一直保留，其余最多 \(ClipboardStore.historyLimit) 条。想让 iOS 不再每次询问，到 设置 › App › Hex › 从其他 App 粘贴 选「允许」。")
                .font(.footnote)
                .foregroundStyle(HexTheme.textMuted)
                .padding(.horizontal, 4)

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
        // Back from the keyboard (its Edit): what it kept meanwhile is here too.
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            items = store.items()
        }
        .sheet(item: $editing) { item in
            ClipboardItemEditor(item: item, groups: ClipboardStore.groups(in: items)) { text, name, group, pinned in
                if pinned != item.pinned { store.setPinned(pinned, id: item.id) }
                items = store.update(id: item.id, text: text, name: name, group: group)
            }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ rows: [ClipboardItem]) -> some View {
        if !rows.isEmpty {
            SettingsSectionHeader(title: LocalizedStringKey(title))
            SettingsCard {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { SettingsDivider() }
                    HStack(spacing: 4) {
                        Button { editing = item } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                if let name = item.name {
                                    Text(name).font(.caption.weight(.semibold)).foregroundStyle(HexTheme.textMuted)
                                }
                                Text(item.text.trimmingCharacters(in: .whitespacesAndNewlines))
                                    .font(.subheadline)
                                    .foregroundStyle(HexTheme.textBase)
                                    .lineLimit(4)
                                    .multilineTextAlignment(.leading)
                                if item.expires != nil {
                                    Text("10 分钟后自动删除").font(.caption2).foregroundStyle(HexTheme.textMuted)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("clipboard-app-item")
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

/// One clipboard item: its text, and for a pinned one a title and a group.
private struct ClipboardItemEditor: View {
    let item: ClipboardItem
    let groups: [String]
    let save: (_ text: String, _ name: String, _ group: String, _ pinned: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var name = ""
    @State private var group = ""
    @State private var pinned = false

    var body: some View {
        NavigationStack {
            Form {
                Section("内容") {
                    TextField("内容", text: $text, axis: .vertical)
                        .lineLimit(3...12)
                        .accessibilityIdentifier("clipboard-edit-text")
                }
                Section {
                    Toggle("置顶（作为常用语保留）", isOn: $pinned)
                    if pinned {
                        TextField("名称（可不填）", text: $name).accessibilityIdentifier("clipboard-edit-name")
                        TextField("分组，比如 地址、话术", text: $group).accessibilityIdentifier("clipboard-edit-group")
                        if !groups.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack {
                                    ForEach(groups, id: \.self) { existing in
                                        Button(existing) { group = existing }.buttonStyle(.bordered)
                                    }
                                }
                            }
                        }
                    }
                } footer: {
                    Text("分组会出现在键盘剪贴板顶上的筛选里。")
                }
            }
            .navigationTitle("编辑")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save(text, name, group, pinned)
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .onAppear {
            text = item.text
            name = item.name ?? ""
            group = item.group ?? ""
            pinned = item.pinned
        }
    }
}
