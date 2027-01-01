import CryptoKit
import Foundation
import Observation

enum LxSourceRuntimeStatus: Equatable, Sendable {
    case idle
    case loading
    case ready([String: LxSourceCapabilities])
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var capabilities: [String: LxSourceCapabilities]? {
        if case .ready(let value) = self { return value }
        return nil
    }

    var errorMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

/// Owns imported LX Music source scripts, keeps them in priority order and resolves songs through them.
@MainActor @Observable
final class LxSourceStore {
    static let shared = LxSourceStore()

    private(set) var scripts: [LxStoredScript] = []
    private(set) var statuses: [String: LxSourceRuntimeStatus] = [:]
    private(set) var updateAlerts: [LxScriptUpdateAlert] = []
    private(set) var isImporting = false
    var importError: String?

    var playbackQuality: LxMusicQuality {
        didSet {
            guard playbackQuality != oldValue else { return }
            defaults.set(playbackQuality.rawValue, forKey: AppDefaultsKey.lxPlaybackQuality)
        }
    }

    var cellularQuality: LxMusicQuality {
        didSet { defaults.set(cellularQuality.rawValue, forKey: AppDefaultsKey.lxCellularQuality) }
    }
    var isOffline = false
    var usesCellular = false
    var currentQuality: LxMusicQuality { usesCellular ? cellularQuality : playbackQuality }

    @ObservationIgnored private let indexURL: URL
    @ObservationIgnored private let scriptDirectory: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var runtimes: [String: LxScriptRuntime] = [:]
    @ObservationIgnored private var activationTokens: [String: UUID] = [:]
    @ObservationIgnored private var didPrepare = false

    init(indexURL: URL = AppStoragePaths.lxSourceIndex,
         scriptDirectory: URL = AppStoragePaths.lxSourceScripts,
         defaults: UserDefaults = .standard) {
        self.indexURL = indexURL
        self.scriptDirectory = scriptDirectory
        self.defaults = defaults
        let storedQuality = defaults.string(forKey: AppDefaultsKey.lxPlaybackQuality)
            .flatMap(LxMusicQuality.parse) ?? .flac
        playbackQuality = storedQuality
        cellularQuality = defaults.string(forKey: AppDefaultsKey.lxCellularQuality)
            .flatMap(LxMusicQuality.parse) ?? storedQuality
        loadIndex()
    }

    // MARK: - Lifecycle

    func prepare() async {
        guard !didPrepare else { return }
        didPrepare = true
        for script in scripts where script.enabled {
            await activate(script)
        }
    }

    private func loadIndex() {
        guard let stored = try? AtomicJSONStore.read([LxStoredScript].self, from: indexURL) else {
            scripts = []
            return
        }
        scripts = stored
        for script in scripts where statuses[script.id] == nil {
            statuses[script.id] = .idle
        }
    }

    private func persist() {
        do {
            try AtomicJSONStore.write(scripts, to: indexURL)
        } catch {
            AppLogger.failure(AppLogger.library, "lx.sources.persist", error: error)
        }
    }

    // MARK: - Import / edit

    @discardableResult
    func importScript(file url: URL) async throws -> LxStoredScript {
        let text = try await Self.readScriptFile(url)
        return try await importScript(text: text)
    }

    // Acquire the file while the picker grant is valid. Never run code during selection.
    static func readScriptFile(_ url: URL) async throws -> String {
        guard url.isFileURL else { throw LxMusicError.invalidScript }
        let text: String
        do {
            text = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try String(contentsOf: url, encoding: .utf8)
            }.value
        } catch {
            throw LxMusicError.sourceInitFailed("无法读取脚本文件：\(error.localizedDescription)")
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LxMusicError.invalidScript
        }
        return text
    }

