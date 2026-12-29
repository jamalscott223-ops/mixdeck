#if DEBUG
import Foundation

/// A small sample library for UI tests and screenshots. Used only with the "-demo" launch argument in debug builds.
enum Demo {
    // id, title, artist, genre, energy, seconds, plays, liked
    private static let songs: [(String, String, String, String, Int, Double, Int, Bool)] = [
        ("J2X5mJ3HDYE", "Invincible", "DEAF KEV", "glitch hop", 4, 273, 9, true),
        ("K4DyBUG242c", "On & On (feat. Daniel Levi)", "Cartoon, Jéja", "electronic pop", 3, 208, 14, true),
        ("TW9d8vYrVFQ", "Sky High", "Elektronomia", "progressive house", 5, 238, 11, true),
        ("p7ZsBPK656s", "Blank", "Disfigure", "dubstep", 4, 209, 5, false),
        ("3nQNiWdeH2Q", "Heroes Tonight (feat. Johnning)", "Janji", "progressive house", 4, 208, 7, false),
        ("yJg-Y5byMMw", "Mortals (feat. Laura Brehm)", "Warriyo", "trap", 4, 230, 3, true),
        ("zyXmsVwZqX4", "Why We Lose (feat. Coleman Trapp)", "Cartoon, Jéja", "drum and bass", 5, 213, 2, false),
        ("jK2aIUmmdP4", "My Heart", "Different Heaven & EH!DE", "drumstep", 5, 267, 1, false),
        ("__CRWE-L45k", "Symbolism", "Electro-Light", "trap", 4, 295, 0, false),
        ("S19UcWdOA-I", "Fearless pt.II (feat. Chris Linton)", "Lost Sky", "trap", 3, 194, 4, false),
        ("n1ddqXIbpa8", "Future", "JJD", "house", 3, 235, 0, false),
        ("cNcy3J4x62M", "Limitless", "Elektronomia", "progressive house", 5, 237, 0, false),
        ("L7kF4MXXCoA", "Dreams pt. II (feat. Sara Skinner)", "Lost Sky", "melodic trap", 2, 216, 0, false),
    ]

    static func snapshot(now: Date = Date()) -> Snapshot {
        var s = Snapshot()
        for (i, row) in songs.enumerated() {
            var song = Song(id: row.0, title: row.1, artist: row.2, duration: row.5, genre: row.3, energy: row.4)
            song.playCount = row.6
            song.liked = row.7
            song.addedAt = now.addingTimeInterval(-Double(i) * 86_400)
            if row.6 > 0 {
                let last = now.addingTimeInterval(-Double(i + 1) * 30 * 3600)
                song.lastPlayed = last
                s.history.append(row.0)
                for n in 0..<row.6 { s.plays.append(PlayEvent(songID: row.0, date: last.addingTimeInterval(-Double(n) * 40 * 3600), seconds: row.5)) }
            }
            s.songs[row.0] = song
            s.library.append(row.0)
        }
        s.plays.sort { $0.date < $1.date }
        let ids = songs.map(\.0)
        s.playlists = [
            Playlist(name: "Late Drive", songIDs: Array(ids.prefix(6)), createdAt: now),
            Playlist(name: "Gym", songIDs: [ids[2], ids[6], ids[7], ids[11], ids[8]], createdAt: now.addingTimeInterval(-86_400)),
        ]
        return s
    }

    static func makeLibrary() -> URL {
        let folder = URL.temporaryDirectory.appending(path: "demo-\(UUID().uuidString)")
        let file = folder.appending(path: "library.json")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(snapshot()).write(to: file)
        } catch { assertionFailure("Couldn’t write the sample library: \(error)") }
        return file
    }
}
#endif
