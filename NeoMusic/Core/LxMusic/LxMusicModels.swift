import Foundation

/// Music sources supported by LX Music (落雪音乐) source scripts.
enum LxSourceKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case kw, kg, tx, wy, mg, local

    var id: String { rawValue }

    var title: String {
        switch self {
        case .kw: "酷我音乐"
        case .kg: "酷狗音乐"
        case .tx: "QQ音乐"
        case .wy: "网易云音乐"
        case .mg: "咪咕音乐"
        case .local: "本地音乐"
        }
    }

    /// Sources whose catalog (search / hot keywords) is built into NeoMusic.
    static let catalogSources: [LxSourceKey] = [.kw, .tx, .kg, .mg]

    var supportsBuiltInCatalog: Bool { Self.catalogSources.contains(self) }
}

/// Playback qualities understood by LX Music sources and our catalog.
enum LxMusicQuality: String, Codable, CaseIterable, Sendable, Identifiable {
    case k128 = "128k"
    case k320 = "320k"
    case flac
    case flac24bit

    var id: String { rawValue }

    var title: String {
        switch self {
        case .k128: "标准"
        case .k320: "高品质"
        case .flac: "无损"
        case .flac24bit: "高解析度无损"
        }
    }

    var detailTitle: String {
        switch self {
        case .k128: "128k"
        case .k320: "320k"
        case .flac: "FLAC"
        case .flac24bit: "FLAC 24bit"
        }
    }

    var isLosslessOrHigher: Bool { self == .flac || self == .flac24bit }

    var rank: Int {
        switch self {
        case .k128: 0
        case .k320: 1
        case .flac: 2
        case .flac24bit: 3
        }
    }

    /// Qualities to try before giving up, highest first.
    static func fallbacks(for quality: LxMusicQuality) -> [LxMusicQuality] {
        allCases.filter { $0.rank <= quality.rank }.sorted { $0.rank > $1.rank }
    }

    static func parse(_ raw: String?) -> LxMusicQuality? {
        guard let raw else { return nil }
        switch raw.lowercased() {
        case "128k", "128": return .k128
        case "320k", "320", "hq": return .k320
        case "flac": return .flac
        case "flac24bit", "flac24bits", "hires", "hi-res", "sq": return .flac24bit
        default: return nil
        }
    }
}

