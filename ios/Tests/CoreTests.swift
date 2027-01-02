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

    func testOwnSongsGoBeforeSuggestions() {
        func pick(_ id: String) -> QueueItem { QueueItem(songID: id, djSection: DJMix.mark) }
        var q = PlayQueue()
        q.play(["a", "b"])
        q.append([pick("x"), pick("y")])
        q.enqueue([QueueItem(songID: "c"), QueueItem(songID: "d")])
        q.enqueue([QueueItem(songID: "e")])
        XCTAssertEqual(q.items.map(\.songID), ["a", "b", "c", "d", "e", "x", "y"])
        XCTAssertEqual(q.current?.songID, "a")
        // Never before the song that is on, even if Auto DJ chose that one too.
        q.jump(to: q.items[5].id)
        q.enqueue([QueueItem(songID: "f")])
        XCTAssertEqual(q.upNext.map(\.songID), ["f", "y"])
        // A planned set keeps its place.
        q.play(["a"])
        q.append([pick("x"), QueueItem(songID: "set", djSection: UUID())])
        q.enqueue([QueueItem(songID: "g")])
        XCTAssertEqual(q.items.map(\.songID), ["a", "x", "set", "g"])
        var empty = PlayQueue()
        empty.enqueue([QueueItem(songID: "a")])
        XCTAssertEqual(empty.current?.songID, "a")
    }

    func testEmptyQueue() {
        var rng = SeededRNG(state: 1)
        var q = PlayQueue()
        q.repeatMode = .all
        XCTAssertNil(q.advance(automatic: true))
        XCTAssertNil(q.advance(automatic: false))
        XCTAssertNil(q.goBack())
        XCTAssertNil(q.jump(to: UUID()))
        q.replaceUpNext(q.upNext.shuffled(using: &rng))
        q.moveUpNext(from: IndexSet(integer: 0), to: 1)
        q.remove([UUID()])
        q.clearUpNext()
        q.play([])
        XCTAssertTrue(q.items.isEmpty)
        XCTAssertNil(q.current)
        q.append(songIDs: ["a", "b"])
        XCTAssertEqual(q.current?.songID, "a", "The first song added becomes the current one")
        XCTAssertEqual(q.upNext.map(\.songID), ["b"])
        var other = PlayQueue()
        other.playNext(["x", "y"])
        XCTAssertEqual(other.current?.songID, "x")
    }

    func testOneSong() {
        var rng = SeededRNG(state: 2)
        var q = PlayQueue()
        q.play(["a"])
        let before = q
        q.replaceUpNext(q.upNext.shuffled(using: &rng))
        q.moveUpNext(from: IndexSet(integer: 0), to: 5)
        q.remove(Set(q.items.map(\.id)))
        q.clearUpNext()
        XCTAssertEqual(q, before)
        XCTAssertNil(q.goBack())
        XCTAssertNil(q.advance(automatic: true))
        XCTAssertEqual(q.current?.songID, "a", "Reaching the end leaves the last song in place")
        q.repeatMode = .all
        XCTAssertEqual(q.advance(automatic: true)?.songID, "a")
        XCTAssertEqual(q.advance(automatic: false)?.songID, "a")
        q.repeatMode = .one
        XCTAssertEqual(q.advance(automatic: true)?.songID, "a")
        XCTAssertNil(q.advance(automatic: false))
    }

    func testEditingAtTheEnds() {
        var q = PlayQueue()
        q.play(["a", "b", "c"], startingAt: 99)
        XCTAssertEqual(q.current?.songID, "c", "A start past the end uses the last song")
        q.playNext(["d", "e"])
        XCTAssertEqual(q.upNext.map(\.songID), ["d", "e"])
        q.moveUpNext(from: IndexSet([0, 1]), to: 2)
        XCTAssertEqual(q.upNext.map(\.songID), ["d", "e"])
        q.moveUpNext(from: IndexSet(integer: 0), to: 2)
        XCTAssertEqual(q.upNext.map(\.songID), ["e", "d"])
        q.remove([q.items[0].id])
        XCTAssertEqual(q.current?.songID, "c", "Removing an earlier song must not change the current one")
        XCTAssertEqual(q.goBack()?.songID, "b")
        q.remove([q.items[3].id])
        XCTAssertEqual(q.items.map(\.songID), ["b", "c", "e"])
        q.play(["a", "b"], startingAt: -4)
        XCTAssertEqual(q.current?.songID, "a")
    }

    func testShuffleOnlyTouchesWhatIsNext() {
        var rng = SeededRNG(state: 3)
        var q = PlayQueue()
        let ids = (0..<50).map { "s\($0)" }
        q.play(ids, startingAt: 10)
        q.replaceUpNext(q.upNext.shuffled(using: &rng))
        XCTAssertEqual(q.items.prefix(11).map(\.songID), Array(ids.prefix(11)))
        XCTAssertNotEqual(q.items.map(\.songID), ids)
        XCTAssertEqual(Set(q.items.map(\.songID)), Set(ids))
        XCTAssertEqual(q.items.count, 50)
    }

    func testSameSongTwiceKeepsItsPlace() {
        var q = PlayQueue()
        q.play(["a", "b", "a", "b"])
        XCTAssertEqual(q.jump(to: q.items[2].id)?.songID, "a")
        XCTAssertEqual(q.upNext.map(\.songID), ["b"])
        q.drop(songID: "a")
        XCTAssertEqual(q.items.count, 4, "The current song and earlier ones stay")
        q.drop(songID: "b")
        XCTAssertEqual(q.items.map(\.songID), ["a", "b", "a"])
    }

    // MARK: Shuffle

    private func names(_ items: [QueueItem]) -> [String] { items.map(\.songID) }

    func testShuffleCanBeTurnedOnAndOff() {
        var q = PlayQueue()
        q.play(["a", "b", "c", "d", "e"], startingAt: 1)
        let before = q
        q.shuffle { $0.reversed() }
        XCTAssertTrue(q.isShuffled)
        XCTAssertEqual(names(q.items), ["a", "b", "e", "d", "c"])
        XCTAssertEqual(q.current?.songID, "b")
        q.unshuffle()
        XCTAssertEqual(q, before)
        q.unshuffle()
        XCTAssertEqual(q, before, "Off twice changes nothing")
    }

    func testUnshufflingLeavesOutWhatPlayedOrWasRemoved() {
        var q = PlayQueue()
        q.play(["a", "b", "c", "d", "e", "f"])
        q.shuffle { $0.reversed() }
        q.advance(automatic: true)
        q.advance(automatic: true)
        q.drop(songID: "c")
        XCTAssertEqual(names(q.items), ["a", "f", "e", "d", "b"])
        q.unshuffle()
        XCTAssertEqual(names(q.items), ["a", "f", "e", "b", "d"])
        XCTAssertEqual(q.current?.songID, "e")
    }

    func testUnshufflingKeepsAddedSongs() {
        var q = PlayQueue()
        q.play(["a", "b", "c", "d"])
        q.append([QueueItem(songID: "pick", djSection: DJMix.mark)])
        q.shuffle { $0.reversed() }
        XCTAssertEqual(names(q.upNext), ["d", "c", "b", "pick"], "Auto DJ's songs stay last")
        q.playNext(["soon", "sooner"])
        q.enqueue([QueueItem(songID: "later")])
        q.append([QueueItem(songID: "pick 2", djSection: DJMix.mark)])
        q.unshuffle()
        XCTAssertEqual(names(q.upNext), ["soon", "sooner", "b", "c", "d", "later", "pick", "pick 2"])
    }

    func testShuffledListRemembersItsOrder() {
        var q = PlayQueue()
        q.play(["a", "b", "c", "d"], shuffledBy: { $0.reversed() })
        XCTAssertEqual(names(q.items), ["d", "c", "b", "a"])
        XCTAssertEqual(q.current?.songID, "d")
        q.unshuffle()
        XCTAssertEqual(names(q.items), ["d", "a", "b", "c"])
        q.shuffle { $0.reversed() }
        q.play(["x", "y"])
        XCTAssertFalse(q.isShuffled, "A new list starts in order")
        q.play([], shuffledBy: { $0.reversed() })
        XCTAssertNil(q.current)
    }

    func testShuffleIsSavedAndOldQueuesStillOpen() throws {
        var q = PlayQueue()
        q.play(["a", "b", "c"])
        q.shuffle { $0.reversed() }
        var again = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(q))
        XCTAssertEqual(again, q)
        again.unshuffle()
        XCTAssertEqual(names(again.items), ["a", "b", "c"])
        let old = #"{"items":[{"id":"\#(UUID().uuidString)","songID":"a"},{"id":"\#(UUID().uuidString)","songID":"b"}],"index":1,"repeatMode":"all"}"#
        let opened = try JSONDecoder().decode(PlayQueue.self, from: Data(old.utf8))
        XCTAssertFalse(opened.isShuffled)
        XCTAssertEqual(opened.current?.songID, "b")
        XCTAssertEqual(opened.repeatMode, .all)
    }
}

