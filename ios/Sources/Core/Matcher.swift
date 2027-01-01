import Foundation

/// A song as another service describes it.
struct ImportedTrack: Codable, Hashable, Identifiable {
    var id = UUID()
    var title: String
    var artist: String
    var duration: Double?
    /// Already known when the source is YouTube.
    var videoID: String?
    /// The cover, when the source gives one.
    var art: URL?
    /// Its ID on SoundCloud, when the whole song plays there.
    var soundCloud: String?

    /// The original on SoundCloud, offered beside what YouTube has.
    var original: VideoCandidate? { soundCloud.map { VideoCandidate(id: $0, title: title, channel: artist.isEmpty ? "SoundCloud" : artist, duration: duration) } }
}

struct ImportedPlaylist: Equatable {
    var name: String
    var source: String
    var tracks: [ImportedTrack]
    /// Entries the source listed but would not describe, such as deleted videos.
    var unavailable = 0
}

/// A YouTube search result.
struct VideoCandidate: Codable, Hashable, Identifiable {
    let id: String
    var title: String
    var channel: String
    var duration: Double?
}

/// Chooses the best YouTube video for a track.
enum Matcher {
    static let sure = 0.72
    static let maybe = 0.45
    static let noise: Set<String> = ["official", "video", "audio", "music", "lyrics", "lyric", "hd", "hq", "4k", "visualizer", "remastered", "remaster", "feat", "ft", "featuring", "with", "explicit", "clean", "version", "mv", "the", "a"]
    /// Versions that are wrong unless the source asked for them.
    private static let variants: [String] = ["cover", "karaoke", "instrumental", "live", "remix", "sped", "slowed", "nightcore", "reaction", "tutorial", "8d", "acoustic", "mashup"]

    private static let separators = CharacterSet.alphanumerics.inverted
    private static let english = Locale(identifier: "en_US")

