// SPDX-License-Identifier: GPL-3.0-only
// Adapted from cwuom/NeriPlayer, LyricCreditFilter.kt, 8b6764d71682d5d51554f07d2380915e7720ffc9.
// 2026-12-31: Swift port for FrontAM. Return source indices and recognize structured JSON metadata.
// FrontAM 1deeb57 compatibility copy until the pinned package exposes these rules.
import Foundation

nonisolated enum LyricsCreditFilter {
    enum Kind {
        case blank, credit, likely, weak, notice, promotion, lyric
        var strong: Bool { self == .credit || self == .notice }
    }

    static func filterPlainText(_ text: String) -> String {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        let hidden = creditLineIndices(inTexts: lines)
        guard !hidden.isEmpty else { return text }
        return lines.indices.filter { !hidden.contains($0) }.map { lines[$0] }
            .joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    /// Use original row indices so filtering never rewrites word clocks or translations.
    static func creditLineIndices(inTexts texts: [String]) -> Set<Int> {
        let kinds = classify(texts)
        var hidden = Set(kinds.indices.filter { kinds[$0] == .notice || kinds[$0] == .promotion })

        // A weak label can bridge two credits, but cannot extend a block into the song.
        func scan(_ indices: some Sequence<Int>) {
            var boundary: Int?
            for index in indices {
                let kind = kinds[index]
                if kind == .lyric { break }
                if kind.strong || (kind == .likely && boundary != nil) { boundary = index }
            }
            guard let boundary else { return }
            for index in indices {
                hidden.insert(index)
                if index == boundary { break }
            }
        }
        scan(kinds.indices)
        scan(kinds.indices.reversed())
        guard kinds.indices.contains(where: { !hidden.contains($0) && kinds[$0] != .blank }) else { return [] }
        return hidden
    }

    static func classify(_ texts: [String]) -> [Kind] {
        var kinds = texts.map(classifyLine)
        if kinds.first == .lyric, texts[0].trimmingCharacters(in: .whitespacesAndNewlines).utf16.count <= 40,
           (kinds.count > 2 && kinds[1].strong && kinds[2].strong) || matches(titleSeparator, texts[0]) {
            kinds[0] = .weak
        }
        return kinds
    }

    static func classifyLine(_ text: String) -> Kind {
        var line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = line.first else { return .blank }
        if first == "{", line.last == "}",
           (try? JSONSerialization.jsonObject(with: Data(line.utf8))) is [String: Any] { return .notice }
        let lower = line.lowercased()
        if noticePhrases.contains(where: lower.contains) || matches(noticePrefix, lower) { return .notice }
        if matches(promotion, lower) { return .promotion }
        if let closing = brackets[first], line.last == closing, line.count > 2 {
            line = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let split = line.firstIndex(where: { $0 == ":" || $0 == "：" }),
           (1...40).contains(line[..<split].utf16.count),
           !line[line.index(after: split)...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let role = line[..<split].trimmingCharacters(in: .whitespacesAndNewlines)
            if isCreditRolePrefix(role) { return .credit }
            guard !partMarkers.contains(role.lowercased()), matches(genericRole, role) else { return .lyric }
            return cjkRoles.contains { $0.count > 1 && (role.hasPrefix($0) || role.hasSuffix($0)) } ? .likely : .weak
        }
        guard let match = englishBy.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range(at: 1), in: line) else { return .lyric }
        let words = line[range].lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard words.allSatisfy({ englishRoles.contains($0) || stopWords.contains($0) }) else { return .lyric }
        return words.contains(where: strictByRoles.contains) ? .credit : .weak
    }

    static func isCreditRolePrefix(_ role: String) -> Bool {
        let normalized = role.lowercased().replacingOccurrences(of: "b站", with: " bilibili ")
        // Vocal synth credits can be split by per-word spacing, e.g. “词曲编 调”.
        // Match complete labels only; individual 编 and 调 are ambiguous.
        if synthRoles.contains(normalized.filter({ !$0.isWhitespace && !"/／、&＆·・+".contains($0) })) {
            return true
        }
        guard matches(roleCharacters, normalized) else { return false }
        let tokens = roleToken.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized))
        guard tokens.count <= 8 else { return false }
        let words = tokens.compactMap { Range($0.range, in: normalized).map { String(normalized[$0]) } }
            .filter { !stopWords.contains($0) }
        return !words.isEmpty && words.allSatisfy { englishRoles.contains($0) || isCompoundRole($0) }
    }

    // Accept a compound only when dictionary words cover the entire token.
    private static func isCompoundRole(_ token: String) -> Bool {
        let chars = Array(token)
        var reachable = [true] + Array(repeating: false, count: chars.count)
        for start in chars.indices where reachable[start] {
            for end in (start + 1)...min(start + 5, chars.count) where cjkRoles.contains(String(chars[start..<end])) {
                reachable[end] = true
            }
        }
        return reachable[chars.count]
    }

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static let brackets = Dictionary(uniqueKeysWithValues: zip("【[(（「『〖<《", "】])）」』〗>》"))
    private static let roleCharacters = try! NSRegularExpression(pattern: #"^[a-z\u4e00-\u9fff\u3400-\u4dbf\uac00-\ud7a3 \u3000/／&＆·・.\-、,，|+_]+$"#)
    private static let roleToken = try! NSRegularExpression(pattern: #"[a-z]+|[\u4e00-\u9fff\u3400-\u4dbf\uac00-\ud7a3]+"#)
    private static let genericRole = try! NSRegularExpression(pattern: #"^\p{L}[\p{L} /]{0,11}$"#)
    private static let englishBy = try! NSRegularExpression(pattern: #"(?i)^([A-Za-z][A-Za-z&/ ]{1,40}?)\s+by\s*[:：\-]?\s+\S.*$"#)
    private static let titleSeparator = try! NSRegularExpression(pattern: #"\s[-–—]\s"#)
    private static let noticePrefix = try! NSRegularExpression(pattern: #"^(?:©|℗|copyright\s*(?:©|\(c\)))"#)
    private static let promotion = try! NSRegularExpression(pattern: [
        #"未经.{0,12}(?:许可|授权|同意|允许).*?(?:不得|禁止|请勿|翻唱|盗版)"#,
        #"本作品声明.*?著作权权利保留.*?不得"#,
        #"本作品[^\s\p{P}]{0,20}授权"#,
        #"^[\p{P}\s]*(?:本(?:歌曲|单曲|专辑|录音))?已获得[^\s\p{P}]{0,20}授权"#,
        #"版权所有\s*未经\s*许可\s*请勿\s*使用"#,
        #"本字幕由\s*tme\s*ai\s*技术生成"#,
        #"部分素材源自网络"#,
        #"酷我音乐.*?特别出品"#,
        #"酷狗.*?星曜计划"#,
        #"星曜计划.*?企划"#,
        #"酷狗.*?国潮"#,
        #"听国潮.*?酷狗"#,
        #"酷狗音乐.*?就是歌多"#,
        #"万物皆可\s*dj.{0,2}企划"#,
        #"听\s*dj\s*[,，]\s*到中国酷狗"#,
        #"本歌曲来自.{0,2}飓风计划"#,
        #"10亿现金激励.{0,2}千亿流量扶持"#,
        #"此歌曲由\s*vemus\s*未音\s*app"#,
        #"^[\p{P}\s]*(?:酷狗(?:音乐)?\s*)?黑胶复刻(?:版|计划)?[\p{P}\s]*$"#,
        #"此歌曲为没有填词的纯音乐"#,
        #"纯音乐\s*[,，]?\s*请(?:您)?欣赏"#,
        #"想听的歌在评\s*论区"#,
    ].joined(separator: "|"))

    private static let synthRoles: Set<String> = [
        "词曲编", "词曲编调", "词曲调", "曲编调", "编调", "曲绘", "调教", "调校",
        "詞曲編", "詞曲編調", "詞曲調", "曲編調", "編調", "曲繪", "調教", "調校"
    ]

    private static let partMarkers: Set<String> = [
        "男", "女", "合", "齐", "全", "男女", "女男", "合唱", "独白", "旁白", "rap", "all", "both", "a", "b"
    ]

    private static let noticePhrases: [String] = [
        "未经著作权人", "未經著作權人", "不得翻唱", "不得翻录", "不得翻錄", "请勿翻唱", "請勿翻唱", "禁止翻唱",
        "严禁翻唱", "不得转载", "禁止转载", "不得商用", "禁止商用", "版权所有", "版權所有", "享有本翻译作品",
        "翻译作品的著作权", "歌词翻译由", "大模型提供", "歌词贡献者", "翻译贡献者", "all rights reserved",
        "unauthorized reproduction", "嚴禁翻唱", "不得轉載", "禁止轉載", "享有本翻譯作品", "翻譯作品的著作權",
        "歌詞翻譯由", "歌詞貢獻者", "翻譯貢獻者"
    ]

    private static let stopWords: Set<String> = [
        "by", "and", "of", "the", "feat", "ft", "featuring", "co", "with", "for"
    ]

    private static let strictByRoles: Set<String> = [
        "lyrics", "produced", "composed", "arranged", "mixed", "mastered", "recorded", "engineered", "programmed"
    ]

    private static let englishRoles: Set<String> = [
        "lyrics", "lyric", "lyricist", "lyricists", "words", "written", "writer", "writers", "composed", "composer",
        "composers", "composition", "music", "arranged", "arranger", "arrangers", "arrangement", "produced",
        "producer", "producers", "production", "executive", "vocal", "vocals", "vocalist", "backing", "background",
        "chorus", "harmony", "harmonies", "recorded", "recording", "engineer", "engineers", "engineered",
        "engineering", "assistant", "studio", "studios", "mixed", "mixing", "mix", "mixer", "mastered", "mastering",
        "master", "guitar", "guitars", "guitarist", "acoustic", "electric", "bass", "bassist", "drum", "drums",
        "drummer", "percussion", "keyboard", "keyboards", "keys", "piano", "pianist", "synth", "synthesizer",
        "strings", "string", "violin", "viola", "cello", "orchestra", "conductor", "programming", "programmed",
        "programmer", "editing", "editor", "edited", "tuning", "cover", "art", "artwork", "design", "designer",
        "director", "visual", "photography", "photographer", "op", "sp", "publisher", "publishing", "published",
        "label", "distribution", "distributed", "copyright", "special", "thanks", "supervisor", "coordinator",
        "manager", "marketing", "promotion", "planning", "planner", "presented", "original", "singer", "artist",
        "performed", "sound", "project", "video", "mv", "bilibili", "weibo", "wechat", "email", "contact", "qq",
        "douyin", "tiktok", "instagram", "youtube", "twitter"
    ]

    private static let cjkRoles: Set<String> = [
        "作词", "作詞", "作曲", "词曲", "詞曲", "填词", "填詞", "词", "詞", "曲", "歌", "作词人", "作詞人", "作曲人", "编曲人", "編曲人",
        "词作者", "曲作者", "作者", "歌词", "歌詞", "翻译", "翻譯", "校对", "校對",
        "编曲", "編曲", "编配", "編配", "配器", "编写", "編寫", "制作", "製作", "制作人", "製作人", "制作方", "製作方",
        "出品", "出品人", "出品方", "联合", "聯合", "发行", "發行", "发行方", "發行方", "出版", "版权", "版權",
        "版权方", "版權方", "授权", "授權", "代理", "统筹", "統籌", "策划", "策劃", "企划", "企劃", "监制", "監製",
        "总监", "總監", "总", "總", "执行", "執行", "艺人", "藝人", "经纪", "經紀", "宣传", "宣傳", "推广", "推廣",
        "宣发", "宣發", "宣推", "营销", "營銷", "市场", "市場", "商务", "商務", "合作", "媒介", "媒体", "媒體",
        "运营", "運營", "项目", "項目", "负责人", "負責人", "助理", "制片", "製片", "制片人", "製片人", "全网", "全網",
        "数字", "數字", "音乐", "音樂", "人声", "人聲", "和声", "和聲", "和音", "伴唱", "配唱", "演唱", "演唱者",
        "原唱", "歌手", "主唱", "录音", "錄音", "录音师", "錄音師", "录音棚", "錄音棚", "录音室", "錄音室", "录制",
        "錄製", "混音", "混音师", "混音師", "缩混", "縮混", "混缩", "混縮", "母带", "母帶", "处理", "處理", "工程", "工程师",
        "工程師", "后期", "後期", "编辑", "編輯", "修音", "调音", "調音", "音频", "音頻", "音效", "采样", "採樣",
        "编程", "編程", "节奏", "節奏", "鼓", "鼓手", "吉他", "吉他手", "贝斯", "貝斯", "贝司", "貝司", "键盘", "鍵盤",
        "钢琴", "鋼琴", "合成器", "弦乐", "弦樂", "絃樂", "弦乐团", "弦樂團", "絃樂團", "乐团", "樂團", "乐队", "樂隊", "管乐", "管樂",
        "铜管", "銅管", "木管", "打击乐", "打擊樂", "提琴", "小提琴", "中提琴", "大提琴", "长笛", "長笛", "萨克斯",
        "薩克斯", "小号", "小號", "古筝", "古箏", "二胡", "琵琶", "笛子", "竹笛", "唢呐", "嗩吶", "扬琴", "揚琴",
        "口琴", "手风琴", "手風琴", "指挥", "指揮", "首席", "演奏", "乐手", "樂手", "器乐", "器樂", "封面", "设计",
        "設計", "视觉", "視覺", "美术", "美術", "摄影", "攝影", "插画", "插畫", "海报", "海報", "视频", "視頻",
        "影像", "导演", "導演", "文案", "鸣谢", "鳴謝", "特别", "特別", "感谢", "感謝", "工作室", "公司", "厂牌",
        "廠牌", "监听", "監聽", "微博", "公众号", "公眾號", "抖音", "快手", "微信", "邮箱", "郵箱", "联系", "聯繫",
        "群", "羣", "작사", "작곡", "편곡", "보컬"
    ]
}
