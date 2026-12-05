import SwiftUI

/// The Chinese nine-key keyboard: pinyin on a phone's 2–9 keys. The row above the keys is
/// the bar's (the mark, dictation, the clipboard) until something is typed; then it is the
/// candidates', as on any Chinese keyboard.
struct NineKeyView: View {
    @ObservedObject var model: NineKeyModel
    var isDark: Bool
    var punctuation: [String]
    var returnTitle: String
    /// Send, search, go: the return key is blue, as on the bar.
    var returnIsAction = false
    /// Holding return where it sends: the other of send and new line. False where there is none.
    var onReturnHeld: (() -> Bool)?
    @State private var returnHeld = false
    var onFeedback: () -> Void
    var onReturn: () -> Void
    var onEnglish: () -> Void
    /// The other set of Chinese keys: nine keys, or 26 letters.
    var onKeysToggle: () -> Void = {}
    /// The delete key swiped up clears the field, and for a few seconds after undoes that.
    var offersUndoClear = false
    var onClearAll: () -> Void = {}
    var onUndoClear: () -> Void = {}
    var onDeletePressBegan: () -> Void = {}

    /// The keys, under the row the bar and the candidates share.
    static let keysHeight: CGFloat = 230
    static let rowHeight: CGFloat = 46
    /// The bottom row's keys either side of space.
    private static let smallKey: CGFloat = 46
    private static let stripHeight: CGFloat = 46
    private static let gap: CGFloat = 6
    private static let letters = ["分词", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ"]
    private static let moreMarks = ["…", "～", "；", "“", "”", "（", "）", "《", "》", "—", "·", "¥", "%", "#", "&", "*", "+", "-", "=", "/"]

    private var text: Color { isDark ? .white : Color(red: 0.08, green: 0.09, blue: 0.11) }
    private var muted: Color { text.opacity(0.55) }
    private var key: Color { isDark ? Color.white.opacity(0.16) : .white }
    private var functionKey: Color { isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.10) }

