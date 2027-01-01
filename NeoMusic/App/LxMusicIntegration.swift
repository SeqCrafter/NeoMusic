import FrontAMCore
import Observation
import SwiftUI

@MainActor @Observable
final class LxMusicIntegration {
    struct SearchOutcome: Sendable {
        let songs: [LxMusicSong]
        let hasMore: Bool
    }

    let container: AppContainer
    let sources: LxSourceStore
    let catalog: LxCatalogClient
    let registry: LxSongRegistry
    let defaults: UserDefaults
    let sessionID = UUID()

    private(set) var favoriteIDs: Set<String>
    private(set) var hotKeywords: [String] = []
    private(set) var isLoadingHotKeywords = false
    private(set) var hotKeywordError: String?

    @ObservationIgnored var stationTask: Task<Void, Never>?
    @ObservationIgnored var refillTask: Task<Void, Never>?
    @ObservationIgnored var fillingStation: PlaybackQueueContinuation?
    @ObservationIgnored var recommendationSearch: (String, [LxSourceKey]) async -> [Result<LxCatalogClient.SearchPage, Error>]
    @ObservationIgnored var onPublication: (() -> Void)?
    @ObservationIgnored private var hotKeywordsTask: Task<Void, Never>?
    @ObservationIgnored private var favoriteSaveTask: Task<Void, Never>?
    @ObservationIgnored private var connected = false

    init(container: AppContainer = .shared,
         sources: LxSourceStore = .shared,
         catalog: LxCatalogClient = LxCatalogClient(),
         registry: LxSongRegistry = LxSongRegistry(),
         defaults: UserDefaults = .standard) {
        self.container = container
        self.sources = sources
        self.catalog = catalog
        recommendationSearch = { query, targets in
            await catalog.searchPages(query, sources: targets, page: 1, limit: 25)
        }
        self.registry = registry
        self.defaults = defaults
        favoriteIDs = Set(defaults.stringArray(forKey: AppDefaultsKey.lxFavoriteSongs) ?? [])
        container.playbackAccountID = OnlineSongIdentity.ownerID
        container.catalog.activeArtistOwner = { OnlineSongIdentity.ownerID }
        container.playlistLibrary.onPlaylistSongsAdded = { [weak self] songs in
            self?.registerArtistCredits(songs)
        }
        container.playlistLibrary.restoredOnlineOwnerID = OnlineSongIdentity.ownerID
        container.playlistLibrary.onlineOwnerID = OnlineSongIdentity.ownerID
        installBridge()
    }

    private func installBridge() {
        container.runtime.configureOnlineResolver { [weak self] id in
            guard let self else { throw LxMusicError.cancelled }
            return try await self.resolvePlaybackResource(id)
        }
        container.songLibrary.onlineFavoriteAction = { [weak self] id, liked in
            self?.setOnlineFavorite(id, liked)
        }
        var bridge = OnlineBridge()
        bridge.favoriteForAccountSong = { [weak self] song in self?.favoriteState(for: song) }
        configureAutoplay(&bridge)
        container.installOnlineBridge(bridge)
        container.player.restoreOnlineIdentity(ownerID: OnlineSongIdentity.ownerID)
        publishOnlineSongs()
    }

    func connect() async {
        guard !connected else { return }
        connected = true
        await container.referenceLibrary.reader.configureRemoteLyrics { [weak self] id in
            try Task.checkCancellation()
            guard let self else { return LyricsDocument() }
            return await self.resolveLyrics(id)
        }
        publishOnlineSongs()
    }

    func start() async {
        await sources.prepare()
        publishOnlineSongs()
    }

    // MARK: - Playback / lyrics

    func remember(_ songs: [LxMusicSong]) {
        registry.register(songs, preserving: favoriteIDs
            .union(container.playlistLibrary.contents.values.joined().lazy.filter(\.isOnline).map(\.id))
            .union(container.player.queue.lazy.map(\.id)))
    }

    private func song(id: String) -> LxMusicSong? {
        if let registered = registry.song(id: id) { return registered }
        guard let parts = OnlineSongIdentity.parseSourceAndSongID(id) else { return nil }
        let source = LxSourceKey(rawValue: parts.source) ?? .kw
        let item = container.songLibrary.song(id: id)
        let song = LxMusicSong.make(
            source: source,
            songmid: parts.songmid,
            name: item?.title ?? "在线歌曲",
            singer: item?.artist ?? "",
            albumName: item?.album ?? "",
            albumId: nil,
            duration: Double(item?.duration ?? 0),
            artworkURL: nil,
            qualities: [.k128]
        )
        remember([song])
        return song
    }