    static func words(_ s: String) -> [String] {
        if let quick = plainWords(s) { return quick }
        return s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: english)
            .lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .components(separatedBy: separators).filter { !$0.isEmpty }
    }

    /// The same as above for unaccented English text, which is most of a library and much quicker to read. Nil for anything else.
    private static func plainWords(_ s: String) -> [String]? {
        var out: [String] = []
        var word: [UInt8] = []
        func finish() {
            if !word.isEmpty { out.append(String(decoding: word, as: UTF8.self)) }
            word.removeAll(keepingCapacity: true)
        }
        for byte in s.utf8 {
            if byte >= 128 { return nil }
            let isDigit = byte >= 48 && byte <= 57, isSmall = byte >= 97 && byte <= 122, isCapital = byte >= 65 && byte <= 90
            if isDigit || isSmall { word.append(byte) }
            else if isCapital { word.append(byte + 32) }
            else if byte != 39 { finish() }   // an apostrophe does not split "don't"
        }
        finish()
        return out
    }

    private static func core(_ s: String) -> Set<String> {
        let all = words(s), kept = all.filter { !noise.contains($0) }
        return Set(kept.isEmpty ? all : kept)
    }

    /// The title without "(feat. …)", which one service adds and another leaves out.
    static func withoutGuests(_ title: String) -> String {
        guard words(title).contains(where: { ["feat", "ft", "featuring"].contains($0) }) else { return title }
        let guests = #"\s*[\(\[]\s*(feat|ft|featuring)\b[^\)\]]*[\)\]]|\s+(feat|ft|featuring)\b[^\(\[]*"#
        return title.replacingOccurrences(of: guests, with: " ", options: [.regularExpression, .caseInsensitive])
    }

    /// The same for two uploads of one song, such as its video and its audio. Nil when that can't be told.
    static func identity(_ song: Song) -> String? {
        let title = core(withoutGuests(song.title)), artist = core(MusicBrainz.mainArtist(song.artist))
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return title.sorted().joined(separator: " ") + "|" + artist.sorted().joined(separator: " ")
    }

    /// The words of the track being looked for, worked out once for comparing with many videos.
    private struct Wanted {
        let title: Set<String>
        let artist: Set<String>
        let asked: Set<String>
        let duration: Double?

        init(_ track: ImportedTrack) {
            title = Matcher.core(track.title)
            artist = Matcher.core(track.artist)
            asked = Set(Matcher.words(track.title))
            duration = track.duration
        }
    }

    /// The words of a video or a library song.
    private struct Found {
        let title: Set<String>
        let everything: Set<String>
        let variants: [String]
        let isOfficial: Bool
        let duration: Double?

        init(title text: String, channel: String, duration: Double?) {
            let words = Set(Matcher.words(text)), name = channel.lowercased()
            title = words
            everything = words.union(Matcher.words(channel))
            variants = Matcher.variants.filter { words.contains($0) }
            isOfficial = name.hasSuffix("- topic") || name.hasSuffix("vevo") || words.contains("official")
            self.duration = duration
        }
    }

    /// 0 to 1.
    static func score(_ track: ImportedTrack, _ video: VideoCandidate) -> Double {
        compare(Wanted(track), Found(title: video.title, channel: video.channel, duration: video.duration))
    }

    private static func compare(_ want: Wanted, _ found: Found) -> Double {
        guard !want.title.isEmpty else { return 0 }
        let title = Double(want.title.intersection(found.title).count) / Double(want.title.count)
        var artist = 0.5
        if !want.artist.isEmpty {
            // Any listed artist's words count: compilations often credit only the first.
            let hits = want.artist.intersection(found.everything).count
            artist = min(1, Double(hits) / Double(min(want.artist.count, 2)))
        }
        var s = title * 0.55 + artist * 0.3
        if let a = want.duration, let b = found.duration, a > 0, b > 0 {
            let off = abs(a - b)
            if off <= 4 { s += 0.15 } else if off <= 15 { s += 0.1 } else if off <= 40 { s += 0.02 } else { s -= 0.2 }
        } else { s += 0.07 }
        for v in found.variants where !want.asked.contains(v) { s -= 0.3 }
        if found.isOfficial { s += 0.05 }
        // The artist and length alone would accept another song by the same artist.
        if title < 0.5 { s = min(s, maybe - 0.01) }
        return min(1, max(0, s))
    }

    static func rank(_ track: ImportedTrack, _ videos: [VideoCandidate]) -> [(video: VideoCandidate, score: Double)] {
        let want = Wanted(track)
        var ranked: [(video: VideoCandidate, score: Double, place: Int)] = []
        for (i, v) in videos.enumerated() {
            ranked.append((video: v, score: compare(want, Found(title: v.title, channel: v.channel, duration: v.duration)), place: i))
        }
        ranked.sort { a, b in a.score != b.score ? a.score > b.score : a.place < b.place }
        return ranked.map { (video: $0.video, score: $0.score) }
    }

    // MARK: Songs already in the library

    private static let certain = 0.85

    /// A library's words, worked out once, so looking up a track only touches songs that share words with it.
    private struct Index {
        private let songs: [Song]
        private let found: [Found]
        /// Positions in `songs` for each word in a title. Unplayable songs are left out.
        private let places: [String: [Int]]

        init(_ songs: [Song]) {
            let found = songs.map { Found(title: Matcher.withoutGuests($0.title), channel: $0.artist, duration: $0.duration) }
            var places: [String: [Int]] = [:]
            for (i, song) in songs.enumerated() where !song.unplayable {
                for word in found[i].title { places[word, default: []].append(i) }
            }
            self.songs = songs
            self.found = found
            self.places = places
        }

        func isFor(_ others: [Song]) -> Bool {
            guard songs.count == others.count else { return false }
            // Usually it is the very same list, which needs no checking.
            let isSame = songs.withUnsafeBufferPointer { a in others.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
            if isSame { return true }
            for i in songs.indices {
                let a = songs[i], b = others[i]
                guard a.id == b.id, a.title == b.title, a.artist == b.artist, a.duration == b.duration, a.unplayable == b.unplayable else { return false }
            }
            return true
        }

        func position(of track: ImportedTrack) -> Int? {
            let want = Wanted(track)
            var hits = [Int](repeating: 0, count: songs.count)
            var touched: [Int] = []
            for word in want.title {
                for i in places[word] ?? [] {
                    if hits[i] == 0 { touched.append(i) }
                    hits[i] += 1
                }
            }
            // Everything but the title adds at most 0.5, so a certain match has well over half of its words.
            let enough = Double(want.title.count) * 0.6
            var best: Int?
            var bestScore = 0.0
            for i in touched where Double(hits[i]) >= enough {
                let s = Matcher.compare(want, found[i])
                // More words in the title mean another song: "Stay With Me" isn't "Stay".
                let extra = found[i].title.subtracting(want.asked).subtracting(want.artist).subtracting(Matcher.noise)
                guard s >= Matcher.certain, extra.isEmpty else { continue }
                // Equal scores go to the song nearer the top of the library.
                if let b = best, bestScore > s || (bestScore == s && b < i) { continue }
                best = i
                bestScore = s
            }
            return best
        }
    }

    /// The library that was looked in last. Imports ask about hundreds of tracks in a row.
    private static var latest: Index?
    private static let lock = NSLock()

    private static func index(of songs: [Song]) -> Index {
        lock.lock()
        defer { lock.unlock() }
        if let latest, latest.isFor(songs) { return latest }
        let new = Index(songs)
        latest = new
        return new
    }

    /// A song already in the library that is clearly the same track, which saves a search. Safe to call from any thread.
    static func known(_ track: ImportedTrack, in songs: [Song]) -> Song? {
        guard !songs.isEmpty, let i = index(of: songs).position(of: track) else { return nil }
        return songs[i]
    }
}

