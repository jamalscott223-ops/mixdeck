import Foundation

/// A song as another service describes it.
struct ImportedTrack: Codable, Hashable, Identifiable {
    var id = UUID()
    var title: String
    var artist: String
    var duration: Double?
    /// Already known when the source is YouTube.
    var videoID: String?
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
    private static let noise: Set<String> = ["official", "video", "audio", "music", "lyrics", "lyric", "hd", "hq", "4k", "visualizer", "remastered", "remaster", "feat", "ft", "featuring", "with", "explicit", "clean", "version", "mv", "the", "a"]
    /// Versions that are wrong unless the source asked for them.
    private static let variants: [String] = ["cover", "karaoke", "instrumental", "live", "remix", "sped", "slowed", "nightcore", "reaction", "tutorial", "8d", "acoustic", "mashup"]

    static func words(_ s: String) -> [String] {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US"))
            .lowercased().replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "’", with: "")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }
    private static func core(_ s: String) -> Set<String> {
        let all = words(s), kept = all.filter { !noise.contains($0) }
        return Set(kept.isEmpty ? all : kept)
    }

    /// 0 to 1.
    static func score(_ track: ImportedTrack, _ video: VideoCandidate) -> Double {
        let wanted = core(track.title), found = Set(words(video.title))
        guard !wanted.isEmpty else { return 0 }
        let title = Double(wanted.intersection(found).count) / Double(wanted.count)
        let artist = core(track.artist)
        let where_ = found.union(words(video.channel))
        // Any listed artist's words count: compilations often credit only the first.
        let artistHit = artist.isEmpty ? 0.5 : min(1, Double(artist.intersection(where_).count) / Double(min(artist.count, 2)))
        var s = title * 0.55 + artistHit * 0.3
        if let a = track.duration, let b = video.duration, a > 0, b > 0 {
            let off = abs(a - b)
            s += off <= 4 ? 0.15 : off <= 15 ? 0.1 : off <= 40 ? 0.02 : -0.2
        } else { s += 0.07 }
        let asked = Set(words(track.title))
        for v in variants where found.contains(v) && !asked.contains(v) { s -= 0.3 }
        let channel = video.channel.lowercased()
        if channel.hasSuffix("- topic") || channel.hasSuffix("vevo") || found.contains("official") { s += 0.05 }
        return min(1, max(0, s))
    }

    static func rank(_ track: ImportedTrack, _ videos: [VideoCandidate]) -> [(video: VideoCandidate, score: Double)] {
        videos.map { ($0, score(track, $0)) }.enumerated()
            .sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .map { (video: $0.element.0, score: $0.element.1) }
    }

    /// A song already in the library that is clearly the same track, which saves a search.
    static func known(_ track: ImportedTrack, in songs: [Song]) -> Song? {
        songs.filter { !$0.unplayable }
            .map { ($0, score(track, VideoCandidate(id: $0.id, title: $0.title, channel: $0.artist, duration: $0.duration))) }
            .filter { $0.1 >= 0.85 }.max { $0.1 < $1.1 }?.0
    }
}

/// Reads a pasted track list, one song per line.
enum TextList {
    static func parse(_ text: String) -> [ImportedTrack] {
        text.components(separatedBy: .newlines).compactMap { line in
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
}
