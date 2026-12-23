import SwiftUI
import UIKit

struct MusicQualitySettingsPage: View {
    @Environment(LxSourceStore.self) private var sources
    @Environment(\.songRowPlayback) private var playback

    var body: some View {
        @Bindable var sources = sources
        Form {
            Section {
                Picker("Wi-Fi 播放", selection: $sources.playbackQuality) {
                    ForEach(LxMusicQuality.allCases) { quality in
                        Text("\(quality.title)（\(quality.detailTitle)）").tag(quality)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("quality.wifi")
                Picker("蜂窝网络播放", selection: $sources.cellularQuality) {
                    ForEach(LxMusicQuality.allCases) { quality in
                        Text("\(quality.title)（\(quality.detailTitle)）").tag(quality)
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("quality.cellular")
            } header: {
                Text("流播放音质")
            } footer: {
                Text("播放时会按首选音质向音乐源脚本请求音乐链接；脚本不支持该音质时会自动降到可用的音质。")
            }
            if let model = playback as? NowPlayingModel {
                @Bindable var model = model
                Section {
                    Toggle("AutoMix 智能衔接", isOn: $model.isAutoMixEnabled)
                        .accessibilityIdentifier("playback.autoMix")
                    if model.isAutoMixEnabled {
                        Picker("对拍门槛", selection: $model.autoMixThreshold) {
                            Text("标准（0.42）").tag(AutoMixThreshold.standard)
                            Text("宽松（0.20）").tag(AutoMixThreshold.relaxed)
                        }
                        .accessibilityIdentifier("playback.autoMixThreshold")
                    }
                } footer: {
                    Text(model.autoMixStatus ?? "适用于本地、已下载和在线歌曲。在线歌曲需要提前补取音频，可能使用蜂窝流量。宽松档会尝试更多组合，节拍不清晰时可能出现错拍。")
                }
            }
            Section {
                LabeledContent("当前音质", value: Self.actualQuality(for: playback as? NowPlayingModel))
                    .accessibilityIdentifier("quality.actual")
            }
        }
        .navigationTitle("音质与音效")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("quality.page")
    }

    static func actualQuality(for model: NowPlayingModel?) -> String {
        guard let model, model.hasCurrent else { return "未在播放歌曲" }
        if model.displaysDownloadedQuality() {
            if let format = model.loadedAudioFileFormat { return "已下载（\(format)）" }
            return "已下载"
        }
        guard model.current.isOnline, let value = model.actualQuality else { return "未在播放歌曲" }
        if let quality = LxMusicQuality.parse(value) {
            return "\(quality.title)（\(quality.detailTitle)）"
        }
        return value
    }
}

struct MusicQualityFeedback: ViewModifier {
    var isVisible = true
    @Environment(\.libraryToastCenter) private var toasts

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if isVisible, let toasts, let presentation = toasts.current, case .error = presentation.toast {
                LibraryToastView(toast: presentation.toast, dismiss: { toasts.dismiss(presentation) }, openRoute: { _ in })
                    .padding(presentation.toast.insets)
            }
        }
    }
}
