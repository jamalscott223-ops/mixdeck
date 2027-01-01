import Foundation

/// Songs that play in SoundCloud's own player have an ID made from their number there. YouTube's IDs are never this long.
enum SoundCloud {
    private static let mark = "soundcloud-"
    static func id(_ number: Int64) -> String { mark + String(number) }
    static func isSong(_ id: String?) -> Bool { id?.hasPrefix(mark) == true }
    /// SoundCloud's player page for the song, which links to everything else.
    static func page(of id: String) -> URL { Net.url("https://w.soundcloud.com/player/", ["url": "https://api.soundcloud.com/tracks/" + id.dropFirst(mark.count), "visual": "true"]) }
}

/// A song. `id` is its YouTube video ID, or a "song-…" ID when it came from another service and is found on YouTube later.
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
    /// The YouTube video found for a song from another service.
    var video: String?
    /// The cover from the service the song came from.
    var art: URL?
    /// Its ID on SoundCloud, for when YouTube doesn't have it.
    var soundCloud: String?

    /// The video that plays. Nil until one has been found.
    var videoID: String? { video ?? (isFromElsewhere ? nil : id) }
    var isFromElsewhere: Bool { id.hasPrefix(Self.elsewhere) }
    private static let elsewhere = "song-"
    /// The same title and artist always give the same ID, so a song in two playlists is one song.
    static func elsewhereID(title: String, artist: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325   // FNV-1a
        for byte in "\(title)|\(artist)".lowercased().utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return elsewhere + String(hash, radix: 16)
    }

    enum CodingKeys: String, CodingKey {
        case video, art, soundCloud
        case id, title, artist, duration, genre, energy, liked, addedAt, playCount, skipCount, lastPlayed, unplayable, taste, lyricsOffset, refreshedAt
    }

    /// Used for planning when the real length is not known yet. YouTube gives live streams a length of 0.
    var plannedDuration: Double {
        guard let duration, duration > 0 else { return 210 }
        return duration
    }
    var isOnSoundCloud: Bool { SoundCloud.isSong(videoID) }
    private var pictured: String? { isOnSoundCloud ? nil : videoID }
    var thumbnail: URL? { art ?? pictured.flatMap { URL(string: "https://i.ytimg.com/vi/\($0)/mqdefault.jpg") } }
    /// Not every video has this one, so `thumbnail` stands by.
    var largeThumbnail: URL? {
        guard let art else { return pictured.flatMap { URL(string: "https://i.ytimg.com/vi/\($0)/maxresdefault.jpg") } }
        return Self.larger(art)
    }
    /// Lists use small covers. Spotify, SoundCloud, Apple and Deezer keep a larger one at a matching address.
    static func larger(_ art: URL) -> URL {
        let sizes = [("ab67616d00001e02", "ab67616d0000b273"), ("-t300x300.", "-t500x500."), ("/300x300", "/1000x1000"), ("/250x250-", "/1000x1000-")]
        return URL(string: sizes.reduce(art.absoluteString) { $0.replacingOccurrences(of: $1.0, with: $1.1) }) ?? art
    }
    var watchURL: URL {
        if let videoID, isOnSoundCloud { return SoundCloud.page(of: videoID) }
        if let videoID { return URL(string: "https://www.youtube.com/watch?v=\(videoID)")! }
        return Net.url("https://www.youtube.com/results", ["search_query": "\(artist) \(title)"])
    }
}

