import FrontAMCore
import FrontAMPages
import Observation
import SwiftUI

@MainActor @Observable
final class SearchMusicIntegration {
    static let searchPrompt = "搜索歌曲、歌手或专辑"

    let model = SearchPageModel(searchPrompt: SearchMusicIntegration.searchPrompt)
    @ObservationIgnored let lx: LxMusicIntegration
    @ObservationIgnored let container: AppContainer
    @ObservationIgnored let player: NowPlayingModel
    @ObservationIgnored var prepareNavigation: ((LibraryNavigationPreview) -> Void)?
    @ObservationIgnored var onPublication: (() -> Void)?

    @ObservationIgnored private var connected = false
    @ObservationIgnored private var queryTask: Task<Void, Never>?
    @ObservationIgnored private var queryID = UUID()
    @ObservationIgnored private var currentQuery = ""
    @ObservationIgnored private var currentPage = 1
    @ObservationIgnored private var songs: [LxMusicSong] = []
    @ObservationIgnored private var hasMore = false
    @ObservationIgnored private var isLoadingMore = false
    @ObservationIgnored private let defaults: UserDefaults
    private(set) var history: [String] = []

    init(lx: LxMusicIntegration, container: AppContainer = .shared, defaults: UserDefaults = .standard) {
        self.lx = lx
        self.container = container
        self.player = container.player
        self.defaults = defaults
        history = defaults.stringArray(forKey: AppDefaultsKey.lxSearchHistory) ?? []
        model.history = history
    }

    func connect() {
        guard !connected else { return }
        connected = true
        model.history = history
        model.onQuery = { [weak self] in self?.queryDidChange() }
        model.onSubmit = { [weak self] in self?.submit() }
        model.onKind = { [weak self] in self?.kindDidChange() }
        model.onRetry = { [weak self] in Task { await self?.refresh() } }
        model.onRefresh = { [weak self] in await self?.refresh() }
        model.onMore = { [weak self] in Task { await self?.loadMore() } }
        model.onOpen = { [weak self] item in self?.play(item) }
        model.onRemoveHistory = { [weak self] query in self?.removeHistory(query) }
        model.onPrepareNavigation = { [weak self] preview in self?.prepareNavigation?(preview) }
    }

    func startSearch(_ keyword: String) {
        let value = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        model.query = value
        model.isSearching = true
        model.submit(value)
    }

    // MARK: - Model callbacks

    private func defaultKeywords() -> [String] {
        var values: [String] = []
        for word in history + lx.hotKeywords where !values.contains(word) {
            values.append(word)
            if values.count >= 20 { break }
        }
        return values
    }

    private func suggestionKeywords(for query: String) -> [String] {
        let lower = query.lowercased()
        var values: [String] = []
        for word in history + lx.hotKeywords {
            guard !word.isEmpty, !values.contains(word) else { continue }
            if lower.isEmpty || word.lowercased().contains(lower) {
                values.append(word)
                if values.count >= 20 { break }
            }
        }
        return values
    }

    private func queryDidChange() {
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        model.error = nil
        if query.isEmpty {
            queryTask?.cancel()
            queryTask = nil
            queryID = UUID()
            currentQuery = ""
            currentPage = 1
            songs = []
            hasMore = false
            isLoadingMore = false
            model.isLoading = false
            model.isLoadingMore = false
            model.hasMore = false
            model.moreError = nil
            model.groups = []
            model.cachedGroups = [:]
            model.keywords = []
            model.suggestions = []
            return
        }
        if !model.submitted {
            model.keywords = suggestionKeywords(for: query)
            model.suggestions = []
            model.isLoading = false
            model.error = nil
        }
    }

    private func kindDidChange() {
        guard model.submitted else { return }
        updatePagination()
        if model.cachedGroups[model.kind] == nil, !model.groups.isEmpty {
            model.cachedGroups[model.kind] = model.groups
        }
        if model.groups.isEmpty, !songs.isEmpty {
            publishGroups()
        }
    }

    private func submit() {
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        if history.first != query {
            history.removeAll { $0 == query }
            history.insert(query, at: 0)
            if history.count > 20 { history.removeLast(history.count - 20) }
            defaults.set(history, forKey: AppDefaultsKey.lxSearchHistory)
            model.history = history
        }
        runSearch(query: query, page: 1, append: false)
    }

