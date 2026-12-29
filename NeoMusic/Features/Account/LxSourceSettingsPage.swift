import FrontAMNavigation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LxSourceSettingsPage: View {
    @Environment(LxSourceStore.self) private var sources
    @State private var showsImport = false
    @State private var pendingDelete: LxStoredScript?

    var body: some View {
        @Bindable var sources = sources
        List {
            Section {
                Picker("首选音质", selection: sources.usesCellular ? $sources.cellularQuality : $sources.playbackQuality) {
                    ForEach(LxMusicQuality.allCases) { quality in
                        Text("\(quality.title)（\(quality.detailTitle)）").tag(quality)
                    }
                }
                LabeledContent("已支持的平台", value: supportedSummary)
            } header: {
                Text("播放音质")
            } footer: {
                Text("优先使用所选平台，失败时尝试其他音质和已启用的音乐源。仍不可用时，在其他平台查找歌名、歌手和时长相符的版本。")
            }

            Section {
                if sources.scripts.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("尚未导入音乐源", systemImage: "music.note.house")
                            .font(.headline)
                        Text("可通过链接、文件或粘贴代码导入 LX Music（落雪音乐）自定义源脚本，脚本头部需要包含 @name 等信息。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("导入音乐源") { showsImport = true }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.vertical, 6)
                } else {
                    ForEach(sources.scripts) { script in
                        NavigationLink(value: AccountRoute.sourceDetail(script.id)) {
                            SourceRow(script: script, status: sources.statuses[script.id] ?? .idle)
                        }
                        .accessibilityIdentifier("source.row.\(script.id)")
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.compactMap { sources.scripts.indices.contains($0) ? sources.scripts[$0].id : nil })
                        if ids.count == 1, let id = ids.first, let script = sources.scripts.first(where: { $0.id == id }) {
                            pendingDelete = script
                        } else {
                            sources.remove(ids: ids)
                        }
                    }
                    .onMove { from, to in sources.move(fromOffsets: from, toOffset: to) }
                }
            } header: {
                HStack {
                    Text("已导入的音乐源")
                    Spacer()
                    Button("导入", systemImage: "plus") { showsImport = true }
                }
            } footer: {
                Text("列表顺序即播放时的优先级。编辑列表可拖动排序，左滑可删除。")
            }

            if !sources.enabledScripts.isEmpty {
                SourceCheckSection()
            }

            if !sources.updateAlerts.isEmpty {
                Section("源更新提示") {
                    ForEach(Array(sources.updateAlerts.enumerated()), id: \.offset) { item in
                        let alert = item.element
                        VStack(alignment: .leading, spacing: 6) {
                            Text(alert.scriptName).font(.headline)
                            Text(alert.log).font(.footnote).foregroundStyle(.secondary)
                            HStack {
                                if let urlText = alert.updateURL, let url = URL(string: urlText) {
                                    Link("打开更新页面", destination: url).font(.footnote)
                                }
                                Spacer()
                                Button("知道了") { sources.dismissUpdateAlert(alert) }.font(.footnote)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("音乐源")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !sources.scripts.isEmpty { EditButton() }
        }
        .navigationDestination(isPresented: $showsImport) {
            LxSourceImportPage()
                .environment(sources)
        }
        .confirmationDialog("删除音乐源？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { script in
            Button("删除「\(script.metadata.name)」", role: .destructive) {
                sources.remove(id: script.id)
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text("删除后需要重新导入该脚本。")
        }
        .accessibilityIdentifier("sources.page")
    }

    private var supportedSummary: String {
        let keys = sources.supportedSources().filter { $0 != .local }
        if keys.isEmpty { return "未启用" }
        return keys.map(\.title).joined(separator: "、")
    }
}

private struct SourceRow: View {
    let script: LxStoredScript
    let status: LxSourceRuntimeStatus

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(script.metadata.name).font(.body).lineLimit(1)
                    if let version = script.metadata.version, !version.isEmpty {
                        Text("v\(version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            statusBadge
        }
        .opacity(script.enabled ? 1 : 0.55)
    }

    private var subtitle: String {
        let capabilities = script.capabilities
        let names = capabilities.keys.compactMap { LxSourceKey(rawValue: $0)?.title }
        var parts: [String] = []
        if !names.isEmpty { parts.append(names.joined(separator: "、")) }
        if let description = script.metadata.description, !description.isEmpty {
            parts.append(description)
        } else if let author = script.metadata.author, !author.isEmpty {
            parts.append("作者 \(author)")
        }
        return parts.isEmpty ? "自定义音乐源" : parts.joined(separator: " · ")
    }

    @ViewBuilder private var statusBadge: some View {
        switch status {
        case .loading:
            ProgressView().controlSize(.small)
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .accessibilityLabel("已初始化")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel("初始化失败")
        case .idle:
            if script.enabled {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "pause.circle")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("未启用")
            }
        }
    }
}

struct LxSourceDetailPage: View {
    let scriptID: String
    @Environment(LxSourceStore.self) private var sources
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDelete = false
    @State private var showsScript = false

    private var script: LxStoredScript? {
        sources.scripts.first(where: { $0.id == scriptID })
    }

    var body: some View {
        Group {
            if let script {
                List {
                    Section("信息") {
                        LabeledContent("名称", value: script.metadata.name)
                        if let version = script.metadata.version, !version.isEmpty {
                            LabeledContent("版本", value: version)
                        }
                        if let author = script.metadata.author, !author.isEmpty {
                            LabeledContent("作者", value: author)
                        }
                        if let homepage = script.metadata.homepage, let url = URL(string: homepage) {
                            Link(destination: url) {
                                LabeledContent("主页", value: homepage)
                            }
                        }
                        LabeledContent("导入时间", value: script.importedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    Section {
                        Toggle("启用此音乐源", isOn: Binding(
                            get: { script.enabled },
                            set: { sources.setEnabled(script.id, enabled: $0) }
                        ))
                    } header: {
                        Text("状态")
                    } footer: {
                        Text(statusDescription(script))
                    }
                    Section("支持的平台与音质") {
                        let capabilities = sources.currentCapabilities(for: script) ?? script.capabilities
                        if capabilities.isEmpty {
                            Text("等待脚本初始化以读取支持的平台…")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(LxSourceKey.allCases.filter { capabilities[$0.rawValue] != nil }) { source in
                                if let value = capabilities[source.rawValue] {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(source.title).font(.subheadline.weight(.medium))
                                        Text(value.qualitys.map(\.detailTitle).joined(separator: " / "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        Button("查看脚本内容") { showsScript = true }
                        Button("重新加载音乐源") { sources.reload() }
                        Button("删除音乐源", role: .destructive) { confirmsDelete = true }
                    }
                }
            } else {
                ContentUnavailableView("音乐源已删除", systemImage: "music.note.house")
            }
        }
        .navigationTitle(script?.metadata.name ?? "音乐源")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsScript) {
            NavigationStack {
                ScrollView {
                    Text(script.flatMap { sources.scriptText(for: $0) } ?? "")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                }
                .navigationTitle("脚本内容")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭") { showsScript = false }
                    }
                }
            }
        }
        .confirmationDialog("删除音乐源？", isPresented: $confirmsDelete) {
            Button("删除", role: .destructive) {
                sources.remove(id: scriptID)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后需要重新导入该脚本。")
        }
    }

    private func statusDescription(_ script: LxStoredScript) -> String {
        if !script.enabled { return "此音乐源暂未启用。" }
        switch sources.statuses[script.id] ?? .idle {
        case .idle: return "等待加载脚本…"
        case .loading: return "正在初始化脚本…"
        case .ready: return "脚本已初始化。可在音乐源列表中检测各平台的链接。"
        case .failed(let message): return message
        }
    }
}

private struct ScriptDocumentPicker: UIViewControllerRepresentable {
    let onSelection: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.javaScript, .plainText], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onSelection: (URL?) -> Void
        init(onSelection: @escaping (URL?) -> Void) { self.onSelection = onSelection }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onSelection(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onSelection(nil)
        }
    }
}

struct LxSourceImportPage: View {
    enum Mode: String, CaseIterable, Identifiable {
        case link, file, code
        var id: String { rawValue }
        var title: String {
            switch self {
            case .link: "链接"
            case .file: "文件"
            case .code: "粘贴脚本"
            }
        }
    }

    @Environment(LxSourceStore.self) private var sources
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.link
    @State private var link = ""
    @State private var code = ""
    @State private var selectedFile: (name: String, text: String)?
    @State private var isReading = false
    @State private var isImporting = false
    @State private var showsFileImporter = false
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Picker("导入方式", selection: $mode) {
                ForEach(Mode.allCases) { item in
                    Text(item.title).tag(item)
                }
            }
            .pickerStyle(.segmented)

            switch mode {
            case .link:
                Section {
                    TextField("https://example.com/lx-source.js", text: $link)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("source.import.link")
                } footer: {
                    Text("支持 https 链接或本机文件路径。脚本需包含 @name 等头部注释。")
                }
            case .file:
                Section {
                    if let selectedFile {
                        Label(selectedFile.name, systemImage: "doc.text")
                            .accessibilityIdentifier("source.import.selectedFile")
                    } else if isReading {
                        ProgressView("正在读取脚本…")
                    }
                    Button(selectedFile == nil ? "选择脚本文件…" : "重新选择…") { showsFileImporter = true }
                        .accessibilityIdentifier("source.import.file")
                } footer: {
                    Text("选择可信的 LX Music 自定义源脚本（.js），轻点「导入」后运行。")
                }
            case .code:
                Section {
                    TextEditor(text: $code)
                        .frame(minHeight: 240)
                        .font(.system(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityIdentifier("source.import.code")
                } footer: {
                    Text("粘贴 LX Music 自定义源脚本的完整内容。")
                }
            }

            if isImporting {
                Section {
                    ProgressView("正在导入并初始化音乐源…")
                }
            } else if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .font(.footnote)
                }
            }
        }
        .navigationTitle("导入音乐源")
        .disabled(isImporting || isReading)
        .onChange(of: mode) { errorMessage = nil }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("导入") {
                    Task { await performImport() }
                }
                .disabled(isImporting || isReading || !hasInput)
            }
        }
        .sheet(isPresented: $showsFileImporter) {
            ScriptDocumentPicker { url in
                showsFileImporter = false
                guard let url else { return }
                selectedFile = nil
                errorMessage = nil
                isReading = true
                Task {
                    defer { isReading = false }
                    do {
                        let text = try await LxSourceStore.readScriptFile(url)
                        selectedFile = (url.lastPathComponent, text)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    private var hasInput: Bool {
        switch mode {
        case .file: selectedFile != nil
        case .link: link.contains { !$0.isWhitespace }
        case .code: code.contains { !$0.isWhitespace }
        }
    }

    private func performImport() async {
        guard hasInput, !isReading, !isImporting else { return }
        isImporting = true
        errorMessage = nil
        defer { isImporting = false }
        do {
            let imported: LxStoredScript
            switch mode {
            case .link:
                imported = try await sources.importScript(from: link)
            case .file:
                guard let selectedFile else { return }
                imported = try await sources.importScript(text: selectedFile.text)
            case .code:
                imported = try await sources.importScript(text: code)
            }
            AppLogger.network.notice("lx.source.imported name=\(imported.metadata.name, privacy: .public)")
            dismiss()
        } catch is CancellationError {
        } catch {
            errorMessage = (error as? LxMusicError)?.errorDescription ?? error.localizedDescription
        }
    }
}

private struct SourceCheckSection: View {
    private struct Probe: Hashable {
        let scriptID: String
        let platform: LxSourceKey
        let quality: LxMusicQuality
    }

    @Environment(LxSourceStore.self) private var sources
    @State private var runID: UUID?
    @State private var results: [Probe: LxSourceStore.CheckResult] = [:]
    @State private var allQualities = true
    @State private var progress = ""

    var body: some View {
        Section {
            Picker("检测范围", selection: $allQualities) {
                Text("首选音质").tag(false)
                Text("全部音质").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(runID != nil)
            Button {
                if runID == nil {
                    reset()
                    runID = UUID()
                } else {
                    runID = nil
                    progress = "已停止"
                }
            } label: {
                HStack {
                    if runID != nil { ProgressView().controlSize(.small) }
                    Text(runID == nil ? "一键检测音乐源" : "停止检测")
                    Spacer()
                    Text(progress).font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("sources.check")
        } header: {
            Text("音源检测")
        } footer: {
            Text("用《慌啥子嘛》逐档检查脚本和链接响应头，不播放歌曲。样本缺少的音质会标为未检测。链接可达不代表可以解码。")
        }
        .task(id: runID) {
            guard let id = runID else { return }
            await run(id)
        }
        .onChange(of: sources.enabledScripts) { reset() }
        .onChange(of: sources.playbackQuality) { reset() }
        .onChange(of: allQualities) { reset() }

        if runID != nil || !results.isEmpty || !progress.isEmpty {
            ForEach(sources.enabledScripts) { script in
                Section(script.metadata.name) {
                    let platforms = supported(script)
                    if sources.statuses[script.id]?.isReady != true {
                        Text("脚本尚未就绪，请检查初始化状态")
                    } else if platforms.isEmpty {
                        Text("没有可检测的在线平台")
                    }
                    ForEach(platforms) { platform in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(platform.title).font(.subheadline.weight(.semibold))
                            ForEach(probes(script, platform), id: \.self) { probe in
                                resultRow(probe)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }

    private func resultRow(_ probe: Probe) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(probe.quality.detailTitle).fontWeight(.medium)
            Spacer(minLength: 4)
            if let result = results[probe] {
                switch result {
                case .reachable: Image(systemName: "checkmark.circle").foregroundStyle(.green)
                case .uncertain: Image(systemName: "questionmark.circle").foregroundStyle(.orange)
                case .failed: Image(systemName: "xmark.circle").foregroundStyle(.red)
                }
                Text(result.message).multilineTextAlignment(.trailing)
            } else {
                Text(runID == nil ? "未检测" : "等待检测").foregroundStyle(.secondary)
            }
        }
        .font(.footnote)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func reset() {
        runID = nil
        results.removeAll()
        progress = ""
    }

    private func supported(_ script: LxStoredScript) -> [LxSourceKey] {
        let caps = sources.statuses[script.id]?.capabilities
        return LxSourceKey.catalogSources.filter { caps?[$0.rawValue]?.supports(LxSourceCapabilities.musicURL) == true }
    }

    private func probes(_ script: LxStoredScript, _ platform: LxSourceKey) -> [Probe] {
        let qualities = allQualities ? Array(LxMusicQuality.allCases.reversed()) : [sources.playbackQuality]
        return qualities.map { Probe(scriptID: script.id, platform: platform, quality: $0) }
    }

    private func run(_ id: UUID) async {
        let scripts = sources.enabledScripts
        let targets = LxSourceKey.catalogSources.filter { platform in
            scripts.contains { supported($0).contains(platform) }
        }
        let keyword = "慌啥子嘛"
        progress = "正在查询样本"
        let pages = await LxCatalogClient().searchPages(keyword, sources: targets, page: 1, limit: 20)
        guard runID == id, !Task.isCancelled else { return }
        let total = scripts.reduce(0) { $0 + supported($1).count } * (allQualities ? LxMusicQuality.allCases.count : 1)
        for script in scripts {
            for (platform, page) in zip(targets, pages) where supported(script).contains(platform) {
                let available = sources.statuses[script.id]?.capabilities?[platform.rawValue]?.qualitys ?? []
                for probe in probes(script, platform) {
                    guard runID == id, !Task.isCancelled else { return }
                    progress = "\(platform.title) \(results.count + 1)/\(total)"
                    let result: LxSourceStore.CheckResult
                    if !available.contains(probe.quality) {
                        result = .uncertain("脚本不支持此音质")
                    } else {
                        switch page {
                        case .failure: result = .uncertain("曲库搜索失败，未检测")
                        case .success(let value):
                            if let song = value.songs.first(where: { $0.name == keyword }) {
                                result = await sources.check(script, song: song, quality: probe.quality)
                            } else {
                                result = .uncertain("未找到样本，未检测")
                            }
                        }
                    }
                    guard runID == id, !Task.isCancelled else { return }
                    results[probe] = result
                }
            }
        }
        progress = "检测完成"
        runID = nil
    }
}
