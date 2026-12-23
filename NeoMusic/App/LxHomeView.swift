import FrontAMCore
import FrontAMPages
import SwiftUI

/// Home page for the LX Music powered client: source status and hot search keywords.
struct LxHomeView: View {
    let lx: LxMusicIntegration
    @Environment(LxSourceStore.self) private var sources
    @Environment(SearchMusicIntegration.self) private var search: SearchMusicIntegration?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsSettings = false
    @State private var didRequestHotKeywords = false

    private var margin: CGFloat { sizeClass == .regular ? 28 : 20 }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if sources.enabledScripts.isEmpty {
                    emptySourceCard
                }
                hotSection
                sourceStatusSection
            }
            .padding(.horizontal, margin)
            .padding(.top, 8)
            .padding(.bottom, 110)
        }
        .background(Color(.systemBackground))
        .libraryNavigationTitle("主页")
        .libraryHomeNavigation(title: "主页")
        .toolbarTitleDisplayMode(.inlineLarge)
        .libraryRootAccountButton()
        .task {
            guard !didRequestHotKeywords else { return }
            didRequestHotKeywords = true
            await lx.refreshHotKeywords()
        }
        .refreshable {
            await lx.refreshHotKeywords(force: true)
        }
        .sheet(isPresented: $showsSettings) {
            AccountPage(initialRoute: .sources)
                .environment(sources)
                .presentationSizing(.page)
        }
        .accessibilityIdentifier("home.page")
    }

    private var emptySourceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("导入落雪音乐源", systemImage: "music.note.house")
                .font(.title3.bold())
            Text("NeoMusic 不再登录网易云账号，所有在线歌曲都由你导入的 LX Music（落雪音乐）自定义源脚本来解析播放链接。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Button {
                showsSettings = true
            } label: {
                Text("导入音乐源").font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("home.importSource")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
    }

    private var hotSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("热门搜索").font(.title3.bold())
                Spacer()
                if lx.isLoadingHotKeywords {
                    ProgressView().controlSize(.small)
                } else {
                    Button {
                        Task { await lx.refreshHotKeywords(force: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 36, height: 36)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("刷新热门搜索")
                }
            }
            if lx.hotKeywords.isEmpty {
                if lx.isLoadingHotKeywords {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在获取热门搜索…").font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if let error = lx.hotKeywordError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).font(.subheadline).foregroundStyle(.secondary)
                        Button("重试") {
                            Task { await lx.refreshHotKeywords(force: true) }
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8, alignment: .leading)],
                          alignment: .leading, spacing: 8) {
                    ForEach(lx.hotKeywords, id: \.self) { keyword in
                        Button {
                            openSearch(keyword)
                        } label: {
                            Text(keyword)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(.secondarySystemFill), in: .capsule)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home.hot.\(keyword)")
                    }
                }
            }
        }
    }

    private var sourceStatusSection: some View {
        let readyKeys = sources.supportedSources().filter { $0 != .local }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("音乐源").font(.title3.bold())
                Spacer()
                Button("管理") { showsSettings = true }
                    .font(.subheadline.weight(.medium))
            }
            if sources.scripts.isEmpty {
                Text("尚未导入音乐源脚本。").font(.subheadline).foregroundStyle(.secondary)
            } else if readyKeys.isEmpty {
                Text("已导入 \(sources.scripts.count) 个脚本，但还没有就绪的音乐源。检查「音乐源」中的状态或错误信息。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("已启用 \(sources.enabledScripts.count) 个脚本，可解析 \(readyKeys.map(\.title).joined(separator: "、")) 的歌曲。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8, alignment: .leading)],
                          alignment: .leading, spacing: 8) {
                    ForEach(readyKeys) { key in
                        Text(key.title)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.tertiarySystemFill), in: .capsule)
                    }
                }
            }
        }
    }

    private func openSearch(_ keyword: String) {
        search?.startSearch(keyword)
        NotificationCenter.default.post(name: .neoMusicSelectTab, object: AppTab.search)
    }
}
