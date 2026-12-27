import SwiftUI

/// Storage summary for artwork cached while browsing LX sources.
struct PlaybackStorageSettingsPage: View {
    @State private var artworkBytes: Int64 = 0
    @State private var isClearing = false
    @State private var confirmsClear = false
    @State private var reloadID = UUID()

    var body: some View {
        Form {
            Section {
                LabeledContent("封面缓存", value: formatted(artworkBytes))
                    .accessibilityIdentifier("storage.artwork.usage")
                Button(role: .destructive) {
                    confirmsClear = true
                } label: {
                    HStack {
                        Text(isClearing ? "正在清除缓存…" : "清除封面缓存")
                        Spacer()
                        if isClearing { ProgressView() }
                    }
                }
                .disabled(isClearing || artworkBytes == 0)
                .accessibilityIdentifier("storage.clear")
            } header: {
                Text("在线播放缓存")
            } footer: {
                Text("仅移除浏览和播放过程中缓存的封面图片，不会影响本地资料库与导入的音乐源脚本。")
            }
        }
        .navigationTitle("存储与缓存")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("cache.page")
        .task(id: reloadID) {
            artworkBytes = await Self.directorySize(AppStoragePaths.lxArtworkCache)
        }
        .alert("清除封面缓存？", isPresented: $confirmsClear) {
            Button("清除", role: .destructive) {
                isClearing = true
                Task {
                    await LxArtworkCache.shared.clear()
                    artworkBytes = 0
                    isClearing = false
                    reloadID = UUID()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅移除在线歌曲的封面缓存图片。")
        }
    }

    private func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func directorySize(_ url: URL) async -> Int64 {
        await Task.detached(priority: .utility) {
            guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey],
                                                                  options: [.skipsHiddenFiles]) else { return 0 }
            var total: Int64 = 0
            while let file = enumerator.nextObject() as? URL {
                if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    total += Int64(size)
                }
            }
            return total
        }.value
    }
}