    @discardableResult
    func importScript(from urlString: String) async throws -> LxStoredScript {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LxMusicError.invalidScript }
        if trimmed.hasPrefix("/"), !trimmed.hasPrefix("/*") {
            return try await importScript(file: URL(filePath: trimmed))
        }
        isImporting = true
        importError = nil
        defer { isImporting = false }
        let text: String
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" || scheme == "file" {
            if scheme == "file" {
                return try await importScript(file: url)
            } else {
                var request = URLRequest(url: url, timeoutInterval: 20)
                request.setValue("NeoMusic/1.0", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw LxMusicError.requestFailed("下载脚本失败（\(http.statusCode)）")
                }
                text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            }
        } else {
            text = trimmed
        }
        let sourceURL = (URL(string: trimmed)?.scheme?.lowercased().hasPrefix("http") == true) ? trimmed : nil
        return try await importScript(text: text, sourceURL: sourceURL)
    }

    @discardableResult
    func importScript(text: String, sourceURL: String? = nil) async throws -> LxStoredScript {
        let code = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { throw LxMusicError.invalidScript }
        guard let metadata = LxScriptMetadata.parse(from: code) else { throw LxMusicError.invalidScript }
        isImporting = true
        importError = nil
        defer { isImporting = false }

        let digest = SHA256.hash(data: Data(code.utf8)).map { String(format: "%02x", $0) }.joined()
        let id = String(digest.prefix(16))
        let fileName = "\(id).js"
        let fileURL = scriptDirectory.appending(path: fileName, directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(at: scriptDirectory, withIntermediateDirectories: true)
            try Data(code.utf8).write(to: fileURL, options: .atomic)
        } catch {
            throw LxMusicError.sourceInitFailed("无法保存脚本文件：\(error.localizedDescription)")
        }

        if let index = scripts.firstIndex(where: { $0.id == id }) {
            scripts[index].metadata = metadata
            scripts[index].sourceURL = sourceURL ?? scripts[index].sourceURL
            scripts[index].enabled = true
            persist()
            return try await activateImported(scripts[index])
        }

        let script = LxStoredScript(id: id, metadata: metadata, scriptFileName: fileName,
                                    importedAt: Date(), sourceURL: sourceURL, enabled: true,
                                    capabilities: [:])
        scripts.append(script)
        persist()
        return try await activateImported(script)
    }

    private func activateImported(_ script: LxStoredScript) async throws -> LxStoredScript {
        await activate(script)
        if let message = statuses[script.id]?.errorMessage {
            throw LxMusicError.sourceInitFailed("脚本已保存，但初始化失败：\(message)")
        }
        guard statuses[script.id]?.isReady == true,
              let current = scripts.first(where: { $0.id == script.id }) else { throw LxMusicError.cancelled }
        return current
    }

    func remove(id: String) {
        remove(ids: [id])
    }

    func remove(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        for id in ids {
            activationTokens[id] = nil
            runtimes.removeValue(forKey: id)?.close()
            statuses.removeValue(forKey: id)
            updateAlerts.removeAll { $0.scriptID == id }
            if let script = scripts.first(where: { $0.id == id }) {
                try? FileManager.default.removeItem(at: scriptDirectory.appending(path: script.scriptFileName, directoryHint: .notDirectory))
            }
        }
        scripts.removeAll { ids.contains($0.id) }
        persist()
    }

    func setEnabled(_ id: String, enabled: Bool) {
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[index].enabled = enabled
        persist()
        if enabled {
            let script = scripts[index]
            Task { await activate(script) }
        } else {
            activationTokens[id] = nil
            runtimes.removeValue(forKey: id)?.close()
            statuses[id] = .idle
        }
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().compactMap { scripts.indices.contains($0) ? scripts[$0] : nil }
        guard !moving.isEmpty else { return }
        let remaining = scripts.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        let removedBeforeDestination = source.filter { $0 < destination }.count
        let index = max(0, min(destination - removedBeforeDestination, remaining.count))
        var updated = remaining
        updated.insert(contentsOf: moving, at: index)
        scripts = updated
        persist()
    }

    func reload() {
        for (id, runtime) in runtimes {
            runtime.close()
            statuses[id] = .idle
        }
        runtimes.removeAll()
        activationTokens.removeAll()
        didPrepare = false
        Task { await prepare() }
    }

    func dismissUpdateAlert(_ alert: LxScriptUpdateAlert) {
        updateAlerts.removeAll { $0 == alert }
    }

    func scriptText(for script: LxStoredScript) -> String? {
        try? String(contentsOf: scriptDirectory.appending(path: script.scriptFileName, directoryHint: .notDirectory), encoding: .utf8)
    }

    // MARK: - Runtime activation

    private func activate(_ script: LxStoredScript) async {
        guard script.enabled else { return }
        let token = UUID()
        activationTokens[script.id] = token
        statuses[script.id] = .loading
        runtimes.removeValue(forKey: script.id)?.close()
        guard let code = scriptText(for: script) else {
            statuses[script.id] = .failed("无法读取脚本文件")
            return
        }
        let runtime = LxScriptRuntime(
            scriptID: script.id,
            metadata: script.metadata,
            onUpdateAlert: { [weak self] alert in
                Task { @MainActor in
                    guard let self else { return }
                    if self.updateAlerts.contains(where: { $0.scriptID == alert.scriptID && $0.log == alert.log }) { return }
                    self.updateAlerts.append(alert)
                }
            },
            onLog: { line in
                AppLogger.network.debug("lx.script log=\(line, privacy: .public)")
            }
        )
        runtimes[script.id] = runtime
        do {
            let capabilities = try await runtime.start(script: code)
            guard activationTokens[script.id] == token, script.enabled else {
                runtime.close()
                return
            }
            statuses[script.id] = .ready(capabilities)
            if let index = scripts.firstIndex(where: { $0.id == script.id }) {
                scripts[index].capabilities = capabilities
            }
            persist()
        } catch {
            guard activationTokens[script.id] == token else { return }
            runtimes.removeValue(forKey: script.id)
            runtime.close()
            let message = (error as? LxMusicError)?.errorDescription ?? error.localizedDescription
            statuses[script.id] = .failed(message)
            AppLogger.failure(AppLogger.network, "lx.sources.activate", error: error)
        }
    }

    // MARK: - Capability queries

    var enabledScripts: [LxStoredScript] { scripts.filter(\.enabled) }

    var activeCapabilities: [String: LxSourceCapabilities] {
        var result: [String: LxSourceCapabilities] = [:]
        for script in enabledScripts {
            guard let capabilities = statuses[script.id]?.capabilities else { continue }
            for (key, value) in capabilities where result[key] == nil {
                result[key] = value
            }
        }
        return result
    }

    func currentCapabilities(for script: LxStoredScript) -> [String: LxSourceCapabilities]? {
        if let runtimeCapabilities = statuses[script.id]?.capabilities { return runtimeCapabilities }
        return script.capabilities.isEmpty ? nil : script.capabilities
    }

    func supportedSources() -> [LxSourceKey] {
        let keys = Set(activeCapabilities.keys)
        return LxSourceKey.allCases.filter { keys.contains($0.rawValue) }
    }

    func supportedQualities(for source: LxSourceKey) -> [LxMusicQuality] {
        var qualities = Set<LxMusicQuality>()
        for script in enabledScripts {
            guard let capabilities = statuses[script.id]?.capabilities?[source.rawValue] else { continue }
            guard capabilities.supports(LxSourceCapabilities.musicURL) else { continue }
            for quality in capabilities.qualitys { qualities.insert(quality) }
        }
        return qualities.sorted { $0.rank > $1.rank }
    }

    func hasScript(for source: LxSourceKey) -> Bool {
        activeCapabilities[source.rawValue]?.supports(LxSourceCapabilities.musicURL) == true
    }

    var hasEnabledScripts: Bool { scripts.contains { $0.enabled } }

    // MARK: - Resolution

    struct ResolvedMusicURL: Sendable {
        let url: URL
        let quality: LxMusicQuality
        let scriptName: String
        let fileExtension: String?

        var playbackQuality: String {
            // A lossy response to a lossless request tells us the codec, not the bitrate.
            if quality.isLosslessOrHigher, let fileExtension, ["mp3", "aac", "opus"].contains(fileExtension) {
                return fileExtension.uppercased()
            }
            return quality.rawValue
        }
    }

    func musicURL(for song: LxMusicSong, quality: LxMusicQuality? = nil) async throws -> ResolvedMusicURL {
        try await musicURL(for: song, quality: quality, only: nil)
    }

    func resolvePlayback(for song: LxMusicSong, cached: @autoclosure () -> [LxMusicSong], excluding failed: Set<URL>,
                         search: ([LxSourceKey]) async -> [LxMusicSong]) async throws -> ResolvedMusicURL {
        try Task.checkCancellation()
        do {
            return try await musicURL(for: song, only: nil, excluding: failed)
        } catch {
            try Task.checkCancellation()
            guard song.canMatchRecording, !(error is CancellationError) else { throw error }
            let targets = LxSourceKey.catalogSources.filter { $0 != song.source && hasScript(for: $0) }
            guard !targets.isEmpty else { throw error }
            let localMatches = song.matchingRecordings(in: cached(), platforms: targets)
            let remaining = targets.filter { key in !localMatches.contains { $0.source == key } }
            for candidate in localMatches {
                if let link = try await alternative(candidate, excluding: failed) { return link }
            }
            try Task.checkCancellation()
            if !remaining.isEmpty {
                let results = await search(remaining)
                try Task.checkCancellation()
                for candidate in song.matchingRecordings(in: results, platforms: remaining) {
                    if let link = try await alternative(candidate, excluding: failed) { return link }
                }
            }
            throw error
        }
    }

    private func alternative(_ song: LxMusicSong, excluding failed: Set<URL>) async throws -> ResolvedMusicURL? {
        try Task.checkCancellation()
        do {
            return try await musicURL(for: song, only: nil, excluding: failed)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            return nil
        }
    }

    private func musicURL(for song: LxMusicSong, quality: LxMusicQuality? = nil, only scriptID: String?,
                          excluding failed: Set<URL> = []) async throws -> ResolvedMusicURL {
        let target = quality ?? currentQuality
        let candidates = enabledScripts.filter { script in
            (scriptID == nil || script.id == scriptID)
                && statuses[script.id]?.isReady == true
                && currentCapabilities(for: script)?[song.source.rawValue]?.supports(LxSourceCapabilities.musicURL) == true
        }
        guard !candidates.isEmpty else {
            throw scripts.contains(where: \.enabled) ? LxMusicError.unsupportedSource(song.source.title) : LxMusicError.noSourceAvailable
        }
        var lastError: Error?
        var unsupportedFormat: LxMusicError?
        for script in candidates {
            guard let runtime = runtimes[script.id] else { continue }
            let scriptQualities = Set(currentCapabilities(for: script)?[song.source.rawValue]?.qualitys ?? [])
            let songQualities = Set(song.availableQualities)
            let common = scriptQualities.intersection(songQualities)
            var attempts = LxMusicQuality.fallbacks(for: target).filter { common.contains($0) }
            if scriptID != nil {
                guard common.contains(target) else { throw LxMusicError.unsupportedAction(target.rawValue) }
                attempts = [target]
            } else if attempts.isEmpty {
                lastError = LxMusicError.unavailable("歌曲和音乐源没有符合首选音质的共同音质。")
                continue
            }
            for attempt in attempts {
                try Task.checkCancellation()
                guard runtimes[script.id] === runtime else { break }
                do {
                    let info: LxJSON = .object([
                        "type": .string(attempt.rawValue),
                        "musicInfo": song.musicInfo
                    ])
                    let result = try await runtime.request(source: song.source, action: LxSourceCapabilities.musicURL,
                                                           info: info, timeout: scriptID == nil ? 18 : 8)
                    let urlText: String? = if case .string(let value) = result { Optional(value) } else { result["url"]?.stringValue }
                    try Task.checkCancellation()
                    guard let urlText, let url = URL(string: urlText.trimmingCharacters(in: .whitespacesAndNewlines)),
                          url.host?.isEmpty == false,
                          let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                        throw LxMusicError.invalidResponse
                    }
                    guard runtimes[script.id] === runtime else { break }
                    if failed.contains(url) { continue }
                    // Diagnostics report the returned format. Playback skips unsupported formats.
                    var ext = url.pathExtension.lowercased()
                    if scriptID == nil {
                        if song.source == .tx, !Self.standardAudioExtensions.contains(ext), !Self.unsupportedExtensions.contains(ext),
                           let probe = try? await Self.probe(url, timeout: 3), [200, 206].contains(probe.statusCode) {
                            ext = Self.responseExtension(probe)
                        }
                        try Task.checkCancellation()
                        if Self.unsupportedExtensions.contains(ext) {
                            unsupportedFormat = .unavailable("播放器不支持 \(ext.uppercased()) 格式，未找到可用的替代版本。")
                            continue
                        }
                    }
                    guard runtimes[script.id] === runtime else { break }
                    let format = Self.standardAudioExtensions.contains(ext) ? ext : nil
                    return ResolvedMusicURL(url: url, quality: attempt, scriptName: script.metadata.name, fileExtension: format)
                } catch {
                    lastError = error
                    try Task.checkCancellation()
                    if error is CancellationError { throw CancellationError() }
                    if case .requestFailed(let message) = error as? LxMusicError, message.contains("超时") { break }
                }
            }
        }
        if let unsupportedFormat { throw unsupportedFormat }
        if !failed.isEmpty && lastError == nil { throw LxMusicError.unavailable("音频流打开或解码失败，未找到其他链接。") }
        throw lastError ?? LxMusicError.unavailable("所有音乐源脚本都无法解析该歌曲")
    }

    func scriptLyrics(for song: LxMusicSong) async -> (original: String, translation: String, words: String)? {
        let candidates = enabledScripts.filter { script in
            statuses[script.id]?.isReady == true
                && currentCapabilities(for: script)?[song.source.rawValue]?.supports(LxSourceCapabilities.lyric) == true
        }
        for script in candidates {
            guard let runtime = runtimes[script.id] else { continue }
            do {
                let info: LxJSON = .object([
                    "type": .string(currentQuality.rawValue),
                    "musicInfo": song.musicInfo
                ])
                let result = try await runtime.request(source: song.source, action: LxSourceCapabilities.lyric,
                                                       info: info, timeout: 15)
                let original = result["lyric"]?.stringValue ?? result.stringValue ?? ""
                let words = result["lxlyric"]?.stringValue ?? result["yrc"]?.stringValue ?? ""
                guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !words.isEmpty else { continue }
                let translation = result["tlyric"]?.stringValue ?? ""
                return (original, translation, words)
            } catch {
                continue
            }
        }
        return nil
    }

    func scriptArtworkURL(for song: LxMusicSong) async -> URL? {
        let candidates = enabledScripts.filter { script in
            statuses[script.id]?.isReady == true
                && currentCapabilities(for: script)?[song.source.rawValue]?.supports(LxSourceCapabilities.pic) == true
        }
        for script in candidates {
            guard let runtime = runtimes[script.id] else { continue }
            do {
                let info: LxJSON = .object([
                    "type": .string(currentQuality.rawValue),
                    "musicInfo": song.musicInfo
                ])
                let result = try await runtime.request(source: song.source, action: LxSourceCapabilities.pic,
                                                       info: info, timeout: 15)
                let urlText: String? = if case .string(let value) = result { Optional(value) } else { result["url"]?.stringValue }
                if let urlText, let url = URL(string: urlText), url.scheme?.lowercased().hasPrefix("http") == true {
                    return url
                }
            } catch {
                continue
            }
        }
        return nil
    }
}