struct Playlist: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var songIDs: [String] = []
    var createdAt = Date()
    /// Where it was imported from, such as "Spotify".
    var source: String?
    var sourceURL: URL?
    var isPinned = false
    var folder: String?
    /// The user's own words about it.
    var note: String?
    /// The file of a picture the user chose.
    var cover: String?

    enum CodingKeys: String, CodingKey { case id, name, songIDs, createdAt, source, sourceURL, isPinned, folder, note, cover }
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

    enum CodingKeys: String, CodingKey { case id, name, isOn, minutes, energy, genre, familiarity }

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

    enum CodingKeys: String, CodingKey { case artists, genres }

    var isEmpty: Bool { artists.isEmpty && genres.isEmpty }

    /// What listening itself shows. Each time counts a little, and never as much as being told.
    static let finished = 0.1, skipped = -0.15, liked = 0.3
    private static let quietLimit = 0.6

    mutating func learn(_ song: Song, more: Bool) { learn(song, by: more ? 0.34 : -0.34, limit: 1) }
    mutating func learn(_ song: Song, by step: Double) { learn(song, by: step, limit: Self.quietLimit) }

    private mutating func learn(_ song: Song, by step: Double, limit: Double) {
        func nudge(_ table: inout [String: Double], _ key: String, _ by: Double) {
            guard !key.isEmpty else { return }
            let old = table[key] ?? 0
            // Something already past the limit stays where it is.
            table[key] = by > 0 ? max(old, min(limit, old + by)) : min(old, max(-limit, old + by))
        }
        nudge(&artists, Self.key(song), step)
        nudge(&genres, song.genre?.lowercased() ?? "", step / 2)
    }
    /// "A, B" and "A feat. C" teach about A.
    private static func key(_ song: Song) -> String { MusicBrainz.mainArtist(song.artist).lowercased() }

    func score(_ song: Song) -> Double {
        let artist = artists.isEmpty ? 0 : artists[Self.key(song)] ?? 0
        let genre = song.genre.flatMap { genres[$0.lowercased()] } ?? 0
        return artist * 0.8 + genre * 0.5 + Double(song.taste) * 0.5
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

    enum CodingKeys: String, CodingKey { case id, name, order, genre, minEnergy, maxEnergy, likedOnly, limit }

    static var starters: [SmartPlaylist] {
        [SmartPlaylist(name: "Most Played", order: .mostPlayed), SmartPlaylist(name: "Recently Added", order: .recentlyAdded),
         SmartPlaylist(name: "Forgotten Songs", order: .notPlayedLately)]
    }

    func songs(from library: [Song], now: Date = Date()) -> [Song] {
        let wanted = DJPlanner.tidy(genre: genre)
        let pool = library.filter { s -> Bool in
            if s.unplayable || (likedOnly && !s.liked) { return false }
            if minEnergy > 1 || maxEnergy < 5 {
                guard let e = s.energy, e >= minEnergy, e <= maxEnergy else { return false }
            }
            return wanted.isEmpty || (s.genre?.lowercased().contains(wanted) ?? false)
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
        return Array(picked.prefix(max(0, limit)))
    }
}

enum RepeatMode: String, Codable, CaseIterable { case off, all, one }

// MARK: Reading saved data

// Files from older and newer versions must always open, so every field with a default is allowed to be missing.
// These sit in extensions to keep the usual initialisers. A new field also goes in its `CodingKeys`.

extension Song {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        id = try r.need(.id)
        title = r.value(.title, or: "Unknown song")
        artist = r.value(.artist, or: "")
        duration = r.maybe(.duration)
        genre = r.maybe(.genre)
        let level: Int? = r.maybe(.energy)
        energy = level.map { min(5, max(1, $0)) }
        liked = r.value(.liked, or: false)
        addedAt = r.value(.addedAt, or: Date())
        playCount = max(0, r.value(.playCount, or: 0))
        skipCount = max(0, r.value(.skipCount, or: 0))
        lastPlayed = r.maybe(.lastPlayed)
        unplayable = r.value(.unplayable, or: false)
        taste = min(3, max(-3, r.value(.taste, or: 0)))
        lyricsOffset = r.value(.lyricsOffset, or: 0)
        refreshedAt = r.value(.refreshedAt, or: Date())
        video = r.maybe(.video)
        art = r.maybe(.art)
        soundCloud = r.maybe(.soundCloud)
    }
}

extension Playlist {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        id = r.value(.id, or: UUID())
        name = r.value(.name, or: "Playlist")
        songIDs = r.list(.songIDs) ?? []
        createdAt = r.value(.createdAt, or: Date())
        source = r.maybe(.source)
        sourceURL = r.maybe(.sourceURL)
        isPinned = r.value(.isPinned, or: false)
        folder = r.maybe(.folder)
        note = r.maybe(.note)
        cover = r.maybe(.cover)
    }
}

extension DJSection {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        id = r.value(.id, or: UUID())
        name = r.value(.name, or: "Section")
        isOn = r.value(.isOn, or: true)
        minutes = min(600, max(1, r.value(.minutes, or: 20)))
        energy = min(5, max(1, r.value(.energy, or: 3)))
        genre = r.value(.genre, or: "")
        familiarity = min(1, max(0, r.value(.familiarity, or: 0.5)))
    }
}

extension Taste {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        artists = r.table(.artists)
        genres = r.table(.genres)
    }
}

extension SmartPlaylist {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        id = r.value(.id, or: UUID())
        name = r.value(.name, or: "Smart Playlist")
        order = r.value(.order, or: .recentlyAdded)
        genre = r.value(.genre, or: "")
        minEnergy = r.value(.minEnergy, or: 1)
        maxEnergy = r.value(.maxEnergy, or: 5)
        likedOnly = r.value(.likedOnly, or: false)
        limit = max(1, r.value(.limit, or: 50))
    }
}
