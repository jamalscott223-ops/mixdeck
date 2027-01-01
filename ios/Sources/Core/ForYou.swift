import Foundation

/// The same seed always gives the same numbers, so a daily mix stays as it is until tomorrow.
struct SteadyRNG: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: String) { state = seed.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 } }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A shuffle that feels random: an artist's songs are spread over the whole list, and what just played comes later.
enum Shuffler {
    static func order<T, G: RandomNumberGenerator>(_ items: [T], artist: (T) -> String, isFresh: (T) -> Bool, using rng: inout G) -> [T] {
        var groups: [String: [T]] = [:]
        for (n, item) in items.shuffled(using: &rng).enumerated() {
            let name = artist(item)
            groups[name.isEmpty ? "\u{0}\(n)" : name, default: []].append(item)
        }
        var placed: [(item: T, at: Double)] = []
        for key in groups.keys.sorted() {
            let all = groups[key] ?? []
            let list = all.filter(isFresh) + all.filter { !isFresh($0) }
            let gap = 1 / Double(max(1, list.count))
            var start = Double.random(in: 0..<gap, using: &rng)
            if list.count == 1, !isFresh(list[0]) { start = max(start, Double.random(in: 0..<1, using: &rng)) }
            for (i, item) in list.enumerated() { placed.append((item: item, at: start + Double(i) * gap)) }
        }
        return placed.sorted { $0.at < $1.at }.map(\.item)
    }
}

/// A list of songs put together for the user.
struct ForYouMix: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let songIDs: [String]
}

enum ForYou {
    /// Mixes of the user's own songs. They change every day.
    static func mixes(songs: [Song], plays: [PlayEvent], taste: Taste, day: Int, now: Date = Date()) -> [ForYouMix] {
        var out: [ForYouMix] = []
        func add(_ id: String, _ title: String, _ detail: String, _ pool: [Song]) {
            guard pool.count >= 8 else { return }
            var rng = SteadyRNG("\(day) \(id)")
            var scored: [(song: Song, score: Double)] = []
            for song in pool { scored.append((song: song, score: taste.score(song) + Double.random(in: 0..<1, using: &rng))) }
            let best = scored.sorted { $0.score > $1.score }.prefix(40).map(\.song)
            let list = Shuffler.order(best, artist: { MusicBrainz.mainArtist($0.artist).lowercased() }, isFresh: { _ in true }, using: &rng)
            out.append(ForYouMix(id: id, title: title, detail: detail, songIDs: list.map(\.id)))
        }

        let playable = songs.filter { !$0.unplayable }
        let month = now.addingTimeInterval(-30 * 86_400)
        var counts: [String: Int] = [:]
        for play in plays where play.date > month { counts[play.songID, default: 0] += 1 }
        let often = playable.filter { counts[$0.id, default: 0] > 1 }.sorted { (counts[$0.id, default: 0], $0.id) > (counts[$1.id, default: 0], $1.id) }
        if often.count >= 4 { out.append(ForYouMix(id: "repeat", title: "On Repeat", detail: "What you keep playing", songIDs: often.prefix(30).map(\.id))) }

        var genres: [String: [Song]] = [:]
        for song in playable { if let genre = song.genre?.lowercased(), !genre.isEmpty { genres[genre, default: []].append(song) } }
        for (genre, list) in genres.sorted(by: { ($0.value.count, $0.key) > ($1.value.count, $1.key) }).prefix(3) {
            add("genre \(genre)", "\(genre.capitalized) Mix", "From your library", list)
        }
        add("energy", "Energy Mix", "Your most intense songs", playable.filter { ($0.energy ?? 0) >= 4 })
        add("chill", "Chill Mix", "Your calmest songs", playable.filter { (1...2).contains($0.energy ?? 0) })
        add("again", "Rediscover", "Songs you haven’t heard lately", playable.filter { ($0.lastPlayed ?? now) < month })
        return out
    }

    /// One song each by the artists the user likes most, best first.
    static func favourites(of songs: [Song], taste: Taste) -> [Song] {
        var scores: [String: (score: Double, song: Song)] = [:]
        for song in songs {
            let key = MusicBrainz.mainArtist(song.artist).lowercased()
            guard !key.isEmpty else { continue }
            let worth = Double(song.playCount) + (song.liked ? 3 : 0) + 0.5
            let old = scores[key]
            scores[key] = (score: (old?.score ?? (taste.artists[key] ?? 0) * 10) + worth, song: old?.song ?? song)
        }
        return scores.sorted { ($0.value.score, $0.key) > ($1.value.score, $1.key) }.filter { $0.value.score > 0 }.map(\.value.song)
    }
}

extension Snapshot {
    /// Songs the user put aside and artists they don't want. Mixdeck never picks these by itself.
    func isUnwanted(_ song: Song, now: Date = Date()) -> Bool {
        if let until = snoozed[song.id], until > now { return true }
        return isBlocked(artist: song.artist)
    }
    func isBlocked(artist: String) -> Bool {
        guard !blocked.isEmpty else { return false }
        let name = MusicBrainz.mainArtist(artist).lowercased()
        return blocked.contains { $0.lowercased() == name }
    }
}
