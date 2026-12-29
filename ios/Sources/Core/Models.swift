import Foundation

/// A playable song. `id` is the YouTube video ID.
struct Song: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var artist: String
    var duration: Double?
    var genre: String?
    /// 1 (calm) to 5 (intense). Nil means unknown.
    var energy: Int?
    var liked = false
    var addedAt = Date()
    var playCount = 0
    var skipCount = 0
    var lastPlayed: Date?
    /// Set when YouTube refuses to play the video in another app.
    var unplayable = false
    /// What the user told Auto DJ: +1 for each "more like this", -1 for each "less", kept within -3...3.
    var taste = 0
    /// Seconds to shift synced lyrics, for videos with an intro.
    var lyricsOffset = 0.0
    /// When YouTube's details were last read. They are refreshed before 30 days pass.
    var refreshedAt = Date()

    /// Used for planning when the real length is not known yet.
    var plannedDuration: Double { duration ?? 210 }
    var thumbnail: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/mqdefault.jpg") }
    var largeThumbnail: URL? { URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg") }
    var watchURL: URL { URL(string: "https://www.youtube.com/watch?v=\(id)")! }
}

struct Playlist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var songIDs: [String] = []
    var createdAt = Date()
    /// Where it was imported from, such as "Spotify".
    var source: String?
    var sourceURL: URL?
}

struct DJSection: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var isOn = true
    var minutes = 20
    /// Target energy, 1 to 5.
    var energy = 3
    /// Empty means any genre.
    var genre = ""
    /// 0 is only new songs, 1 is only familiar songs.
    var familiarity = 0.5

    static var starters: [DJSection] {
        [
            DJSection(name: "Warm-up", minutes: 15, energy: 2, familiarity: 0.7),
            DJSection(name: "Familiar Favorites", minutes: 25, energy: 3, familiarity: 1),
            DJSection(name: "Discovery", minutes: 20, energy: 3, familiarity: 0),
            DJSection(name: "High Energy", minutes: 25, energy: 5, familiarity: 0.6),
            DJSection(name: "Cooldown", minutes: 15, energy: 1, familiarity: 0.6),
        ]
    }
}

struct QueueItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var songID: String
    /// Set when Auto DJ added the song, so manual picks are never touched.
    var djSection: UUID?
}

/// One listen, used for the user's own stats.
struct PlayEvent: Codable, Hashable {
    var songID: String
    var date: Date
    var seconds: Double
}

/// What Auto DJ has learned. Values run from -1 (avoid) to 1 (prefer).
struct Taste: Codable, Equatable {
    var artists: [String: Double] = [:]
    var genres: [String: Double] = [:]
    var isEmpty: Bool { artists.isEmpty && genres.isEmpty }

    mutating func learn(_ song: Song, more: Bool) {
        let step = more ? 0.34 : -0.34
        func nudge(_ table: inout [String: Double], _ key: String, _ by: Double) {
            guard !key.isEmpty else { return }
            table[key] = min(1, max(-1, (table[key] ?? 0) + by))
        }
        nudge(&artists, song.artist.lowercased(), step)
        nudge(&genres, song.genre?.lowercased() ?? "", step / 2)
    }

    func score(_ song: Song) -> Double {
        (artists[song.artist.lowercased()] ?? 0) * 0.8 + (genres[song.genre?.lowercased() ?? ""] ?? 0) * 0.5 + Double(song.taste) * 0.5
    }
}

/// A playlist that fills itself from rules.
struct SmartPlaylist: Codable, Identifiable, Hashable {
    enum Order: String, Codable, CaseIterable, Identifiable {
        case mostPlayed, recentlyAdded, notPlayedLately, neverPlayed
        var id: Self { self }
        var label: String {
            switch self {
            case .mostPlayed: "Most played"
            case .recentlyAdded: "Recently added"
            case .notPlayedLately: "Not played lately"
            case .neverPlayed: "Never played"
            }
        }
        var symbol: String {
            switch self {
            case .mostPlayed: "flame"
            case .recentlyAdded: "sparkles"
            case .notPlayedLately: "clock.arrow.circlepath"
            case .neverPlayed: "circle.dashed"
            }
        }
    }
    var id = UUID()
    var name: String
    var order: Order
    var genre = ""
    var minEnergy = 1
    var maxEnergy = 5
    var likedOnly = false
    var limit = 50

    static var starters: [SmartPlaylist] {
        [SmartPlaylist(name: "Most Played", order: .mostPlayed), SmartPlaylist(name: "Recently Added", order: .recentlyAdded),
         SmartPlaylist(name: "Forgotten Songs", order: .notPlayedLately)]
    }

    func songs(from library: [Song], now: Date = Date()) -> [Song] {
        let pool = library.filter { s in
            if s.unplayable || (likedOnly && !s.liked) || !DJPlanner.matches(s, genre: genre) { return false }
            if minEnergy > 1 || maxEnergy < 5 {
                guard let e = s.energy, e >= minEnergy, e <= maxEnergy else { return false }
            }
            return true
        }
        let picked: [Song]
        switch order {
        case .mostPlayed: picked = pool.filter { $0.playCount > 0 }.sorted { ($0.playCount, $0.addedAt) > ($1.playCount, $1.addedAt) }
        case .recentlyAdded: picked = pool.sorted { $0.addedAt > $1.addedAt }
        case .neverPlayed: picked = pool.filter { $0.lastPlayed == nil }.sorted { $0.addedAt > $1.addedAt }
        case .notPlayedLately:
            let cutoff = now.addingTimeInterval(-14 * 86400)
            picked = pool.filter { ($0.lastPlayed ?? .distantFuture) < cutoff }.sorted { ($0.lastPlayed ?? now) < ($1.lastPlayed ?? now) }
        }
        return Array(picked.prefix(limit))
    }
}

enum RepeatMode: String, Codable, CaseIterable { case off, all, one }
