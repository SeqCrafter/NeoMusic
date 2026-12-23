import SwiftUI
import UIKit

enum AccountRoute: Hashable {
    case sources, sourceDetail(String), quality, cache, tabs, developerMessage, checkUpdates
}

struct AccountPage: View {
    @Environment(LxSourceStore.self) private var sources
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(PlaylistLibrary.self) private var playlistLibrary: PlaylistLibrary?
    @AppStorage(AppDefaultsKey.immersiveModeEnabled) private var immersiveModeEnabled = false
    @AppStorage(AppTabOrder.storageKey) private var storedTabOrder = AppTabOrder.defaultRaw
    @AppStorage(AppTabOrder.hiddenKey) private var storedTabHidden: String?
    @State private var path: [AccountRoute]

    init(initialRoute: AccountRoute? = nil) {
        _path = State(initialValue: initialRoute.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    NavigationLink(value: AccountRoute.sources) {
                        SettingsRowLabel(
                            title: "音乐源",
                            systemImage: "music.note.house",
                            detail: sourceSummary
                        )
                    }
                    .accessibilityIdentifier("account.sources")
                } header: {
                    Text("落雪音乐源")
                } footer: {
                    Text(sources.enabledScripts.isEmpty
                        ? "导入 LX Music 自定义源脚本后即可搜索并播放音乐。"
                        : "脚本按列表顺序依次尝试，可在「音乐源」中调整优先级、启用状态与音质。")
                }

                Section("播放与音频") {
                    NavigationLink(value: AccountRoute.quality) {
                        SettingsRowLabel(
                            title: "音质与音效",
                            systemImage: "waveform",
                            detail: sources.playbackQuality.title
                        )
                    }
                    .accessibilityIdentifier("account.quality")

                    NavigationLink(value: AccountRoute.cache) {
                        SettingsRowLabel(title: "存储与缓存", systemImage: "internaldrive")
                    }
                    .accessibilityIdentifier("account.cache")
                }

                Section {
                    NavigationLink(value: AccountRoute.tabs) {
                        SettingsRowLabel(
                            title: "标签页",
                            systemImage: "square.grid.2x2",
                            detail: "\(displayedTabCount) 个标签"
                        )
                    }
                    .accessibilityIdentifier("account.tabs")

                    Toggle(isOn: $immersiveModeEnabled) {
                        SettingsRowLabel(title: "沉浸模式", systemImage: "sparkles")
                    }
                    .accessibilityIdentifier("account.immersiveMode")
                } header: {
                    Text("外观与导航")
                } footer: {
                    Text(immersiveModeDescription)
                }

                Section {
                    NavigationLink(value: AccountRoute.developerMessage) {
                        SettingsRowLabel(title: "开发者留言板", systemImage: "text.bubble")
                    }
                    .accessibilityIdentifier("account.developerMessage")

                    NavigationLink(value: AccountRoute.checkUpdates) {
                        SettingsRowLabel(
                            title: "检查更新",
                            systemImage: "arrow.down.app",
                            detail: "v\(Bundle.main.neoMusicShortVersion)"
                        )
                    }
                    .accessibilityIdentifier("account.checkUpdates")
                } header: {
                    Text("关于与支持")
                } footer: {
                    Text("NeoMusic 不需要登录任何账户，也不会收集你的搜索与收听记录。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭", systemImage: "xmark", role: .close) { dismiss() }
                        .accessibilityIdentifier("account.close")
                }
            }
            .navigationDestination(for: AccountRoute.self) { route in
                switch route {
                case .sources:
                    LxSourceSettingsPage()
                case .sourceDetail(let id):
                    LxSourceDetailPage(scriptID: id)
                case .quality:
                    MusicQualitySettingsPage()
                case .cache:
                    PlaybackStorageSettingsPage()
                case .tabs:
                    TabOrderPage()
                case .developerMessage:
                    DeveloperMessagePage()
                case .checkUpdates:
                    AppUpdatePage()
                }
            }
            .accessibilityIdentifier("account.page")
        }
        .onAppear {
            AppLogger.navigation.notice("nav.account.open")
        }
        .onChange(of: path) { _, current in
            let destination = current.last.map(Self.diagnosticRouteName) ?? "root"
            AppLogger.navigation.notice("nav.account.route page=\(destination, privacy: .public)")
        }
    }

    private var sourceSummary: String {
        if sources.scripts.isEmpty { return "未导入" }
        let enabled = sources.enabledScripts.count
        return "\(enabled)/\(sources.scripts.count) 个已启用"
    }

    private var immersiveModeDescription: String {
        if horizontalSizeClass == .regular {
            return "开启沉浸模式后，全屏播放器将展示铺满顶部的沉浸式封面（iPad 专辑与播放列表保持宽屏分栏布局）。"
        }
        return "开启沉浸模式后，专辑、播放列表与播放器页面将展示铺满顶部的沉浸式封面。"
    }

    private var displayedTabCount: Int {
        let playlistIDs = (playlistLibrary?.playlists ?? []).compactMap { item -> String? in
            guard !item.isSystem, !item.isDownloadedSnapshot, !item.id.isEmpty, !item.id.contains(",") else { return nil }
            return item.id
        }
        return AppTabOrder.visible(order: storedTabOrder, hidden: storedTabHidden, playlists: playlistIDs).count + 1
    }

    private static func diagnosticRouteName(_ route: AccountRoute) -> String {
        switch route {
        case .sources: "sources"
        case .sourceDetail: "source_detail"
        case .quality: "quality"
        case .cache: "cache"
        case .tabs: "tabs"
        case .developerMessage: "developer_message"
        case .checkUpdates: "check_updates"
        }
    }
}