final class HomeTests: XCTestCase {
    func testHomeFitsThePerson() {
        XCTAssertEqual(HomePerson().blocks, [.welcome, .topSongs, .popularPlaylists, .topAlbums, .vibe])
        let started = HomePerson(hasMusic: true, hasPicks: true, hasHistory: true, plays: 3)
        XCTAssertEqual(started.blocks, [.quickPicks, .recent, .topSongs, .popularPlaylists, .vibe])
        var regular = HomePerson(hasMusic: true, hasPicks: true, hasHistory: true, hasMixes: true, hasReleases: true, plays: 500)
        XCTAssertEqual(regular.blocks, [.quickPicks, .recent, .madeForYou, .releases, .vibe])
        regular.hasReleases = false
        XCTAssertEqual(regular.blocks, [.quickPicks, .recent, .madeForYou, .vibe], "No charts for someone with their own music")
    }

    func testQuickPicksArePinnedThenMostPlayed() {
        var songs = ["a": Song(id: "a", title: "A", artist: ""), "b": Song(id: "b", title: "B", artist: "")]
        songs["b"]?.playCount = 9
        var pinned = Playlist(name: "Pinned", songIDs: ["a"])
        pinned.isPinned = true
        let lists = [Playlist(name: "Empty"), Playlist(name: "Quiet", songIDs: ["a"]), Playlist(name: "Also Quiet", songIDs: ["a"]),
                     Playlist(name: "Loud", songIDs: ["a", "b"]), pinned]
        XCTAssertEqual(HomePerson.picks(from: lists, songs: songs, limit: 6).map(\.name), ["Pinned", "Loud", "Quiet", "Also Quiet"])
        XCTAssertEqual(HomePerson.picks(from: lists, songs: songs, limit: 2).map(\.name), ["Pinned", "Loud"])
    }

