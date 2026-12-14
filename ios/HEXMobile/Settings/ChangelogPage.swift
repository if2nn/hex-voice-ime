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
        Release(version: "2.2.0", date: "2026-12-14", changes: [
            "直播继续只用 Soniox；在已结束的字幕记录里，用已配大模型按句、多选、整场或只补漏译，支持上下文和术语表",
            "重译有进度、取消和失败重试。手改译文默认跳过，AI 建议对照采用、可撤销，实时版始终保留",
            "点句校订、复制、收藏；字幕历史全文搜索，按实时版或校订版导出原文、译文、双语 TXT 和 SRT",
            "保存过音频时，可点时间戳回听、循环单句和变速播放",
            "悬浮窗保留自动模式，增加长条至正方形六档画幅、八款主题、原译文独立字号和字重、三套可保存方案",
        ]),
        Release(version: "2.1.0", date: "2026-12-05", changes: [
            "剪贴板重做：顶上筛选（全部 / 置顶 / 自己的分组 / 链接 / 数字 / 邮箱）",
            "剪贴板：一条里的验证码、电话、单号单独给出，点一下只上屏数字",
            "剪贴板：每条的「⋯」里有拆词（按词 / 句 / 行点选后上屏）、去首尾空格、并成一行、大小写、只要数字",
            "剪贴板：「⋯」里可交给大模型翻译、总结、改写，先看结果再上屏（没配大模型时不可用）",
            "剪贴板：多选几条，按点选顺序一起上屏",
            "剪贴板：在 Hex 里可搜索、编辑内容，置顶的可起名字、分组（常用语）",
            "剪贴板：最近内容从 50 条扩到 200 条；可设保留 1 天 / 7 天 / 30 天 / 一直；验证码和密码 10 分钟后自动删除；可暂停记录",
            "语音键盘上打开剪贴板时，面板用打字键盘的高度，关掉后恢复",
        ]),
        Release(version: "2.0.1", date: "2026-12-05", changes: [
            "中文键盘打字不再飘：打拼音时按键不再被重新排一次（原来每行高度会变），按键位置永远不动",
            "中文键盘按下就出字（原来是抬手才出），两个拇指交替快打不丢键",
            "中英是一个打字键盘：英文键盘空格右边是「中」，中文键盘同一位置是「英」；英文键盘左上角的「中」去掉",
            "语音键盘上只有一个键盘按钮，回到上次用的中文或英文",
            "英文键盘的回车也跟随「换行 / 发送」设置，长按是另一种",
        ]),
        Release(version: "2.0", date: "2026-12-05", changes: [
            "三个键盘各自独立：语音键盘（小听写栏）、中文键盘、英文键盘。切换是整块替换，高度跟着变；顶栏右侧和键盘上都有切换键",
            "中文键盘换用 librime 引擎和万象词库：整句输入、选一段留一段重新算、左侧选拼音、简拼、模糊拼音、越用越准（用户词频存在本机）",
            "中文键盘可选九宫格或 26 键全拼（键盘上「全拼 / 九宫」键切换）；两种都能直接出英文，回车把字母原样上屏",
            "顶上一行两用：没打字时是功能栏，打拼音时换成候选词，不再空一行",
            "在中文键盘点麦克风：键盘高度不变，按键区变成录音页，结束或取消后回到原键盘",
            "删除键上滑清空、可撤销：语音、中文、英文三个键盘一致（英文键盘清空后再点一次删除键即撤销）",
            "功能栏按钮加大点击范围；logo 在三个键盘上都在，点它打开 Hex",
            "会议录音：修复实时活动（灵动岛、锁屏卡）开始后立刻被关掉；没出现时在页面上写明原因（扩展被签名工具去掉、系统里关了实时活动、系统报错）",
            "英文键盘上的「中」和语音切换键不再盖住候选词",
            "去掉旧的自写拼音引擎和词频表",
        ]),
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