    private func resolvePlaybackResource(_ id: String) async throws -> PlaybackResource {
        guard OnlineSongIdentity.hasReservedPrefix(id) else {
            throw LxMusicError.unavailable("无法识别歌曲")
        }
        guard let song = song(id: id) else { throw LxMusicError.unavailable("歌曲信息已丢失") }
        let player = container.player
        let failed = player.hasCurrent && player.current.id == id ? player.failedStreamURLs : []
        let resolved = try await sources.resolvePlayback(for: song, cached: registry.allSongs(), excluding: failed) { [catalog] targets in
            let query = "\(song.name) \(song.singer)"
            let pages = await catalog.searchPages(query, sources: targets, page: 1, limit: 10)
            return pages.flatMap { (try? $0.get().songs) ?? [] }
        }
        try Task.checkCancellation()
        var resource = PlaybackResource(url: resolved.url, quality: resolved.playbackQuality,
                                        songID: id, fileExtension: resolved.fileExtension)
        if player.isAutoMixEnabled, !sources.usesCellular, song.duration <= 15 * 60,
           let ext = resolved.fileExtension, ["mp3", "flac", "aac", "m4a", "mp4", "wav", "alac"].contains(ext) {
            (resource.streamCache, resource.autoMixSource) = LxAutoMixFiles.shared.playbackAttachments(
                fileExtension: ext, quality: resolved.quality)
        }
        return resource
    }

    private func resolveLyrics(_ id: String) async -> LyricsDocument {
        guard OnlineSongIdentity.hasReservedPrefix(id), let song = song(id: id) else {
            return LyricsDocument()
        }
        if let scripted = await sources.scriptLyrics(for: song) {
            let document = await LyricsDocument.lxLyrics(original: scripted.original,
                                                        translation: scripted.translation, words: scripted.words)
            if !document.isEmpty { return document }
            guard !Task.isCancelled else { return LyricsDocument() }
        }
        do {
            let lyric = try await catalog.lyrics(for: song)
            return LyricsDocument.merge(original: lyric.original, translation: lyric.translation, source: song.source.title)
        } catch {
            return LyricsDocument()
        }
    }

    // MARK: - Catalog

