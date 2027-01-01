import SwiftUI

@main
struct NeoMusicApp: App {
    @State private var runtime: AppRuntime
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let interval = PerformanceDiagnostics.begin("AppInitialization")
        defer { PerformanceDiagnostics.end("AppInitialization", interval) }
        Task.detached(priority: .userInitiated) {
            let preparation = PerformanceDiagnostics.begin("ImageCachePreparation")
            defer { PerformanceDiagnostics.end("ImageCachePreparation", preparation) }
            ArtworkImagePipeline.configureMemoryCache()
        }
        let runtime = AppRuntime.shared
        LibraryNetworkAccess.configure(isOffline: { runtime.sources.isOffline }, toasts: runtime.container.toasts)
        _runtime = State(initialValue: runtime)
        #if DEBUG
        if !DebugLaunchRouter.isPreviewLaunch { runtime.start() }
        #else
        runtime.start()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if DebugLaunchRouter.isPreviewLaunch {
                DebugLaunchRouter.previewRoot()
                    .environment(runtime.container.playlistLibrary)
                    .environment(runtime.sources)
            } else {
                libraryApp
            }
            #else
            libraryApp
            #endif
        }
        .commands {
            CommandMenu("控制") {
                let player = runtime.container.player
                Button(player.isPlaying ? "暂停" : "播放") {
                    player.togglePlayback()
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!player.hasCurrent)

                Button("下一首") {
                    player.skipForward()
                }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(!player.canSkipForward)

                Button("上一首") {
                    player.skipBackward()
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(!player.hasCurrent)

                Divider()

                Button(player.isShuffled ? "关闭随机播放" : "随机播放") {
                    player.isShuffled.toggle()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(!player.hasCurrent)

                Button("切换循环模式") {
                    player.cycleRepeat()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(!player.hasCurrent)

                Divider()

                Button("显示或隐藏正在播放") {
                    NotificationCenter.default.post(name: .neoMusicToggleNowPlaying, object: nil)
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(!player.hasCurrent)
            }
            CommandGroup(after: .sidebar) {
                Button("主页") {
                    NotificationCenter.default.post(name: .neoMusicSelectTab, object: AppTab.home)
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("资料库") {
                    NotificationCenter.default.post(name: .neoMusicSelectTab, object: AppTab.library)
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("喜爱歌曲") {
                    NotificationCenter.default.post(name: .neoMusicSelectTab, object: AppTab.favorites)
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("搜索") {
                    NotificationCenter.default.post(name: .neoMusicFocusSearch, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)
            }
        }
        .onChange(of: runtime.container.runtime.hasRestoredPlayback) { _, _ in runtime.completeRestoredPlayback() }
        .onChange(of: runtime.container.player.hasCurrent) { _, _ in runtime.completeRestoredPlayback() }
        .onChange(of: scenePhase) { previous, phase in runtime.sceneDidChange(from: previous, to: phase) }
    }

    private var libraryApp: some View {
        runtime.container.app
            .overlay { LaunchReveal() }
            .onChange(of: runtime.sources.currentQuality) { _, _ in
                runtime.container.player.reloadPreparedNextResource()
            }
            .onChange(of: runtime.sources.isOffline) { _, _ in
                runtime.container.player.autoplayAvailabilityChanged()
            }
            .onChange(of: runtime.online.recommendationSources) { _, _ in
                runtime.container.player.autoplayAvailabilityChanged()
                runtime.container.player.reloadPreparedNextResource()
            }
            .environment(runtime.sources)
            .environment(runtime.online)
            .environment(runtime.search)
            .environment(\.artworkLoadAction, runtime.artworkLoadAction)
    }
}

extension Notification.Name {
    static let neoMusicSelectTab = Notification.Name("NeoMusic.SelectTab")
    static let neoMusicFocusSearch = Notification.Name("NeoMusic.FocusSearch")
    static let neoMusicToggleNowPlaying = Notification.Name("NeoMusic.ToggleNowPlaying")
}