    func testGreeting() {
        XCTAssertEqual([0, 5, 11, 12, 17, 18, 23].map { HomePerson.greeting(hour: $0) },
                       ["Good evening", "Good morning", "Good morning", "Good afternoon", "Good afternoon", "Good evening", "Good evening"])
    }
}

final class MainColorTests: XCTestCase {
    func testOrangeStaysAsItWas() {
        XCTAssertEqual(MainColor.orange.light, 0xB34700)
        XCTAssertEqual(MainColor.orange.dark, 0xFF9A1F)
        XCTAssertEqual(MainColor.presets.map(\.name), ["Orange", "Red", "Pink", "Purple", "Blue", "Green"])
    }

    func testContrast() {
        XCTAssertEqual(MainColor.contrast(0x000000, 0xFFFFFF), 21, accuracy: 0.01)
        XCTAssertEqual(MainColor.contrast(0x123456, 0x123456), 1, accuracy: 0.0001)
    }

    func testEveryColorCanBeRead() {
        var all = MainColor.presets
        let steps: [UInt32] = [0, 51, 102, 153, 204, 255]
        for r in steps { for g in steps { for b in steps { all.append(MainColor(custom: (r << 16) | (g << 8) | b)) } } }
        for color in all {
            XCTAssertGreaterThanOrEqual(MainColor.contrast(color.light, 0xFFFFFF), 4.5, color.id)
            XCTAssertGreaterThanOrEqual(MainColor.contrast(color.dark, 0x000000), 7, color.id)
        }
        XCTAssertEqual(MainColor.forLightMode(0x000080), 0x000080, "Dark enough already")
        XCTAssertEqual(MainColor.forDarkMode(0xFFFF00), 0xFFFF00, "Bright enough already")
    }

    func testSavedColors() {
        for color in MainColor.presets { XCTAssertEqual(MainColor.saved(color.id), color) }
        let own = MainColor(custom: 0x0A1B2C)
        XCTAssertEqual(own.id, "0A1B2C")
        XCTAssertTrue(own.isCustom)
        XCTAssertEqual(MainColor.saved(own.id), own)
        let useless: [String?] = [nil, "", "mauve", "12345", "1234567", "+12345", "GGGGGG"]
        for bad in useless { XCTAssertEqual(MainColor.saved(bad), .orange) }
    }

