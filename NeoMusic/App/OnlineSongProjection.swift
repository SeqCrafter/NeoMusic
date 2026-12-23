import Foundation

struct OnlineSongFavorite: Equatable {
    let isFavorite: Bool
    let addedAt: Date?
    static let unliked = Self(isFavorite: false, addedAt: nil)

    func applying(to song: LibrarySongItem) -> LibrarySongItem {
        var result = song
        result.isFavorite = isFavorite
        result.favoriteAddedAt = addedAt
        return result
    }
}
