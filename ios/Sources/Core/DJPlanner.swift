import Foundation

/// One section of a planned set, with the songs chosen for it.
struct PlannedBlock: Identifiable, Equatable {
    let section: DJSection
    var items: [QueueItem]
    /// True when there were not enough suitable songs to fill the section.
    var isShort = false
    var id: UUID { section.id }
}

/// Builds an editable set from the user's sections. Pure and seedable.
enum DJPlanner {
    static func isFamiliar(_ s: Song) -> Bool { s.liked || s.playCount >= 2 }

    /// The parts of a song that planning needs, worked out once per plan.
    private struct Candidate {
        /// Position in the list that was given to `plan`.
        let place: Int
        /// The same number for songs by the same main artist, 0 when unknown.
        let artist: Int
        let genre: String
        let energy: Int?
        let duration: Double
        let isFamiliar: Bool
        /// Taste, likes, skips and how recently it played. None of these depend on the section.
        let appeal: Double
    }

    /// Quick enough for large libraries, and safe to call from any thread.
    static func plan<G: RandomNumberGenerator>(sections: [DJSection], songs: [Song], avoiding: Set<String> = [],
                                               taste: Taste = Taste(), now: Date = Date(), using rng: inout G) -> [PlannedBlock] {
        let on = sections.filter(\.isOn)
        let all = candidates(songs, avoiding: avoiding, taste: taste, now: now)
        // While no song has a genre yet, a section's genre can't be followed. Ignoring it beats an empty set.
        let knowsGenres = songs.contains { $0.genre?.isEmpty == false }
        var taken = Set<Int>()
        // Two uploads of one song count as the same song.
        var seen = Set(songs.filter { avoiding.contains($0.id) }.compactMap { Matcher.identity($0) })
        var picked = [[Candidate]](repeating: [], count: on.count)

        // When there is too little music for the whole set, every section gets its share of it before any is filled.
        let wanted = on.reduce(0.0) { $0 + length($1) }
        let available = all.reduce(0.0) { $0 + $1.duration }
        // The first round holds a little back, so rounding up to whole songs can't leave the last section empty.
        let fair = available / max(1, wanted)
        let rounds: [Double] = fair < 1 ? [fair * 0.6, fair, 1] : [1]
        for share in rounds {
            for (i, section) in on.enumerated() {
                let target = length(section) * share
                // Stop when adding another average song would overshoot more than it helps.
                let goal = max(1, target - 90)
                var total = picked[i].reduce(0.0) { $0 + $1.duration }
                guard total < goal else { continue }
                let genre = knowsGenres ? tidy(genre: section.genre) : ""
                // The ends of the slider mean only new or only familiar songs, for as long as there are any.
                let mixWeight = section.familiarity <= 0 || section.familiarity >= 1 ? 3.0 : 1.5
                var pool: [(song: Candidate, fit: Double)] = []
                for song in all where !taken.contains(song.place) && (genre.isEmpty || song.genre.contains(genre)) {
                    let luck = Double.random(in: 0..<0.35, using: &rng)
                    pool.append((song: song, fit: song.appeal - mismatch(song.energy, section.energy) + luck))
                }
                while total < goal, !pool.isEmpty {
                    // Steer the running mix towards the requested share of familiar songs.
                    let familiar = picked[i].filter(\.isFamiliar).count
                    let wantFamiliar = Double(familiar) + 0.5 <= section.familiarity * Double(picked[i].count + 1)
                    let before: [Int] = picked[...i].flatMap { $0 }.suffix(3).map(\.artist)
                    var best = 0
                    var bestScore = -Double.infinity
                    for (p, entry) in pool.enumerated() {
                        var s = entry.fit
                        if entry.song.isFamiliar == wantFamiliar { s += mixWeight }
                        if entry.song.artist != 0 {
                            // Strong enough to lose to anything but a song that is quite wrong for the section.
                            if entry.song.artist == before.last { s -= 3 } else if before.contains(entry.song.artist) { s -= 0.5 }
                        }
                        let over = total + entry.song.duration - target - 120
                        if over > 0 { s -= min(4, over / 120) }
                        if s > bestScore { bestScore = s; best = p }
                    }
                    pool.swapAt(best, pool.count - 1)
                    let choice = pool.removeLast().song
                    taken.insert(choice.place)
                    if let key = Matcher.identity(songs[choice.place]), !seen.insert(key).inserted { continue }
                    picked[i].append(choice)
                    total += choice.duration
                }
            }
        }

        var blocks: [PlannedBlock] = []
        var lastArtist = 0
        for (i, section) in on.enumerated() {
            let list = spread(picked[i], after: lastArtist)
            lastArtist = list.last?.artist ?? lastArtist
            let total = list.reduce(0.0) { $0 + $1.duration }
            let items = list.map { QueueItem(songID: songs[$0.place].id, djSection: section.id) }
            blocks.append(PlannedBlock(section: section, items: items, isShort: items.isEmpty || total < length(section) - 90))
        }
        return blocks
    }