    func testChoiceIsKept() throws {
        let name = "theme-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let theme = Theme(defaults: defaults)
        XCTAssertEqual(theme.main, .orange)
        theme.choose(MainColor(custom: 0x3366CC))
        XCTAssertEqual(Theme(defaults: defaults).main.base, 0x3366CC)
        defaults.set("nonsense", forKey: Theme.key)
        XCTAssertEqual(Theme(defaults: defaults).main, .orange)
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

    /// The songs planned for each section.
    private func planned(_ sections: [DJSection], _ songs: [Song], avoiding: Set<String> = [], taste: Taste = Taste(), seed: UInt64) -> [[Song]] {
        var rng = SeededRNG(state: seed)
        let byID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let blocks = DJPlanner.plan(sections: sections, songs: songs, avoiding: avoiding, taste: taste, using: &rng)
        return blocks.map { block in block.items.compactMap { byID[$0.songID] } }
    }

    func testNoArtistTwiceInARowAcrossTheSet() {
        let songs = (0..<12).map { song($0, artist: $0 % 3 == 0 ? "X" : $0 % 3 == 1 ? "Y feat. X" : "Z, Y") }
        for seed in 1...30 {
            let artists = planned([DJSection(name: "1", minutes: 20), DJSection(name: "2", minutes: 20)], songs, seed: UInt64(seed)).flatMap { $0 }.map(\.artist)
            XCTAssertEqual(artists.count, 12)
            for (a, b) in zip(artists, artists.dropFirst()) { XCTAssertNotEqual(a, b) }
        }
    }

    func testFollowsTheFamiliarShare() {
        let songs = (0..<60).map { song($0, plays: $0 < 30 ? 3 : 0) }
        for (share, seed) in zip([0.25, 0.5, 0.75], 1...3) {
            let picked = planned([DJSection(name: "S", minutes: 40, familiarity: share)], songs, seed: UInt64(seed))[0]
            let familiar = picked.filter { DJPlanner.isFamiliar($0) }.count
            XCTAssertEqual(Double(familiar), Double(picked.count) * share, accuracy: 1)
        }
    }

    func testCalmSectionStaysCalmWhateverTheTaste() {
        var taste = Taste()
        var songs: [Song] = []
        for i in 0..<30 {
            var s = song(i, artist: i < 15 ? "Calm \(i)" : "Loud \(i)", energy: i < 15 ? 1 : 5, plays: 5, genre: i < 15 ? "ambient" : "metal")
            if i >= 15 { s.liked = true; s.taste = 3; for _ in 0..<5 { taste.learn(s, more: true) } }
            songs.append(s)
        }
        let picked = planned([DJSection(name: "Cooldown", minutes: 20, energy: 1)], songs, taste: taste, seed: 7)[0]
        XCTAssertEqual(picked.map(\.energy), Array(repeating: 1, count: 6))
    }

    func testSmallLibraryIsSharedBetweenSections() {
        var rng = SeededRNG(state: 8)
        let songs = (0..<10).map { song($0) }
        let plan = DJPlanner.plan(sections: DJSection.starters, songs: songs, using: &rng)
        XCTAssertTrue(plan.allSatisfy { !$0.items.isEmpty && $0.isShort })
        XCTAssertEqual(Set(plan.flatMap(\.items).map(\.songID)).count, 10, "Every song is used once")
        XCTAssertEqual(plan.flatMap(\.items).count, 10)

        XCTAssertEqual(DJPlanner.plan(sections: DJSection.starters, songs: [song(1)], using: &rng).flatMap(\.items).count, 1)
        let none = DJPlanner.plan(sections: DJSection.starters, songs: [], using: &rng)
        XCTAssertEqual(none.count, 5)
        XCTAssertTrue(none.allSatisfy { $0.items.isEmpty && $0.isShort })
        XCTAssertTrue(DJPlanner.plan(sections: [], songs: songs, using: &rng).isEmpty)
    }

    func testMissingDetailsStillMakeASet() {
        // No genre, energy or length is known for anything yet.
        let songs = (0..<30).map { Song(id: "id\($0)", title: "T\($0)", artist: "") }
        XCTAssertEqual(planned([DJSection(name: "House", minutes: 21, genre: "house")], songs, seed: 9)[0].count, 6)
        // Once some genres are known, the section's genre counts again.
        let mixed = songs + [song(50, genre: "Deep House")]
        XCTAssertEqual(planned([DJSection(name: "House", minutes: 21, genre: "house")], mixed, seed: 9)[0].map(\.id), ["id50"])
    }

    func testTwoUploadsOfOneSongCountOnce() {
        var songs = (0..<4).map { song($0) }
        songs += [Song(id: "video", title: "Blue (Official Video)", artist: "Band", duration: 200), Song(id: "audio", title: "Blue", artist: "band", duration: 201)]
        let ids = planned([DJSection(name: "S", minutes: 60)], songs, seed: 10)[0].map(\.id)
        XCTAssertEqual(ids.count, 5)
        XCTAssertFalse(ids.contains("video") && ids.contains("audio"))
        let without = planned([DJSection(name: "S", minutes: 60)], songs, avoiding: ["video"], seed: 10)[0].map(\.id)
        XCTAssertFalse(without.contains("audio"), "The other upload of a queued song is left out too")
    }

    func testLongMixDoesNotSwallowAShortSection() {
        var mix = song(99)
        mix.duration = 3600
        mix.liked = true
        var stream = song(98)
        stream.duration = 0
        let picked = planned([DJSection(name: "S", minutes: 15)], (0..<20).map { song($0) } + [mix], seed: 11)[0]
        XCTAssertFalse(picked.contains { $0.id == "id99" })
        XCTAssertEqual(stream.plannedDuration, 210, "A live stream has no length, so it must not count as 0 seconds")
    }

    func testSkipsAreWeighedAgainstPlays() {
        var favourite = song(1, plays: 40), disliked = song(2, plays: 2)
        favourite.skipCount = 3
        disliked.skipCount = 6
        for seed in 1...20 {
            let first = planned([DJSection(name: "S", minutes: 3, familiarity: 1)], [favourite, disliked], seed: UInt64(seed))[0]
            XCTAssertEqual(first.map(\.id), ["id1"])
        }
    }

    func testRecentlyPlayedSongsWait() {
        var songs = (0..<20).map { song($0) }
        for i in 0..<10 { songs[i].lastPlayed = Date().addingTimeInterval(-600) }
        let picked = planned([DJSection(name: "S", minutes: 30)], songs, seed: 12)[0]
        XCTAssertTrue(picked.allSatisfy { $0.lastPlayed == nil })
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
        XCTAssertEqual(ImportLink.parse("https://www.deezer.com/en/playlist/908622995"), .page(.deezer(.playlist, "908622995")))
        XCTAssertEqual(ImportLink.parse("https://feelthemusi.com/playlist/nck0f"), .page(.musi("nck0f")))
        XCTAssertEqual(ImportLink.parse("https://www.deezer.com/artist/27"), .page(.deezer(.artist, "27")))
        XCTAssertEqual(ImportLink.parse("https://tidal.com/browse/album/123"), .page(.tidal(.album, "123")))
        XCTAssertEqual(ImportLink.parse("https://music.apple.com/us/playlist/x/pl.abc"), URL(string: "https://music.apple.com/us/playlist/x/pl.abc").map { .page(.appleMusic($0)) })
        XCTAssertEqual(ImportLink.parse("https://soundcloud.com/artist/sets/mix?si=1"), URL(string: "https://soundcloud.com/artist/sets/mix").map { .page(.soundCloud($0)) })
        XCTAssertEqual(ImportLink.parse("https://music.amazon.com/playlists/B0"), .unsupported(.amazonMusic))
        XCTAssertEqual(ImportLink.parse("https://open.spotify.com/show/abc"), .unsupported(.notAPlaylist))
        XCTAssertEqual(ImportLink.parse("https://open.spotify.com/collection/tracks"), URL(string: "https://open.spotify.com/collection/tracks").map { .account(.spotify, $0) })
        XCTAssertEqual(ImportLink.parse("https://music.apple.com/us/library/playlist/p.abc"), URL(string: "https://music.apple.com/us/library/playlist/p.abc").map { .account(.appleMusic, $0) })
        XCTAssertEqual(ImportLink.parse("https://open.spotify.com/track/abc"), .page(.spotify(.track, "abc")))
        XCTAssertEqual(ImportLink.parse("My list (https://www.youtube.com/playlist?list=PLabc)."), .youtubePlaylist("PLabc"))
        if case .shortLink = ImportLink.parse("https://spotify.link/abc") {} else { XCTFail() }
    }

    func testVideoOpenedOnYouTubesPage() throws {
        func video(_ s: String) throws -> String? { ImportLink.openedVideo(try XCTUnwrap(URL(string: s))) }
        XCTAssertEqual(try video("https://m.youtube.com/watch?v=J2X5mJ3HDYE&list=RDJ2X5mJ3HDYE&start_radio=1"), "J2X5mJ3HDYE")
        XCTAssertEqual(try video("https://www.youtube.com/shorts/J2X5mJ3HDYE"), "J2X5mJ3HDYE")
        XCTAssertEqual(try video("https://youtu.be/J2X5mJ3HDYE?si=x"), "J2X5mJ3HDYE")
        XCTAssertNil(try video("https://m.youtube.com/results?search_query=watch"))
        XCTAssertNil(try video("https://m.youtube.com/@NoCopyrightSounds"))
        XCTAssertNil(try video("https://example.com/watch?v=J2X5mJ3HDYE"))
        XCTAssertNil(try video("https://m.youtube.com/watch?v=bad')"))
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

    func testWords() {
        let text = "Don't Stop-Me_Now (99) [HD]"
        XCTAssertEqual(Matcher.words(text), ["dont", "stop", "me", "now", "99", "hd"])
        XCTAssertEqual(Matcher.words(text + " É"), ["dont", "stop", "me", "now", "99", "hd", "e"], "Accented text is split the same way")
        XCTAssertEqual(Matcher.words("Don’t"), ["dont"])
        XCTAssertFalse(Matcher.words("夜に駆ける").isEmpty)
        XCTAssertEqual(Matcher.words("?!"), [])
    }

    func testKnownSongs() {
        var songs = [
            Song(id: "live", title: "Blinding Lights (Live)", artist: "The Weeknd", duration: 200),
            Song(id: "first", title: "Blinding Lights", artist: "The Weeknd", duration: 200),
            Song(id: "second", title: "Blinding Lights", artist: "The Weeknd", duration: 200),
            Song(id: "other", title: "Starboy", artist: "The Weeknd", duration: 200),
        ]
        XCTAssertEqual(Matcher.known(track, in: songs)?.id, "first", "The earlier of two equal songs")
        songs[1].unplayable = true
        XCTAssertEqual(Matcher.known(track, in: songs)?.id, "second", "A changed library is read again")
        songs[2].title = "Something Else"
        XCTAssertNil(Matcher.known(track, in: songs))
        XCTAssertNil(Matcher.known(track, in: []))
        XCTAssertNil(Matcher.known(ImportedTrack(title: "?", artist: "The Weeknd"), in: songs))
    }

    /// The quick lookup must choose exactly what comparing every song would.
    func testKnownSongsAgreeWithScoringAll() {
        var rng = SeededRNG(state: 6)
        let words = ["love", "night", "blue", "fire", "the", "you", "remix", "live", "café"]
        func title() -> String { (0..<Int.random(in: 1...4, using: &rng)).map { _ in words.randomElement(using: &rng)! }.joined(separator: " ") }
        var songs: [Song] = []
        for i in 0..<300 { songs.append(Song(id: "\(i)", title: title(), artist: ["Ann", "Bob"][i % 2], duration: Double(180 + i % 5 * 10))) }
        for i in 0..<200 {
            let track = ImportedTrack(title: title(), artist: i % 3 == 0 ? "" : "Ann", duration: 190)
            var best: Song?
            var bestScore = 0.0
            for s in songs {
                let score = Matcher.score(track, VideoCandidate(id: s.id, title: s.title, channel: s.artist, duration: s.duration))
                let extra = Set(Matcher.words(s.title)).subtracting(Matcher.words(track.title)).subtracting(Matcher.noise)
                if score >= 0.85, extra.isEmpty, score > bestScore { best = s; bestScore = score }
            }
            XCTAssertEqual(Matcher.known(track, in: songs)?.id, best?.id, track.title)
        }
    }
}

final class SavedDataTests: XCTestCase {
    private func fullSong() -> Song {
        var s = Song(id: "a", title: "One", artist: "Band", duration: 200, genre: "house", energy: 4)
        s.liked = true
        s.playCount = 3
        s.skipCount = 1
        s.lastPlayed = Date(timeIntervalSinceReferenceDate: 1000)
        s.unplayable = true
        s.taste = 2
        s.lyricsOffset = 1.5
        s.video = "v"
        s.art = URL(string: "https://example.com/cover.jpg")
        s.soundCloud = SoundCloud.id(7)
        return s
    }

    private func roundTrip<T: Codable>(_ value: T) throws -> T { try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }

    /// Fails when a stored property is missing from `CodingKeys`, which would quietly stop saving it.
    private func assertSavesEverything<T: Encodable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any]
        let saved = Set((json ?? [:]).keys), stored = Set(Mirror(reflecting: value).children.compactMap { $0.label })
        XCTAssertEqual(saved, stored, "\(T.self)", file: file, line: line)
    }

