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
    func importScript(from urlString: String) async throws -> LxStoredScript {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LxMusicError.invalidScript }
        isImporting = true
        importError = nil
        defer { isImporting = false }
        let text: String
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" || scheme == "file" {
            if scheme == "file" {
                text = try String(contentsOf: url, encoding: .utf8)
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
            guard let capabilities = currentCapabilities(for: script)?[source.rawValue] else { continue }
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
    }

    func musicURL(for song: LxMusicSong, quality: LxMusicQuality? = nil) async throws -> ResolvedMusicURL {
        let target = quality ?? currentQuality
        let candidates = enabledScripts.filter { script in
            statuses[script.id]?.isReady == true
                && currentCapabilities(for: script)?[song.source.rawValue]?.supports(LxSourceCapabilities.musicURL) == true
        }
        guard !candidates.isEmpty else {
            throw scripts.contains(where: \.enabled) ? LxMusicError.unsupportedSource(song.source.title) : LxMusicError.noSourceAvailable
        }
        var lastError: Error?
        for script in candidates {
            guard let runtime = runtimes[script.id] else { continue }
            let scriptQualities = Set(currentCapabilities(for: script)?[song.source.rawValue]?.qualitys ?? [])
            let songQualities = Set(song.availableQualities)
            let common = scriptQualities.intersection(songQualities)
            let attempts = LxMusicQuality.fallbacks(for: target).filter { common.contains($0) }
            for attempt in attempts {
                do {
                    let info: LxJSON = .object([
                        "type": .string(attempt.rawValue),
                        "musicInfo": song.musicInfo
                    ])
                    let result = try await runtime.request(source: song.source, action: LxSourceCapabilities.musicURL,
                                                           info: info, timeout: 18)
                    let urlText: String? = if case .string(let value) = result { Optional(value) } else { result["url"]?.stringValue }
                    guard let urlText, let url = URL(string: urlText),
                          let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
                        throw LxMusicError.invalidResponse
                    }
                    return ResolvedMusicURL(url: url, quality: attempt, scriptName: script.metadata.name)
                } catch {
                    lastError = error
                    if error is CancellationError { throw CancellationError() }
                }
            }
        }
        throw lastError ?? LxMusicError.unavailable("所有音乐源脚本都无法解析该歌曲")
    }

    func scriptLyrics(for song: LxMusicSong) async -> (original: String, translation: String)? {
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
                let original = result["lyric"]?.stringValue ?? ""
                guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let translation = result["tlyric"]?.stringValue ?? ""
                return (original, translation)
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
