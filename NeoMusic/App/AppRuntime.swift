import FrontAMCore
import Network
import Observation
import SwiftUI

@MainActor
final class AppRuntime {
    static let shared = AppRuntime()

    let container: AppContainer
    let sources: LxSourceStore
    let online: LxMusicIntegration
    let search: SearchMusicIntegration
    private(set) var startupTask: Task<Void, Never>?
    private let monitor = NWPathMonitor()
    private var needsForegroundRefresh = false
    private var foregroundResumeTask: Task<Void, Never>?

    var resolvedPlaybackAccountID: String? { OnlineSongIdentity.ownerID }

    init(container: AppContainer = .shared, sources: LxSourceStore = .shared) {
        self.container = container
        self.sources = sources
        let online = LxMusicIntegration(container: container, sources: sources)
        self.online = online
        self.search = SearchMusicIntegration(lx: online, container: container)
    }

    func start() {
        guard startupTask == nil else { return }
        monitor.pathUpdateHandler = { [weak sources] path in
            let cellular = path.usesInterfaceType(.cellular)
            let offline = path.status == .unsatisfied
            Task { @MainActor in
                sources?.isOffline = offline
                if !offline { sources?.usesCellular = cellular }
            }
        }
        monitor.start(queue: .main)
        NowPlayingWidgetCoordinator.shared.attach(runtime: self)
        startupTask = Task { [self] in
            guard !Task.isCancelled else { return }
            let interval = PerformanceDiagnostics.begin("StartupRestore")
            defer { PerformanceDiagnostics.end("StartupRestore", interval) }
            search.connect()
            ArtworkImagePipeline.onMissingLocalFile = { [weak self] _ in
                self?.online.publishOnlineSongs()
            }
            async let lyricsReady: Void = online.connect()
            async let sourcesReady: Void = online.start()
            await container.runtime.restoreCachedState()
            guard !Task.isCancelled else { return }
            await lyricsReady
            await sourcesReady
            online.publishOnlineSongs()
            guard !Task.isCancelled else { return }
            completeRestoredPlayback()
            NowPlayingWidgetCoordinator.shared.scheduleRefresh(immediate: true)
            await prepareInitialLibraryArtwork()
            guard !Task.isCancelled else { return }
            container.runtime.completeInitialPresentation()

            async let scan: Void = container.runtime.refreshForInitialPresentation()
            async let keywords: Void = online.refreshHotKeywords()
            await scan
            await keywords
            guard !Task.isCancelled else { return }
            NowPlayingWidgetCoordinator.shared.scheduleRefresh(immediate: false)
        }
    }

    private lazy var cachedArtworkLoadAction = ArtworkLoadAction(
        handler: { [weak self] id in self?.requestArtwork(for: id) },
        resolve: { [weak self] id in await self?.resolveArtworkFile(for: id) },
        queueHandler: { [weak self] id, foreground in self?.requestQueueArtwork(for: id, foreground: foreground) },
        artworkProvider: LocalArtworkImages.provider
    )

    var artworkLoadAction: ArtworkLoadAction { cachedArtworkLoadAction }

    func requestArtwork(for id: String) {
        guard DeferredArtworkKey(rawValue: id)?.remoteURL != nil else { return }
        online.requestArtwork(for: id)
    }

    func resolveArtworkFile(for id: String, cachedOnly: Bool = false) async -> URL? {
        guard DeferredArtworkKey(rawValue: id)?.remoteURL != nil else { return nil }
        if cachedOnly { return await online.cachedOnlyArtworkFile(for: id) }
        return await online.cachedArtworkFile(for: id)
    }

    func requestQueueArtwork(for id: String, foreground: Bool) -> Task<Void, Never>? {
        if foreground { requestArtwork(for: id) }
        return nil
    }

    func sceneDidChange(from previous: ScenePhase, to phase: ScenePhase) {
        guard startupTask != nil else { return }
        if phase == .background {
            needsForegroundRefresh = true
            foregroundResumeTask?.cancel()
            foregroundResumeTask = nil
            container.player.snapshotReportingDraftForBackground()
            container.player.saveQueueForBackground()
            container.playlistLibrary.saveForBackground()
            NowPlayingWidgetCoordinator.shared.scheduleRefresh(immediate: true)
            Task { await AlbumArtworkBackdropPreparer.shared.flush() }
            return
        }
        if phase == .active, needsForegroundRefresh, container.runtime.isInitialPresentationReady {
            needsForegroundRefresh = false
            retryCurrentPlaybackArtwork()
            foregroundResumeTask?.cancel()
            foregroundResumeTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled else { return }
                await self.container.runtime.refresh()
                guard !Task.isCancelled else { return }
                await self.online.refreshHotKeywords(force: true)
                self.retryCurrentPlaybackArtwork()
            }
        }
    }

    func completeRestoredPlayback() {
        guard startupTask?.isCancelled == false else { return }
        container.runtime.completeInitialPlaybackRestoration(ownerID: OnlineSongIdentity.ownerID, songs: container.allSongs)
        NowPlayingWidgetCoordinator.shared.scheduleRefresh(immediate: false)
    }

    private func prepareInitialLibraryArtwork() async {
        let items = Array(container.pinned.prefix(6)) + Array(container.recentlyAdded.prefix(6))
        let covers = items.map { item in
            switch item.artistAvatar {
            case .portrait(let artwork), .album(let artwork, _): artwork
            case .missing, nil: item.artwork
            }
        }
        await LocalArtworkImages.prepareFirstShelf(covers) { [self] id in
            await resolveArtworkFile(for: id, cachedOnly: true)
        }
    }

    private func retryCurrentPlaybackArtwork() {
        let player = container.player
        guard player.hasCurrent else { return }
        let indices = [player.currentIndex] + [player.nextPlaybackIndex].compactMap { $0 }
        var seen = Set<String>()
        for index in indices where player.occurrences.indices.contains(index) {
            let song = player.occurrences[index].song
            guard let id = song.artwork.loadID, seen.insert(id).inserted else { continue }
            requestArtwork(for: id)
        }
    }
}
