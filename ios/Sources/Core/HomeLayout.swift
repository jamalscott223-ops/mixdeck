import Foundation

/// What Home knows about the person using it, and what it shows them because of that.
struct HomePerson {
    enum Block: Hashable { case welcome, quickPicks, recent, madeForYou, releases, topSongs, popularPlaylists, topAlbums, vibe }

    /// Songs in the library, or a playlist.
    var hasMusic = false
    /// Liked songs, or a playlist with songs in it.
    var hasPicks = false
    var hasHistory = false
    var hasMixes = false
    var hasReleases = false
    /// How many songs they have listened to.
    var plays = 0

    /// More than this and Home would be cluttered.
    static let most = 5
    /// From here on, someone's own music says more than the charts do.
    static let knownAfter = 30

    /// Their own music first. The charts fill what is left for someone who hasn't listened much.
    var blocks: [Block] {
        var all: [Block] = []
        if !hasMusic { all.append(.welcome) }
        if hasPicks { all.append(.quickPicks) }
        if hasHistory { all.append(.recent) }
        if hasMixes { all.append(.madeForYou) }
        if hasReleases { all.append(.releases) }
        if !hasMusic || plays < Self.knownAfter { all += [.topSongs, .popularPlaylists, .topAlbums] }
        return Array(all.prefix(Self.most - 1)) + [.vibe]
    }

    /// Pinned playlists, then the ones whose songs were played most. Equal ones keep their order.
    static func picks(from playlists: [Playlist], songs: [String: Song], limit: Int) -> [Playlist] {
        let full = playlists.filter { !$0.songIDs.isEmpty }
        let others = full.filter { !$0.isPinned }.enumerated().map { place, list in
            (list: list, place: place, plays: list.songIDs.reduce(0) { $0 + (songs[$1]?.playCount ?? 0) })
        }
        let byPlays = others.sorted { $0.plays == $1.plays ? $0.place < $1.place : $0.plays > $1.plays }
        return Array((full.filter(\.isPinned) + byPlays.map(\.list)).prefix(limit))
    }

    static func greeting(hour: Int) -> String {
        switch hour {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }
}
