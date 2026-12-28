import CryptoKit
import Foundation

/// Downloads remote cover images (from the LX catalog and source scripts) into a local cache
/// so the existing Apple Music style artwork pipeline keeps working with local files.
actor LxArtworkCache {
    static let shared = LxArtworkCache()

    private let directory: URL
    private var inFlight: [URL: Task<URL?, Never>] = [:]
    private static let maximumBytes = 16 * 1_024 * 1_024

    init(directory: URL = AppStoragePaths.lxArtworkCache) {
        self.directory = directory
    }

    static func coverURL(_ text: String, domain: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: value.hasPrefix("//") ? "https:" + value : value),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), host == domain || host.hasSuffix("." + domain),
              parts.user == nil, parts.password == nil, parts.port == nil else { return nil }
        parts.scheme = "https"
        // The nested kwcdn host serves a certificate for the single-level image host.
        if domain == "kuwo.cn", host.hasSuffix(".kwcdn.kuwo.cn"),
           let label = host.split(separator: ".").first, label.hasPrefix("img"),
           label.count > 3, label.dropFirst(3).allSatisfy(\.isNumber) {
            parts.host = "\(label).kuwo.cn"
        }
        return parts.url
    }

    static func isKuwoLookup(_ url: URL) -> Bool {
        url.host == "artistpicserver.kuwo.cn" && url.path == "/pic.web"
    }

    static func lookupURL(for song: LxMusicSong) -> URL? {
        guard song.source == .kw, !song.songmid.isEmpty, song.songmid.allSatisfy(\.isNumber) else {
            return song.artworkURL
        }
        return URL(string: "https://artistpicserver.kuwo.cn/pic.web?corp=kuwo&type=rid_pic&pictype=500&size=500&rid=\(song.songmid)")
    }

    func storageBytes() -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true, let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    nonisolated func cachedFileURL(for remote: URL) -> URL? {
        guard remote.scheme?.lowercased().hasPrefix("http") == true else { return remote }
        let file = fileURL(for: remote)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    nonisolated func fileURL(for remote: URL) -> URL {
        let digest = SHA256.hash(data: Data(remote.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let ext = Self.safeExtension(remote.pathExtension)
        return directory.appending(path: digest + "." + ext)
    }

    func file(for remote: URL) async -> URL? {
        let scheme = remote.scheme?.lowercased() ?? ""
        if scheme == "file" { return remote }
        guard scheme == "http" || scheme == "https" else { return nil }
        let destination = fileURL(for: remote)
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        if let existing = inFlight[remote] { return await existing.value }
        let directory = directory
        let task = Task<URL?, Never> {
            var request = URLRequest(url: remote, timeoutInterval: 15)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                             forHTTPHeaderField: "User-Agent")
            do {
                // Kuwo returns the image address as text. Cache the image under the stable lookup key.
                if Self.isKuwoLookup(remote) {
                    let (body, response) = try await URLSession.shared.data(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200, body.count < 4096,
                          let url = Self.coverURL(String(decoding: body, as: UTF8.self), domain: "kuwo.cn"),
                          !Task.isCancelled else { return nil }
                    request.url = url
                }
                let (data, response) = try await URLSession.shared.data(for: request)
                guard !Task.isCancelled, !data.isEmpty, data.count <= Self.maximumBytes else { return nil }
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return nil }
                guard response.mimeType?.hasPrefix("image/") == true ||
                        data.starts(with: [0xff, 0xd8, 0xff]) ||
                        data.starts(with: [0x89, 0x50, 0x4e, 0x47]) else { return nil }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: destination, options: .atomic)
                return destination
            } catch {
                return nil
            }
        }
        inFlight[remote] = task
        let result = await task.value
        inFlight[remote] = nil
        return result
    }

    func clear() {
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    private static func safeExtension(_ ext: String) -> String {
        let cleaned = ext.lowercased().filter { $0.isLetter || $0.isNumber }
        if cleaned.isEmpty || cleaned.count > 5 { return "jpg" }
        return cleaned
    }
}