    var body: some View {
        VStack(spacing: 0) {
            // Always its height, so the keys never move: empty (and let through to the bar's
            // row under it) until something is being typed.
            if model.isComposing { strip } else { Color.clear.frame(height: Self.stripHeight).allowsHitTesting(false) }
            if model.keys == .letters { letterKeys } else {
            HStack(spacing: Self.gap) {
                side
                VStack(spacing: Self.gap) {
                    ForEach(0..<3, id: \.self) { row in
                        HStack(spacing: Self.gap) {
                            ForEach(0..<3, id: \.self) { column in pad(row * 3 + column) }
                        }
                    }
                    HStack(spacing: Self.gap) {
                        functionButton(model.showsNumbers ? "拼" : "123", label: model.showsNumbers ? "拼音" : "数字", id: "ninekey-numbers") {
                            model.showsNumbers.toggle()
                        }
                        .frame(width: Self.smallKey)
                        functionButton("全拼", label: "全拼键盘", id: "ninekey-letters") { onKeysToggle() }
                            .frame(width: Self.smallKey)
                        KeyDown {
                            onFeedback()
                            if model.isComposing { model.pickFirst() } else { model.enter(model.showsNumbers ? "0" : " ") }
                        } label: {
                            keyFace(model.showsNumbers && !model.isComposing ? "0" : (model.isComposing ? "选定" : "空格"), fill: key, size: 15)
                        }
                        .accessibilityLabel(model.isComposing ? "选定" : "空格")
                        .accessibilityIdentifier("ninekey-space")
                        functionButton("英", label: "英文键盘", id: "ninekey-english") { onEnglish() }
                            .frame(width: Self.smallKey)
                    }
                }
                // Delete and the comma are a row each, return the two rows under them.
                GeometryReader { column in
                let row = max(0, (column.size.height - 3 * Self.gap) / 4)
                VStack(spacing: Self.gap) {
                    NineKeyDelete(
                        ink: text,
                        fill: functionKey,
                        // What is being typed goes first; the field is cleared only once it is empty.
                        offersUndo: offersUndoClear && !model.isComposing,
                        onPressBegan: onDeletePressBegan,
                    onDelete: { onFeedback(); model.delete() },
                        onClearAll: { onFeedback(); if model.isComposing { model.clear() } else { onClearAll() } },
                        onUndo: { onFeedback(); onUndoClear() }
                    )
                    .frame(height: row)
                    .accessibilityIdentifier("ninekey-delete")
                    functionButton(model.isComposing ? "重输" : "，", label: model.isComposing ? "重输" : "逗号", id: "ninekey-comma") {
                        if model.isComposing { model.clear() } else { model.enter("，") }
                    }
                    .frame(height: row)
                    Button {
                        // The lift after a long press isn't a second return.
                        if returnHeld { returnHeld = false; return }
                        onFeedback()
                        if model.isComposing { model.enterLetters() } else { onReturn() }
                    } label: {
                        keyFace(model.isComposing ? "确认" : returnTitle, fill: returnIsAction && !model.isComposing ? Color.blue : functionKey, size: 15,
                                ink: returnIsAction && !model.isComposing ? .white : nil)
                    }
                    .buttonStyle(NineKeyPress())
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                        guard !model.isComposing, let onReturnHeld, onReturnHeld() else { return }
                        returnHeld = true
                        onFeedback()
                    })
                    .frame(maxHeight: .infinity)
                    .accessibilityLabel(model.isComposing ? "确认" : returnTitle)
                    .accessibilityIdentifier("ninekey-return")
                }
                }
                .frame(width: 62)
            }
            .padding(.horizontal, Self.gap)
            .padding(.bottom, 4)
            }
        }
        .frame(height: Self.keysHeight + (model.isComposing ? Self.rowHeight : 0))
    }

    // MARK: 26 letters

    private static let letterRows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]

    /// Whole pinyin on 26 letters: the same row above, the same delete, return and switches.
    private var letterKeys: some View {
        VStack(spacing: Self.gap) {
            HStack(spacing: 5) {
                if model.showsNumbers {
                    ForEach(Array("1234567890"), id: \.self) { digit in letterKey(String(digit)) { model.enter(String(digit)) } }
                } else {
                    ForEach(Array(Self.letterRows[0]), id: \.self) { letter in letterKey(letter) }
                }
            }
            HStack(spacing: 5) {
                if model.showsNumbers {
                    ForEach(["-", "/", "：", "；", "（", "）", "¥", "@", "“", "”"], id: \.self) { mark in letterKey(mark) { model.enter(mark) } }
                } else {
                    ForEach(Array(Self.letterRows[1]), id: \.self) { letter in letterKey(letter) }
                }
            }
            .padding(.horizontal, model.showsNumbers ? 0 : 16)
            HStack(spacing: 5) {
                functionButton("分词", label: "分词", id: "ninekey-separator") { if model.isComposing { model.type(Character("'")) } }
                    .frame(width: 44)
                if model.showsNumbers {
                    ForEach(["。", "，", "、", "？", "！", "…", "～"], id: \.self) { mark in letterKey(mark) { model.enter(mark) } }
                } else {
                    ForEach(Array(Self.letterRows[2]), id: \.self) { letter in letterKey(letter) }
                }
                NineKeyDelete(
                    ink: text,
                    fill: functionKey,
                    offersUndo: offersUndoClear && !model.isComposing,
                    onPressBegan: onDeletePressBegan,
                    onDelete: { onFeedback(); model.delete() },
                    onClearAll: { onFeedback(); if model.isComposing { model.clear() } else { onClearAll() } },
                    onUndo: { onFeedback(); onUndoClear() }
                )
                .frame(width: 44)
                .accessibilityIdentifier("ninekey-delete")
            }
            HStack(spacing: 5) {
                functionButton(model.showsNumbers ? "拼" : "123", label: model.showsNumbers ? "拼音" : "数字", id: "ninekey-numbers") {
                    model.showsNumbers.toggle()
                }
                .frame(width: 44)
                functionButton("九宫", label: "九宫格键盘", id: "ninekey-nine") { onKeysToggle() }
                    .frame(width: 44)
                functionButton(model.isComposing ? "重输" : "，", label: model.isComposing ? "重输" : "逗号", id: "ninekey-comma") {
                    if model.isComposing { model.clear() } else { model.enter("，") }
                }
                .frame(width: 40)
                KeyDown {
                    onFeedback()
                    if model.isComposing { model.pickFirst() } else { model.enter(" ") }
                } label: {
                    keyFace(model.isComposing ? "选定" : "空格", fill: key, size: 15)
                }
                .accessibilityLabel(model.isComposing ? "选定" : "空格")
                .accessibilityIdentifier("ninekey-space")
                functionButton("。", label: "句号", id: "ninekey-period") { model.enter("。") }
                    .frame(width: 40)
                functionButton("英", label: "英文键盘", id: "ninekey-english") { onEnglish() }
                    .frame(width: 44)
                Button {
                    if returnHeld { returnHeld = false; return }
                    onFeedback()
                    if model.isComposing { model.enterLetters() } else { onReturn() }
                } label: {
                    keyFace(model.isComposing ? "确认" : returnTitle, fill: returnIsAction && !model.isComposing ? Color.blue : functionKey, size: 15,
                            ink: returnIsAction && !model.isComposing ? .white : nil)
                }
                .buttonStyle(NineKeyPress())
                .simultaneousGesture(LongPressGesture(minimumDuration: 0.45).onEnded { _ in
                    guard !model.isComposing, let onReturnHeld, onReturnHeld() else { return }
                    returnHeld = true
                    onFeedback()
                })
                .frame(width: 62)
                .accessibilityLabel(model.isComposing ? "确认" : returnTitle)
                .accessibilityIdentifier("ninekey-return")
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
    }

    private func letterKey(_ title: String, action: (() -> Void)? = nil) -> some View {
        KeyDown {
            onFeedback()
            action?()
        } label: {
            keyFace(title, fill: key, size: 20)
                .shadow(color: .black.opacity(isDark ? 0 : 0.18), radius: 0, y: 1)
        }
        .accessibilityLabel(title)
        .accessibilityIdentifier("ninekey-\(title)")
    }

    private func letterKey(_ letter: Character) -> some View {
        letterKey(String(letter)) { model.type(letter) }
    }

    // MARK: Candidates

    private var strip: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(model.composition)
                .font(.system(size: 11))
                .foregroundStyle(muted)
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.leading, 12)
                .frame(height: 13)
                .accessibilityIdentifier("ninekey-composition")
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        Color.clear.frame(width: 4, height: 1).id("start")
                        // The two likeliest characters, then the English the keys spell, then the rest.
                        ForEach(Array(model.candidates.prefix(2).enumerated()), id: \.offset) { index, candidate in
                            candidateButton(candidate.text, first: index == 0, id: "ninekey-candidate-\(index)") { model.pick(candidate) }
                        }
                        ForEach(model.english, id: \.self) { word in
                            candidateButton(word, first: false, id: "ninekey-english-\(word)") { model.pickEnglish(word) }
                        }
                        ForEach(Array(model.candidates.dropFirst(2).enumerated()), id: \.offset) { index, candidate in
                            candidateButton(candidate.text, first: false, id: "ninekey-candidate-\(index + 2)") { model.pick(candidate) }
                        }
                    }
                }
                .onChange(of: model.candidates) { proxy.scrollTo("start", anchor: .leading) }
                .onChange(of: model.english) { proxy.scrollTo("start", anchor: .leading) }
            }
            .frame(height: Self.rowHeight - 13)
        }
        .frame(height: Self.rowHeight)
    }

    private func candidateButton(_ title: String, first: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button {
            onFeedback()
            action()
        } label: {
            Text(title)
                .font(.system(size: 19, weight: first ? .semibold : .regular))
                .foregroundStyle(text)
                .padding(.horizontal, 11)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    // MARK: Keys

    /// The left column: what the next syllable can read as while typing, punctuation otherwise.
    private var side: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                if model.isComposing, !model.readings.isEmpty {
                    ForEach(model.readings, id: \.self) { reading in
                        sideButton(reading, chosen: false) { model.pin(reading) }
                    }
                } else {
                    ForEach(punctuation + Self.moreMarks.filter { !punctuation.contains($0) }, id: \.self) { mark in
                        sideButton(mark, chosen: false) { model.enter(mark) }
                    }
                }
            }
        }
        .frame(width: 54)
        .background(functionKey, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func sideButton(_ title: String, chosen: Bool, action: @escaping () -> Void) -> some View {
        Button {
            onFeedback()
            action()
        } label: {
            Text(title)
                .font(.system(size: 16, weight: chosen ? .semibold : .regular))
                .foregroundStyle(chosen ? HexTheme.warmMic : text)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pad(_ index: Int) -> some View {
        let digit = index + 1
        return KeyDown {
            onFeedback()
            if model.showsNumbers { model.enter(String(digit)) } else { model.type(UInt8(digit)) }
        } label: {
            if model.showsNumbers {
                keyFace(String(digit), fill: key, size: 22)
            } else {
                VStack(spacing: 1) {
                    Text(String(digit)).font(.system(size: 10)).foregroundStyle(muted)
                    Text(Self.letters[index]).font(.system(size: 17, weight: .medium)).foregroundStyle(text)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(key, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .shadow(color: .black.opacity(isDark ? 0 : 0.18), radius: 0, y: 1)
            }
        }
        .accessibilityLabel(model.showsNumbers ? String(digit) : "\(digit) \(Self.letters[index])")
        .accessibilityIdentifier("ninekey-\(digit)")
    }

    private func functionButton(
        _ title: String? = nil, symbol: String? = nil, label: String, id: String = "", action: @escaping () -> Void
    ) -> some View {
        KeyDown {
            onFeedback()
            action()
        } label: {
            if let symbol { keyFace(symbol: symbol, fill: functionKey) } else { keyFace(title ?? "", fill: functionKey, size: 15) }
        }
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func keyFace(_ title: String, fill: Color, size: CGFloat, ink: Color? = nil) -> some View {
        Text(title)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(ink ?? text)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func keyFace(symbol: String, fill: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(text)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// A key that types when the finger lands, as a keyboard's keys do, and takes its press while
/// other keys are still held: a SwiftUI button waits for the lift and drops a second thumb.
private struct KeyDown<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        label()
            .opacity(pressed ? 0.55 : 1)
            .overlay(KeyDownTouch(pressed: $pressed, action: action))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

private struct KeyDownTouch: UIViewRepresentable {
    @Binding var pressed: Bool
    let action: () -> Void

    func makeUIView(context: Context) -> Pad { Pad() }

    func updateUIView(_ view: Pad, context: Context) {
        view.onDown = action
        view.onPress = { pressed = $0 }
    }

    final class Pad: UIView {
        var onDown: () -> Void = {}
        var onPress: (Bool) -> Void = { _ in }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            onPress(true)
            onDown()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { onPress(false) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { onPress(false) }
    }
}

private struct NineKeyPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// The nine-key keyboard's delete, as the bar's: held, it repeats; swiped up and let go, it
/// clears (the key turns red while that is armed, and sliding back down disarms it); for a
/// few seconds after a clear a tap puts the text back.
private struct NineKeyDelete: View {
    private static let clearDistance: CGFloat = 36

    var ink: Color
    var fill: Color
    var offersUndo: Bool
    var onPressBegan: () -> Void = {}
    var onDelete: () -> Void
    var onClearAll: () -> Void
    var onUndo: () -> Void
    @State private var isPressing = false
    @State private var clearArmed = false
    @State private var undoing = false
    @State private var repeatTask: Task<Void, Never>?

    var body: some View {
        Image(systemName: clearArmed ? "trash" : (offersUndo ? "arrow.uturn.backward" : "delete.left"))
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(clearArmed ? Color.white : ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(clearArmed ? Color.red : fill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .opacity(isPressing && !clearArmed ? 0.55 : 1)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !isPressing {
                        isPressing = true
                        undoing = offersUndo
                        guard !undoing else { return }
                        onPressBegan()
                        onDelete()
                        repeatTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(360))
                            while !Task.isCancelled {
                                onDelete()
                                try? await Task.sleep(for: .milliseconds(75))
                            }
                        }
                    }
                    guard !undoing else { return }
                    let armed = -value.translation.height >= Self.clearDistance
                    guard armed != clearArmed else { return }
                    clearArmed = armed
                    // Armed: nothing more goes a character at a time.
                    if armed {
                        repeatTask?.cancel()
                        repeatTask = nil
                    }
                }
                .onEnded { _ in
                    isPressing = false
                    repeatTask?.cancel()
                    repeatTask = nil
                    if undoing { onUndo() } else if clearArmed { onClearAll() }
                    clearArmed = false
                    undoing = false
                })
            .onDisappear { repeatTask?.cancel() }
            .accessibilityLabel(offersUndo ? "撤销清空" : "删除")
            .accessibilityAction(named: "清空") { onClearAll() }
    }
}