    func search(query: String, page: Int = 1, limit: Int = 20) async throws -> SearchOutcome {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return SearchOutcome(songs: [], hasMore: false) }
        let scriptSources = LxSourceKey.catalogSources.filter { sources.hasScript(for: $0) }
        let targets = sources.hasEnabledScripts ? scriptSources : LxSourceKey.catalogSources
        guard !targets.isEmpty else { throw LxMusicError.unavailable("启用的音乐源暂不支持内置搜索") }
        var songs: [LxMusicSong] = []
        var hasMore = false
        var firstError: Error?
        var succeeded = false
        var seen = Set<String>()
        let pages = await catalog.searchPages(keyword, sources: targets, page: page, limit: limit)
        try Task.checkCancellation()
        for result in pages {
            switch result {
            case .success(let value):
                succeeded = true
                hasMore = hasMore || value.hasMore
                for song in value.songs where seen.insert(song.id).inserted { songs.append(song) }
            case .failure(let error):
                if firstError == nil { firstError = error }
            }
        }
        songs = LxCatalogClient.ranked(songs, keyword: keyword)
        if !succeeded, !targets.isEmpty, let firstError { throw firstError }
        remember(songs)
        publishOnlineSongs()
        return SearchOutcome(songs: songs, hasMore: hasMore)
    }

    func artwork(for song: LxMusicSong) -> Artwork {
        guard let remote = LxArtworkCache.lookupURL(for: song) else { return .missing }
        if let cached = LxArtworkCache.shared.cachedFileURL(for: remote) { return .file(cached) }
        let key = DeferredArtworkKey(domain: .music, session: sessionID, url: remote).rawValue
        return .deferred(id: key, placeholder: .missing)
    }

    func cachedArtworkFile(for deferredID: String) async -> URL? {
        guard let key = DeferredArtworkKey(rawValue: deferredID), let remote = key.remoteURL else { return nil }
        return await LxArtworkCache.shared.file(for: remote)
    }

    func cachedOnlyArtworkFile(for deferredID: String) async -> URL? {
        guard let key = DeferredArtworkKey(rawValue: deferredID), let remote = key.remoteURL else { return nil }
        return LxArtworkCache.shared.cachedFileURL(for: remote)
    }

    func requestArtwork(for deferredID: String) {
        guard let key = DeferredArtworkKey(rawValue: deferredID), let remote = key.remoteURL else { return }
        Task {
            _ = await LxArtworkCache.shared.file(for: remote)
        }
    }

    // MARK: - Projection / publication

    func projectedSong(_ song: LxMusicSong) -> LibrarySongItem {
        LibrarySongItem(
            id: song.id,
            title: song.name,
            artist: song.singer,
            album: song.albumName,
            albumArtist: song.singer,
            trackNumber: 0,
            artwork: artwork(for: song),
            artworkURL: song.artworkURL,
            duration: Int(song.duration.rounded()),
            isFavorite: favoriteIDs.contains(song.id)
        )
    }

    func item(for song: LxMusicSong) -> LibrarySongItem {
        if let existing = container.songLibrary.song(id: song.id) {
            var updated = projectedSong(song).retainingArtwork(from: existing)
            updated.isFavorite = favoriteIDs.contains(song.id)
            return updated
        }
        return projectedSong(song)
    }

    private func registerArtistCredits(_ songs: [LibrarySongItem]) {
        let lxSongs = songs.filter {
            $0.unavailabilityReason == nil && OnlineSongIdentity.parseSourceAndSongID($0.id) != nil
        }
        if !lxSongs.isEmpty { container.artistPreferences.registerLocalCredits(in: lxSongs) }
    }

    func publishOnlineSongs() {
        let songs = registry.allSongs().map { projectedSong($0) }
        registerArtistCredits(songs.filter(\.isFavorite))
        let changed = container.songLibrary.replaceOnline(songs)
        container.playlistLibrary.reconcileOnlineSongs(container.songLibrary.onlineSongs, excludingReadOnly: true)
        container.player.reconcileAvailability(songForID: container.runtime.visibleSong(id:))
        if changed { onPublication?() }
    }

    func setOnlineFavorite(_ id: String, _ liked: Bool) {
        guard OnlineSongIdentity.hasReservedPrefix(id) else { return }
        let changed: Bool
        if liked { changed = favoriteIDs.insert(id).inserted } else { changed = favoriteIDs.remove(id) != nil }
        guard changed else { return }
        defaults.set(Array(favoriteIDs), forKey: AppDefaultsKey.lxFavoriteSongs)
        let songs = registry.allSongs().map { projectedSong($0) }
        if liked, let added = songs.first(where: { $0.id == id }) { registerArtistCredits([added]) }
        container.songLibrary.replaceOnline(songs)
        let replacements = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let order = registry.allSongs().filter { favoriteIDs.contains($0.id) }.reversed().map(\.id)
        container.songLibrary.updateOnlineFavorites(replacements, order: order)
        container.playlistLibrary.updateSongFavorites(replacements)
        container.player.reconcileAvailability(songForID: container.runtime.visibleSong(id:))
        container.player.refreshRemoteFavoriteState()
        scheduleFavoriteSave()
        onPublication?()
    }

    func favoriteState(for song: LibrarySongItem) -> OnlineSongFavorite? {
        guard OnlineSongIdentity.hasReservedPrefix(song.id) else { return nil }
        return favoriteIDs.contains(song.id) ? OnlineSongFavorite(isFavorite: true, addedAt: nil) : .unliked
    }

    private func scheduleFavoriteSave() {
        favoriteSaveTask?.cancel()
        favoriteSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            await self.registry.flush()
        }
    }

    // MARK: - Home hot keywords

    func refreshHotKeywords(force: Bool = false) async {
        guard force || hotKeywords.isEmpty else { return }
        if !force, let hotKeywordsTask {
            await hotKeywordsTask.value
            return
        }
        hotKeywordsTask?.cancel()
        isLoadingHotKeywords = true
        hotKeywordError = nil
        let scriptSources = LxSourceKey.catalogSources.filter { sources.hasScript(for: $0) }
        let targets = sources.hasEnabledScripts ? scriptSources : LxSourceKey.catalogSources
        let catalog = self.catalog
        let task = Task { [weak self] in
            var words: [String] = []
            var seen = Set<String>()
            var lastError: String?
            for source in targets {
                if Task.isCancelled { break }
                do {
                    let list = try await catalog.hotKeywords(source: source)
                    for word in list where seen.insert(word).inserted {
                        words.append(word)
                        if words.count >= 24 { break }
                    }
                } catch {
                    lastError = error.localizedDescription
                }
                if words.count >= 24 { break }
            }
            guard let self, !Task.isCancelled else { return }
            self.hotKeywords = words
            self.hotKeywordError = words.isEmpty ? (lastError ?? "无法获取热门搜索，请检查网络连接。") : nil
            self.isLoadingHotKeywords = false
            self.hotKeywordsTask = nil
        }
        hotKeywordsTask = task
        await task.value
    }
}

extension LxMusicError: PlaybackErrorClassifying {
    var actionablePlaybackMessage: String? {
        switch self {
        case .noSourceAvailable, .unsupportedSource, .unsupportedAction, .unavailable:
            return errorDescription
        case .invalidResponse:
            return "音乐源返回的链接无效，请在设置中检测音乐源。"
        case .requestFailed(let reason):
            let message = reason.lowercased()
            if ["timeout", "timed out", "超时"].contains(where: message.contains) {
                return "音乐源请求超时，请检查网络后重试。"
            }
            if ["网络", "互联网", "offline", "network", "连接", "internet"].contains(where: message.contains) {
                return "无法连接音乐源，请检查网络。"
            }
            return "音乐源未能解析这首歌，请在设置中检测音乐源。"
        case .invalidScript, .sourceInitFailed:
            return "音乐源初始化失败，请在设置中重新加载。"
        case .cancelled: return nil
        }
    }
}