/// A minimal JSON value used to pass values across the JavaScript boundary and to persist them.
indirect enum LxJSON: Codable, Equatable, Sendable {
    case object([String: LxJSON])
    case array([LxJSON])
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(_ value: Any) {
        switch value {
        case let dictionary as [String: Any]:
            self = .object(dictionary.mapValues { LxJSON($0) })
        case let dictionary as [NSString: Any]:
            var converted: [String: LxJSON] = [:]
            for (key, item) in dictionary { converted[String(key)] = LxJSON(item) }
            self = .object(converted)
        case let array as [Any]:
            self = .array(array.map { LxJSON($0) })
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .bool(number.boolValue)
            } else if number.doubleValue.isFinite {
                self = .number(number.doubleValue)
            } else {
                self = .null
            }
        case let value as Bool:
            self = .bool(value)
        case let value as Int:
            self = .number(Double(value))
        case let value as Int64:
            self = .number(Double(value))
        case let value as Double:
            self = value.isFinite ? .number(value) : .null
        case let value as String:
            self = .string(value)
        case is NSNull:
            self = .null
        default:
            self = .null
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([LxJSON].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: LxJSON].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .object(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .bool(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    var dictionary: [String: LxJSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var array: [LxJSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var stringValue: String? {
        switch self {
        case .string(let value):
            return value
        case .number(let value):
            if value.isFinite, value == value.rounded(), abs(value) < 1e15 { return String(Int64(value)) }
            return String(value)
        default:
            return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value): value
        case .number(let value): value != 0
        case .string(let value): value == "true" || value == "1"
        default: nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let value): value
        case .string(let value): Double(value)
        default: nil
        }
    }

    var intValue: Int? {
        if case .number(let value) = self, value.isFinite { return Int(value) }
        if case .string(let value) = self { return Int(value) }
        return nil
    }

    subscript(key: String) -> LxJSON? {
        dictionary?[key]
    }

    subscript(index: Int) -> LxJSON? {
        guard let array, array.indices.contains(index) else { return nil }
        return array[index]
    }

    var foundationValue: Any {
        switch self {
        case .object(let value): value.mapValues(\.foundationValue)
        case .array(let value): value.map(\.foundationValue)
        case .string(let value): value
        case .number(let value): value
        case .bool(let value): value
        case .null: NSNull()
        }
    }

    func jsonString() -> String? {
        switch self {
        case .object, .array:
            guard JSONSerialization.isValidJSONObject(foundationValue),
                  let data = try? JSONSerialization.data(withJSONObject: foundationValue, options: [.fragmentsAllowed]),
                  let text = String(data: data, encoding: .utf8) else { return nil }
            return text
        case .string(let value):
            guard let data = try? JSONSerialization.data(withJSONObject: [value]),
                  let text = String(data: data, encoding: .utf8), text.count >= 2 else { return nil }
            return String(text.dropFirst().dropLast())
        case .number(let value):
            return value.isFinite ? String(value) : "null"
        case .bool(let value):
            return value ? "true" : "false"
        case .null:
            return "null"
        }
    }

    static func parse(_ text: String) -> LxJSON? {
        guard let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return LxJSON(value)
    }

    static func parse(_ data: Data) -> LxJSON? {
        guard let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        return LxJSON(value)
    }
}

/// Header metadata declared in the leading `/** ... */` comment of an LX Music source script.
struct LxScriptMetadata: Codable, Equatable, Sendable {
    let name: String
    var description: String?
    var version: String?
    var author: String?
    var homepage: String?

    static func parse(from script: String) -> LxScriptMetadata? {
        var body = script
        if body.hasPrefix("\u{FEFF}") { body.removeFirst() }
        let trimmed = body.drop { $0.isWhitespace || $0.isNewline }
        guard trimmed.hasPrefix("/*") else { return nil }
        guard let end = trimmed.range(of: "*/") else { return nil }
        let header = trimmed[trimmed.startIndex..<end.lowerBound]
        var fields: [String: String] = [:]
        for rawLine in header.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("*") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("@") else { continue }
            let content = line.dropFirst()
            let parts = content.split(maxSplits: 1, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count >= 1 else { continue }
            let key = String(parts[0]).lowercased()
            let value = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
            fields[key] = value
        }
        guard let name = fields["name"]?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        func clean(_ value: String?) -> String? {
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return LxScriptMetadata(
            name: String(name.prefix(40)),
            description: clean(fields["description"]).map { String($0.prefix(120)) },
            version: clean(fields["version"]),
            author: clean(fields["author"]),
            homepage: clean(fields["homepage"])
        )
    }
}

/// What a script's `inited` event declares for one music source.
struct LxSourceCapabilities: Codable, Equatable, Sendable {
    let actions: [String]
    let qualitys: [LxMusicQuality]

    static let musicURL = "musicUrl"
    static let lyric = "lyric"
    static let pic = "pic"

    func supports(_ action: String) -> Bool { actions.contains(action) }
}

struct LxStoredScript: Codable, Equatable, Identifiable, Sendable {
    let id: String
    var metadata: LxScriptMetadata
    let scriptFileName: String
    let importedAt: Date
    var sourceURL: String?
    var enabled: Bool
    var capabilities: [String: LxSourceCapabilities]
}

struct LxSongScriptInfo: Codable, Equatable, Sendable {
    let source: String
    let songmid: String
    let songId: String?
    let copyrightId: String?
    let albumId: String?
    let lrcUrl: String?
}

/// A song discovered through the built-in LX catalog and resolved by LX source scripts.
struct LxMusicSong: Codable, Equatable, Sendable, Identifiable {
    let source: LxSourceKey
    let songmid: String
    var name: String
    var singer: String
    var albumName: String
    var albumId: String?
    var duration: TimeInterval
    var artworkURL: URL?
    var qualities: [LxMusicQuality]
    /// Extra fields scripts expect in `musicInfo` (hash, copyrightId, strMediaMid…).
    var extras: [String: LxJSON]
    /// Raw `musicInfo` object handed to source scripts.
    var musicInfo: LxJSON

    var id: String { "lx:\(source.rawValue):\(songmid)" }

    var availableQualities: [LxMusicQuality] {
        qualities.isEmpty ? [.k128] : qualities.sorted { $0.rank > $1.rank }
    }

    var intervalText: String { Self.formatDuration(duration) }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds.rounded()))
        let minutes = value / 60
        let remainder = value % 60
        let minuteText = minutes < 10 ? "0\(minutes)" : "\(minutes)"
        let secondText = remainder < 10 ? "0\(remainder)" : "\(remainder)"
        return minuteText + ":" + secondText
    }

    static func parseDuration(_ text: String?) -> TimeInterval {
        guard let text else { return 0 }
        let parts = text.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return 0 }
        var seconds = 0.0
        for part in parts { seconds = seconds * 60 + part }
        return seconds
    }
}


extension LxMusicSong {
    private static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    var canMatchRecording: Bool {
        source.supportsBuiltInCatalog && duration.isFinite && duration > 0 &&
        !Self.normalized(name).isEmpty && !["", "未知歌手", "未知艺人", "unknown", "unknown artist", "群星"].contains(Self.normalized(singer))
    }

    /// Never remove edition markers from a title or substitute a different performer.
    func matchingRecordings(in songs: [Self], platforms: [LxSourceKey]) -> [Self] {
        guard canMatchRecording else { return [] }
        let title = Self.normalized(name), artist = Self.normalized(singer), album = Self.normalized(albumName)
        let editions = ["现场", "演唱会", "伴奏", "翻唱", "纯音乐", "live", "remix", "instrumental", "acoustic", "karaoke"]
        let matches = songs.filter { candidate in
            candidate.source != source && platforms.contains(candidate.source) &&
            candidate.duration > 0 && abs(duration - candidate.duration) <= 2 &&
            Self.normalized(candidate.name) == title && Self.normalized(candidate.singer) == artist &&
            !editions.contains { marker in
                album.contains(marker) != Self.normalized(candidate.albumName).contains(marker)
            }
        }
        func albumMatches(_ song: Self) -> Bool {
            !album.isEmpty && Self.normalized(song.albumName) == album
        }
        let sorted = matches.sorted {
            if albumMatches($0) != albumMatches($1) { return albumMatches($0) }
            return abs(duration - $0.duration) < abs(duration - $1.duration)
        }
        var seen = Set<LxSourceKey>()
        return sorted.filter { seen.insert($0.source).inserted }
    }
}