    func testEveryFieldIsSavedAndRead() throws {
        let song = fullSong()
        var list = Playlist(name: "Mix", songIDs: ["a", "b"], source: "Spotify", sourceURL: URL(string: "https://example.com"))
        list.isPinned = true
        list.folder = "Gym"
        list.note = "Loud"
        list.cover = "cover.jpg"
        let section = DJSection(name: "S", isOn: false, minutes: 35, energy: 5, genre: "house", familiarity: 0.25)
        let smart = SmartPlaylist(name: "P", order: .neverPlayed, genre: "pop", minEnergy: 2, maxEnergy: 4, likedOnly: true, limit: 7)
        let taste = Taste(artists: ["band": 0.5], genres: ["house": -0.5])
        var queue = PlayQueue()
        queue.play(["a", "b", "c"], startingAt: 1)
        queue.append([QueueItem(songID: "d", djSection: section.id)])
        queue.repeatMode = .all
        queue.shuffle { $0 }   // what it remembers is saved too
        XCTAssertEqual(try roundTrip(song), song)
        XCTAssertEqual(try roundTrip(list), list)
        XCTAssertEqual(try roundTrip(section), section)
        XCTAssertEqual(try roundTrip(smart), smart)
        XCTAssertEqual(try roundTrip(taste), taste)
        XCTAssertEqual(try roundTrip(queue), queue)
        try assertSavesEverything(song)
        try assertSavesEverything(list)
        try assertSavesEverything(section)
        try assertSavesEverything(smart)
        try assertSavesEverything(taste)
        try assertSavesEverything(queue)
        let mix = DJMix(name: "M", source: .new, staysClose: true, energy: 4, genre: "rap", blend: 12, leavesEarly: false, intro: 5)
        XCTAssertEqual(try roundTrip(mix), mix)
        try assertSavesEverything(mix)
        let comment = SongComment(at: 12.5, text: "Hi", date: Date(timeIntervalSinceReferenceDate: 1000), author: .init(id: "p", name: "ann"), parent: UUID(), likes: 2, isLiked: true, isShared: true)
        XCTAssertEqual(try roundTrip(comment), comment)
        try assertSavesEverything(comment)
        let task = CommentTask(kind: .edit, song: "a", comment: comment.id, text: "Ho")
        XCTAssertEqual(try roundTrip(task), task)
        try assertSavesEverything(task)
        try assertSavesEverything(Snapshot())
    }

