import XCTest
@testable import Mixdeck

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

final class QueueTests: XCTestCase {
    func testAdvanceRepeatAndBack() {
        var q = PlayQueue()
        q.play(["a", "b"])
        XCTAssertNil(q.goBack())
        XCTAssertEqual(q.advance(automatic: true)?.songID, "b")
        XCTAssertNil(q.advance(automatic: true))
        XCTAssertEqual(q.current?.songID, "b")
        q.repeatMode = .all
        XCTAssertEqual(q.advance(automatic: true)?.songID, "a")
        q.repeatMode = .one
        XCTAssertEqual(q.advance(automatic: true)?.songID, "a")
        XCTAssertEqual(q.advance(automatic: false)?.songID, "b", "Skip must still work with repeat one")
    }

    func testEditingKeepsCurrentSong() {
        var q = PlayQueue()
        q.play(["a", "b", "c", "d"], startingAt: 1)
        q.playNext(["x"])
        XCTAssertEqual(q.upNext.map(\.songID), ["x", "c", "d"])
        q.moveUpNext(from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(q.upNext.map(\.songID), ["d", "x", "c"])
        q.moveUpNext(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(q.upNext.map(\.songID), ["x", "c", "d"])
        q.remove(Set(q.items.map(\.id)))
        XCTAssertEqual(q.items.map(\.songID), ["b"])
        XCTAssertEqual(q.current?.songID, "b")
    }

    func testClearingDJKeepsManualSongs() {
        var q = PlayQueue()
        q.play(["a", "b"])
        q.append([QueueItem(songID: "dj", djSection: UUID())])
        q.clearUpcomingDJ()
        XCTAssertEqual(q.items.map(\.songID), ["a", "b"])
    }
}

final class PlannerTests: XCTestCase {
    private func song(_ i: Int, artist: String? = nil, energy: Int = 3, plays: Int = 0, genre: String? = nil) -> Song {
        var s = Song(id: "id\(i)", title: "T\(i)", artist: artist ?? "A\(i)", duration: 200, genre: genre, energy: energy)
        s.playCount = plays
        return s
    }

    func testFillsLengthWithoutRepeats() {
        var rng = SeededRNG(state: 1)
        let sections = [DJSection(name: "One", minutes: 20), DJSection(name: "Off", isOn: false), DJSection(name: "Two", minutes: 10)]
        let plan = DJPlanner.plan(sections: sections, songs: (0..<40).map { song($0) }, using: &rng)
        XCTAssertEqual(plan.map(\.section.name), ["One", "Two"])
        XCTAssertEqual(plan[0].items.count, 6)
        XCTAssertEqual(plan[1].items.count, 3)
        let ids = plan.flatMap { $0.items.map(\.songID) }
        XCTAssertEqual(ids.count, Set(ids).count)
        XCTAssertFalse(plan[0].isShort)
    }

    func testEnergyAndFamiliarity() {
        var rng = SeededRNG(state: 2)
        let songs = (0..<20).map { song($0, energy: $0 % 2 == 0 ? 5 : 1, plays: $0 < 10 ? 5 : 0) }
        let byID = Dictionary(uniqueKeysWithValues: songs.map { ($0.id, $0) })
        let loud = DJPlanner.plan(sections: [DJSection(name: "Loud", minutes: 10, energy: 5, familiarity: 1)], songs: songs, using: &rng)[0]
        XCTAssertTrue(loud.items.allSatisfy { byID[$0.songID]!.energy == 5 && byID[$0.songID]!.playCount > 0 })
        let fresh = DJPlanner.plan(sections: [DJSection(name: "New", minutes: 10, energy: 1, familiarity: 0)], songs: songs, using: &rng)[0]
        XCTAssertTrue(fresh.items.allSatisfy { byID[$0.songID]!.playCount == 0 })
    }

    func testGenreFilterReportsShortSection() {
        var rng = SeededRNG(state: 3)
        let songs = [song(1, genre: "House"), song(2, genre: "Jazz")]
        let block = DJPlanner.plan(sections: [DJSection(name: "House", minutes: 30, genre: "house")], songs: songs, using: &rng)[0]
        XCTAssertEqual(block.items.map(\.songID), ["id1"])
        XCTAssertTrue(block.isShort)
    }

    func testSpacesOutArtists() {
        var rng = SeededRNG(state: 4)
        let songs = (0..<6).map { song($0, artist: $0 < 3 ? "Same" : "Other\($0)") }
        let ids = DJPlanner.plan(sections: [DJSection(name: "S", minutes: 14)], songs: songs, using: &rng)[0].items.map(\.songID)
        let artists = ids.map { id in songs.first { $0.id == id }!.artist }
        for (a, b) in zip(artists, artists.dropFirst()) { XCTAssertFalse(a == "Same" && b == "Same") }
    }
}

final class LinkTests: XCTestCase {
    func testRecognisedLinks() {
        XCTAssertEqual(ImportLink.parse("https://open.spotify.com/playlist/3cEYpjA9oz9GiPac4AsH4n?si=abc"), .spotifyPlaylist("3cEYpjA9oz9GiPac4AsH4n"))
        XCTAssertEqual(ImportLink.parse("https://open.spotify.com/intl-de/playlist/3cEYpjA9oz9GiPac4AsH4n"), .spotifyPlaylist("3cEYpjA9oz9GiPac4AsH4n"))
        XCTAssertEqual(ImportLink.parse("spotify:playlist:abc123"), .spotifyPlaylist("abc123"))
        XCTAssertEqual(ImportLink.parse("Check this out https://www.youtube.com/playlist?list=PLabc_1-2"), .youtubePlaylist("PLabc_1-2"))
        XCTAssertEqual(ImportLink.parse("music.youtube.com/watch?v=K4DyBUG242c&list=RDabc"), .youtubePlaylist("RDabc"))
        XCTAssertEqual(ImportLink.parse("https://youtu.be/K4DyBUG242c?si=x"), .youtubeVideo("K4DyBUG242c"))
        XCTAssertEqual(ImportLink.parse("https://www.deezer.com/en/playlist/908622995"), .deezerPlaylist("908622995"))
        XCTAssertEqual(ImportLink.parse("https://feelthemusi.com/playlist/nck0f"), .unsupported(.musi))
        XCTAssertEqual(ImportLink.parse("https://music.apple.com/us/playlist/x/pl.abc"), .unsupported(.appleMusic))
        XCTAssertEqual(ImportLink.parse("https://open.spotify.com/track/abc"), .unsupported(.spotifyOther))
        if case .shortLink = ImportLink.parse("https://spotify.link/abc") {} else { XCTFail() }
    }

    func testRejectsOtherText() {
        for s in ["", "hello", "https://example.com/playlist/1", "https://evil.com/?u=youtube.com", "file:///etc/passwd", "https://youtu.be/bad"] {
            XCTAssertNil(ImportLink.parse(s), s)
        }
    }
}

final class MatcherTests: XCTestCase {
    private let track = ImportedTrack(title: "Blinding Lights", artist: "The Weeknd", duration: 200)

    func testPrefersOfficialOverVariants() {
        let videos = [
            VideoCandidate(id: "cover", title: "Blinding Lights - The Weeknd (Cover by Someone)", channel: "Someone", duration: 201),
            VideoCandidate(id: "slow", title: "The Weeknd - Blinding Lights (slowed)", channel: "x", duration: 240),
            VideoCandidate(id: "real", title: "The Weeknd - Blinding Lights (Official Audio)", channel: "TheWeekndVEVO", duration: 202),
        ]
        let best = Matcher.rank(track, videos)[0]
        XCTAssertEqual(best.video.id, "real")
        XCTAssertGreaterThanOrEqual(best.score, Matcher.sure)
    }

    func testWrongSongIsNotSure() {
        XCTAssertLessThan(Matcher.score(track, VideoCandidate(id: "x", title: "The Weeknd - Starboy", channel: "TheWeekndVEVO", duration: 230)), Matcher.maybe)
    }

    func testRequestedRemixIsNotPenalised() {
        let t = ImportedTrack(title: "Levels (Skrillex Remix)", artist: "Avicii", duration: 281)
        XCTAssertGreaterThanOrEqual(Matcher.score(t, VideoCandidate(id: "x", title: "Avicii - Levels (Skrillex Remix)", channel: "Avicii", duration: 281)), Matcher.sure)
    }

    func testAccentsAndTextLists() {
        XCTAssertGreaterThanOrEqual(Matcher.score(ImportedTrack(title: "Déjà Vu", artist: "Beyoncé"), VideoCandidate(id: "x", title: "Beyonce - Deja Vu", channel: "beyonceVEVO")), Matcher.sure)
        let list = TextList.parse("1. Drake - God's Plan\n\n2) SZA – Snooze\n99 Problems\n3:45\n")
        XCTAssertEqual(list.map(\.title), ["God's Plan", "Snooze", "99 Problems"])
        XCTAssertEqual(list.map(\.artist), ["Drake", "SZA", ""])
    }
}