    private static func length(_ section: DJSection) -> Double { Double(max(0, section.minutes)) * 60 }

    private static func candidates(_ songs: [Song], avoiding: Set<String>, taste: Taste, now: Date) -> [Candidate] {
        var used = avoiding
        var numbers = ["": 0]     // by artist as written
        var mainArtists = ["": 0]
        func number(_ artist: String) -> Int {
            if let known = numbers[artist] { return known }
            let main = MusicBrainz.mainArtist(artist).lowercased()
            let new = mainArtists[main] ?? mainArtists.count
            mainArtists[main] = new
            numbers[artist] = new
            return new
        }
        var out: [Candidate] = []
        out.reserveCapacity(songs.count)
        for (i, song) in songs.enumerated() where !song.unplayable && used.insert(song.id).inserted {
            out.append(Candidate(place: i, artist: number(song.artist), genre: song.genre?.lowercased() ?? "", energy: song.energy,
                                 duration: song.plannedDuration, isFamiliar: isFamiliar(song), appeal: appeal(song, taste: taste, now: now)))
        }
        return out
    }

    private static func appeal(_ song: Song, taste: Taste, now: Date) -> Double {
        var s = taste.score(song)
        if song.liked { s += 0.2 }
        if song.skipCount > 0 {
            // A few skips of a song that is usually played through say little about it.
            let share = Double(song.skipCount) / Double(song.skipCount + max(0, song.playCount))
            s -= min(1.2, Double(song.skipCount) * 0.3) * share
        }
        if let last = song.lastPlayed {
            let hours = max(0, now.timeIntervalSince(last) / 3600)
            if hours < 24 { s -= 1.2 * (1 - hours / 24) }
        }
        return s
    }

    /// Grows faster than the distance, so a calm section never gets an intense song just because it is a favourite.
    private static func mismatch(_ energy: Int?, _ target: Int) -> Double {
        guard let energy else { return 0.9 }
        let steps = Double(abs(energy - target))
        return steps * 0.6 + steps * (steps - 1) * 0.2
    }

    /// Reorders a section so no artist plays twice in a row, where that is possible.
    private static func spread(_ songs: [Candidate], after previous: Int) -> [Candidate] {
        var out = songs
        for i in out.indices.dropFirst() where out[i].artist != 0 && out[i].artist == out[i - 1].artist {
            let artist = out[i].artist
            if let later = out.indices.first(where: { $0 > i && out[$0].artist != artist }) {
                let other = out.remove(at: later)
                out.insert(other, at: i)
            } else if let gap = (0..<i).first(where: { p in
                let left = p == 0 ? previous : out[p - 1].artist
                return left != artist && out[p].artist != artist
            }) {
                let song = out.remove(at: i)
                out.insert(song, at: gap)
            }
        }
        return out
    }

    static func tidy(genre: String) -> String { genre.trimmingCharacters(in: .whitespaces).lowercased() }

    static func matches(_ song: Song, genre: String) -> Bool {
        let g = tidy(genre: genre)
        return g.isEmpty || (song.genre?.lowercased().contains(g) ?? false)
    }

    /// A rough starting energy from genre. Users can correct it per song.
    static func estimatedEnergy(genre: String?) -> Int? {
        guard let g = genre?.lowercased() else { return nil }
        let table: [(Int, [String])] = [
            (5, ["metal", "hardcore", "drum and bass", "drum & bass", "dubstep", "drumstep", "hardstyle", "techno", "trance", "punk"]),
            (4, ["edm", "house", "dance", "disco", "electro", "trap", "drill", "rock", "reggaeton", "phonk"]),
            (1, ["ambient", "classical", "sleep", "meditation", "piano"]),
            (2, ["acoustic", "folk", "jazz", "lo-fi", "lofi", "singer", "ballad", "soul", "blues"]),
            (3, ["pop", "hip-hop", "hip hop", "rap", "r&b", "indie", "country", "latin", "reggae", "funk", "afrobeat", "alternative"]),
        ]
        return table.first { $0.1.contains { g.contains($0) } }?.0
    }
}
