import Foundation

enum OnlineSongIdentity: Equatable, Hashable, Sendable {
    /// A single local owner stands in for the online catalog; LX songs belong to every playlist.
    static let ownerID = "lx"
    static let ownerNumber: Int64 = 1

    static func hasReservedPrefix(_ id: String) -> Bool {
        id.hasPrefix("lx:") || id.hasPrefix("netease:")
    }

    static func parse(_ id: String) -> (owner: Int64, song: Int64)? {
        if let parts = parseSourceAndSongID(id) {
            return (ownerNumber, stableSongID(source: parts.source, songmid: parts.songmid))
        }
        guard let parts = legacyFields(id), let song = Int64(parts.song) else { return nil }
        return (Int64(parts.owner) ?? ownerNumber, song)
    }

    static func parseOwnerAndSong(_ id: String) -> (ownerID: String, songID: Int64)? {
        if let parts = parseSourceAndSongID(id) {
            return (ownerID, stableSongID(source: parts.source, songmid: parts.songmid))
        }
        guard let parts = legacyFields(id), let song = Int64(parts.song) else { return nil }
        return (String(parts.owner), song)
    }

    static func snapshotOwnerID(_ id: String) -> String? {
        if parseSourceAndSongID(id) != nil { return ownerID }
        return legacyFields(id).map { String($0.owner) }
    }

    /// Parses an LX song ID (`lx:<source>:<songmid>`) back to its source and platform song id.
    static func parseSourceAndSongID(_ id: String) -> (source: String, songmid: String)? {
        guard id.hasPrefix("lx:") else { return nil }
        let rest = id.dropFirst(3)
        guard let colon = rest.firstIndex(of: ":"), colon > rest.startIndex else { return nil }
        let source = String(rest[..<colon])
        let songmid = String(rest[rest.index(after: colon)...])
        guard !source.isEmpty, !songmid.isEmpty else { return nil }
        return (source, songmid)
    }

    private static func legacyFields(_ id: String) -> (owner: Substring, song: Substring)? {
        guard id.hasPrefix("netease:") else { return nil }
        let afterPrefix = id.index(id.startIndex, offsetBy: 8)
        guard let secondColon = id[afterPrefix...].firstIndex(of: ":"), secondColon > afterPrefix else { return nil }
        let songStart = id.index(after: secondColon)
        guard !id[songStart...].contains(":") else { return nil }
        return (id[afterPrefix..<secondColon], id[songStart...])
    }

    static func format(source: String, songmid: String) -> String {
        "lx:\(source):\(songmid)"
    }

    static func format(owner: Int64, song: Int64) -> String {
        "netease:\(owner):\(song)"
    }

    static func format(ownerID: String, song: Int64) -> String {
        "netease:\(ownerID):\(song)"
    }

    static func format(ownerID: String?, guestPrefix: String, song: Int64) -> String {
        if let ownerID { return "netease:\(ownerID):\(song)" }
        return "\(guestPrefix):\(song)"
    }

    static func stableSongID(source: String, songmid: String) -> Int64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in (source + "\u{1F}" + songmid).utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        return Int64(hash & 0x7FFF_FFFF_FFFF_FFFF)
    }
}

enum LibraryMetadataPlaceholder {
    static let missing = "——"

    static func isMissing(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == missing
    }
}

enum LibraryAlbumIdentity {
    static func id(catalogID: Int64?, directory: String?, artist: String, title: String) -> String {
        if let catalogID, catalogID > 0 { return CatalogRouteIdentity.albumID(catalogID) }
        if let directory { return "folder:" + directory }
        return artist + "\u{001F}" + title
    }
}

nonisolated enum DailySnapshotKey {
    private static let gmtCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func isDate(_ text: String) -> Bool {
        let utf8 = text.utf8
        guard utf8.count == 10 else { return false }
        var year = 0
        var month = 0
        var day = 0
        var idx = 0
        for byte in utf8 {
            if idx == 4 || idx == 7 {
                guard byte == 45 else { return false }
            } else {
                guard byte >= 48 && byte <= 57 else { return false }
                let digit = Int(byte - 48)
                if idx < 4 { year = year * 10 + digit }
                else if idx < 7 { month = month * 10 + digit }
                else { day = day * 10 + digit }
            }
            idx += 1
        }
        guard year > 0 else { return false }
        let components = DateComponents(year: year, month: month, day: day)
        return components.isValidDate(in: gmtCalendar)
    }

    static func isValid(_ text: String) -> Bool {
        if text.utf8.count == 36, let uuid = UUID(uuidString: text) {
            return uuid.uuidString.caseInsensitiveCompare(text) == .orderedSame
        }
        return isDate(text)
    }
}

enum PlaylistRouteIdentity: Equatable, Hashable, Sendable {
    case favorites
    case account(ownerID: String, playlistID: Int64)
    case homePlaylist(playlistID: Int64)
    case daily(ownerID: String, date: String)
    case styleDaily(ownerID: String)
    case downloaded(playlistID: Int64)
    case local(id: String)

