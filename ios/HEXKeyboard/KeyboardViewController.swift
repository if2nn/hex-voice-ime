import Combine
import os
import SwiftUI
import UIKit

@MainActor
final class KeyboardViewController: UIInputViewController {
    private let bridge = KeyboardBridge()
    private let viewModel = KeyboardViewModel()
    private let localDictation = KeyboardLocalDictation()
    private var pollTimer: Timer?
    private var coldStartJobID = UUID().uuidString
    private var lastURLRefreshBucket: Int = 0
    private var lastFullAccessReport: KeyboardFullAccessReport?
    /// When this keyboard process started (its first load): its Full Access reports' generation.
    private static let processLaunchedAt = Date().timeIntervalSince1970
    private var surface: UIView?
    private var fullKeyboard: FullKeyboardView?
    /// The dictation bar's emoji panel, at the full keyboard's height while it's open, and
    /// the index it reads (kept while the keyboard runs, as the full keyboard's).
    private var barEmojiPanel: EmojiPanelView?
    private var barEmojiLibrary: EmojiLibrary?
    private var nineKey: NineKeyHost?
    private var nineKeyModel: NineKeyModel?
    private var switchKeys: [UIButton] = []
    private var heightConstraint: NSLayoutConstraint?
    /// The dictation bar's top edge, `barTopInset` below the keyboard's.
    private var barTopConstraint: NSLayoutConstraint?
    /// A thin material under the surface, mounted only when iOS kept an earlier Hex keyboard on
    /// screen in this field (`KeyboardsOnScreen`): then Apple's keys may be under this one, and
    /// through the material they have no shapes. Otherwise Hex allocates no blur view and sits
    /// clear on iOS's glass panel.
    private var backdrop: KeyboardBackdropView?
    private var didConfigureView = false
    /// Hex's keyboards on screen in this process, and this one's name among them.
    private static var onScreen = KeyboardsOnScreen() {
        didSet {
            guard onScreen != oldValue else { return }
            NotificationCenter.default.post(name: onScreenDidChange, object: nil)
        }
    }
    private static let onScreenDidChange = Notification.Name("anomaly.hex.mobile.keyboard.onScreenDidChange")
    private final class WeakInputView {
        weak var view: KeyboardInputView?
        init(_ view: KeyboardInputView) { self.view = view }
    }
    private static var inputViews: [Int: WeakInputView] = [:]
    private static var lastKeyboardID = 0
    private let keyboardID: Int = {
        KeyboardViewController.lastKeyboardID += 1
        return KeyboardViewController.lastKeyboardID
    }()
    private var pollInterval: TimeInterval = 0
    private var didWarmLexicon = false
    /// Learn how I type: what becomes of each dictation Hex inserts.
    private let dictationEdits = DictationEditTracker()
    private lazy var documentTarget = DocumentProxyTextTarget { [weak self] in self?.textDocumentProxy }
    /// Type as I speak: the live words in the field while recording.
    private lazy var liveTyping = KeyboardLiveTyping(target: documentTarget)
    /// Record typing logs: the process's logger while the experiment is on.
    private var typingLog: TypingLogger?
    /// The field the current typing log session is for.
    private var typingLogTraits: TypingLogTraits?
    /// Follows dictations for typing logs' outcomes, apart from Learn how I type's tracker.
    private let logDictationEdits = DictationEditTracker()
    private var pendingHostContext: DispatchWorkItem?
    /// Hides the translation note (`showTranslationNote`).
    private var translationNoteWork: DispatchWorkItem?
    /// How long the note that a dictation went in as spoken stays up.
    static let translationNoteDuration: TimeInterval = 8
    private var isShown = false
    private var isSyncingFromBridge = false
    /// Retired while a newer Hex keyboard sits over this one in the same field (`KeyboardsOnScreen`):
    /// keeps listening and restores its surface if the newer one goes away.
    private var isRetired = false
    /// This appearance hasn't yet checked Settings › Keyboard › Auto-start, which waits until
    /// its keys are up (and UIKit has named the field).
    private var autoStartPending = false
    private let switchGuess = KeyboardSwitchGuessStore()
    /// Notes when the field's app goes to the background, for `KeyboardSwitchGuess`; one per process.
    private static let hostLeaveObserver: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: .NSExtensionHostDidEnterBackground,
        object: nil,
        queue: .main
    ) { _ in
        KeyboardSwitchGuessStore().hostLeft(at: Date().timeIntervalSince1970)
    }
    /// The dictation bar's key haptic; the full keyboard has its own generator.
    private var clearTask: Task<Void, Never>?
    private var undoClearExpiry: Task<Void, Never>?
    /// What the last clear removed, while the delete key offers Undo.
    private var clearedText: String?
    private var keyDeleted = ""
    private var deletePressText: String?
    private var traitsTask: Task<Void, Never>?
    private lazy var barHaptics = UIImpactFeedbackGenerator(style: FullKeyboardView.keyTickStyle(hapticStrength))
    private var barCoreHaptics: CoreHapticsKeyTickDriver?
    /// Settings › Labs › Steadier key haptics as of the last bridge sync.
    private var usesCoreHapticsKeyTicks = false
    /// Settings › Keyboard › Strength as of the last bridge sync.
    private var hapticStrength = KeyHapticStrength.light {
        didSet {
            if hapticStrength != oldValue { barHaptics = UIImpactFeedbackGenerator(style: FullKeyboardView.keyTickStyle(hapticStrength)) }
        }
    }
    /// The dictation bar's selection ticks, as the full keyboard's.
    private lazy var barSelectionHaptics = UISelectionFeedbackGenerator()
    /// The Hex key's last touch-down (wall clock), where a start's probe timeline begins.
    private var hexKeyPressedAt: TimeInterval?
    private var warmStartTimeline: WarmStartTimeline?
    /// What `scheduleLaunchWork` will still run once the keys are up.
    private var launchWork: [DispatchWorkItem] = []
    /// iOS warned this keyboard about memory: optional work stays off.
    private var memoryWarned = false
    /// The launch's optional work ran: Translation's languages may be listed from now on.
    private var mayRunOptionalWork = false

    /// Haptics need Full Access, and Settings › Keyboard › Haptics covers both keyboards.
    private var allowsKeyHaptics: Bool {
        hasFullAccess && hapticsSetting
    }

    /// Settings › Keyboard › Haptics as of the last bridge sync (on appearing and every poll),
    /// so a key press doesn't open the App Group's settings to ask.
    private var hapticsSetting = true

    /// UIKit's own input view, as a `KeyboardInputView` so the keys can click.
    override func loadView() {
        super.loadView()
        let system = inputView
        let input = KeyboardInputView(frame: system?.frame ?? .zero, inputViewStyle: system?.inputViewStyle ?? .keyboard)
        input.allowsSelfSizing = system?.allowsSelfSizing ?? false
        input.autoresizingMask = system?.autoresizingMask ?? []
        input.translatesAutoresizingMaskIntoConstraints = system?.translatesAutoresizingMaskIntoConstraints ?? true
        inputView = input
        if viewIfLoaded !== input { view = input }
        Self.inputViews[keyboardID] = WeakInputView(input)
    }

    deinit {
        // iOS frees a keyboard it never said disappeared without another word.
        let id = keyboardID
        Task { @MainActor in
            KeyboardViewController.onScreen.disappeared(id)
            KeyboardViewController.inputViews.removeValue(forKey: id)?.view?.unmountHexViews()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Hex dictates itself: UIKit turns the system's dictation key under the keyboard off.
        hasDictationKey = true
        reportFullAccess(force: true)
        // The nine-key keyboard is drawn for light or dark when it opens; redraw it when that changes.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: KeyboardViewController, _: UITraitCollection) in
            if let model = self.nineKeyModel { self.nineKey?.rootView = self.nineKeyView(model) }
        }
        // Before any typing log starts: the keyboard may update before Hex is opened.
        TypingLogSettings().turnOffOnce()
        KeyboardLocalDictation.allowHapticsWhileRecording()
        _ = Self.hostLeaveObserver
        configureView()
        syncFromBridge(animated: false)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.showsClipboard = false
        sizeBarForClipboard()
        takeClipboard()
        reportFullAccess(force: true)
        isRetired = false
        autoStartPending = true
        coldStartJobID = UUID().uuidString
        // The keyboard may come back for another field: settle on where the dictation was last seen.
        dictationEdits.finish(nil)
        mountSurface()
        fullKeyboard?.prepareForField()
        isShown = true
        Self.onScreen.appeared(keyboardID, in: currentDocument)
        updateBackdrop()
        beginTypingLogSession(trigger: "appear")
        syncFromBridge(animated: false)
        schedulePoll(force: true)
        followFieldTraits()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // iOS holds back touches near the screen's side edges in a keyboard's window while it
        // waits to see whether they start a system gesture: on an iPhone they reached the keys
        // about 80 ms late (Record typing logs), so q, a, p, l, shift and delete lagged and
        // could land after the next key. Apple's own keyboard has no such delay.
        view.window?.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }
        fullKeyboard?.keyboardDidAppear()
        fullKeyboard?.offerModelNotice()
        // Onboarding's practice tells Hex's keyboard on screen from another one, or iOS's
        // dictation, by these.
        bridge.recordKeyboardShown(at: Date().timeIntervalSince1970)
        scheduleLaunchWork()
    }

    /// The work a keyboard needs only once its keys are up waits for its first frame
    /// (`KeyboardLaunchWork`): the text checker and lexicon, then, while memory allows, Apple
    /// Speech's and Translation's languages and the capture page. Until that frame iOS shows
    /// an empty panel, and it goes back to the previous keyboard when a keyboard is slow to
    /// draw or ends while it starts.
    private func scheduleLaunchWork() {
        launchWork.forEach { $0.cancel() }
        let lexicon = DispatchWorkItem { [weak self] in
            guard let self, self.isShown else { return }
            self.warmFullKeyboardLexiconIfNeeded()
        }
        let optional = DispatchWorkItem { [weak self] in
            guard let self, self.isShown,
                  KeyboardLaunchWork.allowsOptionalWork(
                      headroom: os_proc_available_memory(),
                      memoryWarned: self.memoryWarned
                  ) else { return }
            self.mayRunOptionalWork = true
            self.listDictationLanguagesIfNeeded()
            self.listTranslationLanguagesIfNeeded()
            self.prepareLocalDictationIfNeeded()
        }
        // After the optional work's turn: opening the microphone is the heaviest thing the
        // keyboard does, and iOS gives up on a keyboard slow to draw.
        let autoStart = DispatchWorkItem { [weak self] in
            self?.autoStartDictationIfPending()
            // Settings › Dictation › Speech model in keyboard: last, and it loads off the main thread.
            // After a memory warning it loads nothing, and says so.
            if let self, self.isShown, self.hasFullAccess { KeyboardParakeet.shared.warmUp(memoryWarned: self.memoryWarned) }
        }
        launchWork = [lexicon, optional, autoStart]
        DispatchQueue.main.asyncAfter(deadline: .now() + KeyboardLaunchWork.afterFirstFrame, execute: lexicon)
        DispatchQueue.main.asyncAfter(deadline: .now() + KeyboardLaunchWork.optionalWorkDelay, execute: optional)
        DispatchQueue.main.asyncAfter(deadline: .now() + KeyboardLaunchWork.autoStartDelay, execute: autoStart)
    }

    /// Settings › Keyboard › Auto-start for this appearance: Always, or When switching if you
    /// seem to have switched back to Hex in this field (`KeyboardSwitchGuess`).
    private func wantsAutoStart() -> Bool {
        switch FullKeyboardSettings().dictationBarAutoStart {
        case .never: false
        case .always: true
        case .whenSwitching: switchGuess.guess.isSwitchBack(to: currentDocument)
        }
    }

    /// Starts dictating as Dictate's tap would, only on the dictation bar, idle, and where it
    /// dictates without leaving the field: a warm Hex session or in-keyboard dictation, never
    /// by opening Hex.
    private func autoStartDictationIfPending() {
        guard autoStartPending, isShown else { return }
        autoStartPending = false
        guard wantsAutoStart(), fullKeyboard == nil, barEmojiPanel == nil, nineKey == nil, viewModel.hasFullAccess,
              viewModel.stagePhase == .idle,
              !KeyboardFieldRouting.route(for: textDocumentProxy.keyboardType).field.isNumberPad
        else { return }
        switch viewModel.route {
        case .warm:
            startWarmDictation()
        case .inKeyboard:
            viewModel.onLocalDictateTap?()
        case .setUp, .needsModel, .opensHex:
            break
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        bridge.recordKeyboardHidden(at: Date().timeIntervalSince1970)
        switchGuess.keyboardHid(in: currentDocument, at: Date().timeIntervalSince1970)
        autoStartPending = false
        isRetired = false
        if dictationEdits.isTracking { dictationEdits.finish(editContext) }
        TypingJournal.sharedIfEnabled()?.flush()
        AdaptiveTouch.current?.save()
        isShown = false
        Self.onScreen.disappeared(keyboardID)
        launchWork.forEach { $0.cancel() }
        launchWork = []
        viewModel.dismissDictationBlock()
        fullKeyboard?.engine.commitHangulComposition()
        fullKeyboard?.tearDownKeyHaptics()
        barCoreHaptics?.tearDown()
        barCoreHaptics = nil
        closeBarEmojiPanel()
        // A dictation under way finishes without the keyboard, and the next one delivers it.
        liveTyping.keyboardWillHide()
        localDictation.keyboardWillHide()
        endTypingLogSession(reason: "disappear", settleDictation: editContext)
        pollTimer?.invalidate()
        pollTimer = nil
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard !isShown else { return }
        tearDownSurface()
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        memoryWarned = true
        fullKeyboard?.handleMemoryWarning()
        barCoreHaptics?.tearDown()
        barCoreHaptics = nil
        closeBarEmojiPanel()
        barEmojiLibrary = nil
        EmojiLibrary.evictCached()
        localDictation.handleMemoryWarning()
        typingLog?.flush()
        TypingJournal.sharedIfEnabled()?.flush()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if let fullKeyboard {
            applyHeight(fullKeyboard.preferredHeight)
        } else {
            applyBarInset()
        }
    }

    /// The dictation bar's own height, under `barTopInset`: 4 pt top padding, the 40 pt
    /// top row (44 pt tap areas around 26 pt pills), a 2 pt gap, the 44 pt stage well, an
    /// 8 pt gap, the 42 pt keys, and 6 pt bottom padding.
    private static let barHeight: CGFloat = 146

    /// On an iPad, iPadOS adds its shortcut bar (undo, redo, paste, and the app's own buttons)
    /// to a custom keyboard. Mostly it sits above the keyboard, but some apps draw it over the
    /// keyboard's top instead: in Notes on an iPad mini (iPadOS 26.6, TestFlight) its buttons
    /// reached about 40 pt down and covered the bar's top row and its language and style trays.
    /// The keyboard can't tell which an app does, so on an iPad the bar keeps that strip clear.
    /// A floating keyboard is iPhone-wide and has no shortcut bar; before the first layout
    /// (no width yet) the keyboard is taken to be docked, as it mostly is.
    private var barTopInset: CGFloat {
        let width = view.bounds.width
        return UIDevice.current.userInterfaceIdiom == .pad && (width == 0 || width >= 500) ? 44 : 0
    }

    /// Keeps the dictation bar's top inset, and with it the keyboard's height, right for the
    /// keyboard's width (it changes as an iPad keyboard floats or docks).
    private func applyBarInset() {
        guard fullKeyboard == nil, barEmojiPanel == nil, nineKey == nil, let barTopConstraint else { return }
        let inset = barTopInset
        if barTopConstraint.constant != inset { barTopConstraint.constant = inset }
        // The clipboard panel has a typing keyboard's height.
        applyHeight((viewModel.showsClipboard && viewModel.isTall ? NineKeyView.keysHeight + Self.nineKeyBarHeight : Self.barHeight) + inset)
    }

    /// The keyboard's height. Set once before the first layout (the surface's own height), then
    /// only when the surface asks for another (the emoji search's row), and never animated:
    /// iOS sizes the panel from it while it swaps keyboards.
    private func applyHeight(_ height: CGFloat) {
        guard let heightConstraint else {
            let constraint = view.heightAnchor.constraint(equalToConstant: height)
            constraint.priority = UILayoutPriority(999)
            constraint.isActive = true
            heightConstraint = constraint
            preferredContentSize.height = height
            return
        }
        guard heightConstraint.constant != height else { return }
        UIView.performWithoutAnimation {
            heightConstraint.constant = height
            preferredContentSize.height = height
        }
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        if isShown || isRetired { Self.onScreen.moved(keyboardID, to: currentDocument) }
        updateKeyboardTraits()
        // After the traits: the field's return key is the Chinese keyboard's too.
        if let nineKeyModel { nineKey?.rootView = nineKeyView(nineKeyModel) }
        followTypingLogField()
        fullKeyboard?.textDidChange()
        liveTyping.checkSent()
        observeDictationEdits(fromKeys: false)
        noteHostTextChange()
    }

    /// The cursor moved or a selection changed: a Hangul run that is no longer right before
    /// the cursor commits, as its text is already in the field.
    /// Safari moves between a page's fields without telling the keyboard (no text or selection
    /// change arrives), so the field's return key is read again while the keyboard is up.
    private func followFieldTraits() {
        guard traitsTask == nil else { return }
        traitsTask = Task { @MainActor [weak self] in
            var last: UIReturnKeyType?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled, let self else { return }
                guard self.isShown else { continue }
                let now = self.textDocumentProxy.returnKeyType
                // The face too, each time: a keyboard mounted before the field was read keeps a stale one.
                self.fullKeyboard?.refreshReturnKey()
                defer { last = now }
                guard let last, last != now else { continue }
                self.updateKeyboardTraits()
                self.fullKeyboard?.textDidChange()
                if let model = self.nineKeyModel { self.nineKey?.rootView = self.nineKeyView(model) }
            }
        }
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        fullKeyboard?.engine.commitHangulIfHostMoved()
    }

    // MARK: - Record typing logs

    /// Starts a session for the field the keyboard is in, while the experiment is on. A
    /// field that must not be logged gets a `skipped` line and nothing else.
    private func beginTypingLogSession(trigger: String) {
        guard let log = TypingLogger.sharedIfEnabled() else {
            typingLog = nil
            return
        }
        typingLog = log
        log.contextSource = { [weak self] in
            self?.typingLogContext ?? TypingLogContext(before: nil, after: nil, hasText: false)
        }
        let traits = TypingLogTraits(textDocumentProxy, document: TypingLogTraits.documentIdentifier(of: textDocumentProxy))
        typingLogTraits = traits
        log.beginSession(typingLogSessionInfo(trigger: trigger, traits: traits))
        attachTypingLog()
    }

    /// `settleDictation` is the text the last dictation's outcome is judged on (nil: where
    /// it was last seen, for a field the keyboard already left).
    private func endTypingLogSession(reason: String, settleDictation context: DictationEditTracker.Context?) {
        pendingHostContext?.cancel()
        pendingHostContext = nil
        guard let log = typingLog else { return }
        if logDictationEdits.isTracking { logDictationEdits.finish(context) }
        fullKeyboard?.typingLog = nil
        log.endSession(reason: reason)
        typingLogTraits = nil
    }

    private func attachTypingLog() {
        guard let fullKeyboard else { return }
        let log = typingLog?.isRecording == true ? typingLog : nil
        guard fullKeyboard.typingLog !== log || log != nil else { return }
        fullKeyboard.typingLog = log
        fullKeyboard.typingLogSessionBegan()
    }

    /// Turned on or off while the keyboard is shown.
    private func syncTypingLogEnabled() {
        let enabled = TypingLogSettings().isEnabled
        if enabled, typingLog == nil, isShown {
            beginTypingLogSession(trigger: "enabled")
        } else if !enabled, typingLog != nil {
            endTypingLogSession(reason: "disabled", settleDictation: nil)
            typingLog = nil
            _ = TypingLogger.sharedIfEnabled()
        }
    }

    /// Another field, or the same field with new traits: a new session (which may be skipped).
    private func followTypingLogField() {
        guard typingLog != nil, isShown else { return }
        let traits = TypingLogTraits(textDocumentProxy, document: TypingLogTraits.documentIdentifier(of: textDocumentProxy))
        if let current = typingLogTraits, !current.isOtherField(than: traits) {
            // The same field: keep its document once UIKit names it.
            if current.document == nil { typingLogTraits?.document = traits.document }
            return
        }
        endTypingLogSession(reason: "field_changed", settleDictation: nil)
        beginTypingLogSession(trigger: "field")
    }

    /// The host changed the text or moved the cursor. Hosts call this in bursts (and some
    /// after Hex's own edits), so the context is written once things settle, at once when
    /// the field was emptied.
    private func noteHostTextChange() {
        guard let log = typingLog, log.isRecording else { return }
        pendingHostContext?.cancel()
        guard textDocumentProxy.hasText else {
            pendingHostContext = nil
            log.context("text_did_change")
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingHostContext = nil
                self?.typingLog?.context("text_did_change")
            }
        }
        pendingHostContext = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private var typingLogContext: TypingLogContext {
        TypingLogContext(
            before: textDocumentProxy.documentContextBeforeInput,
            after: textDocumentProxy.documentContextAfterInput,
            hasText: textDocumentProxy.hasText
        )
    }

    private func typingLogSessionInfo(trigger: String, traits: TypingLogTraits) -> TypingLogSessionInfo {
        let bundle = Bundle.main.infoDictionary
        let orientation = fullKeyboard?.orientation ?? FullKeyboardView.orientation(for: traitCollection)
        let dark = textDocumentProxy.keyboardAppearance == .dark || traitCollection.userInterfaceStyle == .dark
        return TypingLogSessionInfo(
            trigger: trigger,
            surface: fullKeyboard == nil ? "bar" : "full",
            traits: traits,
            bounds: view.bounds.size,
            safeArea: view.safeAreaInsets,
            orientation: orientation == .landscape ? "landscape" : "portrait",
            appearance: dark ? "dark" : "light",
            device: TypingLogSessionInfo.deviceModel,
            system: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)",
            version: bundle?["CFBundleShortVersionString"] as? String ?? "",
            build: bundle?["CFBundleVersion"] as? String ?? "",
            locale: Locale.current.identifier,
            languages: Array(Locale.preferredLanguages.prefix(4)),
            keyboardLanguage: primaryLanguage,
            inputMode: textDocumentProxy.documentInputMode?.primaryLanguage,
            fullAccess: hasFullAccess,
            settings: [
                TypingLogField("autocorrect", .bool(FullKeyboardSettings().autocorrect)),
                TypingLogField("spatialAutocorrect", .bool(FullKeyboardSettings().spatialAutocorrect)),
                TypingLogField("swipeTyping", .bool(FullKeyboardSettings().swipeTyping)),
                TypingLogField("emoji", .bool(FullKeyboardSettings().emojiKey)),
                TypingLogField("emojiSuggestions", .bool(FullKeyboardSettings().emojiSuggestions)),
                TypingLogField("key_popups", .bool(FullKeyboardSettings().keyPopups)),
                TypingLogField("haptics", .bool(FullKeyboardSettings().haptics)),
                TypingLogField("learnHowIType", .bool(TypingJournalSettings().isEnabled)),
                TypingLogField("cleanupTagger", .bool(CleanupTaggerSettings().isEnabled)),
                TypingLogField("hexKeyPlacement", .string(HexKeyPlacement.current.rawValue)),
                TypingLogField("keyboardLayout", .string(fullKeyboard?.engine.language.rawValue ?? "")),
                TypingLogField("dictationLanguage", .string(LanguageSettings().dictationLanguage ?? "automatic")),
                TypingLogField("style", .string(bridge.style.rawValue)),
            ]
        )
    }

    // MARK: - Learn how I type

    /// Dictations are followed only while Learn how I type is on, in text and web search
    /// fields that allow autocorrect.
    private var learnsFromDictation: Bool {
        guard TypingJournalSettings().isEnabled,
              case .keys(let kind, _) = KeyboardFieldRouting.route(for: textDocumentProxy.keyboardType)
        else { return false }
        return TypingJournal.allows(field: kind, target: documentTarget)
    }

    private var editContext: DictationEditTracker.Context {
        DictationEditTracker.Context(
            before: textDocumentProxy.documentContextBeforeInput,
            after: textDocumentProxy.documentContextAfterInput,
            hasText: textDocumentProxy.hasText
        )
    }

    private func observeDictationEdits(fromKeys: Bool) {
        guard dictationEdits.isTracking || logDictationEdits.isTracking else { return }
        let context = editContext
        if logDictationEdits.isTracking { logDictationEdits.observe(context, fromKeys: fromKeys) }
        if dictationEdits.isTracking { dictationEdits.observe(context, fromKeys: fromKeys) }
    }

    /// Type as I speak's words went out with the app's Send: a dictation kept as typed (the host
    /// emptying the field, as `DictationEditTracker` reads a send), out of Undo's reach, and
    /// the capture goes on as a fresh dictation.
    private func liveWordsSent(_ sent: KeyboardLiveTyping.Sent?) {
        guard let sent else { return localDictation.releaseSend(sent: false) }
        if learnsFromDictation {
            let before = sent.before ?? ""
            dictationEdits.willInsert(heard: sent.heard, inserted: sent.typed, context: .init(before: before, after: "", hasText: !before.isEmpty))
            dictationEdits.observe(.init(before: before + sent.typed, after: "", hasText: true), fromKeys: true)
            dictationEdits.observe(.init(before: "", after: "", hasText: false), fromKeys: false)
        }
        if !sent.typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bridge.recordSuccessfulDictation()
        }
        fullKeyboard?.hideUndo()
        localDictation.releaseSend(sent: true)
    }

    /// A return key labelled Send ends the dictation's edit window: what is there is sent.
    private func returnKeyWillInsert() {
        guard textDocumentProxy.returnKeyType == .send else { return }
        if logDictationEdits.isTracking { logDictationEdits.finish(editContext) }
        guard dictationEdits.isTracking else { return }
        dictationEdits.finish(editContext)
    }


    private func warmFullKeyboardLexiconIfNeeded() {
        guard let fullKeyboard else { return }
        fullKeyboard.warmUpTextCheckerAsync()
        guard !didWarmLexicon else { return }
        didWarmLexicon = true
        // UIKit calls back on its lexicon-request queue. A main-actor closure here trips
        // Swift's runtime isolation check (EXC_BREAKPOINT, TestFlight build 3), so the
        // callback is nonisolated and hops to the main actor itself.
        requestSupplementaryLexicon { @Sendable [weak self] lexicon in
            Task { @MainActor in
                self?.fullKeyboard?.loadLexicon(lexicon)
            }
        }
    }

    /// The backdrop shows only over an earlier Hex keyboard iOS never took off screen; a keyboard
    /// superseded under a newer one in the same field retires its views and poll timer, and wakes
    /// back up if the newer one disappears while iOS still keeps this one on screen.
    @objc private func updateBackdrop() {
        if isShown, Self.onScreen.isSuperseded(keyboardID) {
            retireSupersededKeyboard()
            return
        }
        if isRetired, !Self.onScreen.isSuperseded(keyboardID) {
            restoreRetiredKeyboard()
        }
        guard isShown else { return }
        if Self.onScreen.isOverAnother(keyboardID) {
            if backdrop == nil {
                let created = KeyboardBackdropView()
                created.translatesAutoresizingMaskIntoConstraints = false
                (view as? KeyboardInputView)?.noteHexSubview(created)
                view.insertSubview(created, at: 0)
                NSLayoutConstraint.activate([
                    created.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                    created.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                    created.topAnchor.constraint(equalTo: view.topAnchor),
                    created.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                ])
                backdrop = created
            }
        } else if let backdrop {
            backdrop.removeFromSuperview()
            self.backdrop = nil
        }
    }

    private func tearDownSurface() {
        closeBarEmojiPanel()
        closeNineKey()
        switchKeys.forEach { $0.removeFromSuperview() }
        switchKeys = []
        barEmojiLibrary = nil
        children.forEach { child in
            child.willMove(toParent: nil)
            child.viewIfLoaded?.removeFromSuperview()
            child.removeFromParent()
        }
        surface?.removeFromSuperview()
        surface = nil
        fullKeyboard = nil
        barTopConstraint = nil
        didWarmLexicon = false
        backdrop?.removeFromSuperview()
        backdrop = nil
        (viewIfLoaded as? KeyboardInputView)?.unmountHexViews()
    }

    private func retireSupersededKeyboard() {
        autoStartPending = false
        if dictationEdits.isTracking { dictationEdits.finish(nil) }
        TypingJournal.sharedIfEnabled()?.flush()
        AdaptiveTouch.current?.save()
        fullKeyboard?.engine.commitHangulComposition()
        fullKeyboard?.tearDownKeyHaptics()
        barCoreHaptics?.tearDown()
        barCoreHaptics = nil
        isShown = false
        isRetired = true
        launchWork.forEach { $0.cancel() }
        launchWork = []
        liveTyping.keyboardWillHide()
        localDictation.keyboardWillHide()
        endTypingLogSession(reason: "superseded", settleDictation: nil)
        pollTimer?.invalidate()
        pollTimer = nil
        tearDownSurface()
    }

    private func restoreRetiredKeyboard() {
        isRetired = false
        autoStartPending = false
        mountSurface()
        fullKeyboard?.prepareForField()
        isShown = true
        syncFromBridge(animated: false)
        schedulePoll(force: true)
        if viewIfLoaded?.window != nil {
            scheduleLaunchWork()
        }
    }

    private func configureView() {
        guard !didConfigureView else { return }
        didConfigureView = true
        view.backgroundColor = .clear
        NotificationCenter.default.addObserver(self, selector: #selector(updateBackdrop), name: Self.onScreenDidChange, object: nil)

        viewModel.inputViewController = self
        dictationEdits.onResult = { result in
            let language = LanguageLearning.dictationCode(LanguageSettings().effectiveDictationLanguage)
            TypingJournal.sharedIfEnabled()?.recordDictation(result, language: language)
        }
        logDictationEdits.onResult = { [weak self] result in
            self?.typingLog?.dictationOutcome(result)
        }
        localDictation.corrections = {
            let language = LanguageLearning.dictationCode(LanguageSettings().effectiveDictationLanguage)
            return TypingJournal.sharedIfEnabled()?.dictationCorrections(language: language) ?? []
        }
        localDictation.currentDocument = { [weak self] in self?.currentDocument }
        localDictation.liveText = viewModel.liveText
        localDictation.onPhaseChange = { [weak self] in
            guard let self, self.isShown, !self.isSyncingFromBridge else { return }
            self.syncFromBridge(animated: true)
        }
        liveTyping.attach(viewModel.liveText)
        liveTyping.mayType = { [weak self] in self?.fullKeyboard?.engine.hasPendingSelectionDictation != true }
        viewModel.liveText.fieldTakesTyping = { [weak self] in self?.liveTyping.takesTyping ?? true }
        liveTyping.didEdit = { [weak self] in
            self?.fullKeyboard?.engine.forgetTextAroundKeys()
            self?.fullKeyboard?.engine.textDidChange()
        }
        liveTyping.willSend = { [weak self] in self?.localDictation.holdForSend() }
        liveTyping.didSettleSend = { [weak self] sent in self?.liveWordsSent(sent) }
        viewModel.onPasteDictation = { [weak self] in self?.pasteOfferedDictation() }
        viewModel.onDictateTap = { [weak self] in self?.startWarmDictation() }
        viewModel.onHexKeyPress = { [weak self] at in self?.hexKeyPressed(at: at) }
        viewModel.onHexKeyAbandon = { [weak self] in self?.localDictation.discard() }
        viewModel.onKeyFeedback = { [weak self] in
            UIDevice.current.playInputClick()
            guard let self, self.allowsKeyHaptics else { return }
            if self.usesCoreHapticsKeyTicks {
                let driver = self.barCoreHaptics ?? CoreHapticsKeyTickDriver()
                self.barCoreHaptics = driver
                driver.tick(strength: self.hapticStrength)
            } else {
                self.barHaptics.impactOccurred(intensity: FullKeyboardView.keyTickIntensity(self.hapticStrength))
                self.barHaptics.prepare()
            }
        }
        viewModel.onSelectionStep = { [weak self] in
            guard let self, self.allowsKeyHaptics else { return }
            self.barSelectionHaptics.selectionChanged()
            self.barSelectionHaptics.prepare()
        }
        viewModel.onStopTap = { [weak self] in
            guard let self else { return }
            if self.localDictation.isActive {
                self.localDictation.stop()
                // Loading the cleanup model while recording starts ran older iPhones out of
                // keyboard memory, so it loads after the microphone closes.
                CleanupTagger.prepareIfEnabled(
                    style: self.bridge.style,
                    language: LanguageSettings().effectiveDictationLanguage
                )
            } else {
                self.stopWarmDictation()
            }
        }
        viewModel.onCancelTap = { [weak self] in
            guard let self else { return }
            if self.localDictation.isActive { self.localDictation.cancel() } else { self.cancelWarmDictation() }
        }
        syncLocalDictationAvailability(access: dictationAccess(now: Date().timeIntervalSince1970))
        viewModel.onStyleSelected = { [weak self] style in
            guard let self else { return }
            switch style {
            case .verbatim: FeatureUsage.styleNative.count()
            case .polished: FeatureUsage.stylePolished.count()
            default: FeatureUsage.styleNotes.count()
            }
            self.bridge.style = style
            self.localDictation.updateActiveStyle(style)
            if self.viewModel.style != style {
                self.viewModel.style = style
            }
            self.refreshColdStartURL(now: Date().timeIntervalSince1970, force: true)
        }
        viewModel.onLanguageSelected = { [weak self] language in
            LanguageSettings().chooseDictationLanguage(language)
            self?.languageSignature = nil
            self?.syncLanguageState()
        }
        viewModel.onLanguageRemoved = { [weak self] language in
            self?.typingLog?.ui("dictation_language_removed", [TypingLogField("language", .string(language))])
            LanguageSettings().removeDictationLanguage(language)
            self?.languageSignature = nil
            self?.syncLanguageState()
        }
        viewModel.onTranslationToggled = { [weak self] on in
            DictationTranslationSettings().isEnabled = on
            self?.languageSignature = nil
            self?.syncLanguageState()
        }
        viewModel.onTranslateLast = { [weak self] in
            guard let self else { return }
            let target = DictationTranslationSettings().targetLanguage
            self.rework("translated:\(target)", target: self.reworkTarget()) {
                try await LanguageModelClient.translate($0, to: target)
            }
        }
        viewModel.onVoiceEdit = { [weak self] in
            guard let self, !self.viewModel.cloudBusy, let target = self.reworkTarget(),
                  let dictate = self.viewModel.onLocalDictateTap else { return }
            FeatureUsage.voiceEdit.count()
            self.editTarget = target
            self.editArmed = true
            dictate()
        }
        viewModel.onTranslationTargetSelected = { [weak self] target in
            let settings = DictationTranslationSettings()
            settings.targetLanguage = target
            settings.isEnabled = true
            self?.languageSignature = nil
            self?.syncLanguageState()
        }
        viewModel.onSpace = { [weak self] in
            self?.typingLog?.edit("insert", [
                TypingLogField("inserted", .string(" ")),
                TypingLogField("src", .string("bar")),
            ])
            self?.textDocumentProxy.insertText(" ")
            self?.observeDictationEdits(fromKeys: true)
            self?.typingLog?.context("space")
        }
        viewModel.onMoveCursor = { [weak self] offset in
            self?.typingLog?.edit("cursor", [
                TypingLogField("offset", .int(offset)),
                TypingLogField("src", .string("bar")),
            ])
            self?.textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
        }
        // A dictation takes the bar back from the clipboard panel, at the bar's own height.
        clipboardWatch = viewModel.$stagePhase.receive(on: DispatchQueue.main).sink { [weak self] phase in
            guard let self, phase != .idle, phase != .failed, self.viewModel.showsClipboard, self.nineKey == nil, self.fullKeyboard == nil else { return }
            self.viewModel.showsClipboard = false
            self.sizeBarForClipboard()
        }
        viewModel.onClipboardToggle = { [weak self] in
            guard let self else { return }
            if self.viewModel.showsClipboard {
                self.viewModel.showsClipboard = false
            } else {
                FeatureUsage.clipboardPanel.count()
                self.takeClipboard()
                self.viewModel.clipboardItems = ClipboardStore().items()
                self.viewModel.showsClipboard = true
            }
            self.sizeBarForClipboard()
        }
        viewModel.onClipboardText = { [weak self] text in
            FeatureUsage.clipboardInsert.count()
            self?.textDocumentProxy.insertText(text)
            self?.observeDictationEdits(fromKeys: true)
        }
        viewModel.onClipboardEdit = { [weak self] _ in
            guard let self else { return }
            _ = ContainingAppOpener.open(KeyboardLaunchRequest.clipboard.url, from: self)
        }
        viewModel.onClipboardRework = CloudSettings().hasLanguageModel ? { text, rework in
            FeatureUsage.clipboardRework.count()
            let instruction = switch rework {
            case .translate: "把这段文字翻译：原文是中文就译成英文，否则译成简体中文。只给出译文。"
            case .summarize: "用原文的语言把这段文字总结成几句话。只给出总结。"
            case .polish: "把这段文字改写得通顺、简洁，保留原意和语言。只给出改写后的文字。"
            }
            return try? await LanguageModelClient.edit(text, instruction: instruction)
        } : nil
        viewModel.onClipboardPin = { [weak self] item in
            self?.viewModel.clipboardItems = ClipboardStore().setPinned(!item.pinned, id: item.id)
        }
        viewModel.onClipboardRemove = { [weak self] item in
            self?.viewModel.clipboardItems = ClipboardStore().remove(id: item.id)
        }
        viewModel.onClearAll = { [weak self] in self?.clearField() }
        viewModel.onUndoClear = { [weak self] in self?.undoClear() }
        viewModel.onInsertText = { [weak self] text in
            self?.typingLog?.edit("insert", [
                TypingLogField("inserted", .string(text)),
                TypingLogField("src", .string("bar")),
            ])
            self?.textDocumentProxy.insertText(text)
            self?.observeDictationEdits(fromKeys: true)
        }
        viewModel.onEmojiTap = { [weak self] in self?.openBarEmojiPanel() }
        viewModel.onKeyboardChange = { [weak self] kind in
            guard let self else { return }
            if self.viewModel.tallForClipboard {
                self.viewModel.showsClipboard = false
                self.sizeBarForClipboard()
            }
            // From the voice keyboard: the typing keyboard as it was left, Chinese or English.
            let english = UserDefaults(suiteName: KeyboardBridge.appGroup)?.bool(forKey: Self.typingEnglishKey) == true
            self.change(to: kind == .voice ? .voice : (self.nineKey == nil && self.fullKeyboard == nil && english ? .english : kind))
        }
        viewModel.onDeletePressBegan = { [weak self] in self?.keyDeleted = "" }
        viewModel.onDelete = { [weak self] in
            if let self, let log = self.typingLog {
                let deleted = self.textDocumentProxy.documentContextBeforeInput?.last.map { String($0) }
                log.edit("delete", [
                    deleted.map { TypingLogField("deleted", .string($0)) } ?? TypingLogField("deletedCount", .int(1)),
                    TypingLogField("src", .string("bar")),
                ])
            }
            self?.noteKeyDelete()
            self?.textDocumentProxy.deleteBackward()
            self?.observeDictationEdits(fromKeys: true)
        }
        viewModel.onReturn = { [weak self] in
            if let self {
                self.typingLog?.edit("return", [
                    TypingLogField("inserted", .string("\n")),
                    TypingLogField("returnKeyType", .string(TypingLogTraits.name(self.textDocumentProxy.returnKeyType ?? .default))),
                    TypingLogField("send", .bool(self.textDocumentProxy.returnKeyType == .send)),
                    TypingLogField("src", .string("bar")),
                ])
            }
            guard let self else { return }
            self.returnKeyWillInsert()
            let breaksLine = self.textDocumentProxy.returnKeyType == .send && !CloudSettings().returnSends
            self.textDocumentProxy.insertText(breaksLine ? CloudSettings.lineBreakInSendingField : "\n")
            self.observeDictationEdits(fromKeys: true)
            self.typingLog?.context("return")
        }
        viewModel.onReturnHeld = { [weak self] in
            guard let self, self.textDocumentProxy.returnKeyType == .send else { return }
            FeatureUsage.returnHeld.count()
            self.returnKeyWillInsert()
            self.textDocumentProxy.insertText(CloudSettings().returnSends ? CloudSettings.lineBreakInSendingField : "\n")
            self.observeDictationEdits(fromKeys: true)
        }
        viewModel.onOpenURL = { [weak self] url in
            guard let self else { return }
            if url == self.viewModel.coldStartURL, case .opensHex(let reason?) = self.viewModel.route {
                KeyboardSelfDictation().recordHandedToHex(reason)
            }
            if url == KeyboardLaunchRequest.home.url { FeatureUsage.logo.count() }
            let opened = ContainingAppOpener.open(url, from: self)
            self.typingLog?.ui(opened ? "open_hex" : "open_hex_failed")
        }
        viewModel.onDismissTranslationNote = { [weak self] in self?.showTranslationNote(nil) }

        mountSurface()
    }

    /// The full keyboard, or the dictation bar once it was chosen, on an iPhone and an iPad alike.
    /// Without Full Access always the full keyboard: the bar types nothing but spaces and line
    /// breaks, and its Dictate needs Full Access. Only switches while idle.
    private func mountSurface() {
        let wantsFull = FullKeyboardSettings().isEnabled || !hasFullAccess
        guard surface == nil || wantsFull != (fullKeyboard != nil) else { return }
        guard surface == nil || viewModel.stagePhase == .idle || viewModel.stagePhase == .failed else { return }
        closeBarEmojiPanel()
        closeNineKey()
        switchKeys.forEach { $0.removeFromSuperview() }
        switchKeys = []

        // Hex's own views only (UIKit may keep views of its own here): the surface, and any
        // keyboard or bar an earlier mount left behind.
        children.forEach { child in
            child.willMove(toParent: nil)
            child.viewIfLoaded?.removeFromSuperview()
            child.removeFromParent()
        }
        surface?.removeFromSuperview()
        fullKeyboard = nil
        barTopConstraint = nil
        didWarmLexicon = false

        let mounted: UIView
        var topInset: CGFloat = 0
        if wantsFull {
            ChineseKey.isShown = hasFullAccess
            let keyboard = FullKeyboardView(
                model: viewModel,
                target: DocumentProxyTextTarget { [weak self] in self?.textDocumentProxy }
            )
            keyboard.hostController = self
            keyboard.onPreferredHeightChange = { [weak self] in
                self?.view.setNeedsLayout()
                self?.view.layoutIfNeeded()
            }
            keyboard.allowsHaptics = { [weak self] in
                self?.allowsKeyHaptics ?? false
            }
            keyboard.onTextEdit = { [weak self] in self?.observeDictationEdits(fromKeys: true) }
            keyboard.onChineseKey = { [weak self] in self?.change(to: .chinese) }
            keyboard.onDeleteWillBegin = { [weak self] in
                guard let self else { return false }
                // Only while the field is still as the clear left it: after new text, delete deletes.
                let proxy = self.textDocumentProxy
                if self.viewModel.offersUndoClear, (proxy.documentContextBeforeInput ?? "").isEmpty,
                   (proxy.documentContextAfterInput ?? "").isEmpty {
                    self.undoClear()
                    return true
                }
                self.deletePressText = self.textDocumentProxy.documentContextBeforeInput
                return false
            }
            keyboard.onDeleteClear = { [weak self] in
                guard let self else { return }
                // What this press already deleted comes back with Undo too.
                let now = self.textDocumentProxy.documentContextBeforeInput ?? ""
                if let start = self.deletePressText, start.hasPrefix(now) {
                    self.keyDeleted = String(start.dropFirst(now.count))
                } else {
                    self.keyDeleted = ""
                }
                self.clearField()
            }
            keyboard.onUndoDictation = { [weak self] in
                self?.dictationEdits.didUndo()
                self?.logDictationEdits.didUndo()
            }
            keyboard.onReturnKey = { [weak self] in self?.returnKeyWillInsert() }
            fullKeyboard = keyboard
            mounted = keyboard
            applyHeight(keyboard.preferredHeight)
        } else {
            let hosting = UIHostingController(
                rootView: KeyboardSurfaceView(model: viewModel, defersDotScopeUntilActive: true)
            )
            hosting.view.backgroundColor = .clear
            addChild(hosting)
            hosting.didMove(toParent: self)
            mounted = hosting.view
            topInset = barTopInset
            applyHeight(Self.barHeight + topInset)
        }
        mounted.translatesAutoresizingMaskIntoConstraints = false
        (view as? KeyboardInputView)?.noteHexSubview(mounted)
        if let backdrop {
            view.insertSubview(mounted, aboveSubview: backdrop)
        } else {
            view.addSubview(mounted)
        }
        let top = mounted.topAnchor.constraint(equalTo: view.topAnchor, constant: topInset)
        NSLayoutConstraint.activate([
            mounted.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mounted.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            top,
            mounted.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        if !wantsFull { barTopConstraint = top }
        surface = mounted
        attachTypingLog()
        restoreNineKey()
        if wantsFull, hasFullAccess { addChineseKey() }
        schedulePoll(force: false)
    }

    /// The dictation bar polls at 25 Hz; the full keyboard at 4 Hz, and 30 Hz while recording.
    private func schedulePoll(force: Bool) {
        let busy = viewModel.stagePhase == .starting || viewModel.stagePhase == .recording || viewModel.stagePhase == .transcribing
            || viewModel.pendingCommand != nil
        let interval: TimeInterval = fullKeyboard == nil ? 0.04 : (busy ? 1.0 / 30 : 0.25)
        guard force || (pollTimer != nil && interval != pollInterval) else { return }
        pollInterval = interval
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncFromBridge(animated: true)
            }
        }
    }

    /// Full Access, which dictation needs (Hex's App Group, the microphone). In the simulator
    /// a live Hex session stands in for it.
    private func dictationAccess(now: TimeInterval) -> Bool {
        #if targetEnvironment(simulator)
        return hasFullAccess || bridge.snapshot().isAvailable(at: now)
        #else
        return hasFullAccess
        #endif
    }

    /// Tells Hex what this keyboard sees of Full Access, which only a keyboard can see: as it
    /// loads and each time it appears, before anything else runs, then every 5 s while it's
    /// shown. One small App Group write; it reads nothing from the field.
    private func reportFullAccess(force: Bool) {
        let now = Date().timeIntervalSince1970
        let isOn = hasFullAccess
        if let last = lastFullAccessReport, last.isOn == isOn, now - last.at < (force ? 1 : 5) { return }
        let report = KeyboardFullAccessReport(isOn: isOn, at: now, launchedAt: Self.processLaunchedAt)
        lastFullAccessReport = report
        bridge.recordFullAccess(report)
    }

    private func syncFromBridge(animated: Bool) {
        isSyncingFromBridge = true
        defer { isSyncingFromBridge = false }
        let now = Date().timeIntervalSince1970
        reportFullAccess(force: false)
        updateKeyboardTraits()
        hapticsSetting = FullKeyboardSettings().haptics
        hapticStrength = FullKeyboardSettings().hapticStrength
        let coreTicks = FullKeyboardSettings().coreHapticsKeyTicks
        if coreTicks != usesCoreHapticsKeyTicks {
            usesCoreHapticsKeyTicks = coreTicks
            if !coreTicks {
                barCoreHaptics?.tearDown()
                barCoreHaptics = nil
            }
        }
        fullKeyboard?.syncSettings()
        syncTypingLogEnabled()
        let effectiveFullAccess = dictationAccess(now: now)
        syncLocalDictationAvailability(access: effectiveFullAccess)

        guard effectiveFullAccess else {
            viewModel.applyBridgeState(
                hasFullAccess: false,
                snapshot: .offline,
                isModelInstalled: false,
                style: viewModel.style,
                now: now,
                clearPending: true,
                animated: animated
            )
            return
        }

        if dictationEdits.isTracking {
            dictationEdits.tick { editContext }
        }
        if logDictationEdits.isTracking {
            logDictationEdits.tick { editContext }
        }

        localDictation.healIfStalled(now: now)
        let localSnapshot = localDictation.snapshot(now: now)
        let appSnapshot = bridge.snapshot()
        let snap = localSnapshot ?? appSnapshot
        if let timeline = warmStartTimeline, timeline.observe(snap, now: now) { warmStartTimeline = nil }
        var insertedResult = false

        // The keyboard's own dictation, and Hex's even while one of the keyboard's is on screen.
        // Only while shown: a keyboard iOS starts afresh as you come back from Hex syncs in
        // viewDidLoad, before its field is connected, and text inserted then never reaches the
        // field though the proxy takes it (iPad, TestFlight build 115: nothing went in).
        if isShown {
            if let localSnapshot, insertResult(of: localSnapshot, source: "keyboard", now: now) {
                insertedResult = true
            }
            if insertResult(of: appSnapshot, source: "app", now: now) {
                insertedResult = true
            }
            if insertHeldDictation(now: now) {
                insertedResult = true
            }
        }
        if insertedResult {
            coldStartJobID = UUID().uuidString
        }
        refreshOfferedDictation(app: appSnapshot, now: now)

        syncLanguageState()

        viewModel.applyBridgeState(
            hasFullAccess: true,
            snapshot: snap,
            isModelInstalled: bridge.isModelInstalled,
            style: bridge.style,
            now: now,
            clearPending: insertedResult,
            animated: animated
        )

        if viewModel.stagePhase == .starting || viewModel.stagePhase == .recording || viewModel.stagePhase == .transcribing {
            closeBarEmojiPanel()
        }
        refreshColdStartURL(now: now, force: false)
        schedulePoll(force: false)
    }

    // MARK: - Delivering dictations

    /// The field the keyboard is in, when UIKit names it.
    private var currentDocument: UUID? {
        TypingLogTraits.documentIdentifier(of: textDocumentProxy)
    }

    /// Inserts `snap`'s finished dictation once, while it's deliverable.
    private func insertResult(of snap: KeyboardSnapshot, source: String, now: TimeInterval) -> Bool {
        guard snap.hasDeliverableResult(at: now),
              let resultID = snap.resultID,
              let transcript = snap.transcript,
              bridge.lastInsertedResultID != resultID else { return false }
        insertDictation(
            transcript,
            resultID: resultID,
            heard: snap.heard,
            stages: snap.stages,
            translationFailure: snap.translationFailure,
            source: source
        )
        if source == "keyboard" {
            localDictation.markDelivered(resultID: resultID)
            KeyboardSelfDictation().clearHandedToHex()
        }
        return true
    }

    /// A dictation the keyboard finished after it hid goes into its own field while fresh;
    /// elsewhere or later the strip offers it (`refreshOfferedDictation`).
    private func insertHeldDictation(now: TimeInterval) -> Bool {
        guard let held = bridge.heldDictation, bridge.lastInsertedResultID != held.id,
              held.delivery(in: currentDocument, at: now) == .insert else { return false }
        bridge.heldDictation = nil
        insertDictation(held.text, resultID: held.id, heard: held.heard, stages: nil, source: "keyboard")
        return true
    }

    private struct OfferedDictation {
        let id: String
        let text: String
        let heard: String?
        let held: Bool
    }

    /// What the strip's Paste dictation inserts.
    private var offeredDictation: OfferedDictation?

    /// A held dictation for another field or past its moment, else Hex's result that came
    /// too late to go in by itself (the keyboard wasn't up, or came back after it). Never one
    /// already inserted.
    private func refreshOfferedDictation(app: KeyboardSnapshot, now: TimeInterval) {
        var offer: OfferedDictation?
        if let held = bridge.heldDictation {
            if bridge.lastInsertedResultID == held.id {
                bridge.heldDictation = nil
            } else {
                switch held.delivery(in: currentDocument, at: now) {
                case .offer: offer = OfferedDictation(id: held.id, text: held.text, heard: held.heard, held: true)
                case .expired: bridge.heldDictation = nil
                case .insert: break
                }
            }
        }
        if offer == nil, !app.hasDeliverableResult(at: now), app.hasOfferableResult(at: now),
           let id = app.resultID, let text = app.transcript, bridge.lastInsertedResultID != id {
            offer = OfferedDictation(id: id, text: text, heard: app.heard, held: false)
        }
        if offer?.id != offeredDictation?.id { viewModel.showStoppedNote(offer?.held == true ? bridge.heldDictation?.stoppedAfter : nil) }
        offeredDictation = offer
        if viewModel.offeredDictation != offer?.text {
            viewModel.offeredDictation = offer?.text
        }
    }

    private func pasteOfferedDictation() {
        guard let offer = offeredDictation else { return }
        if offer.held { bridge.heldDictation = nil }
        insertDictation(offer.text, resultID: offer.id, heard: offer.heard, stages: nil, source: offer.held ? "keyboard" : "app")
        offeredDictation = nil
        viewModel.offeredDictation = nil
    }

    /// The dictation the field last took, for Polish, Translate and Edit.
    private var lastInsertion: (id: String, text: String)?
    /// What Edit's instruction will change, while its dictation runs.
    private var editTarget: (text: String, id: String?)?
    private var editArmed = false

    private func insertDictation(
        _ transcript: String,
        resultID: String,
        heard: String?,
        stages: DictationStages?,
        translationFailure: TranslationFailure? = nil,
        source: String
    ) {
        // Edit's dictation is what to change, not text: the language model applies it.
        if let target = editTarget {
            editTarget = nil
            localDictation.takesInstruction = false
            liveTyping.handOver()
            rework("edited", target: target) { try await LanguageModelClient.edit($0, instruction: transcript) }
            return
        }
        FeatureUsage.dictation.count()
        if nineKey != nil { FeatureUsage.nineKeyDictation.count() }
        if LiveDictationSettings().typesIntoField { FeatureUsage.liveTyping.count() }
        if let outcome = ModelOutcome.take() {
            viewModel.showModelNote(outcome.message, isFailure: !outcome.ran)
        }
        // A two-thumb Dictate's words replace the range it picked, if the field still shows
        // it; either way, the context below is read after that, so spacing sees the result.
        fullKeyboard?.engine.commitHangulComposition()
        fullKeyboard?.applyPendingSelectionDictation()
        // Type as I speak's words come out first: the text goes in where and as it would without them.
        let context = liveTyping.handOver() ?? editContext
        let insertion = TranscriptFormatter.insertionText(
            for: transcript,
            beforeContext: context.before,
            afterContext: context.after,
            isWord: dictationWordCheck()
        )
        if learnsFromDictation {
            dictationEdits.willInsert(heard: heard, inserted: insertion, context: context)
        } else {
            dictationEdits.finish(context)
        }
        if let log = typingLog, log.isRecording {
            // A translation can't be compared with what was heard.
            let logHeard = stages?.translated == nil ? (heard ?? stages?.raw) : nil
            logDictationEdits.willInsert(heard: logHeard, inserted: insertion, context: context)
        } else if logDictationEdits.isTracking {
            logDictationEdits.finish(context)
        }
        textDocumentProxy.insertText(insertion)
        lastInsertion = (resultID, insertion)
        pushJournalIfDue()
        fullKeyboard?.didInsertDictation(insertion, before: context.before ?? "", after: context.after ?? "")
        typingLog?.dictation(
            source: source,
            resultID: resultID,
            style: bridge.style.rawValue,
            stages: stages,
            delivered: transcript,
            inserted: insertion
        )
        observeDictationEdits(fromKeys: true)
        bridge.lastInsertedResultID = resultID
        if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bridge.recordSuccessfulDictation()
        }
        showTranslationNote(translationFailure)
    }

    /// Sends the journal's finished days to the webhook, at most once an hour from the
    /// keyboard: the first dictation of a new day is what sends yesterday.
    private static var lastJournalPush: TimeInterval = 0

    private func pushJournalIfDue() {
        let now = Date().timeIntervalSince1970
        guard hasFullAccess, now - Self.lastJournalPush > 3600 else { return }
        Self.lastJournalPush = now
        Task.detached(priority: .utility) { await VoiceJournal().pushPending() }
    }

    // MARK: - Clipboard

    /// On the voice keyboard the clipboard panel has a typing keyboard's height, and the bar
    /// its own again when the panel closes.
    private func sizeBarForClipboard() {
        guard fullKeyboard == nil, nineKey == nil, barEmojiPanel == nil else { return }
        let open = viewModel.showsClipboard
        if viewModel.isTall != open { viewModel.isTall = open }
        if viewModel.tallForClipboard != open { viewModel.tallForClipboard = open }
        applyBarInset()
        // iOS now and then keeps the old height though the constraint changed: ask again.
        for delay in [0.15, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.viewModel.tallForClipboard, let wanted = self.heightConstraint?.constant,
                      abs(self.view.bounds.height - wanted) > 1 else { return }
                self.typingLog?.ui("clipboard_height_retry")
                self.heightConstraint?.isActive = false
                self.heightConstraint = nil
                self.applyBarInset()
                self.view.setNeedsLayout()
                self.view.superview?.setNeedsLayout()
            }
        }
    }

    /// The `UIPasteboard.changeCount` already in the clipboard panel's history.
    private static let takenClipboardKey = "clipboard.takenChange"

    /// What was copied since the keyboard last looked joins the clipboard panel's history: once
    /// per copy, since each read from another app asks "Allow Paste" while Settings › Apps ›
    /// Hex › Paste from Other Apps is Ask. Needs Full Access, as the clipboard does.
    private func takeClipboard() {
        guard hasFullAccess else { return }
        let pasteboard = UIPasteboard.general
        let defaults = UserDefaults(suiteName: KeyboardBridge.appGroup)
        let change = pasteboard.changeCount
        guard defaults?.object(forKey: Self.takenClipboardKey) as? Int != change else { return }
        defaults?.set(change, forKey: Self.takenClipboardKey)
        guard let text = KeyboardClipboardTracker.read(pasteboard) else { return }
        ClipboardStore().add(text, copied: true)
    }

    // MARK: - Clear all

    /// How long the delete key offers Undo after a clear.
    private static let undoClearSeconds: Double = 6
    /// A field's text reaches the keyboard a stretch at a time; this many stretches is a very
    /// long document, and where a field that never reads empty stops.
    private static let clearPasses = 400

    /// Deletes everything in the field: to the end first, then back to the start, a stretch
    /// of what iOS shows the keyboard at a time. What went is kept for Undo.
    private func clearField() {
        clearTask?.cancel()
        undoClearExpiry?.cancel()
        clearTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let proxy = self.textDocumentProxy
            // The cursor to the end, so what follows it goes too.
            for _ in 0..<Self.clearPasses {
                guard !Task.isCancelled, let after = proxy.documentContextAfterInput, !after.isEmpty else { break }
                proxy.adjustTextPosition(byCharacterOffset: after.utf16.count)
                try? await Task.sleep(for: .milliseconds(40))
            }
            var removed = ""
            var emptyReads = 0
            for _ in 0..<Self.clearPasses {
                guard !Task.isCancelled else { break }
                guard let before = proxy.documentContextBeforeInput, !before.isEmpty else {
                    // The field answers late: empty twice in a row is empty.
                    emptyReads += 1
                    if emptyReads >= 2 { break }
                    try? await Task.sleep(for: .milliseconds(40))
                    continue
                }
                emptyReads = 0
                removed = before + removed
                for _ in before { proxy.deleteBackward() }
                try? await Task.sleep(for: .milliseconds(30))
            }
            // The press that became this swipe deleted first: Undo puts those back too.
            // However long the swipe was held: the run of deletes it ended is what is kept.
            removed += self.keyDeleted
            self.keyDeleted = ""
            guard !removed.isEmpty else { return }
            self.typingLog?.edit("clear", [TypingLogField("deletedCount", .int(removed.count)), TypingLogField("src", .string("bar"))])
            self.clearedText = removed
            self.viewModel.offersUndoClear = true
            self.undoClearExpiry = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Self.undoClearSeconds))
                guard !Task.isCancelled else { return }
                self?.clearedText = nil
                self?.viewModel.offersUndoClear = false
            }
        }
    }

    /// The delete key is about to take a character: kept briefly, for a clear that follows.
    private func noteKeyDelete() {
        if let last = textDocumentProxy.documentContextBeforeInput?.last { keyDeleted = String(last) + keyDeleted }
    }

    private func undoClear() {
        undoClearExpiry?.cancel()
        viewModel.offersUndoClear = false
        guard let text = clearedText else { return }
        clearedText = nil
        textDocumentProxy.insertText(text)
    }

    // MARK: - Polish, Translate and Edit

    /// What the language model works on: the dictation just inserted while the field still
    /// ends with it, else everything the field gives before the cursor.
    private func reworkTarget() -> (text: String, id: String?)? {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        if let last = lastInsertion, !last.text.isEmpty, before.hasSuffix(last.text) {
            return (last.text, last.id)
        }
        return before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : (before, nil)
    }

    /// Replaces `target` in the field with what `work` makes of it, if the field still ends with
    /// it when the answer comes, and writes the change to the journal. A failure leaves the
    /// field as it is.
    private func rework(
        _ step: String,
        target: (text: String, id: String?)?,
        _ work: @escaping @Sendable (String) async throws -> String
    ) {
        guard !viewModel.cloudBusy, let target else { return }
        viewModel.cloudBusy = true
        Task { [weak self] in
            var result: String?
            do {
                result = try await work(target.text.trimmingCharacters(in: .whitespacesAndNewlines))
            } catch {
                KeyboardProbeLog.shared.write("cloud: \(step) failed (\(error.localizedDescription))")
                CloudStatus.note("\(step): \(error.localizedDescription)")
            }
            guard let self else { return }
            self.viewModel.cloudBusy = false
            guard let result, (self.textDocumentProxy.documentContextBeforeInput ?? "").hasSuffix(target.text) else { return }
            // The spaces the dictation went in with stay around the new words.
            let lead = String(target.text.prefix { $0.isWhitespace })
            let trail = String(target.text.reversed().prefix { $0.isWhitespace }.reversed())
            let text = lead + result + trail
            for _ in 0..<target.text.count { self.textDocumentProxy.deleteBackward() }
            self.textDocumentProxy.insertText(text)
            let journal = VoiceJournal()
            let now = Date()
            if let id = target.id {
                self.lastInsertion = (id, text)
                journal.update(id: id, on: journal.day(of: now)) { entry in
                    if entry.raw == nil { entry.raw = entry.text }
                    entry.text = result
                    entry.steps = (entry.steps ?? []) + [step]
                }
            } else {
                let id = UUID().uuidString
                self.lastInsertion = (id, text)
                journal.append(JournalEntry(
                    id: id, at: now, text: result, raw: target.text, provider: "field", steps: [step], audio: nil
                ))
            }
        }
    }

    /// Translate what I say pasted a dictation as spoken: both keyboards say so with the fix
    /// (Open Hex goes to Settings › Dictation) for a few seconds, or until the next dictation.
    private func showTranslationNote(_ failure: TranslationFailure?) {
        translationNoteWork?.cancel()
        translationNoteWork = nil
        if viewModel.translationNote != failure {
            viewModel.translationNote = failure
            fullKeyboard?.refreshStrip()
        }
        guard let failure else { return }
        UIAccessibility.post(notification: .announcement, argument: "\(TranslationFailure.note). \(failure.fix)")
        let work = DispatchWorkItem { [weak self] in self?.showTranslationNote(nil) }
        translationNoteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.translationNoteDuration, execute: work)
    }

    // MARK: - The dictation bar's emoji panel

    /// The full keyboard's emoji panel in place of the dictation bar, at the full keyboard's
    /// height (the bar's 146 pt can't hold its grid); its back key (in place of ABC) goes back to the bar. No
    /// search: its query is typed on letter keys the bar doesn't have.
    private func openBarEmojiPanel() {
        guard barEmojiPanel == nil, fullKeyboard == nil, let surface else { return }
        let language = viewModel.effectiveLanguage
            .flatMap { Locale(identifier: $0).language.languageCode?.identifier } ?? "en"
        guard let library = barEmojiLibrary?.language == language ? barEmojiLibrary
            : EmojiLibrary.bundled(language: language, bundle: Bundle(for: FullKeyboardView.self)) else { return }
        barEmojiLibrary = library
        typingLog?.ui("emoji_open")
        let orientation = FullKeyboardView.orientation(for: traitCollection)
        let panel = EmojiPanelView(library: library, usage: EmojiUsageStore())
        panel.metrics = KeyboardMetrics.for(orientation, innerWidth: view.bounds.width)
        panel.palette = FullKeyboardPalette(isDark: FullKeyboardPalette.isDark(traits: traitCollection))
        panel.showsKeyPopups = FullKeyboardSettings().keyPopups
        panel.showsSearch = false
        panel.returnsToBar = true
        panel.onKeyDown = { [weak self] in self?.viewModel.onKeyFeedback?() }
        panel.onSelectionStep = { [weak self] in self?.viewModel.onKeyFeedback?() }
        panel.onInsert = { [weak self, weak panel] text, entry, source in
            guard let self else { return }
            self.typingLog?.edit("insert", [
                TypingLogField("inserted", .string(text)),
                TypingLogField("src", .string("emoji_\(source)")),
            ])
            self.textDocumentProxy.insertText(text)
            self.observeDictationEdits(fromKeys: true)
            if let panel, entry < panel.library.entries.count {
                panel.usage.record(panel.library.entries[entry].emoji)
            }
        }
        panel.onDelete = { [weak self] in self?.viewModel.onDelete?() }
        panel.onDeleteRepeat = { [weak self] _ in self?.viewModel.onDelete?() }
        panel.onLetters = { [weak self] in
            self?.typingLog?.ui("emoji_close")
            self?.closeBarEmojiPanel()
        }
        panel.translatesAutoresizingMaskIntoConstraints = false
        (view as? KeyboardInputView)?.noteHexSubview(panel)
        view.insertSubview(panel, aboveSubview: surface)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.topAnchor.constraint(equalTo: view.topAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        surface.isHidden = true
        barEmojiPanel = panel
        applyHeight(KeyboardLayout.height(for: orientation))
        panel.fill(before: textDocumentProxy.documentContextBeforeInput)
    }

    // MARK: - Chinese nine-key

    private static let nineKeyOpenKey = "pinyin.open"
    private static var englishNineKey: EnglishNineKey?
    /// The bar's own row, which stays above the Chinese keyboard: 4 pt, the 40 pt bar, 2 pt.
    private static let nineKeyBarHeight: CGFloat = 46
    private var nineKeyWatch: AnyCancellable?
    private var clipboardWatch: AnyCancellable?
    private var nineKeyTop: NSLayoutConstraint?

    /// The Chinese nine-key keyboard over the bar, as the emoji panel is. It stays the
    /// keyboard the next time one comes up, until its microphone key gives the bar back.
    private func openNineKey() {
        guard nineKey == nil, fullKeyboard == nil, let surface else { return }
        closeBarEmojiPanel()
        viewModel.showsClipboard = false
        let model = NineKeyModel(keys: CloudSettings().pinyinLetters ? .letters : .nine, fuzzy: CloudSettings().fuzzyPinyin)
        model.insert = { [weak self] text in
            guard let self else { return }
            self.typingLog?.edit("insert", [
                TypingLogField("insertedCount", .int(text.count)),
                TypingLogField("src", .string("ninekey")),
            ])
            self.textDocumentProxy.insertText(text)
            self.observeDictationEdits(fromKeys: true)
        }
        let settings = CloudSettings()
        if settings.jevReranks, let jev = settings.jev {
            model.rerank = { [weak self] candidates, composing in
                guard let self else { return nil }
                let context = String((self.textDocumentProxy.documentContextBeforeInput ?? "").suffix(40))
                FeatureUsage.jevRerank.count()
                return await JevClient.rerank(candidates, text: { $0.text }, context: context, pinyin: composing, configuration: jev)
            }
        }
        model.deleteBackward = { [weak self] in
            self?.noteKeyDelete()
            self?.textDocumentProxy.deleteBackward()
            self?.observeDictationEdits(fromKeys: true)
        }
        if let english = Self.englishNineKey {
            model.englishWords = { english.words(for: $0) }
        } else if let typing = TypingDecoderModel.bundled("en") {
            // Read once per keyboard process, off the main thread; English shows once it is.
            Task.detached(priority: .userInitiated) {
                let english = EnglishNineKey(model: typing)
                await MainActor.run { [weak self] in
                    Self.englishNineKey = english
                    self?.nineKeyModel?.englishWords = { english.words(for: $0) }
                }
            }
        }
        let host = NineKeyHost(rootView: nineKeyView(model))
        host.passesTop = { [weak model] in model?.isComposing == true ? 0 : Self.nineKeyBarHeight }
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        (view as? KeyboardInputView)?.noteHexSubview(host.view)
        view.insertSubview(host.view, aboveSubview: surface)
        // Over the bar's row too, which shows through (and takes its touches) until
        // candidates are in that row: the keys never move.
        let top = host.view.topAnchor.constraint(equalTo: surface.topAnchor)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            top,
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        nineKeyTop = top
        // The bar's row stays, with everything it does; the keys cover what is under it,
        // and step aside while the bar needs the page (a dictation, the clipboard, a tray):
        // the keyboard keeps its height, and the keys come back when the bar is done.
        viewModel.isTall = true
        viewModel.bodyCovered = true
        nineKeyWatch = viewModel.objectWillChange.merge(with: model.objectWillChange)
            .receive(on: DispatchQueue.main).sink { [weak self] in self?.showNineKeyWhereFree() }
        nineKey = host
        nineKeyModel = model
        typingLog?.ui("ninekey_open")
        applyHeight(NineKeyView.keysHeight + Self.nineKeyBarHeight + barTopInset)
        showNineKeyWhereFree()
    }

    private func showNineKeyWhereFree() {
        guard let host = nineKey, let model = nineKeyModel else { return }
        if host.rootView.offersUndoClear != viewModel.offersUndoClear || host.rootView.returnIsAction != viewModel.returnKey.isAction {
            host.rootView = nineKeyView(model)
        }
        let busy = viewModel.showsClipboard || viewModel.activeTray != .none
            || [.starting, .recording, .transcribing].contains(viewModel.stagePhase)
        // The page is the bar's: what was being typed is entered first.
        if busy, model.isComposing { model.pickFirst() }
        if host.view.isHidden != busy { host.view.isHidden = busy }
        if viewModel.bodyCovered == busy { viewModel.bodyCovered = !busy }
        let composing = model.isComposing && !busy
        if viewModel.topBarCovered != composing { viewModel.topBarCovered = composing }
    }

    private func nineKeyView(_ model: NineKeyModel) -> NineKeyView {
        NineKeyView(
            model: model,
            isDark: FullKeyboardPalette.isDark(traits: traitCollection),
            punctuation: CloudSettings().barPunctuationKeys,
            returnTitle: Self.nineKeyReturnTitle(
                textDocumentProxy.returnKeyType == .send && !CloudSettings().returnSends ? .default : textDocumentProxy.returnKeyType ?? .default
            ),
            returnIsAction: viewModel.returnKey.isAction,
            // Asked at the press: the field's return key is known only after the view is made.
            onReturnHeld: { [weak self] in
                guard let self, self.viewModel.returnKeyHasAlternate else { return false }
                self.viewModel.onReturnHeld?()
                return true
            },
            onFeedback: { [weak self] in self?.viewModel.onKeyFeedback?() },
            onReturn: { [weak self] in self?.viewModel.onReturn?() },
            onEnglish: { [weak self] in self?.change(to: .english) },
            onKeysToggle: { [weak self] in
                guard let self, self.nineKey != nil else { return }
                CloudSettings().pinyinLetters.toggle()
                self.closeNineKey()
                self.openNineKey()
            },
            offersUndoClear: viewModel.offersUndoClear,
            onClearAll: { [weak self] in self?.viewModel.onClearAll?() },
            onUndoClear: { [weak self] in self?.viewModel.onUndoClear?() },
            onDeletePressBegan: { [weak self] in self?.keyDeleted = "" }
        )
    }

    private static func nineKeyReturnTitle(_ type: UIReturnKeyType) -> String {
        switch type {
        case .send: "发送"
        case .search, .google, .yahoo: "搜索"
        case .go: "前往"
        case .done: "完成"
        case .next: "下一项"
        default: "换行"
        }
    }

    /// Takes the nine-key keyboard's keys away, entering what was being typed.
    private func closeNineKey() {
        guard let host = nineKey else { return }
        nineKeyModel?.enterLetters()
        nineKeyModel?.close()
        host.willMove(toParent: nil)
        host.view.removeFromSuperview()
        host.removeFromParent()
        nineKey = nil
        nineKeyModel = nil
        nineKeyWatch = nil
        nineKeyTop = nil
        viewModel.bodyCovered = false
        viewModel.topBarCovered = false
        viewModel.isTall = false
        typingLog?.ui("ninekey_close")
        surface?.isHidden = false
        applyBarInset()
    }

    /// Which of Hex's three keyboards is up, as last chosen.
    private var keyboardKind: HexKeyboardKind {
        if FullKeyboardSettings().isEnabled || !hasFullAccess { return .english }
        return UserDefaults(suiteName: KeyboardBridge.appGroup)?.bool(forKey: Self.nineKeyOpenKey) == true ? .chinese : .voice
    }

    /// Replaces the keyboard with another of the three, whole and at its own height. Not
    /// while a dictation is running: that finishes on the keyboard it began on.
    private static let typingEnglishKey = "typing.english"

    private func change(to kind: HexKeyboardKind) {
        guard ![.starting, .recording, .transcribing].contains(viewModel.stagePhase) else { return }
        viewModel.showsClipboard = false
        viewModel.activeTray = .none
        UserDefaults(suiteName: KeyboardBridge.appGroup)?.set(kind == .chinese, forKey: Self.nineKeyOpenKey)
        if kind != .voice { UserDefaults(suiteName: KeyboardBridge.appGroup)?.set(kind == .english, forKey: Self.typingEnglishKey) }
        FullKeyboardSettings().isEnabled = kind == .english
        typingLog?.ui("keyboard_\(kind.rawValue)")
        switch kind {
        case .voice: FeatureUsage.voiceKeyboard.count()
        case .chinese: FeatureUsage.nineKey.count()
        case .english: FeatureUsage.englishKeyboard.count()
        }
        if fullKeyboard != nil || kind == .english {
            mountSurface()
        } else if kind == .chinese {
            openNineKey()
        } else {
            closeNineKey()
        }
    }

    /// On the English keyboard, the ways to the other two: a small 中 and a voice key at the
    /// strip's leading edge.
    private func addChineseKey() {
        func key(_ title: String?, symbol: String?, label: String, id: String, leading: CGFloat, to kind: HexKeyboardKind) -> UIButton {
            var configuration = UIButton.Configuration.plain()
            if let title {
                configuration.attributedTitle = AttributedString(title, attributes: .init([.font: UIFont.systemFont(ofSize: 14, weight: .medium)]))
            }
            if let symbol {
                configuration.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
            }
            configuration.contentInsets = .zero
            configuration.baseForegroundColor = .secondaryLabel
            configuration.background.backgroundColor = UIColor.secondaryLabel.withAlphaComponent(0.14)
            configuration.background.cornerRadius = 7
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                self?.viewModel.onKeyFeedback?()
                self?.change(to: kind)
            })
            button.accessibilityLabel = label
            button.accessibilityIdentifier = id
            button.translatesAutoresizingMaskIntoConstraints = false
            (view as? KeyboardInputView)?.noteHexSubview(button)
            view.addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: leading),
                button.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
                button.widthAnchor.constraint(equalToConstant: 30),
                button.heightAnchor.constraint(equalToConstant: 28),
            ])
            return button
        }
        // Chinese is this keyboard's own key, right of space; the voice keyboard is the other keyboard.
        fullKeyboard?.stripLeadingReserve = max(0, 40 - (fullKeyboard?.stripView.frame.minX ?? 0))
        switchKeys = [
            key(nil, symbol: "waveform", label: "语音键盘", id: "full-keyboard-voice", leading: 6, to: .voice),
        ]
    }

    /// Brings the nine-key keyboard back where it was the keyboard last time.
    private func restoreNineKey() {
        guard nineKey == nil, fullKeyboard == nil, hasFullAccess,
              UserDefaults(suiteName: KeyboardBridge.appGroup)?.bool(forKey: Self.nineKeyOpenKey) == true else { return }
        openNineKey()
    }

    private func closeBarEmojiPanel() {
        guard let panel = barEmojiPanel else { return }
        panel.tearDown()
        panel.removeFromSuperview()
        barEmojiPanel = nil
        surface?.isHidden = false
        applyBarInset()
    }

    // MARK: - In-keyboard dictation

    /// Whether the Dictate and Hex keys dictate in the keyboard; nil until first decided.
    private var localDictationAvailable: Bool?
    private var lastAvailabilityNote: TimeInterval = 0

    /// Feeds in-keyboard dictation availability and any handoff reason into `viewModel` so
    /// `viewModel.route` stays the single source of truth for every tap and hold.
    private func syncLocalDictationAvailability(access: Bool) {
        guard KeyboardLocalDictation.isSupported else { return }
        guard access || localDictation.isActive else {
            if viewModel.onLocalDictateTap != nil { viewModel.onLocalDictateTap = nil }
            viewModel.opensHexReason = nil
            localDictationAvailable = nil
            return
        }
        let reason: KeyboardSelfDictation.Reason? = localDictation.isActive
            ? nil
            : KeyboardSelfDictation().handoffReason(
                hasMemoryToStart: localDictation.hasMemoryToStart,
                includeRecentHandoff: false
            )
        let available = reason == nil
        viewModel.opensHexReason = reason
        guard available != localDictationAvailable else { return }
        // Noted at most every 5 s, as the footprint can hover at the line.
        let now = Date().timeIntervalSince1970
        if localDictationAvailable != nil || !available, now - lastAvailabilityNote >= 5 {
            lastAvailabilityNote = now
            let change: String = switch reason {
            case nil: "dictating in the keyboard"
            case .speechModel, .languageUnavailable: "speech model missing here, Dictate says so"
            case .memory, .openedHex: "short of memory, Dictate says so with Open Hex"
            }
            KeyboardProbeLog.shared.write("\(change) \(KeyboardProbeLog.memory())")
        }
        let wasAvailable = localDictationAvailable
        localDictationAvailable = available
        viewModel.onLocalDictateTap = available ? { [weak self] in
            guard let self else { return }
            // Only the dictation Edit itself starts is an instruction.
            if !self.editArmed { self.editTarget = nil }
            self.editArmed = false
            self.localDictation.takesInstruction = self.editTarget != nil
            self.localDictation.start(
                in: self.view,
                microphone: self.bridge.microphone,
                pressedAt: self.takeHexKeyPress()
            )
        } : nil
        viewModel.localDictationChanged(available: available, was: wasAvailable, reason: reason)
    }

    /// Loads in-keyboard dictation's capture page once the keyboard has shown
    /// (`scheduleLaunchWork`, after its first frame), so the Hex key only waits for the
    /// microphone. Only when the route dictates in the keyboard; `prepare` checks memory.
    private func prepareLocalDictationIfNeeded() {
        guard viewModel.route == .inKeyboard else { return }
        localDictation.prepare(in: view)
    }

    // MARK: - Dictation language

    /// The dictation language's dictionary, for lowercasing a dictation that continues a
    /// sentence; nil (case kept) when the iPhone has no dictionary for it.
    private func dictationWordCheck() -> ((String) -> Bool)? {
        let settings = LanguageSettings()
        let language = settings.resolvedDictationLanguage
            ?? settings.effectiveDictationLanguage
            ?? Locale.preferredLanguages.first
            ?? "en-US"
        guard TranscriptFormatter.lowercasesContinuations(in: language),
              let code = KeyboardLanguage.spellCheckLanguage(
            forDictation: language,
            available: UITextChecker.availableLanguages
        ) else { return nil }
        let checker = SystemTextChecker(language: code)
        return { checker.isWordValid($0) }
    }

    /// What `syncLanguageState` last read, so the 25 Hz poll only works out the choices on a change.
    private var languageSignature: String?
    /// Apple Speech's languages are listed once per keyboard process.
    private static var didListDictationLanguages = false

    /// Settings › Dictation language, what Automatic picks, and the switch's choices, plus
    /// Translate what I say's target and paste switch, from the App Group (iOS 26, where
    /// dictation is Apple Speech).
    private func syncLanguageState() {
        guard KeyboardLocalDictation.isSupported else { return }
        let settings = LanguageSettings()
        let explicit = settings.dictationLanguage
        // Automatic follows the keyboard's language while it switches between two or more.
        let automatic = settings.keyboardDictationLanguage() ?? settings.automaticDictationLanguage
        let recent = settings.recentDictationLanguages
        let removed = settings.removedDictationLanguages
        let supported = settings.supportedDictationLanguages
        let translation = DictationTranslationSettings()
        let target = translation.isEnabled ? translation.targetLanguage : nil
        // Apple's translation (iOS 26+) backs the keyboards' Translate to <language> switch.
        let translationLanguage: String? = if #available(iOS 26.0, *) { translation.targetLanguage } else { nil }
        // The language model and Soniox translate into any language: Apple's list doesn't apply.
        let cloud = CloudSettings()
        let translationLanguages = cloud.hasLanguageModel || cloud.translatesWithSoniox ? nil : Self.translationLanguages
        let hinglish = HinglishSettings().isEnabled
        let greeklish = GreeklishSettings().isEnabled
        let signature = [
            explicit ?? "", automatic ?? "", recent.joined(separator: ","), removed.joined(separator: ","),
            "\(supported.count)",
            target ?? "", "\(hinglish)", "\(greeklish)",
            translationLanguage ?? "", "\(translationLanguages?.count ?? -1)",
        ].joined(separator: "|")
        guard signature != languageSignature else { return }
        languageSignature = signature
        let choices = settings.keyboardLanguageChoices(hinglish: hinglish, greeklish: greeklish)
        let more = DictationLanguageSwitch.more(choices: choices, preferred: Locale.preferredLanguages, supported: supported)
        if viewModel.dictationLanguage != explicit { viewModel.dictationLanguage = explicit }
        if viewModel.automaticLanguage != automatic { viewModel.automaticLanguage = automatic }
        if viewModel.languageChoices != choices { viewModel.languageChoices = choices }
        if viewModel.moreLanguages != more { viewModel.moreLanguages = more }
        if viewModel.translationTarget != target { viewModel.translationTarget = target }
        if viewModel.translationLanguage != translationLanguage { viewModel.translationLanguage = translationLanguage }
        let targets = translationLanguage.map {
            DictationTranslationSettings.targetChoices(
                current: $0,
                dictation: choices,
                preferred: Locale.preferredLanguages,
                supported: translationLanguages
            )
        } ?? []
        if viewModel.translationTargetChoices != targets { viewModel.translationTargetChoices = targets }
        listTranslationLanguagesIfNeeded()
    }

    /// Apple's translation languages (minimal identifiers), listed once per keyboard process
    /// so the Hex key menu offers only targets Apple can translate into.
    private static var translationLanguages: [String]?
    private static var didListTranslationLanguages = false

    private func listTranslationLanguagesIfNeeded() {
        guard #available(iOS 26.0, *), hasFullAccess, mayRunOptionalWork, !Self.didListTranslationLanguages else { return }
        Self.didListTranslationLanguages = true
        Task { [weak self] in
            Self.translationLanguages = await DictationTranslator.supportedTargets()
            self?.languageSignature = nil
            self?.syncLanguageState()
        }
    }

    /// Asks Apple Speech which languages it has and what Automatic picks, so the switch can
    /// offer them before Hex has listed them.
    private func listDictationLanguagesIfNeeded() {
        guard #available(iOS 26.0, *), hasFullAccess, !Self.didListDictationLanguages else { return }
        Self.didListDictationLanguages = true
        Task { [weak self] in
            _ = await AppleSpeechLanguages.options()
            _ = await AppleSpeechLanguages.automatic()
            self?.languageSignature = nil
            self?.syncLanguageState()
        }
    }

    private func refreshColdStartURL(now: TimeInterval, force: Bool) {
        let bucket = Int(now / 2.0)
        guard force || bucket != lastURLRefreshBucket else { return }
        lastURLRefreshBucket = bucket
        mountSurface()

        let request: KeyboardLaunchRequest
        if bridge.isModelInstalled {
            request = .startRecording(
                jobID: coldStartJobID,
                requestedAt: now,
                style: bridge.style
            )
        } else {
            request = .startSession(requestedAt: now)
        }
        viewModel.coldStartURL = request.url
    }

    private func updateKeyboardTraits() {
        let globe = needsInputModeSwitchKey
        if viewModel.needsGlobeKey != globe {
            viewModel.needsGlobeKey = globe
        }
        // No interface style override: iOS already gives the keyboard the field's appearance
        // (a field that asks for a dark keyboard gets dark traits in light mode, like the system
        // keyboard), while the document proxy's `keyboardAppearance` can go stale.
        // Where return sends, Settings › Keyboard decides whether the key sends or breaks the line.
        let sends = textDocumentProxy.returnKeyType == .send
        viewModel.returnKeyHasAlternate = sends
        let nextReturn = ReturnKeyStyle(sends && !CloudSettings().returnSends ? .default : textDocumentProxy.returnKeyType)
        if viewModel.returnKey != nextReturn {
            viewModel.returnKey = nextReturn
        }
        let returnOn = ReturnKeyStyle.isEnabled(
            automatically: textDocumentProxy.enablesReturnKeyAutomatically,
            hasText: textDocumentProxy.hasText
        )
        if viewModel.returnKeyEnabled != returnOn {
            viewModel.returnKeyEnabled = returnOn
        }
        let punctuation = CloudSettings().barPunctuationKeys
        if viewModel.barPunctuation != punctuation {
            viewModel.barPunctuation = punctuation
        }
        // As the full keyboard's emoji key: fields that take any text.
        let takesEmoji: Bool = {
            guard case .keys(let kind, _) = KeyboardFieldRouting.route(for: textDocumentProxy.keyboardType), kind.takesWords else { return false }
            return textDocumentProxy.keyboardType != .asciiCapable
        }()
        let showsEmoji = FullKeyboardSettings().emojiKey && takesEmoji
        if viewModel.showsEmojiKey != showsEmoji {
            viewModel.showsEmojiKey = showsEmoji
        }
    }

    /// In-keyboard dictation starts listening as the finger lands on the Hex key, not when the
    /// touch has become a tap (on lifting) or a hold (0.35 s): both keep that capture, and a
    /// slide to the menu or a cancelled touch drops it (`onHexKeyAbandon`). The same checks as
    /// the Hex key's own choice of in-keyboard dictation; a warm Hex session records instead.
    private func hexKeyPressed(at time: TimeInterval) {
        hexKeyPressedAt = time
        guard viewModel.route == .inKeyboard,
              viewModel.stagePhase == .idle || viewModel.stagePhase == .failed else { return }
        localDictation.arm(in: view, microphone: bridge.microphone, pressedAt: time)
    }

    /// The touch-down that led to this start, if it was the Hex key's in the last 2 s.
    private func takeHexKeyPress() -> TimeInterval? {
        defer { hexKeyPressedAt = nil }
        guard let at = hexKeyPressedAt, Date().timeIntervalSince1970 - at < 2 else { return nil }
        return at
    }

    private func startWarmDictation() {
        let now = Date().timeIntervalSince1970
        guard viewModel.hasFullAccess, viewModel.currentSnapshot.isAvailable(at: now) else { return }
        // A warm session that came up since touch-down records instead.
        localDictation.discard(reason: "warm session")
        let jobID = UUID().uuidString
        warmStartTimeline = WarmStartTimeline(jobID: jobID, pressedAt: takeHexKeyPress() ?? now, sentAt: now)
        viewModel.setPendingCommand(
            KeyboardViewModel.PendingCommand(kind: .start, jobID: jobID, sentAt: now),
            now: now,
            animated: true
        )
        bridge.send(.start, jobID: jobID, style: viewModel.style, sentAt: now)
    }

    private func stopWarmDictation() {
        let now = Date().timeIntervalSince1970
        guard let jobID = viewModel.currentSnapshot.jobID ?? viewModel.pendingCommand?.jobID else { return }
        viewModel.setPendingCommand(
            KeyboardViewModel.PendingCommand(kind: .stop, jobID: jobID, sentAt: now),
            now: now,
            animated: true
        )
        bridge.send(.stop, jobID: jobID, style: viewModel.style, sentAt: now)
    }

    private func cancelWarmDictation() {
        let now = Date().timeIntervalSince1970
        guard let jobID = viewModel.currentSnapshot.jobID ?? viewModel.pendingCommand?.jobID else { return }
        viewModel.setPendingCommand(
            KeyboardViewModel.PendingCommand(kind: .cancel, jobID: jobID, sentAt: now),
            now: now,
            animated: true
        )
        bridge.send(.cancel, jobID: jobID, style: viewModel.style, sentAt: now)
    }
}

/// The Chinese keyboard's host. Its top row is the bar's until candidates are in it: touches
/// there go through to the bar under it.
final class NineKeyHost: UIHostingController<NineKeyView> {
    var passesTop: () -> CGFloat = { 0 }

    override func loadView() {
        super.loadView()
        let hosted = view!
        hosted.backgroundColor = .clear
        let through = NineKeyThroughView()
        through.passesTop = { [weak self] in self?.passesTop() ?? 0 }
        hosted.translatesAutoresizingMaskIntoConstraints = true
        hosted.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        through.addSubview(hosted)
        view = through
    }
}

private final class NineKeyThroughView: UIView {
    var passesTop: () -> CGFloat = { 0 }

    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.first?.frame = bounds
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        point.y < passesTop() ? nil : super.hitTest(point, with: event)
    }
}
