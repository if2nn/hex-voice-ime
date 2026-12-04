import SwiftUI

/// Home › Release notes: what each version changed, newest first. Every release adds its
/// entry here and raises `MARKETING_VERSION` in project.yml: the third number for fixes, the
/// second for features, the first for a rework.
struct ChangelogPage: View {
    struct Release {
        let version: String
        let date: String
        let changes: [String]
    }

    static let releases: [Release] = [
        Release(version: "1.4", date: "2026-12-04", changes: [
            "九宫格：整句按前后词搭配选词，一次最多可输入 160 键（原来 40 键后丢字）；模糊拼音不再抢正常拼写的词",
            "九宫格：顶栏与听写栏一致（听写、AI 编辑、剪贴板、风格、logo）；候选里直接给出英文单词",
            "听写：实时结果直接写进输入框（首页 › 听写 可改回显示在键盘上方或关闭）",
            "听写：点下开始的同时连接 Soniox，缩短出字等待",
            "风格改为 原生 / 精修 / 笔记：原生不经过大模型；没配大模型时精修、笔记不可选；每次显示是否真的调用了大模型",
            "点键盘左侧 logo 打开 Hex，不再开始听写",
            "回车键可设为「换行」或「发送」：发送时为蓝色，长按是另一种",
            "同传字幕可保存音频（默认关），可回放、导出、设保留天数、清空",
            "新增会议录音：后台持续录音识别，灵动岛和锁屏卡可停止，结果进每日记录",
            "各项 key 和地址另存一份在钥匙串：覆盖更新或重装后自动恢复，主动清空的不会恢复",
            "请求系统隐藏自带听写键；设置里附手动关闭的路径",
            "新增更新日志和功能使用统计（只在本机记次数）；版本号改为 1.x",
        ]),
        Release(version: "1.3", date: "2026-12-04", changes: [
            "新增中文九宫格拼音：整句输入、模糊拼音、记住选过的词",
            "新增 Jev 候选重排和从每日记录里找人名、术语入词库（默认关）",
            "键盘语言只留中文和英文",
        ]),
        Release(version: "1.2", date: "2026-12-04", changes: [
            "风格走大模型，提示词可改；✦ 按钮用语音修改上一段",
            "新增剪贴板历史和收藏",
            "标点键可自定义；删除键上滑清空，可撤销",
            "自动拉取模型列表，可选思考档位",
            "同传字幕并入首页，和键盘共用一个 key 入口；去掉隐私政策、反馈等链接",
        ]),
        Release(version: "1.1", date: "2026-12-04", changes: [
            "并入 Dual：同传字幕和录屏转录，共用 Soniox key 和每日记录",
            "修正画中画退出中断、录屏掉线、SRT 乱序",
        ]),
        Release(version: "1.0", date: "2026-12-04", changes: [
            "基于 Hex 的 iOS 语音输入法：键盘内录音，不跳转主 App",
            "Soniox 实时中英混合识别；OpenAI 兼容的语音识别和大模型后处理",
            "每日记录、导出和 webhook",
        ]),
    ]

    private var installed: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? ""
        let build = info?["CFBundleVersion"] as? String ?? ""
        return "\(version) (\(build))"
    }

    /// What was used and how often, so what never was can go in the next release.
    private var usage: some View {
        SettingsCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(verbatim: "功能使用统计")
                        .font(.body.weight(.medium))
                        .foregroundStyle(HexTheme.textBase)
                    Spacer()
                    Button {
                        UIPasteboard.general.string = "Hex \(installed)\n" + FeatureUsage.report()
                    } label: {
                        Text(verbatim: "复制")
                    }
                    .font(.subheadline)
                }
                Text(verbatim: "只在本机记次数和最后使用日期，不记内容，不上传。")
                    .font(.footnote)
                    .foregroundStyle(HexTheme.textMuted)
                ForEach(FeatureUsage.records(), id: \.feature) { item in
                    HStack {
                        Text(verbatim: item.feature.title)
                            .foregroundStyle(item.record == nil ? HexTheme.textMuted : HexTheme.textBase)
                        Spacer()
                        Text(verbatim: item.record.map { "\($0.count) 次 · \($0.last)" } ?? "没用过")
                            .foregroundStyle(HexTheme.textMuted)
                    }
                    .font(.subheadline)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    var body: some View {
        SettingsPageScaffold(title: "Release notes") {
            Text(verbatim: "当前版本 \(installed)")
                .font(.footnote)
                .foregroundStyle(HexTheme.textMuted)
            usage
            ForEach(Self.releases, id: \.version) { release in
                SettingsCard {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: release.version)
                                .font(.body.weight(.medium))
                                .foregroundStyle(HexTheme.textBase)
                            Spacer()
                            Text(verbatim: release.date)
                                .font(.footnote)
                                .foregroundStyle(HexTheme.textMuted)
                        }
                        ForEach(release.changes, id: \.self) { change in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: "·").foregroundStyle(HexTheme.textMuted)
                                Text(verbatim: change)
                                    .font(.subheadline)
                                    .foregroundStyle(HexTheme.textBase)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
