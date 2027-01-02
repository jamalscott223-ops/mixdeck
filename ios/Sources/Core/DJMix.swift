import Foundation

/// How Auto DJ carries on from whatever is playing: what it picks, and how it goes from one song to the next.
/// The user can keep several and switch between them.
struct DJMix: Codable, Identifiable, Hashable {
    enum Source: String, Codable, CaseIterable, Identifiable {
        case new, both, library
        var id: Self { self }
        var label: String {
            switch self {
            case .new: "New songs"
            case .both: "New songs and mine"
            case .library: "Only my library"
            }
        }
    }

    var id = UUID()
    var name: String
    var source = Source.both
    /// Every pick resembles the first song. Otherwise each one resembles the song before it, so the mix wanders.
    var staysClose = false
    /// For songs from the library, 1 to 5. 0 means any.
    var energy = 0
    /// For songs from the library. Empty means any.
    var genre = ""
    /// Seconds two songs play together.
    var blend = 16
    /// Mixes while the music is still going. Many music videos end with talking, credits or silence.
    var leavesEarly = true
    /// Seconds skipped at the start of the next song.
    var intro = 0

    enum CodingKeys: String, CodingKey { case id, name, source, staysClose, energy, genre, blend, leavesEarly, intro }

    /// Marks what Auto DJ added to the queue this way, so songs the user queued are never touched.
    static let mark = UUID(uuidString: "D1D1D1D1-0000-4000-8000-000000000001")!
    static let blends = [0, 4, 12, 16, 20, 30]
    static let intros = [0, 5, 10, 15]

    static var starters: [DJMix] {
        [DJMix(name: "Smooth"),
         DJMix(name: "Party", staysClose: true, energy: 5, blend: 16, intro: 10),
         DJMix(name: "Discover", source: .new, blend: 4)]
    }

    /// What decides the songs. The rest can change without picking again.
    var choices: [String] { [source.rawValue, String(staysClose), String(energy), genre] }

    /// New songs in the order this user should hear them: liked artists sooner, with enough luck left for unknown ones.
    /// Each artist gets one turn before any gets a second.
    static func ranked<G: RandomNumberGenerator>(_ songs: [Song], taste: Taste, using rng: inout G) -> [Song] {
        var scored: [(song: Song, score: Double)] = []
        for (place, song) in songs.enumerated() {
            scored.append((song: song, score: taste.score(song) - Double(place) * 0.01 + Double.random(in: 0..<0.3, using: &rng)))
        }
        scored.sort { $0.score > $1.score }
        var first: [Song] = [], again: [Song] = []
        var seen = Set<String>()
        for entry in scored {
            if seen.insert(MusicBrainz.mainArtist(entry.song.artist).lowercased()).inserted { first.append(entry.song) } else { again.append(entry.song) }
        }
        return first + again
    }

    /// Takes turns between new songs and the user's own.
    static func alternate(_ a: [String], _ b: [String]) -> [String] {
        var seen = Set<String>()
        return (0..<max(a.count, b.count)).flatMap { i in [a, b].compactMap { i < $0.count ? $0[i] : nil } }.filter { seen.insert($0).inserted }
    }
}

extension DJMix {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        id = r.value(.id, or: UUID())
        name = r.value(.name, or: "Mix")
        source = r.value(.source, or: .both)
        staysClose = r.value(.staysClose, or: false)
        energy = min(5, max(0, r.value(.energy, or: 0)))
        genre = r.value(.genre, or: "")
        blend = min(30, max(0, r.value(.blend, or: 16)))
        if blend == 8 { blend = 16 }   // the old standard, too short for a real mix
        leavesEarly = r.value(.leavesEarly, or: true)
        intro = min(30, max(0, r.value(.intro, or: 0)))
    }
}