/// Reads a pasted track list, one song per line.
enum TextList {
    static func parse(_ text: String) -> [ImportedTrack] {
        if let table = table(text) { return table }
        return text.components(separatedBy: .newlines).compactMap { line -> ImportedTrack? in
            var s = line.trimmingCharacters(in: .whitespaces)
            // "12. " or "12) " numbering, but not titles such as "99 Problems".
            if let r = s.range(of: #"^\d{1,4}[.)]\s+"#, options: .regularExpression) { s.removeSubrange(r) }
            guard s.rangeOfCharacter(from: .letters) != nil else { return nil }
            for dash in [" - ", " – ", " — ", "\t"] {
                if let r = s.range(of: dash) {
                    let artist = s[..<r.lowerBound].trimmingCharacters(in: .whitespaces), title = s[r.upperBound...].trimmingCharacters(in: .whitespaces)
                    if !artist.isEmpty, !title.isEmpty { return ImportedTrack(title: title, artist: artist) }
                }
            }
            return ImportedTrack(title: s, artist: "")
        }
    }

    /// A CSV file as playlist exporters write them, with a heading for each column. Nil for anything else.
    private static func table(_ text: String) -> [ImportedTrack]? {
        guard let heading = text.prefix(while: { !$0.isNewline }).split(separator: ",", omittingEmptySubsequences: false).first, !heading.contains(" - ") else { return nil }
        let rows = cells(text)
        guard let names = rows.first?.map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff} ")).lowercased() }), names.count > 1 else { return nil }
        func column(_ options: [String]) -> Int? { options.lazy.compactMap { names.firstIndex(of: $0) }.first }
        guard let title = column(["track name", "title", "song", "song name", "name", "track"]),
              let artist = column(["artist name(s)", "artist name", "artist", "artists"]) else { return nil }
        let length = column(["track duration (ms)", "duration (ms)", "duration_ms"])
        return rows.dropFirst().compactMap { row in
            guard row.indices.contains(title), row.indices.contains(artist), !row[title].isEmpty else { return nil }
            let duration = length.flatMap { row.indices.contains($0) ? Double(row[$0]) : nil }.map { $0 / 1000 }
            return ImportedTrack(title: row[title], artist: row[artist].replacingOccurrences(of: ";", with: ", "), duration: duration)
        }
    }

    /// Splits CSV text. Quoted cells may hold commas, line breaks and doubled quotes.
    private static func cells(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell = "", isQuoted = false
        var rest = text.makeIterator(), next = rest.next()
        while let c = next {
            next = rest.next()
            if isQuoted {
                if c != "\"" { cell.append(c) }
                else if next == "\"" { cell.append("\""); next = rest.next() }
                else { isQuoted = false }
            } else if c == "\"" { isQuoted = true }
            else if c == "," { row.append(cell); cell = "" }
            else if c.isNewline { row.append(cell); rows.append(row); row = []; cell = "" }
            else { cell.append(c) }
        }
        if !cell.isEmpty || !row.isEmpty { row.append(cell); rows.append(row) }
        return rows
    }
}
