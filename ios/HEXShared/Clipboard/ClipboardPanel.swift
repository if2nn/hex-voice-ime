import SwiftUI

struct ClipboardPanelColors {
    var text: Color
    var muted: Color
    var key: Color
    var chip: Color
    var chipActive: Color
}

/// What the keyboard does for the panel.
struct ClipboardPanelActions {
    var insert: (String) -> Void = { _ in }
    var pin: (ClipboardItem) -> Void = { _ in }
    var remove: (ClipboardItem) -> Void = { _ in }
    /// Opens the item in the app, where it can be changed, titled and grouped.
    var edit: (ClipboardItem) -> Void = { _ in }
    var feedback: () -> Void = {}
    /// Nil where no language model is set up. The reply, or nil where the model failed.
    var rework: ((String, ClipboardRework) async -> String?)?
}

enum ClipboardRework: String, CaseIterable {
    case translate, summarize, polish

    var title: String {
        switch self {
        case .translate: "翻译"
        case .summarize: "总结"
        case .polish: "改写"
        }
    }
}

/// The keyboard's clipboard: filters over the list; a tap types an item, its numbers are
/// chips of their own, ⋯ opens what else it can do (split into words, paste another way,
/// hand to the model), and Select types several in the order they were picked.
struct ClipboardPanel: View {
    var items: [ClipboardItem]
    var colors: ClipboardPanelColors
    var actions: ClipboardPanelActions

    private enum Filter: Hashable {
        case all, pinned, kind(ClipboardKind), group(String)
    }

    private enum Page: Equatable {
        case list
        case menu(ClipboardItem)
        case split(ClipboardItem)
        case reply(ClipboardItem, String)
    }

    @State private var filter = Filter.all
    @State private var page = Page.list
    @State private var selecting = false
    @State private var picked: [String] = []
    @State private var splitBy = ClipboardText.Split.words
    @State private var pieces: Set<Int> = []
    @State private var working: ClipboardRework?
    @State private var failed = false

    var body: some View {
        VStack(spacing: 5) {
            switch page {
            case .list:
                filters
                list
            case .menu(let item):
                menu(item)
            case .split(let item):
                split(item)
            case .reply(let item, let reply):
                self.reply(item, reply)
            }
        }
        .onChange(of: items) { _, items in
            picked.removeAll { id in !items.contains { $0.id == id } }
        }
    }

    // MARK: List

    private var shown: [ClipboardItem] {
        items.filter { item in
            switch filter {
            case .all: true
            case .pinned: item.pinned
            case .kind(let kind): ClipboardText.kind(of: item.text) == kind
            case .group(let group): item.group == group
            }
        }
    }