    private func removeHistory(_ query: String?) {
        if let query { history.removeAll { $0 == query } } else { history.removeAll() }
        defaults.set(history, forKey: AppDefaultsKey.lxSearchHistory)
        model.history = history
        if model.isSearching, !model.submitted {
            model.keywords = suggestionKeywords(for: model.query.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @discardableResult
    private func runSearch(query: String, page: Int, append: Bool) -> Task<Void, Never>? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        queryTask?.cancel()
        let id = UUID()
        queryID = id
        currentQuery = trimmed
        if !append {
            currentPage = 1
            songs = []
            hasMore = false
            model.groups = []
            model.cachedGroups = [:]
            model.hasMore = false
            model.moreError = nil
            model.error = nil
            model.isLoading = true
            model.isLoadingMore = false
            isLoadingMore = false
        } else {
            isLoadingMore = true
            model.isLoadingMore = true
            model.moreError = nil
        }
        let lx = self.lx
        let task = Task { [weak self] in
            do {
                let outcome = try await lx.search(query: trimmed, page: page, limit: 20)
                try Task.checkCancellation()
                guard let self, self.queryID == id, !Task.isCancelled else { return }
                if append {
                    let existing = Set(self.songs.map(\.id))
                    self.songs.append(contentsOf: outcome.songs.filter { !existing.contains($0.id) })
                } else {
                    self.songs = outcome.songs
                }
                self.currentPage = page
                self.hasMore = outcome.hasMore
                self.isLoadingMore = false
                self.model.isLoading = false
                self.model.isLoadingMore = false
                self.updatePagination()
                self.publishGroups()
                self.onPublication?()
            } catch is CancellationError {
                guard let self, self.queryID == id else { return }
                self.isLoadingMore = false
                self.model.isLoading = false
                self.model.isLoadingMore = false
            } catch {
                guard let self, self.queryID == id, !Task.isCancelled else { return }
                self.isLoadingMore = false
                self.model.isLoading = false
                self.model.isLoadingMore = false
                if append {
                    if self.model.kind == .song { self.model.moreError = error.localizedDescription }
                } else {
                    self.model.error = error.localizedDescription
                    self.publishGroups()
                }
            }
        }
        queryTask = task
        return task
    }

    private func refresh() async {
        guard model.submitted else { return }
        let query = currentQuery.isEmpty ? model.query.trimmingCharacters(in: .whitespacesAndNewlines) : currentQuery
        guard !query.isEmpty else { return }
        await runSearch(query: query, page: 1, append: false)?.value
    }

    private func updatePagination() {
        // FrontAM mounts an automatic loading row whenever the page has more results.
        model.hasMore = model.kind == .song && hasMore
        if model.kind != .song { model.moreError = nil }
    }

    private func loadMore() async {
        guard model.kind == .song, model.submitted, hasMore, !isLoadingMore, !currentQuery.isEmpty else { return }
        await runSearch(query: currentQuery, page: currentPage + 1, append: true)?.value
    }

    // MARK: - Publication

    private func publishGroups() {
        let items = songs.map(mapItem)
        let group = MusicSearchGroup(kind: .song, items: items, hasMore: hasMore)
        let groups = items.isEmpty ? [] : [group]
        model.groups = groups
        model.cachedGroups[.combined] = groups
        model.cachedGroups[.song] = groups
        if model.kind != .combined, model.kind != .song {
            model.cachedGroups[model.kind] = groups
        }
    }

    private func mapItem(_ song: LxMusicSong) -> MusicSearchItem {
        let item = lx.item(for: song)
        let subtitle = [song.source.title, song.singer, song.albumName]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return MusicSearchItem(id: item.id, kind: .song, title: song.name, subtitle: subtitle,
                               artwork: item.artwork, song: item)
    }

    private func play(_ item: MusicSearchItem) {
        guard let target = item.song else { return }
        let candidates: [MusicSearchItem]
        if model.submitted {
            candidates = model.groups.flatMap(\.items)
        } else if !model.suggestions.isEmpty {
            candidates = model.suggestions
        } else if !model.categoryItems.isEmpty {
            candidates = model.categoryItems
        } else {
            candidates = [item]
        }
        let available = candidates.contains(where: { $0.song?.id == target.id }) ? candidates : [item]
        let playable = available.compactMap(\.song)
        guard let index = playable.firstIndex(where: { $0.id == target.id }) else { return }
        let title = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        player.requestPlay(playable, startingAt: index, from: title.isEmpty ? "搜索" : title,
                           sourceOwnerID: OnlineSongIdentity.ownerID, givesFeedback: false)
    }

    var songActions: SongMenuActions {
        var actions = container.songActions(for: .category(.songs))
        actions.isAsynchronousFavorite = { _ in false }
        return actions
    }

    func requestArtwork(for id: String) {
        lx.requestArtwork(for: id)
    }

    func cachedArtworkFile(for id: String) async -> URL? {
        await lx.cachedOnlyArtworkFile(for: id)
    }
}
