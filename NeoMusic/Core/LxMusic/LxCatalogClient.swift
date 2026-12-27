import CryptoKit
import Foundation

extension LxMusicSong {
    static func make(source: LxSourceKey, songmid: String, name: String, singer: String,
                     albumName: String, albumId: String?, duration: TimeInterval,
                     artworkURL: URL?, qualities: [LxMusicQuality],
                     extras: [String: LxJSON] = [:]) -> LxMusicSong {
        let sorted = qualities.isEmpty ? [LxMusicQuality.k128] : Array(Set(qualities)).sorted { $0.rank > $1.rank }
        var typeDictionary: [String: LxJSON] = [:]
        let typeEntries: LxJSON = .array(sorted.map { quality in
            let key = quality.rawValue
            var fields: [String: LxJSON] = ["size": extras["typeSizes"]?[key] ?? .string("")]
            if let hash = extras["typeHashes"]?[key] { fields["hash"] = hash }
            typeDictionary[key] = .object(fields)
            fields["type"] = .string(key)
            return .object(fields)
        })
        var info: [String: LxJSON] = [
            "name": .string(name),
            "singer": .string(singer),
            "source": .string(source.rawValue),
            "songmid": extras["songmid"] ?? .string(songmid),
            "albumName": .string(albumName),
            "albumId": .string(albumId ?? ""),
            "interval": .string(formatDuration(duration)),
            "img": .string(artworkURL?.absoluteString ?? ""),
            "lrc": .null,
            "types": typeEntries,
            "_types": .object(typeDictionary),
            "typeUrl": .object([:])
        ]
        for (key, value) in extras where info[key] == nil { info[key] = value }
        return LxMusicSong(source: source, songmid: songmid, name: name, singer: singer,
                           albumName: albumName, albumId: albumId, duration: duration,
                           artworkURL: artworkURL, qualities: sorted, extras: extras,
                           musicInfo: .object(info))
    }
}

/// Built-in LX Music catalog: search, hot keywords and lyrics for kw/kg/tx/mg.
/// Custom source scripts only provide playback URLs (`musicUrl`), so the catalog lives here.
struct LxCatalogClient: Sendable {
    struct SearchPage: Sendable {
        let songs: [LxMusicSong]
        let hasMore: Bool
    }

    func searchPages(_ query: String, sources: [LxSourceKey], page: Int, limit: Int) async -> [Result<SearchPage, Error>] {
        typealias PageResult = Result<SearchPage, Error>
        return await withTaskGroup(of: (Int, PageResult).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    do {
                        let result = try await search(query: query, source: source, page: page, limit: limit)
                        return (index, .success(result))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            // Keep ties in catalog order regardless of network completion order.
            var results = [PageResult?](repeating: nil, count: sources.count)
            for await (index, result) in group { results[index] = result }
            return results.compactMap { $0 }
        }
    }

    static func ranked(_ songs: [LxMusicSong], keyword: String) -> [LxMusicSong] {
        let query = keyword.lowercased()
        func rank(_ song: LxMusicSong) -> Int {
            let name = song.name.lowercased()
            if name == query { return 0 }
            if name.hasPrefix(query) { return 1 }
            if name.contains(query) || song.singer.lowercased() == query { return 2 }
            return 3
        }
        return songs.sorted { rank($0) < rank($1) }
    }

    private static let userAgent = "Mozilla/5.0 (Linux; U; Android 11.0.0; zh-cn; MI 11 Build/OPR1.170623.032) AppleWebKit/534.30 (KHTML, like Gecko) Version/4.0 Mobile Safari/534.30"

    func search(query: String, source: LxSourceKey, page: Int = 1, limit: Int = 30) async throws -> SearchPage {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return SearchPage(songs: [], hasMore: false) }
        switch source {
        case .kw: return try await searchKuwo(keyword: keyword, page: page, limit: limit)
        case .kg: return try await searchKugou(keyword: keyword, page: page, limit: limit)
        case .tx: return try await searchQQ(keyword: keyword, page: page, limit: limit)
        case .mg: return try await searchMigu(keyword: keyword, page: page, limit: limit)
        case .wy, .local: throw LxMusicError.unsupportedSource(source.title)
        }
    }

