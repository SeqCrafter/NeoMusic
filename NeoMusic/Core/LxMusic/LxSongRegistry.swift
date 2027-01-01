import Foundation

/// Remembers the `musicInfo` payload of every LX song we have shown so playback, lyrics and
/// artwork can hand the original object back to source scripts, even after the app relaunches.
@MainActor
final class LxSongRegistry {
    private struct Snapshot: Codable {
        var songs: [LxMusicSong]
    }

    private let url: URL
    private let limit = 600
    private var songsByID: [String: LxMusicSong] = [:]
    private var order: [String] = []
    private var pendingSave: Task<Void, Never>?

    init(url: URL = AppStoragePaths.lxSongRegistry) {
        self.url = url
        load()
    }

    private func load() {
        guard let snapshot = try? AtomicJSONStore.read(Snapshot.self, from: url) else { return }
        for song in snapshot.songs where songsByID[song.id] == nil {
            songsByID[song.id] = song
            order.append(song.id)
        }
    }

    func song(id: String) -> LxMusicSong? {
        songsByID[id]
    }

    // Only transient search and recommendation results count against the limit.
    // The host supplies identities after restoring its library and playback queue.
    func register(_ songs: [LxMusicSong], preserving ids: @autoclosure () -> Set<String> = []) {
        var changed = false
        for song in songs {
            if songsByID[song.id] != song {
                songsByID[song.id] = song
                changed = true
            }
            if let index = order.firstIndex(of: song.id) {
                if index != order.count - 1 {
                    order.remove(at: index)
                    order.append(song.id)
                }
            } else {
                order.append(song.id)
            }
        }
        guard changed || order.count > limit else { return }
        if order.count > limit {
            let retained = ids()
            let transient = order.filter { !retained.contains($0) }
            let expired = Set(transient.dropLast(limit))
            if !expired.isEmpty {
                order.removeAll(where: expired.contains)
                for id in expired { songsByID.removeValue(forKey: id) }
                changed = true
            }
        }
        if changed { scheduleSave() }
    }

    func allSongs() -> [LxMusicSong] {
        order.compactMap { songsByID[$0] }
    }

    func flush() async {
        pendingSave?.cancel()
        pendingSave = nil
        save()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let existing = pendingSave
        pendingSave = Task { [weak self] in
            await existing?.value
            guard let self, !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self.save()
        }
    }

    private func save() {
        let snapshot = Snapshot(songs: order.compactMap { songsByID[$0] })
        do {
            try AtomicJSONStore.write(snapshot, to: url)
        } catch {
            AppLogger.failure(AppLogger.library, "lx.songRegistry.save", error: error)
        }
    }
}
