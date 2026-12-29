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

    static func plan<G: RandomNumberGenerator>(sections: [DJSection], songs: [Song], avoiding: Set<String> = [],
                                               taste: Taste = Taste(), now: Date = Date(), using rng: inout G) -> [PlannedBlock] {
        var used = avoiding
        var lastArtist = ""
        return sections.filter(\.isOn).map { section in
            let target = Double(section.minutes) * 60
            var total = 0.0
            var familiar = 0
            var items: [QueueItem] = []
            var pool = songs.filter { !$0.unplayable && !used.contains($0.id) && matches($0, genre: section.genre) }
            // Stop when adding another average song would overshoot more than it helps.
            while total < target - 90, !pool.isEmpty {
                // Steer the running mix towards the requested share of familiar songs.
                let share = items.isEmpty ? section.familiarity : Double(familiar) / Double(items.count)
                let wantFamiliar = section.familiarity >= 1 || (section.familiarity > 0 && share <= section.familiarity)
                var best = 0
                var bestScore = -Double.infinity
                for (i, song) in pool.enumerated() {
                    let s = score(song, section: section, wantFamiliar: wantFamiliar, lastArtist: lastArtist, now: now)
                        + taste.score(song)
                        + Double.random(in: 0..<0.35, using: &rng)
                    if s > bestScore { bestScore = s; best = i }
                }
                let song = pool.remove(at: best)
                used.insert(song.id)
                lastArtist = song.artist.lowercased()
                total += song.plannedDuration
                if isFamiliar(song) { familiar += 1 }
                items.append(QueueItem(songID: song.id, djSection: section.id))
            }
            return PlannedBlock(section: section, items: items, isShort: total < target - 90)
        }
    }

    static func matches(_ song: Song, genre: String) -> Bool {
        let g = genre.trimmingCharacters(in: .whitespaces).lowercased()
        return g.isEmpty || (song.genre?.lowercased().contains(g) ?? false)
    }

    static func score(_ song: Song, section: DJSection, wantFamiliar: Bool, lastArtist: String, now: Date) -> Double {
        var s = 0.0
        if let e = song.energy { s -= abs(Double(e - section.energy)) * 0.6 } else { s -= 0.9 }
        s += isFamiliar(song) == wantFamiliar ? 1.5 : 0
        if song.liked { s += 0.2 }
        s -= min(1, Double(song.skipCount) * 0.25)
        if !lastArtist.isEmpty, song.artist.lowercased() == lastArtist { s -= 2 }
        if let last = song.lastPlayed {
            let hours = now.timeIntervalSince(last) / 3600
            if hours < 24 { s -= 1.2 * (1 - max(0, hours) / 24) }
        }
        return s
    }

    /// A rough starting energy from genre. Users can correct it per song.
    static func estimatedEnergy(genre: String?) -> Int? {
        guard let g = genre?.lowercased() else { return nil }
        let table: [(Int, [String])] = [
            (5, ["metal", "hardcore", "drum and bass", "drum & bass", "dubstep", "hardstyle", "techno", "punk"]),
            (4, ["edm", "house", "dance", "electro", "trap", "drill", "rock", "reggaeton", "phonk"]),
            (1, ["ambient", "classical", "sleep", "meditation", "piano"]),
            (2, ["acoustic", "folk", "jazz", "lo-fi", "lofi", "singer", "ballad", "soul", "blues"]),
            (3, ["pop", "hip-hop", "hip hop", "rap", "r&b", "indie", "country", "latin", "reggae", "funk", "afrobeat", "alternative"]),
        ]
        return table.first { $0.1.contains { g.contains($0) } }?.0
    }
}
