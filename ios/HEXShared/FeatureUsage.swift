import Foundation

/// How often each feature is used, kept on this iPhone only (Home › Release notes shows it):
/// a count and the day it was last used, never what was said or typed. A feature nobody
/// used by the next release is one to take out.
nonisolated enum FeatureUsage: String, CaseIterable {
    case dictation, liveTyping, voiceEdit, clipboardPanel, clipboardInsert
    case nineKey, nineKeyDictation, voiceKeyboard, englishKeyboard, styleNative, stylePolished, styleNotes
    case returnHeld, logo, jevRerank, jevWords, clipboardRework
    case captions, meeting, journalExport, webhook

    var title: String {
        switch self {
        case .dictation: "听写"
        case .liveTyping: "听写实时写入输入框"
        case .voiceEdit: "AI 语音编辑"
        case .clipboardPanel: "打开剪贴板"
        case .clipboardInsert: "从剪贴板插入"
        case .nineKey: "切到中文九宫格"
        case .voiceKeyboard: "切到语音键盘"
        case .englishKeyboard: "切到英文键盘"
        case .nineKeyDictation: "在九宫格里听写"
        case .styleNative: "选「原生」"
        case .stylePolished: "选「精修」"
        case .styleNotes: "选「笔记」"
        case .returnHeld: "长按回车"
        case .clipboardRework: "剪贴板交给大模型"
        case .logo: "点 logo 打开 Hex"
        case .jevRerank: "Jev 候选重排"
        case .jevWords: "Jev 找词入词库"
        case .captions: "同传字幕 / 录屏转录"
        case .meeting: "会议录音"
        case .journalExport: "导出每日记录"
        case .webhook: "推送 webhook"
        }
    }

    private static let key = "featureUsage"

    struct Record: Equatable {
        var count: Int
        var last: String
    }

    func count(defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup), on date: Date = Date()) {
        guard let defaults else { return }
        var all = defaults.dictionary(forKey: Self.key) ?? [:]
        let before = (all[rawValue] as? [String: Any])?["count"] as? Int ?? 0
        let day = date.formatted(.iso8601.year().month().day())
        all[rawValue] = ["count": before + 1, "last": day]
        defaults.set(all, forKey: Self.key)
    }

    static func records(defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup)) -> [(feature: FeatureUsage, record: Record?)] {
        let all = defaults?.dictionary(forKey: key) ?? [:]
        return allCases.map { feature in
            guard let stored = all[feature.rawValue] as? [String: Any], let count = stored["count"] as? Int else { return (feature, nil) }
            return (feature, Record(count: count, last: stored["last"] as? String ?? ""))
        }
        .sorted { ($0.record?.count ?? 0) > ($1.record?.count ?? 0) }
    }

    static func report(defaults: UserDefaults? = UserDefaults(suiteName: KeyboardBridge.appGroup)) -> String {
        records(defaults: defaults).map { item in
            item.record.map { "\(item.feature.title)：\($0.count) 次，最后 \($0.last)" } ?? "\(item.feature.title)：没用过"
        }.joined(separator: "\n")
    }
}