    private func read(_ json: String) throws -> Snapshot { try JSONDecoder().decode(Snapshot.self, from: Data(json.utf8)) }

    func testOldFileWithFewFields() throws {
        let s = try read(#"{"songs":{"a":{"id":"a","title":"One"}},"library":["a","a"],"playlists":[{"name":"Mix","songIDs":["a"]}]}"#)
        XCTAssertEqual(s.songs["a"]?.title, "One")
        XCTAssertEqual(s.songs["a"]?.artist, "")
        XCTAssertEqual(s.songs["a"]?.liked, false)
        XCTAssertEqual(s.library, ["a"], "A song is in the library once")
        XCTAssertEqual(s.playlists.map(\.songIDs), [["a"]])
        XCTAssertEqual(s.sections.count, DJSection.starters.count)
        XCTAssertNil(s.queue.current)
    }

    func testDamagedPartsAreLeftOut() throws {
        let s = try read(#"""
        {"version":"x","songs":{"a":{"id":"a","title":"One","energy":"loud","taste":99,"playCount":-4},"b":{"title":"No id"},"c":7},"library":["a",5,"b"],
         "playlists":[{"name":"Mix","songIDs":["a",null,"b"]},"nonsense"],"smart":[{"name":"P","order":"someday","limit":-1}],"sections":[],
         "queue":{"items":[{"id":"00000000-0000-0000-0000-000000000001","songID":"a"},{"songID":3}],"index":9,"repeatMode":"backwards"},
         "taste":{"artists":{"band":0.5,"x":"y"}},"plays":{},"history":["a"]}
        """#)
        XCTAssertEqual(Array(s.songs.keys), ["a"])
        XCTAssertNil(s.songs["a"]?.energy)
        XCTAssertEqual(s.songs["a"]?.taste, 3)
        XCTAssertEqual(s.songs["a"]?.playCount, 0)
        XCTAssertEqual(s.library, ["a", "b"])
        XCTAssertEqual(s.playlists.map(\.songIDs), [["a", "b"]])
        XCTAssertEqual(s.smart.map(\.order), [.recentlyAdded])
        XCTAssertEqual(s.smart.first?.songs(from: Array(s.songs.values)).count, 1)
        XCTAssertTrue(s.sections.isEmpty, "Removing every section is a choice, not damage")
        XCTAssertEqual(s.queue.current?.songID, "a")
        XCTAssertEqual(s.queue.repeatMode, .off)
        XCTAssertEqual(s.taste.artists, ["band": 0.5])
        XCTAssertTrue(s.plays.isEmpty)
        XCTAssertEqual(s.history, ["a"])
    }

    func testOtherFilesAreRefused() {
        for text in ["{}", "[]", "7", #"{"name":"something else"}"#, "not json"] { XCTAssertThrowsError(try read(text), text) }
    }

    @MainActor
    private func makeFile(_ text: String) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "core-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "library.json")
        try Data(text.utf8).write(to: file)
        return file
    }

    @MainActor
    private func copies(of file: URL, _ kind: String) throws -> [URL] {
        let all = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        return all.filter { $0.lastPathComponent.hasPrefix("library-\(kind)-") }
    }

    @MainActor
    func testACopyIsKeptBeforeSavingOverAnImperfectFile() throws {
        let damaged = #"{"songs":{"a":{"id":"a","title":"One"},"b":7},"library":["a","b"]}"#
        let file = try makeFile(damaged)
        let library = Library(file: file)
        XCTAssertFalse(library.loadProblem)
        XCTAssertTrue(library.loadDamage)
        XCTAssertEqual(library.librarySongs.map(\.id), ["a"])
        library.saveNow()
        let kept = try copies(of: file, "damaged")
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try String(contentsOf: kept[0], encoding: .utf8), damaged)
        XCTAssertFalse(Library(file: file).loadDamage, "The saved file is whole again")

        let newer = try makeFile(#"{"version":9,"songs":{"a":{"id":"a","title":"One","mood":"happy"}},"library":["a"],"stations":[1]}"#)
        let opened = Library(file: newer)
        XCTAssertFalse(opened.loadProblem || opened.loadDamage)
        XCTAssertEqual(opened.librarySongs.map(\.title), ["One"])
        XCTAssertEqual(try copies(of: newer, "newer").count, 1)
    }

    @MainActor
    func testRestoreRefusesFilesThatWouldEmptyTheLibrary() throws {
        let library = Library(file: try makeFile(#"{"songs":{"a":{"id":"a","title":"One"}},"library":["a"]}"#))
        for text in ["{}", #"{"songs":"other"}"#] {
            let other = try makeFile(text)
            XCTAssertThrowsError(try library.restore(from: other))
        }
        XCTAssertEqual(library.librarySongs.map(\.id), ["a"])
    }

    @MainActor
    func testLibraryListsFollowChanges() throws {
        let library = Library(file: try makeFile(#"{"songs":{"a":{"id":"a","title":"One"}},"library":["a"]}"#))
        library.keep([Song(id: "b", title: "Two", artist: "")])
        XCTAssertEqual(library.librarySongs.map(\.id), ["a"])
        XCTAssertFalse(library.isSaved("b"))
        library.save(["b", "b", "a"])
        XCTAssertEqual(library.librarySongs.map(\.id), ["b", "a"])
        XCTAssertTrue(library.isSaved("b"))
        library.edit("b") { $0.title = "New" }
        XCTAssertEqual(library.librarySongs.first?.title, "New")
        library.unsave(["b"])
        XCTAssertEqual(library.librarySongs.map(\.id), ["a"])
        XCTAssertFalse(library.isSaved("b"))
    }
}

/// Generous limits, because the build machine is slow. Work that grows with the square of the library still misses them by far.
final class LargeLibraryTests: XCTestCase {
    private func library() -> [Song] {
        let words = ["love", "night", "blue", "fire", "you", "dance", "river", "gold", "rain", "home"]
        let genres = ["house", "pop", "jazz", "metal", "rap"]
        return (0..<10_000).map { i -> Song in
            let title = "\(words[i % 10]) \(words[i / 10 % 10]) \(words[i / 100 % 10]) number\(i)"
            var s = Song(id: "id\(i)", title: title, artist: "Artist \(i % 900)", duration: Double(150 + i % 120), genre: genres[i % 5], energy: i % 5 + 1)
            s.playCount = i % 4
            return s
        }
    }

    private func seconds(_ work: () throws -> Void) rethrows -> Double {
        let start = Date()
        try work()
        return Date().timeIntervalSince(start)
    }

    func testPlanning() {
        var rng = SeededRNG(state: 1)
        let songs = library(), sections = DJSection.starters
        var plan: [PlannedBlock] = []
        XCTAssertLessThan(seconds { plan = DJPlanner.plan(sections: sections, songs: songs, avoiding: ["id1", "id2"], using: &rng) }, 15)
        let ids = plan.flatMap(\.items).map(\.songID)
        XCTAssertGreaterThan(ids.count, 20)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertFalse(plan.contains { $0.isShort })
    }

    func testMatchingAnImport() {
        let songs = library()
        var found = 0
        let time = seconds {
            for i in 0..<500 {
                let s = songs[i * 20]
                if Matcher.known(ImportedTrack(title: s.title, artist: s.artist, duration: s.duration), in: songs)?.id == s.id { found += 1 }
            }
        }
        XCTAssertEqual(found, 500)
        XCTAssertLessThan(time, 30)
    }

    func testSavingAndOpening() throws {
        var data = Snapshot()
        let songs = library()
        for s in songs { data.songs[s.id] = s }
        data.library = songs.map(\.id)
        data.playlists = (0..<100).map { n in Playlist(name: "List \(n)", songIDs: (0..<200).map { "id\(n * 50 + $0)" }) }
        data.plays = (0..<20_000).map { PlayEvent(songID: "id\($0 % 10_000)", date: Date(), seconds: 200) }
        var opened = Snapshot()
        let time = try seconds { opened = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(data)) }
        XCTAssertEqual(opened.songs.count, 10_000)
        XCTAssertEqual(opened.playlists.count, 100)
        XCTAssertEqual(opened.plays.count, 20_000)
        XCTAssertLessThan(time, 30)
    }
}