    func hotKeywords(source: LxSourceKey) async throws -> [String] {
        switch source {
        case .kw: return try await hotKeywordsKuwo()
        case .kg: return try await hotKeywordsKugou()
        case .tx: return try await hotKeywordsQQ()
        case .mg: return try await hotKeywordsMigu()
        case .wy, .local: throw LxMusicError.unsupportedSource(source.title)
        }
    }

    /// Fetches a plain or LRC lyric for an online song. Translation is returned separately when available.
    func lyrics(for song: LxMusicSong) async throws -> (original: String, translation: String) {
        switch song.source {
        case .tx:
            return try await lyricsQQ(songmid: song.songmid)
        case .kw:
            return try await lyricsKuwo(songmid: song.songmid)
        case .mg:
            guard let url = song.extras["lrcUrl"]?.stringValue, let remote = URL(string: url) else {
                throw LxMusicError.unavailable("该歌曲没有可用的歌词")
            }
            let text = try await fetchText(URLRequest(url: remote))
            let cleaned = Self.decodeHTML(text)
            guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw LxMusicError.unavailable("该歌曲没有可用的歌词")
            }
            return (cleaned, "")
        default:
            throw LxMusicError.unavailable("该音乐源暂不支持自动获取歌词")
        }
    }

    // MARK: - KW (酷我)

    static func kuwoSearchRequest(keyword: String, page: Int, limit: Int) throws -> URLRequest {
        let encoded = Self.percentEncode(keyword)
        let urlText = "https://search.kuwo.cn/r.s?client=kt&all=\(encoded)&pn=\(max(0, page - 1))&rn=\(limit)&uid=794762570&ver=kwplayer_ar_9.2.2.1&vipver=1&show_copyright_off=1&newver=1&ft=music&cluster=0&strategy=2012&encoding=utf8&rformat=json&vermerge=1&mobi=1&issubtitle=1"
        guard let url = URL(string: urlText) else { throw LxMusicError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("Dalvik/2.1.0 (Linux; U; Android 9;)", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func searchKuwo(keyword: String, page: Int, limit: Int) async throws -> SearchPage {
        let request = try Self.kuwoSearchRequest(keyword: keyword, page: page, limit: limit)
        let body = try await fetchJSON(request)
        let rawList = body["abslist"]?.array ?? []
        let total = Self.intValue(body["TOTAL"]) ?? rawList.count
        var songs: [LxMusicSong] = []
        for item in rawList {
            guard let song = Self.kuwoSong(item) else { continue }
            songs.append(song)
        }
        return SearchPage(songs: songs, hasMore: page * limit < total)
    }

    static func kuwoSong(_ item: LxJSON) -> LxMusicSong? {
        guard let rid = item["MUSICRID"]?.stringValue, !rid.isEmpty else { return nil }
        let songmid = rid.replacingOccurrences(of: "MUSIC_", with: "")
        let name = decodeHTML(item["SONGNAME"]?.stringValue ?? "")
        guard !songmid.isEmpty, !name.isEmpty else { return nil }
        let singer = decodeHTML((item["ARTIST"]?.stringValue ?? "").replacingOccurrences(of: "&", with: "、"))
        let albumName = decodeHTML(item["ALBUM"]?.stringValue ?? "")
        let albumId = decodeHTML(item["ALBUMID"]?.stringValue ?? "")
        let duration = Self.doubleValue(item["DURATION"]) ?? 0
        let formats = item["N_MINFO"]?.stringValue ?? item["MINFO"]?.stringValue ?? ""
        let sizes = kuwoSizes(formats)
        let qualities = sizes.keys.compactMap(LxMusicQuality.init(rawValue:))
        let extras: [String: LxJSON] = [
            "typeSizes": .object(sizes),
            "songId": .string(songmid),
            "albumId": .string(albumId),
            "hash": .string("")
        ]
        return .make(source: .kw, songmid: songmid, name: name, singer: singer, albumName: albumName,
                     albumId: albumId.isEmpty ? nil : albumId, duration: duration,
                     artworkURL: nil, qualities: qualities, extras: extras)
    }

    private static func kuwoSizes(_ info: String) -> [String: LxJSON] {
        let qualities: [Int: LxMusicQuality] = [4000: .flac24bit, 2000: .flac, 320: .k320, 128: .k128]
        var sizes: [String: LxJSON] = [:]
        for part in info.split(separator: ";") {
            guard let bitrate = regexInt("bitrate:(\\d+)", in: String(part)),
                  let quality = qualities[bitrate] else { continue }
            let size = part.split(separator: ",").first { $0.hasPrefix("size:") }?.dropFirst(5)
            sizes[quality.rawValue] = .string(size?.uppercased() ?? "")
        }
        return sizes
    }

    // MARK: - KG (酷狗)

    private func searchKugou(keyword: String, page: Int, limit: Int) async throws -> SearchPage {
        let encoded = Self.percentEncode(keyword)
        let urlText = "https://songsearch.kugou.com/song_search_v2?keyword=\(encoded)&page=\(max(1, page))&pagesize=\(limit)&userid=0&clientver=&platform=WebFilter&filter=2&iscorrection=1&privilege_filter=0&area_code=1"
        guard let url = URL(string: urlText) else { throw LxMusicError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let body = try await fetchJSON(request)
        guard Self.intValue(body["error_code"]) == 0 else {
            throw LxMusicError.requestFailed(body["error_msg"]?.stringValue ?? "酷狗搜索失败")
        }
        let data = body["data"]
        let rawList = data?["lists"]?.array ?? []
        let total = Self.intValue(data?["total"]) ?? rawList.count
        var songs: [LxMusicSong] = []
        var seen = Set<String>()
        for item in rawList {
            for candidate in [item] + (item["Grp"]?.array ?? []) {
                guard let song = Self.kugouSong(candidate), seen.insert(song.songmid + ":" + (song.extras["hash"]?.stringValue ?? "")).inserted else { continue }
                songs.append(song)
            }
        }
        return SearchPage(songs: songs, hasMore: page * limit < total)
    }

    static func kugouSong(_ item: LxJSON) -> LxMusicSong? {
        guard let songmid = item["Audioid"]?.stringValue, !songmid.isEmpty else { return nil }
        let fileName = decodeHTML(item["OriSongName"]?.stringValue ?? "")
        guard !fileName.isEmpty else { return nil }
        let suffix = item["Suffix"]?.stringValue ?? ""
        let name = suffix.isEmpty ? fileName : "\(fileName) \(suffix)"
        var singerNames: [String] = []
        for singer in item["Singers"]?.array ?? [] {
            if let value = singer["name"]?.stringValue, !value.isEmpty { singerNames.append(value) }
        }
        let singer = decodeHTML(singerNames.joined(separator: "、"))
        let albumName = decodeHTML(item["AlbumName"]?.stringValue ?? "")
        let albumId = item["AlbumID"]?.stringValue
        let duration = Self.doubleValue(item["Duration"]) ?? 0
        let fileHash = item["FileHash"]?.stringValue ?? ""
        let formats: [(LxMusicQuality, String)] = [(.k128, ""), (.k320, "HQ"), (.flac, "SQ"), (.flac24bit, "Res")]
        var qualities: [LxMusicQuality] = []
        var typeHashes: [String: LxJSON] = [:]
        var typeSizes: [String: LxJSON] = [:]
        for (quality, prefix) in formats {
            guard let size = item[prefix + "FileSize"]?.doubleValue, size > 0,
                  let hash = item[prefix + "FileHash"]?.stringValue, !hash.isEmpty else { continue }
            qualities.append(quality)
            typeHashes[quality.rawValue] = .string(hash)
            typeSizes[quality.rawValue] = .string(String(format: "%.2fMB", size / 1_048_576))
        }
        let artwork = ["AlbumImage", "Image"].compactMap { key -> URL? in
            guard let value = item[key]?.stringValue else { return nil }
            return LxArtworkCache.coverURL(value.replacingOccurrences(of: "{size}", with: "500"), domain: "kugou.com")
        }.first
        let extras: [String: LxJSON] = [
            "songmid": item["Audioid"] ?? .string(songmid),
            "albumAudioId": item["MixSongID"] ?? .null,
            "typeSizes": .object(typeSizes),
            "hash": .string(fileHash),
            "albumId": .string(albumId ?? ""),
            "typeHashes": .object(typeHashes)
        ]
        return .make(source: .kg, songmid: songmid, name: name, singer: singer, albumName: albumName,
                     albumId: albumId, duration: duration, artworkURL: artwork, qualities: qualities, extras: extras)
    }

    // MARK: - TX (QQ音乐)

    private func searchQQ(keyword: String, page: Int, limit: Int) async throws -> SearchPage {
        let request = Self.qqSearchRequest(keyword: keyword, page: page, limit: limit)
        let body = try await fetchJSON(request)
        let response = body["music.search.SearchCgiService"] ?? body["req"]
        guard let data = response?["data"] else {
            let message = response?["msg"]?.stringValue ?? "QQ音乐搜索失败"
            throw LxMusicError.requestFailed(message)
        }
        let rawList = data["body"]?["song"]?["list"]?.array ?? []
        let total = Self.intValue(data["meta"]?["sum"]) ?? Self.intValue(data["meta"]?["total"]) ?? rawList.count
        var songs: [LxMusicSong] = []
        for item in rawList {
            guard let song = Self.qqSong(item) else { continue }
            songs.append(song)
        }
        return SearchPage(songs: songs, hasMore: page * limit < total)
    }

    static func qqSearchRequest(keyword: String, page: Int, limit: Int) -> URLRequest {
        let guid = randomHexString(length: 32).uppercased()
        let packet: LxJSON = .object([
            "comm": .object([
                "_channelid": .string("0"),
                "_os_version": .string("6.2.9200-2"),
                "ct": .string("19"),
                "cv": .string("2151"),
                "guid": .string(guid),
                "patch": .string("118"),
                "psrf_access_token_expiresAt": .number(0),
                "psrf_qqaccess_token": .string(""),
                "psrf_qqopenid": .string(""),
                "psrf_qqunionid": .string(""),
                "tmeAppID": .string("qqmusic"),
                "tmeLoginType": .number(0),
                "uin": .string("0"),
                "wid": .string("7223299733393904640")
            ]),
            "music.search.SearchCgiService": .object([
                "module": .string("music.search.SearchCgiService"),
                "method": .string("DoSearchForQQMusicDesktop"),
                "param": .object([
                    "grp": .number(1),
                    "num_per_page": .number(Double(limit)),
                    "page_num": .number(Double(page)),
                    "query": .string(keyword),
                    "remoteplace": .string("txt.newclient.top"),
                    "search_type": .number(0),
                    "searchid": .string(randomHexString(length: 32).uppercased() + String(format: "%05d", Int.random(in: 0..<100000)))
                ])
            ])
        ])
        let text = packet.jsonString() ?? "{}"
        let sign = zzcSign(text)
        var request = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musics.fcg?sign=\(sign)")!)
        request.httpMethod = "POST"
        request.httpBody = Data(text.utf8)
        request.setValue("QQMusic 14090508(android 12)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private static func zzcSign(_ text: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(text.utf8))
        let hash = digest.map { String(format: "%02x", $0) }.joined()
        let characters = Array(hash)
        // SHA-1 的十六进制字符串只有 0...39，原脚本中越界的字符不参与拼接。
        let part1Indexes = [23, 14, 6, 36, 16, 7, 19]
        let part2Indexes = [16, 1, 32, 12, 19, 27, 8, 5]
        let scrambleValues = [89, 39, 179, 150, 218, 82, 58, 252, 177, 52, 186, 123, 120, 64, 242, 133, 143, 161, 121, 179]
        guard characters.count >= 40 else { return hash }
        let part1 = part1Indexes.map { String(characters[$0]) }.joined()
        let part2 = part2Indexes.map { String(characters[$0]) }.joined()
        var bytes = [UInt8]()
        bytes.reserveCapacity(scrambleValues.count)
        for (index, value) in scrambleValues.enumerated() {
            let pair = String(characters[index * 2]) + String(characters[index * 2 + 1])
            let byte = UInt8(pair, radix: 16) ?? 0
            bytes.append(UInt8(value) ^ byte)
        }
        let raw = Data(bytes).base64EncodedString()
        let cleaned = String(raw.filter { $0 != "\\" && $0 != "/" && $0 != "+" && $0 != "=" })
        return "zzc\(part1)\(cleaned)\(part2)".lowercased()
    }

    private static func qqSong(_ item: LxJSON) -> LxMusicSong? {
        guard let file = item["file"], let mediaMid = file["media_mid"]?.stringValue, !mediaMid.isEmpty,
              let songmid = item["mid"]?.stringValue, !songmid.isEmpty else { return nil }
        let name = decodeHTML(item["title"]?.stringValue ?? item["name"]?.stringValue ?? "")
        guard !name.isEmpty else { return nil }
        var singerNames: [String] = []
        for singer in item["singer"]?.array ?? [] {
            if let value = singer["name"]?.stringValue, !value.isEmpty { singerNames.append(value) }
        }
        let singer = decodeHTML(singerNames.joined(separator: "、"))
        let albumMid = item["album"]?["mid"]?.stringValue ?? ""
        let albumName = decodeHTML(item["album"]?["name"]?.stringValue ?? "")
        let albumId = albumMid.isEmpty ? nil : albumMid
        let duration = Self.doubleValue(item["interval"]) ?? 0
        var qualities: [LxMusicQuality] = []
        if let value = Self.doubleValue(file["size_128mp3"]), value > 0 { qualities.append(.k128) }
        if let value = Self.doubleValue(file["size_320mp3"]), value > 0 { qualities.append(.k320) }
        if let value = Self.doubleValue(file["size_flac"]), value > 0 { qualities.append(.flac) }
        if let value = Self.doubleValue(file["size_hires"]), value > 0 { qualities.append(.flac24bit) }
        var artworkURL: URL?
        if !albumMid.isEmpty, albumMid != "空" {
            artworkURL = URL(string: "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumMid).jpg")
        } else if let firstSingerMid = item["singer"]?.array?.first?["mid"]?.stringValue, !firstSingerMid.isEmpty {
            artworkURL = URL(string: "https://y.gtimg.cn/music/photo_new/T001R500x500M000\(firstSingerMid).jpg")
        }
        let extras: [String: LxJSON] = [
            "songId": item["id"] ?? .null,
            "albumMid": .string(albumMid),
            "strMediaMid": .string(mediaMid),
            "hash": .string("")
        ]
        return .make(source: .tx, songmid: songmid, name: name, singer: singer, albumName: albumName,
                     albumId: albumId, duration: duration, artworkURL: artworkURL, qualities: qualities, extras: extras)
    }

    // MARK: - MG (咪咕)

    private func searchMigu(keyword: String, page: Int, limit: Int) async throws -> SearchPage {
        let timestamp = String(Int64(Date().timeIntervalSince1970 * 1000))
        let signSource = "\(keyword)6cdc72a439cef99a3418d2a78aa28c73yyapp2d16148780a1dcc7408e06336b98cfd50963B7AA0D21511ED807EE5846EC87D20\(timestamp)"
        let sign = Self.md5Hex(signSource)
        let switchValue = "%7B%22song%22%3A1%2C%22album%22%3A0%2C%22singer%22%3A0%2C%22tagSong%22%3A1%2C%22mvSong%22%3A0%2C%22bestShow%22%3A1%2C%22songlist%22%3A0%2C%22lyricSong%22%3A0%7D"
        let urlText = "https://jadeite.migu.cn/music_search/v3/search/searchAll?isCorrect=0&isCopyright=1&searchSwitch=\(switchValue)&pageSize=\(limit)&text=\(Self.percentEncode(keyword))&pageNo=\(max(1, page))&sort=0&sid=USS"
        guard let url = URL(string: urlText) else { throw LxMusicError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("A_music_3.6.1", forHTTPHeaderField: "uiVersion")
        request.setValue("963B7AA0D21511ED807EE5846EC87D20", forHTTPHeaderField: "deviceId")
        request.setValue(timestamp, forHTTPHeaderField: "timestamp")
        request.setValue(sign, forHTTPHeaderField: "sign")
        request.setValue("0146921", forHTTPHeaderField: "channel")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let body = try await fetchJSON(request)
        guard body["code"]?.stringValue == "000000" else {
            throw LxMusicError.requestFailed(body["info"]?.stringValue ?? "咪咕搜索失败")
        }
        let data = body["songResultData"]
        let total = Self.intValue(data?["totalCount"]) ?? 0
        var songs: [LxMusicSong] = []
        var seen = Set<String>()
        for group in data?["resultList"]?.array ?? [] {
            for item in group.array ?? [group] {
                guard let song = Self.miguSong(item), seen.insert(song.songmid).inserted else { continue }
                songs.append(song)
            }
        }
        return SearchPage(songs: songs, hasMore: page * limit < total)
    }

    private static func miguSong(_ item: LxJSON) -> LxMusicSong? {
        guard let songmid = item["songId"]?.stringValue, !songmid.isEmpty else { return nil }
        let copyrightId = item["copyrightId"]?.stringValue ?? ""
        let name = decodeHTML(item["name"]?.stringValue ?? "")
        guard !name.isEmpty else { return nil }
        var singerNames: [String] = []
        for singer in item["singerList"]?.array ?? [] {
            if let value = singer["name"]?.stringValue, !value.isEmpty { singerNames.append(value) }
        }
        let singer = decodeHTML(singerNames.joined(separator: "、"))
        let albumName = decodeHTML(item["album"]?.stringValue ?? "")
        let albumId = item["albumId"]?.stringValue
        let duration = Self.doubleValue(item["duration"]) ?? 0
        var qualities: [LxMusicQuality] = []
        var seenQualities = Set<LxMusicQuality>()
        for format in item["audioFormats"]?.array ?? [] {
            let type = format["formatType"]?.stringValue ?? ""
            let quality: LxMusicQuality? = switch type {
            case "PQ": LxMusicQuality.k128
            case "HQ": LxMusicQuality.k320
            case "SQ": LxMusicQuality.flac
            case "ZQ24": LxMusicQuality.flac24bit
            default: nil
            }
            if let quality, seenQualities.insert(quality).inserted { qualities.append(quality) }
        }
        var artworkText = item["img3"]?.stringValue ?? item["img2"]?.stringValue ?? item["img1"]?.stringValue ?? ""
        if !artworkText.isEmpty, !artworkText.hasPrefix("http") {
            artworkText = "https://d.musicapp.migu.cn" + (artworkText.hasPrefix("/") ? artworkText : "/" + artworkText)
        }
        if artworkText.hasPrefix("http://") {
            artworkText = "https://" + artworkText.dropFirst("http://".count)
        }
        let artworkURL = URL(string: artworkText)
        var extras: [String: LxJSON] = [
            "copyrightId": .string(copyrightId),
            "songId": .string(songmid)
        ]
        if let lrc = item["lrcUrl"]?.stringValue, !lrc.isEmpty { extras["lrcUrl"] = .string(lrc) }
        if let mrc = item["mrcurl"]?.stringValue, !mrc.isEmpty { extras["mrcUrl"] = .string(mrc) }
        if let trc = item["trcUrl"]?.stringValue, !trc.isEmpty { extras["trcUrl"] = .string(trc) }
        return .make(source: .mg, songmid: songmid, name: name, singer: singer, albumName: albumName,
                     albumId: albumId, duration: duration, artworkURL: artworkURL,
                     qualities: qualities, extras: extras)
    }

    // MARK: - Hot keywords

    private func hotKeywordsKuwo() async throws -> [String] {
        var request = URLRequest(url: URL(string: "http://hotword.kuwo.cn/hotword.s?prod=kwplayer_ar_9.3.0.1&corp=kuwo&newver=2&vipver=9.3.0.1&source=kwplayer_ar_9.3.0.1_40.apk&p2p=1&notrace=0&uid=0&plat=kwplayer_ar&rformat=json&encoding=utf8&tabid=1")!)
        request.setValue("Dalvik/2.1.0 (Linux; U; Android 9;)", forHTTPHeaderField: "User-Agent")
        let body = try await fetchJSON(request)
        return (body["tagvalue"]?.array ?? []).compactMap { $0["key"]?.stringValue }.map(Self.decodeHTML)
    }

    private func hotKeywordsQQ() async throws -> [String] {
        let payload: LxJSON = .object([
            "comm": .object([
                "ct": .string("19"), "cv": .string("1803"), "guid": .string("0"), "patch": .string("118"),
                "psrf_access_token_expiresAt": .number(0), "psrf_qqaccess_token": .string(""),
                "psrf_qqopenid": .string(""), "psrf_qqunionid": .string(""), "tmeAppID": .string("qqmusic"),
                "tmeLoginType": .number(0), "uin": .string("0"), "wid": .string("0")
            ]),
            "hotkey": .object([
                "method": .string("GetHotkeyForQQMusicPC"),
                "module": .string("tencent_musicsoso_hotkey.HotkeyService"),
                "param": .object(["search_id": .string(""), "uin": .number(0)])
            ])
        ])
        var request = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!)
        request.httpMethod = "POST"
        request.httpBody = Data((payload.jsonString() ?? "{}").utf8)
        request.setValue("https://y.qq.com/portal/player.html", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = try await fetchJSON(request)
        guard Self.intValue(body["code"]) == 0 else { throw LxMusicError.requestFailed("获取 QQ音乐热搜失败") }
        return (body["hotkey"]?["data"]?["vec_hotkey"]?.array ?? []).compactMap { $0["query"]?.stringValue }
    }

    private func hotKeywordsKugou() async throws -> [String] {
        var request = URLRequest(url: URL(string: "http://gateway.kugou.com/api/v3/search/hot_tab?signature=ee44edb9d7155821412d220bcaf509dd&appid=1005&clientver=10026&plat=0")!)
        request.setValue("1ssiv93oVqMp27cirf2CvoF1", forHTTPHeaderField: "dfid")
        request.setValue("156798703528610303473757548878786007104", forHTTPHeaderField: "mid")
        request.setValue("1584257267", forHTTPHeaderField: "clienttime")
        request.setValue("msearch.kugou.com", forHTTPHeaderField: "x-router")
        request.setValue("Android9-AndroidPhone-10020-130-0-searchrecommendprotocol-wifi", forHTTPHeaderField: "user-agent")
        request.setValue("1", forHTTPHeaderField: "kg-rc")
        let body = try await fetchJSON(request)
        guard Self.intValue(body["errcode"]) == 0 else { throw LxMusicError.requestFailed("获取酷狗热搜失败") }
        var result: [String] = []
        for item in body["data"]?["list"]?.array ?? [] {
            for keyword in item["keywords"]?.array ?? [] {
                if let value = keyword["keyword"]?.stringValue, !value.isEmpty { result.append(Self.decodeHTML(value)) }
            }
        }
        return result
    }

    private func hotKeywordsMigu() async throws -> [String] {
        let body = try await fetchJSON(URLRequest(url: URL(string: "http://jadeite.migu.cn:7090/music_search/v3/search/hotword")!))
        guard body["code"]?.stringValue == "000000" else { throw LxMusicError.requestFailed("获取咪咕热搜失败") }
        let words = body["data"]?["hotwords"]?.array?.first?["hotwordList"]?.array ?? []
        return words.compactMap { item in
            guard item["resourceType"]?.stringValue == "song" else { return nil }
            return item["word"]?.stringValue
        }
    }

    // MARK: - Lyrics

    private func lyricsQQ(songmid: String) async throws -> (original: String, translation: String) {
        let urlText = "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid=\(Self.percentEncode(songmid))&format=json&nobase64=1"
        var request = URLRequest(url: URL(string: urlText)!)
        request.setValue("https://y.qq.com/portal/player.html", forHTTPHeaderField: "Referer")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let body = try await fetchJSON(request)
        let original = Self.decodeHTML(body["lyric"]?.stringValue ?? "")
        let translation = Self.decodeHTML(body["trans"]?.stringValue ?? "")
        guard Self.containsTimedLyric(original) else { throw LxMusicError.unavailable("该歌曲没有可用的歌词") }
        return (original, translation)
    }

    private func lyricsKuwo(songmid: String) async throws -> (original: String, translation: String) {
        let urlText = "https://m.kuwo.cn/newh5/singles/songinfoandlrc?musicId=\(Self.percentEncode(songmid))&httpsStatus=1"
        var request = URLRequest(url: URL(string: urlText)!)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let body = try await fetchJSON(request)
        let entries = body["data"]?["lrclist"]?.array ?? []
        var lines: [(time: Double, text: String)] = []
        for entry in entries {
            guard let text = entry["lineLyric"]?.stringValue, !text.isEmpty,
                  let time = Self.doubleValue(entry["time"]) else { continue }
            lines.append((time, Self.decodeHTML(text)))
        }
        guard !lines.isEmpty else { throw LxMusicError.unavailable("该歌曲没有可用的歌词") }
        lines.sort { $0.time < $1.time }
        let original = lines.map { line -> String in
            let minutes = Int(line.time) / 60
            let seconds = line.time - Double(minutes * 60)
            return String(format: "[%02d:%05.2f]%@", minutes, seconds, line.text)
        }.joined(separator: "\n")
        return (original, "")
    }

    private static func containsTimedLyric(_ text: String) -> Bool {
        text.range(of: "\\[\\d{1,2}:.*\\d{1,4}\\]", options: .regularExpression) != nil
    }

    // MARK: - Networking helpers

    private func fetchJSON(_ request: URLRequest) async throws -> LxJSON {
        let data = try await fetchData(request)
        guard let value = LxJSON.parse(data) else { throw LxMusicError.invalidResponse }
        return value
    }

    private func fetchText(_ request: URLRequest) async throws -> String {
        let data = try await fetchData(request)
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    private func fetchData(_ request: URLRequest) async throws -> Data {
        var request = request
        if request.timeoutInterval <= 0 || request.timeoutInterval > 30 { request.timeoutInterval = 15 }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            try Task.checkCancellation()
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw LxMusicError.requestFailed("服务器返回 \(http.statusCode)")
            }
            return data
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as LxMusicError {
            throw error
        } catch {
            throw LxMusicError.requestFailed(error.localizedDescription)
        }
    }

    // MARK: - Value helpers

    private static func intValue(_ value: LxJSON?) -> Int? {
        guard let value else { return nil }
        if let number = value.intValue { return number }
        if case .number(let number) = value { return Int(number) }
        return nil
    }

    private static func doubleValue(_ value: LxJSON?) -> Double? {
        guard let value else { return nil }
        if case .number(let number) = value { return number }
        if case .string(let text) = value { return Double(text) }
        return nil
    }

    private static func percentEncode(_ value: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private static func md5Hex(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func randomHexString(length: Int) -> String {
        let characters = Array("0123456789ABCDEF")
        return String((0..<length).map { _ in characters[Int.random(in: 0..<characters.count)] })
    }

    private static func regexInt(_ pattern: String, in text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[range])
    }

    private static func decodeHTML(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var result = ""
        result.reserveCapacity(input.count)
        var index = input.startIndex
        while index < input.endIndex {
            if input[index] == "&",
               let semicolon = input[index...].firstIndex(of: ";"),
               input.distance(from: index, to: semicolon) <= 10 {
                let entity = String(input[input.index(after: index)..<semicolon])
                var replacement: String?
                if entity.lowercased().hasPrefix("#x") {
                    if let code = UInt32(entity.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(code) {
                        replacement = String(scalar)
                    }
                } else if entity.hasPrefix("#") {
                    if let code = UInt32(entity.dropFirst()), let scalar = Unicode.Scalar(code) {
                        replacement = String(scalar)
                    }
                } else {
                    switch entity.lowercased() {
                    case "amp": replacement = "&"
                    case "lt": replacement = "<"
                    case "gt": replacement = ">"
                    case "quot": replacement = "\""
                    case "apos": replacement = "'"
                    case "nbsp": replacement = " "
                    default: replacement = nil
                    }
                }
                if let replacement {
                    result += replacement
                    index = input.index(after: semicolon)
                    continue
                }
            }
            result.append(input[index])
            index = input.index(after: index)
        }
        return result
    }
}
