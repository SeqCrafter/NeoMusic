import Foundation

enum AppStoragePaths {
    static let music = musicDirectory(in: .documentsDirectory)
    static let library = URL.applicationSupportDirectory.appending(path: "LocalLibrary", directoryHint: .isDirectory)
    static let lyrics = URL.applicationSupportDirectory.appending(path: "Lyrics", directoryHint: .isDirectory)
    static let lxSources = URL.applicationSupportDirectory.appending(path: "LxSources", directoryHint: .isDirectory)
    static let lxSourceIndex = lxSources.appending(path: "sources.json")
    static let lxSourceScripts = lxSources.appending(path: "Scripts", directoryHint: .isDirectory)
    static let lxSongRegistry = lxSources.appending(path: "songs.json")
    static let lxArtworkCache = URL.cachesDirectory.appending(path: "LxArtwork", directoryHint: .isDirectory)
    static let navigationDiagnostics = URL.applicationSupportDirectory.appending(path: "NavigationDiagnostics", directoryHint: .isDirectory)
    static let artworkBackdrops = URL.cachesDirectory.appending(path: "ArtworkBackdrops.json")
    static let amllLyricsCache = URL.cachesDirectory.appending(path: "AMLLLyrics", directoryHint: .isDirectory)

    static func musicDirectory(in documents: URL) -> URL {
        documents.appending(path: "音乐", directoryHint: .isDirectory)
    }

    static func prepareCacheDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        excludeFromBackup(url)
    }

    static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = url
        try? url.setResourceValues(values)
    }
}
