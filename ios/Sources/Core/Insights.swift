import Foundation

/// The user's listening, worked out on the phone from what they played here.
struct ListeningStats: Equatable {
    struct Entry: Equatable, Identifiable { let id: String; let name: String; let detail: String; let plays: Int; let seconds: Double }
    var seconds = 0.0
    var plays = 0
    var topSongs: [Entry] = []
    var topArtists: [Entry] = []
    var topGenres: [Entry] = []
    /// How many different songs were played.
    var different = 0
    /// Days in a row with music, up to today or yesterday.
    var streak = 0

    init(events: [PlayEvent], songs: [String: Song], since: Date? = nil, now: Date = Date()) {
        let used = events.filter { e in since.map { e.date >= $0 } ?? true }
        seconds = used.reduce(0) { $0 + $1.seconds }
        plays = used.count
        different = Set(used.map(\.songID)).count
        let calendar = Calendar.current, days = Set(events.map { calendar.startOfDay(for: $0.date) })
        var day = calendar.startOfDay(for: now)
        if !days.contains(day) { day = calendar.date(byAdding: .day, value: -1, to: day) ?? day }
        while days.contains(day), let before = calendar.date(byAdding: .day, value: -1, to: day) { streak += 1; day = before }
        var byGenre: [String: (Int, Double)] = [:]
        var bySong: [String: (Int, Double)] = [:], byArtist: [String: (String, Int, Double)] = [:]
        for e in used {
            guard let s = songs[e.songID] else { continue }
            let a = bySong[e.songID] ?? (0, 0)
            bySong[e.songID] = (a.0 + 1, a.1 + e.seconds)
            if let genre = s.genre?.lowercased(), !genre.isEmpty {
                let g = byGenre[genre] ?? (0, 0)
                byGenre[genre] = (g.0 + 1, g.1 + e.seconds)
            }
            guard !s.artist.isEmpty else { continue }
            let key = s.artist.lowercased()
            let b = byArtist[key] ?? (s.artist, 0, 0)
            byArtist[key] = (b.0, b.1 + 1, b.2 + e.seconds)
        }
        func ranked(_ list: [Entry]) -> [Entry] {
            let sorted = list.sorted { a, b in
                if a.seconds != b.seconds { return a.seconds > b.seconds }
                return (a.name, a.id) < (b.name, b.id)
            }
            return Array(sorted.prefix(10))
        }
        topSongs = ranked(bySong.map { Entry(id: $0.key, name: songs[$0.key]?.title ?? "", detail: songs[$0.key]?.artist ?? "", plays: $0.value.0, seconds: $0.value.1) })
        topGenres = Array(ranked(byGenre.map { Entry(id: $0.key, name: $0.key.capitalized, detail: "", plays: $0.value.0, seconds: $0.value.1) }).prefix(5))
        topArtists = ranked(byArtist.map { Entry(id: $0.key, name: $0.value.0, detail: "", plays: $0.value.1, seconds: $0.value.2) })
    }
}

struct LyricLine: Equatable, Identifiable {
    let id: Int
    let time: Double
    let text: String
}

enum Lyrics: Equatable {
    case synced([LyricLine])
    case plain(String)
    case instrumental

    /// Reads "[01:23.45] words". One line may carry several times.
    static func parse(_ lrc: String) -> [LyricLine] {
        var found: [(Double, String)] = []
        for raw in lrc.components(separatedBy: .newlines) {
            var rest = Substring(raw)
            var times: [Double] = []
            while let m = rest.prefixMatch(of: #/\s*\[(\d{1,3}):(\d{1,2}(?:\.\d+)?)\]/#) {
                times.append((Double(m.1) ?? 0) * 60 + (Double(m.2) ?? 0))
                rest = rest[m.range.upperBound...]
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for t in times { found.append((t, text)) }
        }
        return found.sorted { $0.0 < $1.0 }.enumerated().map { LyricLine(id: $0.offset, time: $0.element.0, text: $0.element.1) }
    }

    /// Spreads plain lyrics over a song of this length, for words that come without times. It is a guess: longer lines take longer,
    /// blank lines and headings like "[Chorus]" are pauses, and the song starts and ends with a little music.
    /// Empty when the length isn't known.
    static func guess(_ text: String, length: Double) -> [LyricLine] {
        guard length.isFinite, length > 0 else { return [] }
        let rows = text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var starts: [(at: Double, text: String)] = []
        var total = 0.0, wasBlank = false
        for row in rows {
            if row.isEmpty {
                if !wasBlank { total += 2 }   // several blank lines are still one pause
            } else {
                starts.append((at: total, text: row))
                let isHeading = row.hasPrefix("[") && row.hasSuffix("]")
                total += isHeading ? 1 : 1.5 + 0.35 * Double(row.split(separator: " ").count)
            }
            wasBlank = row.isEmpty
        }
        guard total > 0 else { return [] }
        let intro = min(12, length * 0.06), outro = min(15, length * 0.07)
        let scale = (length - intro - outro) / total
        return starts.enumerated().map { LyricLine(id: $0.offset, time: intro + $0.element.at * scale, text: $0.element.text) }
    }

    static func current(_ lines: [LyricLine], at time: Double) -> Int? { lines.last { $0.time <= time }?.id }
}

/// What the sleep timer is waiting for.
enum SleepTimer: Equatable {
    case at(Date)
    case endOfSong
}