private struct SettingsRowIcon: View {
    let systemImage: String
    @ScaledMetric(relativeTo: .body) private var width = 24.0

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(.primary)
            .frame(width: width, alignment: .center)
            .accessibilityHidden(true)
    }
}

private struct SettingsRowLabel: View {
    let title: LocalizedStringKey
    let systemImage: String
    var detail: String? = nil
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 12) {
            SettingsRowIcon(systemImage: systemImage)
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    if let detail {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            } else {
                Text(title)
                    .foregroundStyle(.primary)
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                if let detail {
                    Spacer(minLength: 8)
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }
}

private struct TabOrderPage: View {
    @Environment(PlaylistLibrary.self) private var playlistLibrary
    @AppStorage(AppTabOrder.storageKey) private var storedOrder = AppTabOrder.defaultRaw
    @AppStorage(AppTabOrder.hiddenKey) private var storedHidden: String?
    private var playlistIDs: [String] {
        playlistLibrary.playlists.compactMap { item in
            guard !item.isSystem, !item.isDownloadedSnapshot, !item.id.isEmpty, !item.id.contains(",") else { return nil }
            return item.id
        }
    }
    private var order: [AppTab] { AppTabOrder.resolve(storedOrder, playlists: playlistIDs) }
    private var shown: [AppTab] { AppTabOrder.visible(order: storedOrder, hidden: storedHidden, playlists: playlistIDs) }
    private var hidden: Set<AppTab> { AppTabOrder.effectiveHidden(order: storedOrder, hidden: storedHidden, playlists: playlistIDs) }
    private var hiddenInOrder: [AppTab] { order.filter { hidden.contains($0) } }

    init(defaults: UserDefaults = .standard) {
        _storedOrder = AppStorage(wrappedValue: AppTabOrder.defaultRaw, AppTabOrder.storageKey, store: defaults)
        _storedHidden = AppStorage(AppTabOrder.hiddenKey, store: defaults)
    }

    var body: some View {
        let ids = playlistIDs
        let currentOrder = AppTabOrder.resolve(storedOrder, playlists: ids)
        let currentShown = AppTabOrder.visible(order: storedOrder, hidden: storedHidden, playlists: ids)
        let currentHidden = AppTabOrder.effectiveHidden(order: storedOrder, hidden: storedHidden, playlists: ids)
        let currentHiddenInOrder = currentOrder.filter { currentHidden.contains($0) }
        let canRemove = currentShown.count > 1
        let canAdd = currentShown.count < AppTabOrder.maxVisible
        let playlistTitles = Dictionary(uniqueKeysWithValues: playlistLibrary.playlists.map { ($0.id, $0.title) })
        func titleForTab(_ tab: AppTab) -> String {
            if case .playlist(let id) = tab { return playlistTitles[id] ?? "播放列表" }
            return tab.title
        }
        return Form {
            Section("显示的标签") {
                ForEach(currentShown) { tab in
                    HStack {
                        tabLabel(tab, title: titleForTab(tab))
                        Spacer()
                        Button { setHidden(tab, true) } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                        }
                        .buttonStyle(.borderless)
                        .disabled(!canRemove)
                        .accessibilityLabel("移除\(titleForTab(tab))")
                    }
                    .accessibilityIdentifier("tab-order.\(tab.rawValue)")
                }
                .onMove(perform: moveShown)
                tabLabel(.search, title: AppTab.search.title)
                    .foregroundStyle(.secondary)
                    .moveDisabled(true)
            }

            if !currentHiddenInOrder.isEmpty {
                Section("可添加的标签") {
                    ForEach(currentHiddenInOrder) { tab in
                        HStack {
                            tabLabel(tab, title: titleForTab(tab)).foregroundStyle(.secondary)
                            Spacer()
                            Button { setHidden(tab, false) } label: {
                                Image(systemName: "plus.circle.fill").foregroundStyle(.green)
                            }
                            .buttonStyle(.borderless)
                            .disabled(!canAdd)
                            .accessibilityLabel("添加\(titleForTab(tab))")
                        }
                        .moveDisabled(true)
                    }
                }
            }

            Section {
                Button("恢复默认") {
                    storedOrder = AppTabOrder.defaultRaw
                    storedHidden = AppTabOrder.raw(AppTabOrder.defaultHidden)
                }
                .disabled(currentShown == [.home, .library] && currentHidden.subtracting(ids.map(AppTab.playlist)) == AppTabOrder.defaultHidden)
            }
        }
        .environment(\.editMode, .constant(.active))
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .navigationTitle("标签页")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("account.tab-order")
    }

    private func moveShown(from source: IndexSet, to destination: Int) {
        let ids = playlistIDs
        let currentOrder = AppTabOrder.resolve(storedOrder, playlists: ids)
        let currentHidden = AppTabOrder.effectiveHidden(order: storedOrder, hidden: storedHidden, playlists: ids)
        var reordered = AppTabOrder.visible(order: storedOrder, hidden: storedHidden, playlists: ids)
        reordered.move(fromOffsets: source, toOffset: destination)
        var iterator = reordered.makeIterator()
        storedOrder = AppTabOrder.raw(currentOrder.map { tab in
            currentHidden.contains(tab) ? tab : (iterator.next() ?? tab)
        })
    }

    private func setHidden(_ tab: AppTab, _ isHidden: Bool) {
        var updated = hidden
        if isHidden { updated.insert(tab) } else { updated.remove(tab) }
        let current = order
        if case .playlist = tab, !isHidden { storedOrder = AppTabOrder.raw(current) }
        storedHidden = AppTabOrder.raw(current.filter(updated.contains))
    }

    private func tabLabel(_ tab: AppTab, title: String) -> some View {
        Label {
            Text(title)
        } icon: {
            if tab == .home {
                Image("HomeTabIcon").resizable().scaledToFit()
            } else {
                Image(systemName: tab.systemImage)
            }
        }
    }
}
