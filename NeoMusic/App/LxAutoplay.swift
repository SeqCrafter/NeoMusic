import Foundation

extension LxMusicIntegration {
    var recommendationSources: [LxSourceKey] {
        LxSourceKey.catalogSources.filter { sources.hasScript(for: $0) }
    }

    private func supportsRecommendations(_ song: LibrarySongItem) -> Bool {
        guard !sources.isOffline, song.unavailabilityReason == nil,
              let parts = OnlineSongIdentity.parseSourceAndSongID(song.id),
              LxSourceKey(rawValue: parts.source)?.supportsBuiltInCatalog == true else { return false }
        return !recommendationSources.isEmpty
    }

    func configureAutoplay(_ bridge: inout OnlineBridge) {
        let player = container.player
        player.recommendationOwner = { [weak self] song in
            self?.supportsRecommendations(song) == true ? OnlineSongIdentity.ownerID : nil
        }
        player.recommendationsOffline = { [weak self] in
            guard let self else { return true }
            return sources.isOffline || recommendationSources.isEmpty
        }
        player.fetchRecommendations = { [weak self] request in
            guard let self else { throw CancellationError() }
            let player = container.player
            let end = request.replacing ? player.autoplayReplacementIndex : player.occurrences.count
            return try await recommendations(request, excluding: player.occurrences.prefix(end).map(\.song))
        }
        player.onRecommendationUnavailable = { [weak toasts = container.toasts] in
            toasts?.show(.error("暂时没有更多可播放的推荐歌曲"))
        }
        bridge.supportsSimilarSongs = { [weak self] song in self?.supportsRecommendations(song) == true }
        bridge.playSimilarSongs = { [weak self] song in self?.playSimilar(song) }
        player.replenishQueue = { [weak self] token, advance, ended in
            self?.refillStation(token, advance: advance, ended: ended)
        }
    }

    // LX has no recommendation endpoint. Search only the enabled catalogs and
    // keep artist, favorite and history selection on device.
    func recommendationQueries(_ request: AutoplayRequest) -> [String] {
        let artists = request.seeds.map(\.artist)
        let current = request.current
        let liked = registry.allSongs().reversed().filter { favoriteIDs.contains($0.id) }.map(\.singer)
        let queries: [String]
        switch request.mode {
        case .similarSongs:
            queries = artists + [current.artist, current.title]
        case .similarArtists:
            queries = request.seeds.map(\.title) + [current.title, current.artist]
        case .heart:
            queries = Array(liked.prefix(1)) + [current.artist] + liked
        case .personalFM:
            let recent = container.player.recentlyPlayedSongs.filter { $0.onlineOwnerID == OnlineSongIdentity.ownerID }
            queries = (recent.map(\.artist) + liked).shuffled() + [current.artist, current.title]
        }
        var seen = Set<String>()
        return Array(queries.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter {
            !LibraryMetadataPlaceholder.isMissing($0) && seen.insert($0.lowercased()).inserted
        }.prefix(2))
    }

    func recommendations(_ request: AutoplayRequest, excluding queue: [LibrarySongItem]) async throws -> [LibrarySongItem] {
        let targets = recommendationSources
        guard !targets.isEmpty, !sources.isOffline else { throw CancellationError() }
        let queries = recommendationQueries(request)
        var candidates: [LxMusicSong] = []
        var failure: Error?
        for query in queries {
            try Task.checkCancellation()
            let pages = await recommendationSearch(query, targets)
            for page in pages {
                switch page {
                case .success(let value): candidates += value.songs
                case .failure(let error): failure = failure ?? error
                }
            }
        }
        try Task.checkCancellation()
        guard !sources.isOffline, targets == recommendationSources else { throw CancellationError() }
        if candidates.isEmpty, let failure { throw failure }
        let batch = recommendationBatch(candidates, for: request, excluding: queue)
        if !batch.isEmpty {
            remember(batch)
            publishOnlineSongs()
        }
        return batch.map(item(for:))
    }

