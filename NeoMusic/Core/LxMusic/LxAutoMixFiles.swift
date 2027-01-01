import CryptoKit
import Foundation

struct OnlineStreamCachePlan: Sendable {
    let makePartialFileURL: @Sendable () -> URL
    let maximumBytes: Int64
    let onComplete: @Sendable (URL, Int64) -> Void
}

/// LX scripts supply a URL, not a stable content version. Analyze only the
/// complete file produced by this particular player, never a second download.
@MainActor
final class LxAutoMixFiles {
    static let shared = LxAutoMixFiles(directory: URL.cachesDirectory.appending(path: "LxAutoMix"))
    static let analysisDirectoryName = "BitChord-BeatThis-v1"
    static let fileLimit: Int64 = 96 * 1024 * 1024
    private let pending: URL
    private let analysis: URL

    init(directory: URL) {
        pending = directory.appending(path: "Pending", directoryHint: .isDirectory)
        analysis = directory.appending(path: Self.analysisDirectoryName, directoryHint: .isDirectory)
        // Only temporary audio left over from an interrupted app session.
        try? FileManager.default.removeItem(at: pending)
    }

    func playbackAttachments(fileExtension ext: String, quality: LxMusicQuality)
        -> (OnlineStreamCachePlan, AutoMixRemoteSource) {
        let completion = OnlineTrackCompletion { [analysis] file, completion in
            Task { [weak completion] in
                do {
                    let version = try await Self.version(of: file, quality: quality.rawValue)
                    guard let completion else { throw CancellationError() }
                    completion.finish(.success(AutoMixFileLease(url: file, version: version,
                        analysisDirectory: analysis, access: AutoMixFileAccess()) {
                        try? FileManager.default.removeItem(at: file)
                    }))
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    completion?.finish(.failure(error))
                }
            }
        }
        let plan = OnlineStreamCachePlan(makePartialFileURL: { [pending] in
            pending.appendingPathComponent(UUID().uuidString).appendingPathExtension("part")
        }, maximumBytes: Self.fileLimit) { [weak completion] file, length in
            Task { @MainActor in
                defer { try? FileManager.default.removeItem(at: file) }
                guard let completion else { return }
                do {
                    let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
                    guard length > 0, length <= Self.fileLimit, bytes == Int(exactly: length) else {
                        throw OnlineTrackCompletion.Failure.incomplete
                    }
                    let audio = file.deletingPathExtension().appendingPathExtension(ext)
                    try FileManager.default.moveItem(at: file, to: audio)
                    if !completion.publish(audio) { try? FileManager.default.removeItem(at: audio) }
                } catch {
                    completion.finish(.failure(error))
                }
            }
        }
        return (plan, AutoMixRemoteSource(version: nil) { try await completion.wait() })
    }

    @concurrent private static func version(of url: URL, quality: String) async throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return quality + ":" + hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
