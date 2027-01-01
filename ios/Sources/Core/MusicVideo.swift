import Foundation

/// Tells uploads with something to watch from those with only a cover.
enum MusicVideo {
    enum Kind: String { case video, picture, unknown }

    /// When Now Playing shows the video by itself.
    enum Choice: String, CaseIterable, Identifiable {
        case automatic, always, off
        var id: Self { self }
        var title: String {
            switch self {
            case .automatic: "Automatic"
            case .always: "Always"
            case .off: "Off"
            }
        }
    }

    private static let moving: Set<String> = ["video", "videoclip", "mv", "visualizer", "visualiser"]
    private static let words: Set<String> = ["lyric", "lyrics"]

    /// What the title and channel say. Unknown means the picture itself has to be looked at, as with lyric videos.
    static func kind(title: String, channel: String) -> Kind {
        if channel.lowercased().hasSuffix("- topic") { return .picture }   // YouTube makes these from the album and its cover
        let found = Set(Matcher.words(title))
        if !found.isDisjoint(with: words) { return .unknown }
        if !found.isDisjoint(with: moving) || title.lowercased().contains("m/v") { return .video }
        return found.contains("audio") ? .picture : .unknown
    }

    static func query(for song: Song) -> String {
        [song.artist, Matcher.withoutGuests(song.title), "official music video"].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The song's real music video among search results. Its length doesn't matter, because videos often have scenes before the music.
    static func pick(for song: Song, from videos: [VideoCandidate], not avoided: Set<String>) -> VideoCandidate? {
        let track = ImportedTrack(title: Matcher.withoutGuests(song.title), artist: song.artist)
        let wrong = Set(["teaser", "trailer", "behind", "making"]).subtracting(Matcher.words(song.title))
        let good = videos.filter { v in
            !avoided.contains(v.id) && kind(title: v.title, channel: v.channel) == .video && wrong.isDisjoint(with: Matcher.words(v.title))
        }
        guard let best = Matcher.rank(track, good).first, best.score >= Matcher.sure else { return nil }
        return best.video
    }

    /// The same recording, so the music can carry on where it is.
    static func isSameLength(_ a: Double?, _ b: Double) -> Bool {
        guard let a, a > 0, b > 0 else { return false }
        return abs(a - b) <= 3
    }
}

/// How far a moving cover has zoomed and drifted, in parts of its size. It never moves so far that an edge shows.
enum CoverDrift {
    static func at(_ seconds: Double) -> (scale: Double, x: Double, y: Double) {
        let turn = seconds * 2 * Double.pi
        let zoom = 0.07 * (1 - cos(turn / 44)), room = zoom / 2 * 0.9
        return (scale: 1 + zoom, x: room * sin(turn / 31), y: room * cos(turn / 37))
    }
}