extension LxSourceStore {
    nonisolated private static let standardAudioExtensions: Set<String> = [
        "mp3", "flac", "aac", "m4a", "mp4", "wav", "ogg", "opus", "ape", "alac"
    ]
    nonisolated private static let unsupportedExtensions: Set<String> = ["mflac", "mgg"]

    enum CheckResult: Equatable {
        case reachable(String)
        case uncertain(String)
        case failed(String)

        var message: String {
            switch self {
            case .reachable(let value), .uncertain(let value), .failed(let value): value
            }
        }

        static func headers(status: Int, mime: String?, length: Int64, quality: String, fileExtension: String = "") -> Self {
            let label = "HTTP \(status)"
            switch status {
            case 200, 206:
                if length == 0 { return .failed("\(label) · 空响应") }
                let type = mime?.lowercased() ?? ""
                let ext = fileExtension.lowercased()
                let suffix = ext.isEmpty || ext.count > 10 || !ext.allSatisfy({ $0.isLetter || $0.isNumber })
                    ? "" : ext.uppercased()
                let format = suffix.isEmpty ? (type.hasPrefix("audio/") ? String(type.dropFirst(6)).uppercased() : "二进制") : suffix
                let size = length > 0 ? ByteCountFormatter.string(fromByteCount: length, countStyle: .file) : ""
                let details = [format, size].filter { !$0.isEmpty }.joined(separator: " · ")
                if type.hasPrefix("audio/") || type == "application/octet-stream" || type == "video/mp4" {
                    if LxSourceStore.unsupportedExtensions.contains(ext) {
                        return .failed("\(label) · 格式不支持\n\(details)")
                    }
                    if ["FLAC", "FLAC 24bit"].contains(quality), ["mp3", "aac", "opus"].contains(ext) {
                        return .uncertain("\(label) · 音质不符\n\(details)")
                    }
                    if !suffix.isEmpty && !LxSourceStore.standardAudioExtensions.contains(ext) {
                        return .uncertain("\(label) · 格式待确认\n\(details)")
                    }
                    return .reachable("\(label) · 链接可达\n\(details)")
                }
                if type.hasPrefix("text/") || type.contains("json") {
                    return .failed("\(label) · 返回网页或文本")
                }
                return .uncertain("\(label) · 类型未知")
            case 403, 405, 501:
                return .uncertain("\(label) · 服务器拒绝探测")
            default:
                return .failed("\(label) · 链接异常")
            }
        }
    }