    func recommendationBatch(_ candidates: [LxMusicSong], for request: AutoplayRequest,
                             excluding queue: [LibrarySongItem]) -> [LxMusicSong] {
        func normalize(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { !$0.isWhitespace }
        }
        let known = queue + [request.current]
        var ids = Set(known.map(\.id))
        var recordings = Set(known.map { normalize($0.title) + "\u{1f}" + normalize($0.artist) })
        let artists = Set((request.seeds + [request.current]).map { normalize($0.artist) })
        let allowed = Set(LxMusicQuality.fallbacks(for: sources.currentQuality))
        let qualities = Dictionary(uniqueKeysWithValues: recommendationSources.map {
            ($0, allowed.intersection(sources.supportedQualities(for: $0)))
        })
        var groups: [String: [LxMusicSong]] = [:]
        var order: [String] = []
        for song in candidates {
            let artist = normalize(song.singer)
            guard let supported = qualities[song.source], !supported.isDisjoint(with: song.availableQualities),
                  !artist.isEmpty, !normalize(song.name).isEmpty,
                  request.mode != .similarArtists || !artists.contains(artist),
                  ids.insert(song.id).inserted,
                  recordings.insert(normalize(song.name) + "\u{1f}" + artist).inserted else { continue }
            if groups[artist] == nil { order.append(artist) }
            groups[artist, default: []].append(song)
        }
        if request.mode == .personalFM { order.shuffle() }
        // Interleave artists so the first platform or favorite cannot fill the queue alone.
        var result: [LxMusicSong] = []
        for index in 0..<10 {
            for artist in order {
                guard let songs = groups[artist], songs.indices.contains(index) else { continue }
                result.append(songs[index])
                if result.count == 10 { return result }
            }
        }
        return result
    }

    private func playSimilar(_ song: LibrarySongItem) {
        guard supportsRecommendations(song), let id = song.onlineSongID else { return }
        let player = container.player
        let intent = player.playbackToken
        stationTask?.cancel()
        stationTask = Task { [weak self] in
            guard let self else { return }
            let request = AutoplayRequest(mode: .similarSongs, current: song, seeds: [song], replacing: false)
            let songs = try? await recommendations(request, excluding: [song])
            guard !Task.isCancelled, player.playbackToken == intent else { return }
            guard let songs, !songs.isEmpty else { player.onRecommendationUnavailable?(); return }
            let token = PlaybackQueueContinuation(ownerID: OnlineSongIdentity.ownerID,
                                                  kind: .similarSongRoaming, sourceIDs: [id])
            player.requestSimilarStation([song] + songs, seedID: id,
                currentSongID: player.hasCurrent ? player.current.onlineSongID : nil,
                from: "相似歌曲", continuation: token, requestedAt: intent) {}
        }
    }

    private func refillStation(_ token: PlaybackQueueContinuation, advance: Bool, ended: Bool) {
        let player = container.player
        guard player.continuation == token, player.hasCurrent, player.upcoming.count <= 1 else { return }
        if advance && player.next == nil {
            player.advanceAfterRecommendations = player.currentEntryID
            player.endedWaitingForRecommendations = player.endedWaitingForRecommendations || ended
        }
        guard fillingStation != token else { return }
        fillingStation = token
        refillTask?.cancel()
        refillTask = Task { [weak self] in
            guard let self else { return }
            defer { if fillingStation == token { fillingStation = nil } }
            let request = AutoplayRequest(mode: .similarSongs, current: player.current, seeds: [player.current], replacing: false)
            let songs = try? await recommendations(request, excluding: player.queue)
            guard !Task.isCancelled, player.continuation == token, player.hasCurrent else { return }
            let advance = player.advanceAfterRecommendations == player.currentEntryID && player.next == nil
            let ended = player.endedWaitingForRecommendations
            player.advanceAfterRecommendations = nil
            player.endedWaitingForRecommendations = false
            let queued = Set(player.queue.map(\.id))
            let additions = songs?.filter { !queued.contains($0.id) } ?? []
            guard !additions.isEmpty else {
                player.continuation = nil
                if advance && ended { player.isPlaying = false }
                if advance { player.onRecommendationUnavailable?() }
                player.saveQueue()
                return
            }
            player.appendContinuing(additions)
            if advance { player.select(player.currentIndex + 1) }
        }
    }
}