    private var filters: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("全部", on: filter == .all, id: "clipboard-filter-all") { filter = .all }
                    chip("置顶", on: filter == .pinned, id: "clipboard-filter-pinned") { filter = .pinned }
                    ForEach(ClipboardStore.groups(in: items), id: \.self) { group in
                        chip(group, on: filter == .group(group), id: "clipboard-filter-group-\(group)") { filter = .group(group) }
                    }
                    chip("链接", on: filter == .kind(.link), id: "clipboard-filter-link") { filter = .kind(.link) }
                    chip("数字", on: filter == .kind(.number), id: "clipboard-filter-number") { filter = .kind(.number) }
                    chip("邮箱", on: filter == .kind(.email), id: "clipboard-filter-email") { filter = .kind(.email) }
                }
            }
            if selecting {
                chip("上屏 \(picked.count)", on: true, id: "clipboard-select-insert") {
                    let texts = picked.compactMap { id in items.first { $0.id == id }?.text }
                    if !texts.isEmpty { actions.insert(texts.joined(separator: "\n")) }
                    picked = []
                    selecting = false
                }
                .disabled(picked.isEmpty)
                .opacity(picked.isEmpty ? 0.5 : 1)
            }
            chip(selecting ? "取消" : "多选", on: false, id: "clipboard-select") {
                selecting.toggle()
                picked = []
            }
        }
        .frame(height: 28)
    }

    private var list: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 5) {
                if shown.isEmpty {
                    Text(items.isEmpty ? "还没有复制过内容。复制的内容会在键盘弹出时记到这里。" : "这一类里没有内容")
                        .font(.system(size: 13))
                        .foregroundStyle(colors.muted)
                        .multilineTextAlignment(.center)
                        .padding(.top, 24)
                }
                ForEach(shown) { item in row(item) }
            }
        }
    }

    private func row(_ item: ClipboardItem) -> some View {
        let order = picked.firstIndex(of: item.id)
        return HStack(spacing: 2) {
            Button {
                actions.feedback()
                if selecting {
                    if let order { picked.remove(at: order) } else { picked.append(item.id) }
                } else {
                    actions.insert(item.text)
                }
            } label: {
                HStack(spacing: 8) {
                    if selecting {
                        Text(order.map { String($0 + 1) } ?? "")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(colors.key)
                            .frame(width: 18, height: 18)
                            .background(order == nil ? Color.clear : colors.text, in: Circle())
                            .overlay(Circle().stroke(colors.muted, lineWidth: order == nil ? 1 : 0))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        if let name = item.name {
                            Text(name).font(.system(size: 11, weight: .semibold)).foregroundStyle(colors.muted).lineLimit(1)
                        }
                        Text(item.text.trimmingCharacters(in: .whitespacesAndNewlines))
                            .font(.system(size: 14))
                            .foregroundStyle(colors.text)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 10)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("clipboard-item")
            if !selecting {
                ForEach(ClipboardText.numbers(in: item.text).prefix(2), id: \.self) { number in
                    Button {
                        actions.feedback()
                        actions.insert(number.filter { $0.isNumber || $0 == "+" })
                    } label: {
                        Text(number)
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(colors.text)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .frame(height: 24)
                            .background(colors.chipActive, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("clipboard-number")
                }
                iconButton(item.pinned ? "pin.fill" : "pin", ink: item.pinned ? colors.text : colors.muted, label: item.pinned ? "取消置顶" : "置顶") {
                    actions.pin(item)
                }
                iconButton("ellipsis", ink: colors.muted, label: "更多", id: "clipboard-more") { page = .menu(item) }
            }
        }
        .frame(minHeight: 34)
        .background(colors.key, in: RoundedRectangle(cornerRadius: HexTheme.controlRadius, style: .continuous))
    }

    // MARK: An item's menu

    private func header(_ title: String, back: Page = .list, @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 6) {
            chip("‹ 返回", on: false, id: "clipboard-back") {
                page = back
                failed = false
            }
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(colors.muted)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .frame(height: 28)
    }

    private func menu(_ item: ClipboardItem) -> some View {
        let text = item.text
        let preview = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return Group {
            header(preview)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 8) {
                    menuRow {
                        chip("拆词", on: true, id: "clipboard-split") {
                            pieces = []
                            splitBy = .words
                            page = .split(item)
                        }
                        chip("编辑", on: false, id: "clipboard-edit") { actions.edit(item) }
                        chip(item.pinned ? "取消置顶" : "置顶", on: false, id: "clipboard-pin") {
                            actions.pin(item)
                            page = .list
                        }
                        chip("删除", on: false, id: "clipboard-remove") {
                            actions.remove(item)
                            page = .list
                        }
                    }
                    menuRow {
                        variantChip("去首尾空格", .trimmed, text)
                        variantChip("并成一行", .oneLine, text)
                        variantChip("大写", .upper, text)
                        variantChip("小写", .lower, text)
                        variantChip("只要数字", .digits, text)
                    }
                    menuRow {
                        ForEach(ClipboardRework.allCases, id: \.self) { rework in
                            chip(working == rework ? "\(rework.title)中…" : rework.title, on: false, id: "clipboard-ai-\(rework.rawValue)") {
                                guard working == nil, let run = actions.rework else { return }
                                working = rework
                                failed = false
                                Task {
                                    let reply = await run(text, rework)
                                    working = nil
                                    guard case .menu(let open) = page, open.id == item.id else { return }
                                    if let reply { page = .reply(item, reply) } else { failed = true }
                                }
                            }
                            .opacity(actions.rework == nil ? 0.4 : 1)
                        }
                        if actions.rework == nil {
                            Text("先在 Hex 里配置大模型").font(.system(size: 11)).foregroundStyle(colors.muted)
                        } else if failed {
                            Text("大模型失败").font(.system(size: 11)).foregroundStyle(.red)
                        }
                    }
                }
            }
        }
    }

    private func menuRow(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) { content() }
        }
    }

    @ViewBuilder
    private func variantChip(_ title: String, _ variant: ClipboardText.Variant, _ text: String) -> some View {
        let result = ClipboardText.variant(variant, of: text)
        if !result.isEmpty, result != text {
            chip(title, on: false, id: "clipboard-variant-\(variant.rawValue)") {
                actions.insert(result)
                page = .list
            }
        }
    }

    private func reply(_ item: ClipboardItem, _ reply: String) -> some View {
        Group {
            header("大模型结果", back: .menu(item)) {
                chip("上屏", on: true, id: "clipboard-reply-insert") {
                    actions.insert(reply)
                    page = .list
                }
            }
            ScrollView(.vertical, showsIndicators: false) {
                Text(reply)
                    .font(.system(size: 14))
                    .foregroundStyle(colors.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(colors.key, in: RoundedRectangle(cornerRadius: HexTheme.controlRadius, style: .continuous))
            }
        }
    }

    // MARK: Split into pieces

    private func split(_ item: ClipboardItem) -> some View {
        let all = ClipboardText.split(item.text, by: splitBy)
        return Group {
            header("点选要上屏的部分", back: .menu(item)) {
                ForEach(ClipboardText.Split.allCases, id: \.self) { way in
                    chip(way == .words ? "词" : way == .sentences ? "句" : "行", on: splitBy == way, id: "clipboard-split-\(way.rawValue)") {
                        splitBy = way
                        pieces = []
                    }
                }
                chip(pieces.count == all.count ? "不选" : "全选", on: false, id: "clipboard-split-all") {
                    pieces = pieces.count == all.count ? [] : Set(all.indices)
                }
                chip("上屏 \(pieces.count)", on: true, id: "clipboard-split-insert") {
                    actions.insert(ClipboardText.join(pieces.sorted().map { all[$0] }, by: splitBy))
                    pieces = []
                    page = .list
                }
                .disabled(pieces.isEmpty)
                .opacity(pieces.isEmpty ? 0.5 : 1)
            }
            ScrollView(.vertical, showsIndicators: false) {
                PieceFlow(spacing: 5) {
                    ForEach(Array(all.enumerated()), id: \.offset) { index, piece in
                        Button {
                            actions.feedback()
                            if pieces.contains(index) { pieces.remove(index) } else { pieces.insert(index) }
                        } label: {
                            Text(piece)
                                .font(.system(size: 15))
                                .foregroundStyle(pieces.contains(index) ? colors.key : colors.text)
                                .lineLimit(splitBy == .words ? 1 : 3)
                                .padding(.horizontal, 8)
                                .frame(minHeight: 30)
                                .background(
                                    pieces.contains(index) ? colors.text : colors.key,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("clipboard-piece-\(index)")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Pieces

    private func chip(_ title: String, on: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button {
            actions.feedback()
            action()
        } label: {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(colors.text)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(on ? colors.chipActive : colors.chip, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private func iconButton(_ symbol: String, ink: Color, label: String, id: String = "", action: @escaping () -> Void) -> some View {
        Button {
            actions.feedback()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(ink)
                .frame(width: 32, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// Pieces left to right, wrapping to the next line.
private struct PieceFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        return CGSize(width: width, height: place(subviews, in: width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = place(subviews, in: bounds.width)
        for (subview, frame) in zip(subviews, placed.frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(width: frame.width, height: frame.height)
            )
        }
    }

    private func place(_ subviews: Subviews, in width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var line: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            size.width = min(size.width, width)
            if x > 0, x + size.width > width {
                x = 0
                y += line + spacing
                line = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
        }
        return (frames, y + line)
    }
}