    /// Use the same resolution path as playback, without falling through to another script.
    func check(_ script: LxStoredScript, song: LxMusicSong, quality target: LxMusicQuality) async -> CheckResult {
        let link: ResolvedMusicURL
        do {
            link = try await musicURL(for: song, quality: target, only: script.id)
        } catch {
            switch error as? LxMusicError {
            case .unsupportedAction: return .uncertain("样本无此音质")
            case .invalidResponse: return .failed("脚本返回的链接无效")
            case .requestFailed(let reason) where reason.contains("超时"):
                return .failed("脚本请求超时")
            case .unsupportedSource, .noSourceAvailable: return .failed("脚本未就绪或不支持该平台")
            default: return .failed("脚本未能解析样本")
            }
        }
        let quality = link.quality.detailTitle
        do {
            let http = try await Self.probe(link.url, timeout: 10)
            return .headers(status: http.statusCode, mime: http.mimeType,
                            length: http.expectedContentLength, quality: quality,
                            fileExtension: Self.responseExtension(http))
        } catch {
            let code = (error as NSError).code
            return .uncertain("链接探测失败（\(code)）")
        }
    }

    private static func responseExtension(_ http: HTTPURLResponse) -> String {
        let suffix = http.suggestedFilename.map { ($0 as NSString).pathExtension } ?? ""
        return (suffix.isEmpty ? http.url?.pathExtension ?? "" : suffix).lowercased()
    }

    private static func probe(_ url: URL, timeout: TimeInterval) async throws -> HTTPURLResponse {
        try Task.checkCancellation()
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "HEAD"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request, delegate: HeaderProbeDelegate())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return http
    }
}

private final class HeaderProbeDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let scheme = request.url?.scheme?.lowercased(), ["http", "https"].contains(scheme) else {
            completionHandler(nil)
            return
        }
        var next = request
        next.httpMethod = "HEAD"
        completionHandler(next)
    }
}