    init(_ rawValue: String) {
        if rawValue == "favorites" {
            self = .favorites
            return
        }
        if rawValue.hasPrefix("netease-playlist:") {
            let rest = rawValue.dropFirst("netease-playlist:".count)
            if let colon = rest.firstIndex(of: ":"), colon > rest.startIndex {
                let idPart = rest[rest.index(after: colon)...]
                if !idPart.contains(":"), let id = Int64(idPart) {
                    self = .account(ownerID: String(rest[..<colon]), playlistID: id)
                    return
                }
            }
        } else if rawValue.hasPrefix("home:playlist:") {
            let idPart = rawValue.dropFirst("home:playlist:".count)
            if !idPart.contains(":"), let id = Int64(idPart) {
                self = .homePlaylist(playlistID: id)
                return
            }
        } else if rawValue.hasPrefix("home:daily:") {
            let rest = rawValue.dropFirst("home:daily:".count)
            if let colon = rest.firstIndex(of: ":"), colon > rest.startIndex {
                let datePart = rest[rest.index(after: colon)...]
                if !datePart.contains(":"), DailySnapshotKey.isValid(String(datePart)) {
                    self = .daily(ownerID: String(rest[..<colon]), date: String(datePart))
                    return
                }
            }
        } else if rawValue.hasPrefix("home:style-daily:") {
            let ownerPart = rawValue.dropFirst("home:style-daily:".count)
            if !ownerPart.isEmpty, !ownerPart.contains(":") {
                self = .styleDaily(ownerID: String(ownerPart))
                return
            }
        } else if rawValue.hasPrefix("downloaded:playlist:") {
            let idPart = rawValue.dropFirst("downloaded:playlist:".count)
            if !idPart.contains(":"), let id = Int64(idPart) {
                self = .downloaded(playlistID: id)
                return
            }
        }
        self = .local(id: rawValue)
    }

    var rawValue: String {
        switch self {
        case .favorites: "favorites"
        case .account(let ownerID, let playlistID): "netease-playlist:\(ownerID):\(playlistID)"
        case .homePlaylist(let playlistID): "home:playlist:\(playlistID)"
        case .daily(let ownerID, let date): "home:daily:\(ownerID):\(date)"
        case .styleDaily(let ownerID): "home:style-daily:\(ownerID)"
        case .downloaded(let playlistID): "downloaded:playlist:\(playlistID)"
        case .local(let id): id
        }
    }

    var onlinePlaylistNumber: Int64? {
        switch self {
        case .account(_, let id), .homePlaylist(let id), .downloaded(let id): id
        case .favorites, .daily, .styleDaily, .local: nil
        }
    }

    var isHomeRoute: Bool {
        switch self {
        case .homePlaylist, .daily, .styleDaily: true
        default: false
        }
    }

    static func accountID(owner: some CustomStringConvertible, playlistID: some CustomStringConvertible) -> String {
        "netease-playlist:\(owner):\(playlistID)"
    }

    static func homePlaylistID(_ playlistID: some CustomStringConvertible) -> String {
        "home:playlist:\(playlistID)"
    }

    static func downloadedID(_ playlistID: some CustomStringConvertible) -> String {
        "downloaded:playlist:\(playlistID)"
    }
}

enum CatalogRouteIdentity: Equatable, Hashable, Sendable {
    case artist(Int64)
    case album(Int64)

    init?(_ rawValue: String) {
        if rawValue.hasPrefix("catalog:artist:"), let id = Int64(rawValue.dropFirst("catalog:artist:".count)) {
            self = .artist(id)
        } else if rawValue.hasPrefix("catalog:album:"), let id = Int64(rawValue.dropFirst("catalog:album:".count)) {
            self = .album(id)
        } else {
            return nil
        }
    }

    var rawValue: String {
        switch self {
        case .artist(let id): Self.artistID(id)
        case .album(let id): Self.albumID(id)
        }
    }

    var itemID: Int64 {
        switch self {
        case .artist(let id), .album(let id): id
        }
    }

    static func isCatalogID(_ id: String) -> Bool {
        id.hasPrefix("catalog:")
    }

    static func artistID(_ id: some CustomStringConvertible) -> String {
        "catalog:artist:\(id)"
    }

    static func albumID(_ id: some CustomStringConvertible) -> String {
        "catalog:album:\(id)"
    }

    static func parseAlbumID(_ id: String) -> Int64? {
        guard case .album(let value) = CatalogRouteIdentity(id) else { return nil }
        return value
    }

    static func parseArtistID(_ id: String) -> Int64? {
        guard case .artist(let value) = CatalogRouteIdentity(id) else { return nil }
        return value
    }
}

struct DeferredArtworkKey: Equatable, Hashable, Sendable {
    enum Domain: String, Equatable, Hashable, Sendable {
        case music
        case libraryPlaylist = "library-playlist"
        case home
        case homePlaylist = "home-playlist"
        case artists
        case search = "search-artwork"
    }

    let domain: Domain
    let session: String
    let payload: String
}

extension DeferredArtworkKey {
    init(domain: Domain, session: UUID, url: URL) {
        self.init(domain: domain, session: session.uuidString, payload: url.absoluteString)
    }

    init(domain: Domain, session: UUID, playlistID: Int64) {
        self.init(domain: domain, session: session.uuidString, payload: String(playlistID))
    }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let domain = Domain(rawValue: String(parts[0])),
              !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        self.init(domain: domain, session: String(parts[1]), payload: String(parts[2]))
    }

    var rawValue: String {
        "\(domain.rawValue):\(session):\(payload)"
    }

    var remoteURL: URL? {
        URL(string: payload)
    }

    var playlistID: Int64? {
        Int64(payload)
    }

    func matches(domain expectedDomain: Domain, session expectedSession: UUID) -> Bool {
        domain == expectedDomain && session == expectedSession.uuidString
    }
}
