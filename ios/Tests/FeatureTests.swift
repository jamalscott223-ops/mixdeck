import XCTest
@testable import Mixdeck

/// Answers requests from a closure and remembers what was asked.
final class FakeWeb {
    private(set) var urls: [URL] = []
    private let lock = NSLock()   // some callers ask for several things at once
    var reply: (URL) -> (Int, String)
    init(_ reply: @escaping (URL) -> (Int, String)) { self.reply = reply }
    var send: HTTPSend {
        { [self] request in
            let url = request.url!
            lock.withLock { urls.append(url) }
            let (status, body) = reply(url)
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
    func count(_ part: String) -> Int { urls.filter { $0.absoluteString.contains(part) }.count }
}

private func song(_ id: String, _ artist: String = "Artist", genre: String? = nil, energy: Int? = nil, plays: Int = 0) -> Song {
    var s = Song(id: id, title: "Title \(id)", artist: artist, duration: 200, genre: genre, energy: energy)
    s.playCount = plays
    return s
}

final class InsightTests: XCTestCase {
    func testTasteLearnsAndStaysInRange() {
        var t = Taste()
        let liked = song("a", "Good", genre: "House"), other = song("b", "Bad", genre: "Metal")
        XCTAssertTrue(t.isEmpty)
        for _ in 0..<10 { t.learn(liked, more: true); t.learn(other, more: false) }
        XCTAssertEqual(t.artists["good"], 1)
        XCTAssertEqual(t.artists["bad"], -1)
        XCTAssertEqual(t.genres["house"], 1)
        XCTAssertGreaterThan(t.score(liked), 0)
        XCTAssertLessThan(t.score(other), 0)
        XCTAssertEqual(t.score(song("c", "Unknown")), 0)
    }

    func testListeningTeachesLessThanBeingTold() {
        var t = Taste()
        let band = song("a", "Band, Guest"), other = song("b", "Other")
        for _ in 0..<30 { t.learn(band, by: Taste.finished); t.learn(other, by: Taste.skipped) }
        XCTAssertEqual(t.artists["band"] ?? 0, 0.6, accuracy: 0.001, "The main artist is what counts")
        XCTAssertEqual(t.artists["other"] ?? 0, -0.6, accuracy: 0.001)
        for _ in 0..<3 { t.learn(band, more: true) }
        t.learn(band, by: Taste.finished)
        XCTAssertEqual(t.artists["band"], 1, "Listening never takes back what the user said")
        XCTAssertGreaterThan(t.score(song("c", "Band feat. Someone")), 0)
    }

    func testNewSongsFollowTasteAndTakeTurns() {
        var rng = SeededRNG(state: 3)
        var taste = Taste()
        for _ in 0..<3 { taste.learn(song("x", "Best"), more: true) }
        let found = [song("1", "Plain"), song("2", "Other"), song("3", "Best"), song("4", "Best")]
        let order = DJMix.ranked(found, taste: taste, using: &rng).map(\.artist)
        XCTAssertEqual(order.first, "Best")
        XCTAssertEqual(order.last, "Best", "Everyone gets a turn before an artist plays again")
    }

    func testPlannerFollowsTaste() {
        var rng = SeededRNG(state: 5)
        var taste = Taste()
        for _ in 0..<3 { taste.learn(song("x", "Best"), more: true); taste.learn(song("y", "Worst"), more: false) }
        let songs = ["Best", "Worst", "Plain"].enumerated().map { song("\($0.offset)", $0.element, energy: 3) }
        let block = DJPlanner.plan(sections: [DJSection(name: "S", minutes: 3)], songs: songs, taste: taste, using: &rng)[0]
        XCTAssertEqual(block.items.map(\.songID), ["0"])
    }

    func testSmartPlaylists() {
        let now = Date()
        func made(_ id: String, plays: Int, playedDaysAgo: Double?, addedDaysAgo: Double, energy: Int? = nil) -> Song {
            var s = song(id, genre: "Deep House", energy: energy, plays: plays)
            s.lastPlayed = playedDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) }
            s.addedAt = now.addingTimeInterval(-addedDaysAgo * 86_400)
            return s
        }
        var gone = made("gone", plays: 99, playedDaysAgo: 40, addedDaysAgo: 0)
        gone.unplayable = true
        let all = [made("a", plays: 5, playedDaysAgo: 1, addedDaysAgo: 3, energy: 5), made("b", plays: 9, playedDaysAgo: 30, addedDaysAgo: 2, energy: 2),
                   made("c", plays: 0, playedDaysAgo: nil, addedDaysAgo: 1), gone]
        func ids(_ p: SmartPlaylist) -> [String] { p.songs(from: all, now: now).map(\.id) }
        XCTAssertEqual(ids(SmartPlaylist(name: "", order: .mostPlayed)), ["b", "a"])
        XCTAssertEqual(ids(SmartPlaylist(name: "", order: .recentlyAdded)), ["c", "b", "a"])
        XCTAssertEqual(ids(SmartPlaylist(name: "", order: .notPlayedLately)), ["b"])
        XCTAssertEqual(ids(SmartPlaylist(name: "", order: .neverPlayed)), ["c"])
        XCTAssertEqual(ids(SmartPlaylist(name: "", order: .recentlyAdded, genre: "house", minEnergy: 4)), ["a"], "Unknown energy must not pass an energy rule")
        XCTAssertEqual(ids(SmartPlaylist(name: "", order: .recentlyAdded, genre: "jazz")), [])
        XCTAssertEqual(ids(SmartPlaylist(name: "", order: .recentlyAdded, limit: 1)), ["c"])
    }

    func testStats() {
        let now = Date()
        let songs = ["a": song("a", "One"), "b": song("b", "Two"), "c": song("c", "one")]
        let events = [PlayEvent(songID: "a", date: now, seconds: 100), PlayEvent(songID: "a", date: now, seconds: 50), PlayEvent(songID: "b", date: now, seconds: 120),
                      PlayEvent(songID: "c", date: now, seconds: 10), PlayEvent(songID: "b", date: now.addingTimeInterval(-30 * 86_400), seconds: 1000)]
        let week = ListeningStats(events: events, songs: songs, since: now.addingTimeInterval(-7 * 86_400))
        XCTAssertEqual(week.seconds, 280)
        XCTAssertEqual(week.plays, 4)
        XCTAssertEqual(week.topSongs.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(week.topSongs[0].plays, 2)
        XCTAssertEqual(week.topArtists.map(\.seconds), [160, 120], "Artist names differing only in case are one artist")
        XCTAssertEqual(ListeningStats(events: events, songs: songs).topSongs[0].id, "b")
    }

    func testLyrics() {
        let lines = Lyrics.parse("[ar:Someone]\n[00:10.50] First\n[00:20.00][01:00.00] Chorus\nno time\n[00:15]\n")
        XCTAssertEqual(lines.map(\.time), [10.5, 15, 20, 60])
        XCTAssertEqual(lines.map(\.text), ["First", "", "Chorus", "Chorus"])
        XCTAssertEqual(Set(lines.map(\.id)).count, 4)
        XCTAssertNil(Lyrics.current(lines, at: 3))
        XCTAssertEqual(Lyrics.current(lines, at: 10.5), 0)
        XCTAssertEqual(Lyrics.current(lines, at: 999), 3)
    }

    func testLyricsPickClosestLength() async throws {
        let web = FakeWeb { _ in (200, #"[{"duration":263,"syncedLyrics":"[00:01.00] video"},{"duration":200,"syncedLyrics":"[00:01.00] album"}]"#) }
        let found = try await LyricsService(send: web.send).lyrics(for: song("a"))
        XCTAssertEqual(found, .synced([LyricLine(id: 0, time: 1, text: "album")]))
        let none = try await LyricsService(send: FakeWeb { _ in (200, "[]") }.send).lyrics(for: song("a"))
        XCTAssertNil(none)
    }

    func testLyricsAreAskedForAgainInShort() async throws {
        let web = FakeWeb { url in
            let text = url.absoluteString.removingPercentEncoding ?? ""
            return (200, text.contains("feat") || text.contains("Jéja") ? "[]" : #"[{"duration":200,"plainLyrics":"Words"}]"#)
        }
        let song = Song(id: "a", title: "On & On (feat. Daniel Levi)", artist: "Cartoon, Jéja", duration: 200)
        let found = try await LyricsService(send: web.send).lyrics(for: song)
        XCTAssertEqual(found, .plain("Words"))
        XCTAssertEqual(web.urls.count, 2)
    }

    func testSyncedLyricsWinOverPlainOnes() async throws {
        let web = FakeWeb { _ in (200, #"[{"duration":200,"plainLyrics":"Plain"},{"duration":290,"syncedLyrics":"[00:01.00] far"},{"duration":240,"syncedLyrics":"[00:01.00] near"}]"#) }
        let found = try await LyricsService(send: web.send).lyrics(for: song("a"))
        XCTAssertEqual(found, .synced([LyricLine(id: 0, time: 1, text: "near")]))
        XCTAssertEqual(web.urls.count, 1, "A good answer ends the search")
    }

    func testLyricsTitlesAreCleaned() {
        let titles = ["Nino Paid - Real Life (Official Video)": "Nino Paid - Real Life", "Real Life [Lyrics]": "Real Life", "Real Life | visualizer": "Real Life",
                      "Real Life prod. by Someone": "Real Life", "Real Life (prod. Someone)": "Real Life", "Real Life Official Music Video": "Real Life",
                      "Real Life - Remastered 2011": "Real Life", "Real Life (Live)": "Real Life (Live)", "Official Video": "Official Video", "Video Games": "Video Games"]
        for (title, short) in titles { XCTAssertEqual(LyricsService.cleaned(title), short) }
    }

    func testLyricsAsksInOrder() {
        func asks(_ title: String, _ artist: String) -> [String] {
            LyricsService.asks(for: Song(id: "a", title: title, artist: artist)).map { "\($0.artist)/\($0.title)" }
        }
        XCTAssertEqual(asks("Nino Paid - Real Life (Official Video)", "NinoPaidVEVO"), ["Nino Paid/Real Life"])
        XCTAssertEqual(asks("Nino Paid - Real Life (Official Video)", "Some Channel"), ["Some Channel/Nino Paid - Real Life", "Nino Paid/Real Life"])
        XCTAssertEqual(asks("Real Life (feat. Guest)", "Nino Paid, Guest"), ["Nino Paid, Guest/Real Life (feat. Guest)", "Nino Paid/Real Life"])
        XCTAssertEqual(asks("Real Life", ""), [])
    }

    func testLyricsFreeSearchTakesOnlyTheSameSong() async throws {
        let wrong = #"{"trackName":"Title a Again","artistName":"Artist","duration":200,"syncedLyrics":"[00:01.00] wrong"}"#
        let other = #"{"trackName":"Title a","artistName":"Nobody","duration":200,"syncedLyrics":"[00:01.00] other"}"#
        let right = #"{"trackName":"Title A (Official Audio)","artistName":"The Artist","duration":230,"plainLyrics":"Right"}"#
        let web = FakeWeb { url in (200, url.absoluteString.contains("?q=") ? "[\(wrong),\(other),\(right)]" : "[]") }
        let found = try await LyricsService(send: web.send).lyrics(for: song("a"))
        XCTAssertEqual(found, .plain("Right"))
        XCTAssertEqual(web.urls.count, 2)
        XCTAssertEqual(web.count("?q="), 1, "The free search comes last, once")
    }

    func testGuessedLyricsFillTheSong() {
        let text = "[Verse]\r\nOne two three\r\n\r\n\r\nOne two three\r\nOne two three four five six\r\nEnd\n"
        let lines = Lyrics.guess(text, length: 200)
        XCTAssertEqual(lines.map(\.text), ["[Verse]", "One two three", "One two three", "One two three four five six", "End"])
        XCTAssertEqual(lines.map(\.id), Array(0..<5))
        XCTAssertEqual(lines[0].time, 12, accuracy: 0.001, "A little music comes first")
        XCTAssertLessThan(lines[4].time, 186, "The last line is heard before the music ends")
        let gaps = zip(lines.dropFirst(), lines).map { $0.time - $1.time }
        XCTAssertGreaterThan(gaps[1], gaps[0], "A heading is short")
        XCTAssertGreaterThan(gaps[1], gaps[2], "A blank line is a pause")
        XCTAssertGreaterThan(gaps[3], gaps[2], "More words take longer")
        XCTAssertEqual(Lyrics.guess(text, length: 400)[0].time, 12, accuracy: 0.001, "The start is never long")
        XCTAssertEqual(Lyrics.guess(text, length: 0), [])
        XCTAssertEqual(Lyrics.guess(" \n\n", length: 200), [])
    }

    func testLyricsWebSearch() {
        let url = LyricsService.webSearch(for: Song(id: "a", title: "On & On (Lyrics)", artist: "A+B"))
        XCTAssertEqual(url.absoluteString, "https://www.google.com/search?q=A%2BB%20On%20%26%20On%20lyrics")
    }

    func testSavingPower() {
        XCTAssertFalse(PowerSaver.isNeeded(lowPower: false, heat: .fair))
        XCTAssertTrue(PowerSaver.isNeeded(lowPower: true, heat: .nominal))
        XCTAssertTrue(PowerSaver.isNeeded(lowPower: false, heat: .serious))
    }

    func testMusicBrainzHelpers() {
        XCTAssertEqual(MusicBrainz.mainArtist("Drake, 21 Savage"), "Drake")
        XCTAssertEqual(MusicBrainz.mainArtist("Janji feat. Johnning"), "Janji")
        XCTAssertEqual(MusicBrainz.mainArtist("Different Heaven & EH!DE"), "Different Heaven")
        XCTAssertEqual(MusicBrainz.mainArtist("The Weeknd"), "The Weeknd")
        let tags = [MusicBrainz.Artist.Tag(count: 9, name: "canadian"), .init(count: 5, name: "pop"), .init(count: 0, name: "metal")]
        XCTAssertEqual(MusicBrainz.genre(from: tags), "pop")
        XCTAssertEqual(MusicBrainz.genre(from: [.init(count: 2, name: "canadian")]), "canadian")
        XCTAssertNil(MusicBrainz.genre(from: nil))
    }
}

final class ServiceTests: XCTestCase {
    func testTidyTitles() {
        func tidy(_ t: String, _ c: String) -> [String] { let r = YouTubeAPI.tidy(title: t, channel: c); return [r.title, r.artist] }
        XCTAssertEqual(tidy("Elektronomia - Sky High | Progressive House | NCS - Copyright Free Music", "NoCopyrightSounds"), ["Sky High", "Elektronomia"])
        XCTAssertEqual(tidy("JJD - Future [NCS Release]", "NoCopyrightSounds"), ["Future", "JJD"])
        XCTAssertEqual(tidy("The Weeknd - Blinding Lights (Official Video)", "TheWeekndVEVO"), ["Blinding Lights", "The Weeknd"])
        XCTAssertEqual(tidy("Semi-Charmed Life", "Third Eye Blind - Topic"), ["Semi-Charmed Life", "Third Eye Blind"])
        XCTAssertEqual(tidy("Hello", "AdeleVEVO"), ["Hello", "Adele"])
    }

    /// What YouTube's results page looks like, cut down to the parts Mixdeck reads.
    private let resultsPage = #"""
    <html><script>var ytInitialData = {"contents":{"list":[{"itemSectionRenderer":{"contents":[
      {"adSlotRenderer":{"title":"Ad"}},
      {"videoRenderer":{"videoId":"J2X5mJ3HDYE","title":{"runs":[{"text":"DEAF KEV - "},{"text":"Invincible"}]},"ownerText":{"runs":[{"text":"NoCopyrightSounds"}]},"lengthText":{"simpleText":"4:34"}}},
      {"videoRenderer":{"videoId":"aaaaaaaaaaa","title":{"runs":[{"text":"Live now"}]},"ownerText":{"runs":[{"text":"C"}]}}},
      {"videoRenderer":{"videoId":"bbbbbbbbbbb","title":{"runs":[{"text":"Short"}]},"lengthText":{"simpleText":"0:20"}}},
      {"videoRenderer":{"videoId":"J2X5mJ3HDYE","title":{"runs":[{"text":"Again"}]},"lengthText":{"simpleText":"4:34"}}},
      {"videoRenderer":{"videoId":"ywn9MRus-BE","title":{"simpleText":"10 Hours"},"longBylineText":{"runs":[{"text":"S"}]},"lengthText":{"simpleText":"10:00:47"}}}
    ]}}]}};</script></html>
    """#

    func testSearchReadsTheResultsPage() async throws {
        let web = FakeWeb { [resultsPage] _ in (200, resultsPage) }
        let found = try await YouTubeAPI(send: web.send).search("deaf kev")
        XCTAssertEqual(found.map(\.id), ["J2X5mJ3HDYE", "ywn9MRus-BE"], "No ads, live streams, Shorts or repeats")
        XCTAssertEqual(found.first?.title, "DEAF KEV - Invincible")
        XCTAssertEqual(found.first?.channel, "NoCopyrightSounds")
        XCTAssertEqual(found.map(\.duration), [274, 36_047])
        XCTAssertEqual(web.count("youtube.com/results"), 1)
    }

    func testUnreadableResultsPageIsAnError() async {
        let web = FakeWeb { _ in (200, "<html>Before you continue</html>") }
        do { _ = try await YouTubeAPI(send: web.send).search("x"); XCTFail("Expected an error") }
        catch { XCTAssertTrue(error is AppError) }
    }

    func testAddressEncoding() {
        XCTAssertEqual(Net.url("https://a.b/c", ["q": "1+1 &"]).absoluteString, "https://a.b/c?q=1%2B1%20%26")
    }

    func testLinkInsideASentence() {
        XCTAssertEqual(ImportLink.parse("Listen to this. https://www.youtube.com/playlist?list=PLabc"), .youtubePlaylist("PLabc"))
    }
}

final class ImportTests: XCTestCase {
    private let track = ImportedTrack(title: "Blinding Lights", artist: "The Weeknd", duration: 200)

    /// A results page with one video on it.
    private static func results(_ title: String, _ channel: String, _ seconds: Int) -> String {
        let clock = "\(seconds / 60):" + String(format: "%02d", seconds % 60)
        return #"<script>var ytInitialData = {"a":[{"videoRenderer":{"videoId":"abcdefghijk","title":{"runs":[{"text":"\#(title)"}]},"ownerText":{"runs":[{"text":"\#(channel)"}]},"lengthText":{"simpleText":"\#(clock)"}}}]};</script>"#
    }

    private func service(title: String, channel: String, seconds: Int = 201) -> (ImportService, FakeWeb) {
        let web = FakeWeb { url in
            url.path == "/results" ? (200, Self.results(title, channel, seconds)) : (200, #"{"title":"\#(title)","author_name":"\#(channel)"}"#)
        }
        return (ImportService(youtube: YouTubeAPI(send: web.send), send: web.send), web)
    }

    func testMatchedReviewAndMissing() async throws {
        let sure = try await service(title: "The Weeknd - Blinding Lights (Official Audio)", channel: "TheWeekndVEVO").0.match(ImportRow(track: track), library: [])
        XCTAssertEqual(sure.state, .matched)
        XCTAssertEqual(sure.chosen?.id, "abcdefghijk")
        XCTAssertEqual(sure.chosen?.duration, 201)

        let unsure = try await service(title: "The Weeknd - Blinding Lights (Cover)", channel: "Someone").0.match(ImportRow(track: track), library: [])
        XCTAssertEqual(unsure.state, .review)
        XCTAssertNotNil(unsure.chosen)

        let wrong = try await service(title: "Cooking pasta", channel: "Kitchen", seconds: 900).0.match(ImportRow(track: track), library: [])
        XCTAssertEqual(wrong.state, .missing)
        XCTAssertNil(wrong.chosen)
        XCTAssertEqual(wrong.candidates.count, 1, "The user can still pick it by hand")
    }

    func testLibrarySongCostsNoSearch() async throws {
        let (s, web) = service(title: "x", channel: "y")
        let have = Song(id: "known", title: "Blinding Lights", artist: "The Weeknd", duration: 200)
        let row = try await s.match(ImportRow(track: track), library: [have])
        XCTAssertEqual(row.chosen?.id, "known")
        XCTAssertTrue(web.urls.isEmpty)
        _ = try await s.match(ImportRow(track: track), library: [have], text: "my own words")
        XCTAssertEqual(web.count("/results"), 1, "The user's own words always search")
    }

    @MainActor
    func testMatchingStopsAtAProblemAndResumes() async {
        let app = makeApp(songs: 0)
        var allowed = 1
        let web = FakeWeb { _ in
            if allowed == 0 { return (403, "Forbidden") }
            allowed -= 1
            return (200, Self.results("Song", "Band - Topic", 200))
        }
        app.importer = ImportService(youtube: YouTubeAPI(send: web.send), send: web.send)
        let job = ImportService.job(from: ImportedPlaylist(name: "P", source: "Spotify", tracks: (0..<3).map { _ in ImportedTrack(title: "Song", artist: "Band") }), url: nil)
        app.library.update(job)
        await app.runMatching(job.id)
        XCTAssertEqual(app.library.job(job.id)?.count(.matched), 1)
        XCTAssertEqual(app.library.job(job.id)?.count(.waiting), 2)
        XCTAssertNotNil(app.matchProblem)
        allowed = 5
        await app.runMatching(job.id)
        XCTAssertEqual(app.library.job(job.id)?.isMatchingDone, true)
        XCTAssertNil(app.matchProblem)
    }

    @MainActor
    func testYouTubePlaylistKeepsOrderAndCountsGaps() async throws {
        let web = FakeWeb { url in
            let text = url.absoluteString.removingPercentEncoding ?? ""
            if text.contains("playlist?list=") { return (200, #"{"title":"My List","author_name":"Me"}"#) }
            if text.contains("v=bbbbbbbbbbb") { return (401, "Unauthorized") }
            return (200, #"{"title":"\#(text.suffix(11))","author_name":"C"}"#)
        }
        var s = ImportService(youtube: YouTubeAPI(send: web.send), send: web.send)
        s.readPlaylist = { _ in ["aaaaaaaaaaa", "bbbbbbbbbbb", "ccccccccccc"] }
        let p = try await s.fetch(.youtubePlaylist("PLx"))
        XCTAssertEqual(p.name, "My List")
        XCTAssertEqual(p.tracks.map(\.videoID), ["aaaaaaaaaaa", "ccccccccccc"])
        XCTAssertEqual(p.unavailable, 1)
        XCTAssertTrue(ImportService.job(from: p, url: nil).isMatchingDone)
    }

    func testUnfinishedImportSurvivesMissingFields() throws {
        let json = #"{"name":"P","rows":[{"track":{"id":"6F9619FF-8B86-D011-B42D-00CF4FC964FF","title":"T","artist":"A"},"state":"matched"},{"track":5}]}"#
        let job = try JSONDecoder().decode(ImportJob.self, from: Data(json.utf8))
        XCTAssertEqual(job.name, "P")
        XCTAssertEqual(job.rows.map(\.track.title), ["T"], "Only the damaged row is left out")
        XCTAssertEqual(job.rows.first?.state, .waiting, "A match without its video is looked for again")
    }

    func testOldDetailsAreClearedWithoutLosingSongs() {
        let video = VideoCandidate(id: "abcdefghijk", title: "Blinding Lights", channel: "TheWeekndVEVO")
        let rows = [
            ImportRow(track: track, state: .matched, candidates: [video], chosen: video),
            ImportRow(track: track, state: .review, candidates: [video], chosen: video),
            ImportRow(track: track, state: .skipped, candidates: [video], chosen: video),
        ]
        let job = ImportJob(name: "P", source: "Spotify", rows: rows)
        XCTAssertEqual(ImportJob.withoutOldDetails([job]), [job], "Recent details stay")
        let later = ImportJob.withoutOldDetails([job], now: Date().addingTimeInterval(26 * 86400))[0]
        XCTAssertEqual(later.rows.map(\.state), [.waiting, .waiting, .skipped])
        XCTAssertEqual(later.rows.map(\.kept), ["abcdefghijk", nil, "abcdefghijk"])
        XCTAssertTrue(later.rows.allSatisfy { $0.chosen == nil && $0.candidates.isEmpty })
    }

    func testTroubleAtYouTubeIsNotAMissingVideo() async throws {
        let gone = try await YouTubeAPI(send: FakeWeb { _ in (404, "") }.send).lookUp("abcdefghijk")
        XCTAssertNil(gone)
        do {
            _ = try await YouTubeAPI(send: FakeWeb { _ in (501, "") }.send).lookUp("abcdefghijk")
            XCTFail("A server problem must not count as a deleted video")
        } catch { XCTAssertTrue(error is AppError) }
    }

    func testKeptVideoCostsNoSearch() async throws {
        let (s, web) = service(title: "Blinding Lights", channel: "y")
        let row = try await s.match(ImportRow(track: track, kept: "abcdefghijk"), library: [])
        XCTAssertEqual(row.state, .matched)
        XCTAssertEqual(row.chosen?.id, "abcdefghijk")
        XCTAssertNil(row.kept)
        XCTAssertEqual(web.count("/results"), 0)
    }

    // MARK: Lists from other services

    func testSpotifyPageIsRead() async throws {
        let page = #"<script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":{"name":"Mix","trackList":[{"title":"A","subtitle":"X,\u00a0Y","duration":61000,"entityType":"track"},{"title":"Talk","entityType":"episode"}]}}}}}}</script>"#
        let list = try await SharePages(send: FakeWeb { _ in (200, page) }.send).playlist(.spotify(.playlist, "x"))
        XCTAssertEqual(list.name, "Mix")
        XCTAssertEqual(list.tracks.map(\.title), ["A"])
        XCTAssertEqual(list.tracks.first?.artist, "X, Y")
        XCTAssertEqual(list.tracks.first?.duration, 61)
        XCTAssertEqual(list.unavailable, 1)
    }

    @MainActor
    func testLongSpotifyListReplacesTheFirstHundred() async throws {
        let page = #"<script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":{"name":"Mix","trackList":[{"title":"A","subtitle":"X"}]}}}}}}</script>"#
        let web = FakeWeb { _ in (200, page) }
        var s = ImportService(youtube: YouTubeAPI(send: web.send), send: web.send)
        s.readPage = { _, _, _ in LongList(tracks: (0..<1500).map { ImportedTrack(title: "T\($0)", artist: "X") }, total: 1501) }
        let whole = try await s.fetch(.spotifyPlaylist("x"))
        XCTAssertEqual(whole.tracks.count, 1500)
        XCTAssertEqual(whole.unavailable, 1)
        s.readPage = { _, _, _ in throw AppError.offline }
        let short = try await s.fetch(.spotifyPlaylist("x"))
        XCTAssertEqual(short.tracks.map(\.title), ["A"], "The first songs are better than none")
    }

    /// Spotify's page says "not found" for a private playlist, which its owner can open after signing in.
    @MainActor
    func testPrivatePlaylistNeedsItsOwner() async throws {
        let web = FakeWeb { _ in (200, #"<script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"status":404}}}</script>"#) }
        var s = ImportService(youtube: YouTubeAPI(send: web.send), send: web.send)
        s.readPage = { url, _, _ in LongList(name: url.lastPathComponent, tracks: [ImportedTrack(title: "Mine", artist: "Me")], total: 1) }
        s.isSignedIn = { _ in false }
        do { _ = try await s.fetch(.spotifyPlaylist("x")); XCTFail("Expected an error") } catch { XCTAssertEqual(error as? AppError, .needsSignIn(.spotify)) }
        s.isSignedIn = { _ in true }
        let list = try await s.fetch(.spotifyPlaylist("x"))
        XCTAssertEqual(list.name, "x")
        XCTAssertEqual(list.tracks.map(\.title), ["Mine"])
        let liked = try XCTUnwrap(ImportLink.parse("https://open.spotify.com/collection/tracks"))
        let songs = try await s.fetch(liked)
        XCTAssertEqual(songs.source, "Spotify")
    }

    /// The user's own playlist: pages of songs, a deleted video, and a sign-in that has run out and is renewed.
    @MainActor
    func testYouTubeAccountReadsPrivatePlaylists() async throws {
        let web = FakeWeb { url in
            let text = url.absoluteString
            if url.host == "oauth2.googleapis.com" { return (200, #"{"access_token":"new","expires_in":3599}"#) }
            if url.path.hasSuffix("/videos") { return (200, #"{"items":[{"id":"aaaaaaaaaaa","contentDetails":{"duration":"PT3M21S"}},{"id":"bbbbbbbbbbb","contentDetails":{"duration":"PT1H"}}]}"#) }
            if url.path.hasSuffix("/playlists") { return (200, #"{"items":[{"id":"PLx","snippet":{"title":"Mine"},"contentDetails":{"itemCount":3}}]}"#) }
            let id = text.contains("pageToken=two") ? "bbbbbbbbbbb" : "aaaaaaaaaaa"
            let gone = text.contains("pageToken=two") ? "" : #",{"snippet":{"title":"Deleted video"},"contentDetails":{"videoId":"ccccccccccc"}}"#
            let next = text.contains("pageToken=two") ? "" : #""nextPageToken":"two","#
            return (200, #"{\#(next)"pageInfo":{"totalResults":3},"items":[{"snippet":{"title":"Song","videoOwnerChannelTitle":"Band - Topic"},"contentDetails":{"videoId":"\#(id)"}}\#(gone)]}"#)
        }
        let account = YouTubeAccount(clientID: "1-a.apps.googleusercontent.com", tokens: .init(access: "old", refresh: "r", expires: .distantPast))
        account.send = web.send
        XCTAssertTrue(account.isSignedIn)
        let lists = try await account.playlists()
        XCTAssertEqual(lists.map(\.title), ["Liked Videos", "Mine"])
        let list = try await account.playlist("PLx") { _, _ in }
        XCTAssertEqual(list.name, "Mine")
        XCTAssertEqual(list.tracks.map(\.videoID), ["aaaaaaaaaaa", "bbbbbbbbbbb"])
        XCTAssertEqual(list.tracks.map(\.duration), [201, 3600])
        XCTAssertEqual(list.tracks.first?.artist, "Band")
        XCTAssertEqual(list.unavailable, 1)
        XCTAssertEqual(web.count("/token"), 1, "One renewal lasts for all requests")
        await account.signOut()
        XCTAssertFalse(account.isSignedIn)
        XCTAssertEqual(web.count("/revoke"), 1)
        XCTAssertFalse(YouTubeAccount(clientID: "").isOffered)
    }

    /// The example from the standard for this kind of sign-in, RFC 7636.
    @MainActor
    func testSignInChallenge() {
        XCTAssertEqual(YouTubeAccount.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @MainActor
    func testLikedVideosNeedYouTubeSignIn() async throws {
        let web = FakeWeb { _ in (404, "") }
        var s = ImportService(youtube: YouTubeAPI(send: web.send), send: web.send)
        s.offersYouTube = { true }
        s.isSignedIn = { _ in false }
        let link = try XCTUnwrap(ImportLink.parse("https://www.youtube.com/playlist?list=LL"))
        do { _ = try await s.fetch(link); XCTFail("Expected an error") } catch { XCTAssertEqual(error as? AppError, .needsSignIn(.youtube)) }
        s.isSignedIn = { $0 == .youtube }
        s.readYouTube = { id, _ in ImportedPlaylist(name: id, source: "YouTube", tracks: [ImportedTrack(title: "A", artist: "B", videoID: "aaaaaaaaaaa")]) }
        let list = try await s.fetch(link)
        XCTAssertEqual(list.name, "LL")
    }

    /// Apple's page data stops at 300 songs. The rest come from scrolling through it, signed in or not.
    @MainActor
    func testLongAppleMusicListIsReadToTheEnd() async throws {
        let songs = (0..<300).map { #"{"title":"T\#($0)","artistName":"A"}"# }.joined(separator: ",")
        let page = #"<script type="application/json" id="serialized-server-data">{"data":[{"data":{"sections":[{"itemKind":"trackLockup","items":[\#(songs)]}]}}]}</script>"#
        let web = FakeWeb { _ in (200, page) }
        var s = ImportService(youtube: YouTubeAPI(send: web.send), send: web.send)
        s.readPage = { _, _, _ in LongList(tracks: (0..<1700).map { ImportedTrack(title: "T\($0)", artist: "A") }, total: 1700) }
        let link = try XCTUnwrap(ImportLink.parse("https://music.apple.com/us/playlist/x/pl.u-abc"))
        s.isSignedIn = { _ in false }
        let whole = try await s.fetch(link)
        XCTAssertEqual(whole.tracks.count, 1700)
        s.readPage = { _, _, _ in throw AppError.message("No page") }
        let start = try await s.fetch(link)
        XCTAssertEqual(start.tracks.count, 300, "The first songs are better than none")
    }

    /// A Musi list as its site sends it: JSON inside a JSON string.
    private func musi(_ count: Int) throws -> String {
        let videos = (0..<count).map { ["video_id": String(format: "vid%08d", $0), "video_name": "Song \($0)", "video_creator": "Artist \($0 % 300)", "video_duration": 200] as [String: Any] }
        let inner = String(decoding: try JSONSerialization.data(withJSONObject: ["data": videos]), as: UTF8.self)
        return String(decoding: try JSONSerialization.data(withJSONObject: ["success": ["data": inner, "title": "Big"]]), as: UTF8.self)
    }

    /// Two thousand Musi videos and a thousand Spotify songs without videos, all the way from the link to a mixed Auto DJ set.
    @MainActor
    func testHugeListsFromTwoServicesMixInAutoDJ() async throws {
        let app = makeApp(songs: 0), body = try musi(2000)
        let web = FakeWeb { _ in (200, body) }
        app.importer = ImportService(youtube: YouTubeAPI(send: web.send), send: web.send)
        let list = try await app.importer.fetch(.page(.musi("abc")))
        XCTAssertEqual(list.tracks.count, 2000)
        let spotify = ImportedPlaylist(name: "S", source: "Spotify", tracks: (0..<1000).map { ImportedTrack(title: "Other \($0)", artist: "Band \($0 % 200)", duration: 180) })

        let start = Date()
        let first = app.library.finish(ImportService.job(from: list, url: nil))
        let second = app.library.finish(ImportService.job(from: spotify, url: nil))
        XCTAssertEqual(app.library.playlist(first)?.songIDs.count, 2000)
        XCTAssertEqual(app.library.playlist(second)?.songIDs.count, 1000)
        XCTAssertEqual(app.library.librarySongs.filter { $0.videoID == nil }.count, 1000)
        app.setDJ(true)
        let planned = app.plan.flatMap(\.items).compactMap { app.library.song($0.songID) }
        XCTAssertTrue(planned.contains(where: \.isFromElsewhere) && planned.contains { !$0.isFromElsewhere }, "A set mixes both services")
        app.startSet()
        app.toggleShuffle()
        app.play(app.library.playlist(first)?.songIDs ?? [], shuffled: true)
        for _ in 0..<20 { app.skip() }
        XCTAssertEqual(app.queue.items.count, 2000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 20, "Thousands of songs should not feel slow")
    }

    @MainActor
    func testVideoIsFoundWhenTheSongPlays() async throws {
        let app = makeApp(songs: 0)
        app.importer = service(title: "The Weeknd - Blinding Lights (Official Audio)", channel: "TheWeekndVEVO").0
        let id = app.library.songs(from: [track])[0].id
        XCTAssertTrue(app.library.data.library.isEmpty, "Playing something doesn’t add it to the library")
        app.play([id])
        XCTAssertEqual(app.finding, id)
        for _ in 0..<200 where app.finding != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(app.finding)
        XCTAssertEqual(app.library.song(id)?.videoID, "abcdefghijk")
        XCTAssertEqual(app.player.videoID, "abcdefghijk")
    }

    @MainActor
    func testSongThatIsNotOnYouTubeIsSkipped() async throws {
        let app = makeApp(songs: 1)
        app.importer = service(title: "Cooking pasta", channel: "Kitchen", seconds: 900).0
        let id = app.library.songs(from: [track])[0].id
        app.play([id, "s0"])
        for _ in 0..<200 where app.finding != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(app.currentSong?.id, "s0")
    }

    func testSameSongFromTwoPlacesIsOneSong() {
        XCTAssertEqual(Song.elsewhereID(title: "Halo", artist: "Beyoncé"), Song.elsewhereID(title: "halo", artist: "BEYONCÉ"))
        XCTAssertNotEqual(Song.elsewhereID(title: "Halo", artist: "Beyoncé"), Song.elsewhereID(title: "Halo", artist: "Depeche Mode"))
    }

    func testSongRadioUsesNoAccount() async throws {
        let web = FakeWeb { url in
            url.path.hasSuffix("/radio")
                ? (200, #"{"data":[{"title":"Blinding Lights","duration":200,"artist":{"name":"The Weeknd"}},{"title":"Near","duration":180,"artist":{"name":"Someone"},"album":{"cover_medium":"https://a.b/c.jpg"}}]}"#)
                : (200, #"{"data":[{"id":1,"name":"Weeknd Tribute"},{"id":2,"name":"The Weeknd"}]}"#)
        }
        let tracks = try await SongRadio(send: web.send).tracks(like: Song(id: "x", title: "Blinding Lights", artist: "The Weeknd"))
        XCTAssertEqual(tracks.map(\.title), ["Near"])
        XCTAssertEqual(tracks.first?.art?.absoluteString, "https://a.b/c.jpg")
        XCTAssertEqual(web.count("/artist/2/radio"), 1)
    }

    func testDifferentSongsStayApart() {
        let track = ImportedTrack(title: "Blinding Lights", artist: "The Weeknd", duration: 200)
        let other = VideoCandidate(id: "x", title: "The Weeknd - Save Your Tears (Official Music Video)", channel: "TheWeekndVEVO", duration: 203)
        XCTAssertLessThan(Matcher.score(track, other), Matcher.maybe, "Same artist and length, another song")
        let longer = Song(id: "a", title: "Stay With Me", artist: "Band"), guests = Song(id: "b", title: "Stay (feat. Someone)", artist: "Band")
        XCTAssertNil(Matcher.known(ImportedTrack(title: "Stay", artist: "Band"), in: [longer]))
        XCTAssertEqual(Matcher.known(ImportedTrack(title: "Stay", artist: "Band"), in: [longer, guests])?.id, "b")
        XCTAssertEqual(Matcher.identity(Song(id: "a", title: "On & On", artist: "Cartoon, Jéja, Daniel Levi")),
                       Matcher.identity(Song(id: "b", title: "On & On (feat. Daniel Levi)", artist: "Cartoon, Jéja")))
        XCTAssertNotEqual(Matcher.identity(Song(id: "a", title: "One (feat. X) [Remix]", artist: "B")), Matcher.identity(Song(id: "b", title: "One", artist: "B")))
    }

    @MainActor
    func testBackPassesSongsThatCantPlay() {
        let app = makeApp(songs: 3)
        app.library.data.songs["s1"]?.unplayable = true
        app.play(["s0", "s1", "s2"], startingAt: 2)
        app.back()
        XCTAssertEqual(app.queue.current?.songID, "s0")
    }

    func testLargerCovers() throws {
        let covers = ["https://image-cdn-ak.spotifycdn.com/image/ab67616d00001e02abc": "https://image-cdn-ak.spotifycdn.com/image/ab67616d0000b273abc",
                      "https://i1.sndcdn.com/artworks-1-t300x300.jpg": "https://i1.sndcdn.com/artworks-1-t500x500.jpg",
                      "https://is1-ssl.mzstatic.com/a.jpg/300x300bb.jpg": "https://is1-ssl.mzstatic.com/a.jpg/1000x1000bb.jpg",
                      "https://cdn-images.dzcdn.net/a/250x250-000000-80-0-0.jpg": "https://cdn-images.dzcdn.net/a/1000x1000-000000-80-0-0.jpg",
                      "https://a.b/c.jpg": "https://a.b/c.jpg"]
        for (small, large) in covers { XCTAssertEqual(Song.larger(try XCTUnwrap(URL(string: small))).absoluteString, large) }
    }

    @MainActor
    func testSimilarSongsOnlyWhenAskedFor() async throws {
        let app = makeApp(songs: 1)
        let web = FakeWeb { url in
            url.path.hasSuffix("/radio")
                ? (200, #"{"data":[{"title":"Near","duration":180,"artist":{"name":"Someone"}}]}"#)
                : (200, #"{"data":[{"id":1,"name":"Someone"}]}"#)
        }
        app.importer.send = web.send
        app.isMixing = false
        let song = try XCTUnwrap(app.library.librarySongs.first)
        app.play(song)
        XCTAssertTrue(app.queue.upNext.isEmpty)
        app.isMixing = true
        defer { app.isMixing = false }
        for _ in 0..<100 where app.queue.upNext.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(app.queue.upNext.compactMap { app.library.song($0.songID)?.title }, ["Near"])
        // Off takes its picks away again, but nothing the user queued.
        app.library.data.songs["mine"] = Song(id: "mine", title: "Mine", artist: "Me")
        app.addToQueue(["mine"])
        app.isMixing = false
        XCTAssertEqual(app.queue.upNext.map(\.songID), ["mine"])
        XCTAssertEqual(app.currentSong?.id, song.id)
    }

    /// Any song will do: nothing has to be in the library.
    @MainActor
    func testMixWorksWithAnEmptyLibrary() async throws {
        let app = makeApp(songs: 0)
        let web = FakeWeb { url in
            url.path.hasSuffix("/radio")
                ? (200, #"{"data":[{"title":"One","duration":180,"artist":{"name":"A"}},{"title":"Two","duration":180,"artist":{"name":"B"}}]}"#)
                : (200, #"{"data":[{"id":1,"name":"Someone"}]}"#)
        }
        app.importer.send = web.send
        app.isMixing = false
        defer { app.isMixing = false }
        let found = Song(id: "found", title: "Found by searching", artist: "Someone")
        app.library.keep([found])
        app.play(found)
        app.isMixing = true
        for _ in 0..<100 where app.queue.upNext.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(app.queue.upNext.count, 2)
        XCTAssertTrue(app.queue.upNext.allSatisfy { $0.djSection == DJMix.mark })
        XCTAssertEqual(app.currentSong?.id, "found")
    }

    func testMixTakesTurns() {
        XCTAssertEqual(DJMix.alternate(["a", "b", "c"], ["x", "a"]), ["a", "x", "b", "c"])
    }

    func testSpreadsheetExportIsRead() {
        let list = TextList.parse("Track URI,Track Name,Artist Name(s),Duration (ms)\nx,\"Hello, World\",\"A,B\",61000\ny,Two,C,2000")
        XCTAssertEqual(list.map(\.title), ["Hello, World", "Two"])
        XCTAssertEqual(list.map(\.duration), [61, 2])
    }

    @MainActor
    func testUnsupportedLinkExplainsItself() async {
        do { _ = try await ImportService().fetch(.unsupported(.demus)); XCTFail("Expected an error") }
        catch { XCTAssertEqual(error as? AppError, .unsupported(.demus)) }
    }

    @MainActor
    func testFinishKeepsOrderAndNames() {
        let library = makeApp(songs: 0).library
        var rows = ["one", "two", "three", "one again"].map { ImportRow(track: ImportedTrack(title: $0, artist: "Band")) }
        for (i, id) in ["v1", "v2", "v3", "v1"].enumerated() {
            rows[i].chosen = VideoCandidate(id: id, title: "Messy (Official Video)", channel: "Channel")
            rows[i].state = .matched
        }
        rows[1].state = .skipped
        let job = ImportJob(name: "Mine", source: "Spotify", rows: rows)
        library.update(job)
        let id = library.finish(job)
        XCTAssertEqual(library.playlist(id)?.songIDs, ["v1", "v3"])
        XCTAssertEqual(library.playlist(id)?.source, "Spotify")
        XCTAssertEqual(library.song("v3")?.title, "three")
        XCTAssertEqual(library.data.library, ["v1", "v3"])
        XCTAssertNil(library.job(job.id))
    }
}

@MainActor
private func tempFile() -> URL {
    URL.temporaryDirectory.appending(path: "test-\(UUID().uuidString)").appending(path: "library.json")
}

@MainActor
private func makeApp(songs count: Int) -> AppModel {
    let library = Library(file: tempFile())
    for i in 0..<count { library.data.songs["s\(i)"] = song("s\(i)", "Artist \(i)", energy: i % 5 + 1, plays: i % 3) }
    library.data.library = (0..<count).map { "s\($0)" }
    return AppModel(library: library, player: WebPlayer())
}

@MainActor
final class LibraryTests: XCTestCase {
    func testSavesAndLoads() {
        let file = tempFile()
        let first = Library(file: file)
        first.remember(VideoCandidate(id: "v", title: "Band - Song", channel: "C", duration: 100))
        first.toggleLike("v")
        let list = first.createPlaylist("  ", songs: ["v"])
        first.saveNow()
        let second = Library(file: file)
        XCTAssertEqual(second.liked.map(\.title), ["Song"])
        XCTAssertEqual(second.playlist(list)?.name, "New Playlist")
        XCTAssertFalse(second.loadProblem)
    }

    func testStraySongsAreDroppedOnOpening() {
        let file = tempFile()
        let first = Library(file: file)
        first.keep(["saved", "listed", "queued", "heard", "liked", "stray"].map { song($0) })
        first.save(["saved"])
        first.createPlaylist("P", songs: ["listed"])
        first.data.queue.append(songIDs: ["queued"])
        first.recordPlay("heard", counted: true, seconds: 5)
        first.edit("liked") { $0.liked = true }
        first.saveNow()
        XCTAssertEqual(Set(Library(file: file).data.songs.keys), ["saved", "listed", "queued", "heard", "liked"])
    }

    func testBackupAndRestore() throws {
        let from = Library(file: tempFile()), file = tempFile(), to = Library(file: file)
        from.createPlaylist("Kept")
        to.createPlaylist("Replaced")
        try to.restore(from: from.exportBackup())
        XCTAssertEqual(to.data.playlists.map(\.name), ["Kept"])
        XCTAssertEqual(Library(file: file).data.playlists.map(\.name), ["Kept"], "A restore is saved at once")
        let old = Library(file: file.deletingLastPathComponent().appending(path: "library-before-restore.json"))
        XCTAssertEqual(old.data.playlists.map(\.name), ["Replaced"])
    }

    func testBadBackupChangesNothing() throws {
        let library = Library(file: tempFile()), bad = URL.temporaryDirectory.appending(path: "bad-\(UUID().uuidString).json")
        library.createPlaylist("Mine")
        try Data("not a backup".utf8).write(to: bad)
        XCTAssertThrowsError(try library.restore(from: bad))
        XCTAssertEqual(library.data.playlists.map(\.name), ["Mine"])
    }

    func testUnreadableFileIsKept() throws {
        let file = tempFile(), folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: file)
        let library = Library(file: file)
        XCTAssertTrue(library.loadProblem)
        let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix("library-unreadable") }
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(try String(contentsOf: kept[0], encoding: .utf8), "broken")
    }
}

@MainActor
final class AutoDJTests: XCTestCase {
    func testOffNeverChangesTheQueue() {
        let app = makeApp(songs: 40)
        app.play(["s0", "s1"])
        app.skip()
        XCTAssertEqual(app.queue.items.map(\.songID), ["s0", "s1"])
        app.skip()
        app.refreshSet()
        app.startSet()
        app.skipSection()
        XCTAssertEqual(app.queue.items.map(\.songID), ["s0", "s1"])
        XCTAssertEqual(app.currentSong?.id, "s1")
        XCTAssertEqual(app.dj, .off)
    }

    func testPauseAlsoStopsWaitingForSimilarSongs() async throws {
        let app = makeApp(songs: 1)
        let web = FakeWeb { url in
            Thread.sleep(forTimeInterval: 0.1)
            return url.path.hasSuffix("/radio")
                ? (200, #"{"data":[{"title":"Near","duration":180,"artist":{"name":"Someone"}}]}"#)
                : (200, #"{"data":[{"id":1,"name":"Someone"}]}"#)
        }
        app.importer.send = web.send
        app.isMixing = false
        defer { app.isMixing = false }
        app.play(["s0"])
        app.queue.repeatMode = .all
        app.isMixing = true
        XCTAssertEqual(app.queue.repeatMode, .off, "Repeat would keep Auto DJ from ever adding a song")
        app.skip()    // nothing is next yet, so it waits
        app.pause()   // as the sleep timer does
        for _ in 0..<150 where app.queue.upNext.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(app.queue.upNext.count, 1)
        XCTAssertEqual(app.currentSong?.id, "s0")
        XCTAssertFalse(app.player.isPlaying)
    }

    func testLearnsFromSkipsFinishesAndLikes() {
        let app = makeApp(songs: 4)
        app.isMixing = false
        app.play(["s0", "s1", "s2"])
        app.skip()
        XCTAssertTrue(app.library.data.taste.isEmpty, "A song that never played says nothing")
        app.player.onTime(1)
        app.skip()
        XCTAssertLessThan(app.library.data.taste.artists["artist 1"] ?? 0, 0)
        for second in 1...40 { app.player.onTime(Double(second)) }
        app.player.onEnded()
        XCTAssertGreaterThan(app.library.data.taste.artists["artist 2"] ?? 0, 0)
        app.library.toggleLike("s3")
        XCTAssertGreaterThan(app.library.data.taste.artists["artist 3"] ?? 0, 0)
    }

    func testPlaceWorthGoingBackTo() {
        XCTAssertEqual(AppModel.place(5, of: 200), 0)
        XCTAssertEqual(AppModel.place(90, of: 200), 90)
        XCTAssertEqual(AppModel.place(190, of: 200), 0)
        XCTAssertEqual(AppModel.place(90, of: nil), 90)
    }

    func testPlanWaitsForStart() {
        let app = makeApp(songs: 40)
        app.play(["s0", "s1"])
        let before = app.queue
        app.setDJ(true)
        XCTAssertEqual(app.dj, .reviewing)
        XCTAssertGreaterThan(app.plannedCount, 0)
        XCTAssertEqual(app.queue, before)
        XCTAssertFalse(app.plan.flatMap(\.items).contains { ["s0", "s1"].contains($0.songID) }, "Songs already queued are not planned again")

        let planned = app.plan.flatMap(\.items)
        app.startSet()
        XCTAssertEqual(app.dj, .running)
        XCTAssertEqual(app.queue.items, before.items + planned)
        XCTAssertEqual(app.currentSong?.id, "s0", "A set never interrupts the song that is on")
    }

    func testTurningOffLeavesTheQueue() {
        let app = makeApp(songs: 40)
        app.setDJ(true)
        app.startSet()
        XCTAssertNotNil(app.currentSong)
        let queue = app.queue
        app.setDJ(false)
        XCTAssertEqual(app.dj, .off)
        XCTAssertEqual(app.queue, queue)
        XCTAssertTrue(app.plan.isEmpty)
        while app.queue.upNext.count > 0 { app.skip() }
        XCTAssertEqual(app.queue.items, queue.items, "Nothing is added at the end of the queue once Auto DJ is off")
    }

    private func answersSimilarSongs(_ app: AppModel) {
        let web = FakeWeb { url in
            url.path.hasSuffix("/radio")
                ? (200, #"{"data":[{"title":"Near","duration":180,"artist":{"name":"Someone"}}]}"#)
                : (200, #"{"data":[{"id":1,"name":"Someone"}]}"#)
        }
        app.importer.send = web.send
    }

    func testAutoDJIsBackAfterASet() async throws {
        let app = makeApp(songs: 40)
        answersSimilarSongs(app)
        app.isMixing = true
        defer { app.isMixing = false }
        app.setDJ(true)
        app.startSet()
        XCTAssertEqual(app.dj, .running)
        XCTAssertTrue(app.isMixing)
        XCTAssertFalse(app.queue.items.contains { $0.djSection == DJMix.mark }, "It rests while the set plays")
        app.queue.clearUpNext()
        app.endSet()
        XCTAssertEqual(app.dj, .off)
        for _ in 0..<150 where app.queue.upNext.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(app.queue.upNext.contains { $0.djSection == DJMix.mark }, "Nobody had to turn it on again")
    }

    func testASetGoesOnWhenTheAppIsOpenedAgain() {
        let app = makeApp(songs: 40)
        app.isMixing = false
        app.setDJ(true)
        XCTAssertFalse(app.library.data.setIsOn, "Only planned")
        app.startSet()
        let again = AppModel(library: app.library, player: WebPlayer())
        XCTAssertEqual(again.dj, .running)
        again.endSet()
        XCTAssertEqual(AppModel(library: app.library, player: WebPlayer()).dj, .off)
    }

    func testRepeatNeverStopsAutoDJ() async throws {
        let app = makeApp(songs: 1)
        answersSimilarSongs(app)
        app.isMixing = false
        defer { app.isMixing = false }
        app.play(["s0"])
        app.changeRepeat()
        XCTAssertEqual(app.queue.repeatMode, .all)
        app.isMixing = true
        XCTAssertEqual(app.queue.repeatMode, .off)
        app.changeRepeat()
        XCTAssertEqual(app.queue.repeatMode, .one, "The whole queue can’t repeat while Auto DJ adds to it")
        for _ in 0..<150 where app.queue.upNext.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(app.queue.upNext.isEmpty)
        app.changeRepeat()
        XCTAssertEqual(app.queue.repeatMode, .off)
    }

    func testRefreshKeepsManualSongs() {
        let app = makeApp(songs: 40)
        app.play(["s0"])
        app.setDJ(true)
        app.startSet()
        app.playNext(["s1"])
        app.addToQueue(["s2"])
        app.refreshSet()
        XCTAssertEqual(app.queue.upNext.filter { $0.djSection == nil }.map(\.songID), ["s1", "s2"])
        XCTAssertTrue(app.queue.upNext.contains { $0.djSection != nil })
        XCTAssertEqual(app.currentSong?.id, "s0")
    }

    func testPickingASongEndsTheSet() {
        let app = makeApp(songs: 40)
        app.setDJ(true)
        app.startSet()
        app.play(["s3"])
        XCTAssertEqual(app.dj, .off)
        XCTAssertEqual(app.queue.items.map(\.songID), ["s3"])
    }

    func testSkipSectionMovesOn() {
        let app = makeApp(songs: 40)
        app.setDJ(true)
        app.startSet()
        let first = app.currentSection
        XCTAssertTrue(app.canSkipSection)
        app.skipSection()
        XCTAssertNotNil(app.currentSection)
        XCTAssertNotEqual(app.currentSection, first)
    }

    func testStartFromSiriPutsTheSetFirstAndKeepsQueuedSongs() {
        let app = makeApp(songs: 40)
        app.play(["s0", "s1"])
        app.player.pause()
        app.startDJNow()
        XCTAssertEqual(app.dj, .running)
        XCTAssertNotNil(app.queue.current?.djSection)
        XCTAssertEqual(app.queue.items.last?.songID, "s1")

        let empty = makeApp(songs: 0)
        empty.startDJNow()
        XCTAssertEqual(empty.dj, .off)
    }

    func testDemoLibraryLoads() {
        let library = Library(file: Demo.makeLibrary())
        XCTAssertFalse(library.loadProblem)
        XCTAssertEqual(library.librarySongs.count, 13)
        XCTAssertEqual(library.data.playlists.count, 2)
    }
}

@MainActor
final class NewFeatureTests: XCTestCase {
    func testShuffleSpreadsArtistsAndKeepsEverySong() {
        var rng = SteadyRNG("test")
        let songs = (0..<30).map { song("s\($0)", "Artist \($0 % 3)") }
        let list = Shuffler.order(songs, artist: { $0.artist }, isFresh: { _ in true }, using: &rng)
        XCTAssertEqual(Set(list.map(\.id)), Set(songs.map(\.id)))
        XCTAssertEqual(list.count, 30)
        let repeats = zip(list, list.dropFirst()).filter { $0.artist == $1.artist }.count
        XCTAssertLessThanOrEqual(repeats, 3, "An artist should hardly ever play twice in a row")
    }

    func testShufflePlaysFreshSongsOfAnArtistFirst() {
        var rng = SteadyRNG("fresh")
        let list = Shuffler.order((0..<10).map { $0 }, artist: { _ in "One" }, isFresh: { $0 >= 5 }, using: &rng)
        XCTAssertTrue(list.prefix(5).allSatisfy { $0 >= 5 })
        XCTAssertEqual(Shuffler.order([Int](), artist: { _ in "" }, isFresh: { _ in true }, using: &rng), [])
    }

    func testDailyMixesStayTheSameForADay() {
        let songs = (0..<20).map { song("s\($0)", "Artist \($0)", genre: "house", energy: 5, plays: 3) }
        let now = Date()
        let plays = (0..<5).flatMap { i in [PlayEvent(songID: "s\(i)", date: now, seconds: 100), PlayEvent(songID: "s\(i)", date: now, seconds: 100)] }
        let first = ForYou.mixes(songs: songs, plays: plays, taste: Taste(), day: 1, now: now)
        XCTAssertEqual(first, ForYou.mixes(songs: songs, plays: plays, taste: Taste(), day: 1, now: now))
        XCTAssertNotEqual(first, ForYou.mixes(songs: songs, plays: plays, taste: Taste(), day: 2, now: now))
        XCTAssertEqual(first.first?.id, "repeat")
        XCTAssertEqual(first.first?.songIDs.count, 5)
        XCTAssertTrue(first.contains { $0.id == "genre house" } && first.contains { $0.id == "energy" })
        XCTAssertTrue(ForYou.mixes(songs: [], plays: [], taste: Taste(), day: 1).isEmpty)
    }

    func testUnwantedSongsAreNeverPicked() {
        let app = makeApp(songs: 20)
        app.block(artistOf: song("x", "Artist 3 feat. Someone"))
        app.snooze(song("s4", "Artist 4"))
        app.setDJ(true)
        let planned = Set(app.plan.flatMap(\.items).map(\.songID))
        XCTAssertFalse(planned.isEmpty)
        XCTAssertTrue(planned.isDisjoint(with: ["s3", "s4"]))
        app.setDJ(false)
        app.play(app.library.data.library, shuffled: true)
        XCTAssertEqual(app.queue.items.count, 18, "Shuffle leaves them out too")
        app.undoLast()
        app.play(["s3"])
        XCTAssertEqual(app.currentSong?.id, "s3", "The user can still play them")
        XCTAssertFalse(app.library.data.isUnwanted(song("s4", "Artist 4"), now: Date().addingTimeInterval(31 * 86_400)))
    }

    func testBlockingCanBeUndone() {
        let app = makeApp(songs: 3)
        app.block(artistOf: song("s1", "Artist 1"))
        XCTAssertEqual(app.library.data.blocked, ["Artist 1"])
        app.undoLast()
        XCTAssertTrue(app.library.data.blocked.isEmpty)
        XCTAssertNil(app.toast)
    }

    func testQueueChangesCanBeUndone() {
        let app = makeApp(songs: 6)
        app.play(["s0", "s1", "s2", "s3"])
        app.changeQueue("Cleared") { $0.clearUpNext() }
        XCTAssertTrue(app.queue.upNext.isEmpty)
        app.addToQueue(["s5"])
        app.say("Something else")
        XCTAssertNil(app.undo, "A newer message replaces the offer")
        app.changeQueue("Cleared") { $0.clearUpNext() }
        app.undoLast()
        XCTAssertEqual(app.queue.upNext.map(\.songID), ["s5"])
        app.play(["s0", "s1", "s2"])
        XCTAssertNil(app.undo)
    }

    func testShuffleIsASwitch() {
        let app = makeApp(songs: 30)
        let ids = app.library.data.library
        app.play(ids)
        XCTAssertFalse(app.isShuffled)
        app.toggleShuffle()
        XCTAssertTrue(app.isShuffled)
        XCTAssertEqual(app.currentSong?.id, "s0")
        XCTAssertNotEqual(app.queue.items.map(\.songID), ids)
        app.toggleShuffle()
        XCTAssertFalse(app.isShuffled)
        XCTAssertEqual(app.queue.items.map(\.songID), ids)

        app.play(ids, shuffled: true)
        XCTAssertTrue(app.isShuffled)
        let now = app.currentSong?.id
        app.toggleShuffle()
        XCTAssertEqual(app.currentSong?.id, now, "The song that is on carries on")
        XCTAssertEqual(app.queue.upNext.map(\.songID), ids.filter { $0 != now })
        app.toggleShuffle()
        app.play(ids)
        XCTAssertFalse(app.isShuffled, "A new list starts in order")
    }

    func testImportOpensInPlaylists() {
        let app = makeApp(songs: 0)
        app.openImport()
        XCTAssertEqual(app.tab, .playlists)
        XCTAssertEqual(app.paths[.playlists], [.importStart])
    }

    func testAddedSongsCanBeTakenBack() {
        let app = makeApp(songs: 6)
        app.addToQueue(["s0", "s1"])
        XCTAssertEqual(app.toast, "Added 2 songs to queue")
        XCTAssertEqual(app.currentSong?.id, "s0")
        XCTAssertNil(app.undo, "Adding started the music")
        app.playNext(["s2"])
        XCTAssertEqual(app.toast, "Playing next")
        app.undoLast()
        XCTAssertEqual(app.queue.items.map(\.songID), ["s0", "s1"])
        app.addToQueue(["s1", "s3"])
        app.undoLast()
        XCTAssertEqual(app.queue.items.map(\.songID), ["s0", "s1"], "Only what was just added goes, not the same song queued before")
        app.playNext(["s2", "s3"])
        XCTAssertEqual(app.toast, "Playing 2 songs next")
        XCTAssertEqual(app.queue.upNext.map(\.songID), ["s2", "s3", "s1"])
        app.playNext([])
        XCTAssertEqual(app.queue.upNext.count, 3)
    }

    func testPlaylistTools() throws {
        let library = Library(file: tempFile())
        library.keep([song("a", "One"), song("b", "Two")])
        var twin = song("c", "One")
        twin.title = "Title a"
        library.keep([twin])
        let id = library.createPlaylist("Mine", songs: ["a", "b", "a", "c"])
        XCTAssertEqual(library.removeDuplicates(in: id), 2)
        XCTAssertEqual(library.playlist(id)?.songIDs, ["a", "b"])
        library.editPlaylist(id) { $0.isPinned = true; $0.folder = "Gym"; $0.note = "Loud" }
        library.duplicatePlaylist(id)
        XCTAssertEqual(library.data.playlists.map(\.name), ["Mine", "Mine Copy"])
        XCTAssertFalse(library.data.playlists[1].isPinned)
        XCTAssertEqual(library.folders, ["Gym"])
        library.createPlaylist("Newer")
        let saved = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(library.data))
        XCTAssertEqual(saved.playlists, library.data.playlists)
        // A playlist saved by an older version has none of these.
        let old = try JSONDecoder().decode(Playlist.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Old","songIDs":["a"]}"#.utf8))
        XCTAssertFalse(old.isPinned)
        XCTAssertNil(old.folder)
    }

    func testNewAlbumsAreRecentAndNewestFirst() async {
        let web = FakeWeb { url in
            url.path.contains("search/artist")
                ? (200, #"{"data":[{"id":7,"name":"Band","nb_fan":5000}]}"#)
                : (200, #"{"data":[{"id":1,"title":"Old","release_date":"2020-01-01"},{"id":2,"title":"Single","release_date":"2026-11-01","record_type":"single"},{"id":3,"title":"Album","release_date":"2026-12-01","record_type":"album"},{"id":4,"title":"album","release_date":"2026-12-01","record_type":"album"}]}"#)
        }
        let now = ISO8601DateFormatter().date(from: "2026-12-20T12:00:00Z")!
        let found = await Catalog(send: web.send).newAlbums(by: ["Band"], now: now)
        XCTAssertEqual(found.map(\.title), ["Album", "Single"])
        XCTAssertEqual(found.first?.link, "https://www.deezer.com/album/3")
        XCTAssertEqual(found.last?.detail, "Band · Single")
    }

    func testTooManyArtistSearchesAreNotCalledNoResults() async throws {
        let refusal = #"{"error":{"type":"Exception","message":"Quota limit exceeded","code":4}}"#
        XCTAssertTrue(Net.busy(200, Data(refusal.utf8)))
        XCTAssertFalse(Net.busy(200, Data(#"{"data":[]}"#.utf8)))
        let none = FakeWeb { _ in (200, #"{"data":[]}"#) }
        let nobody = try await Catalog(send: none.send).artists("Nobody")
        XCTAssertTrue(nobody.isEmpty)
        let web = FakeWeb { _ in (200, refusal) }
        do {
            _ = try await Catalog(send: web.send).artists("Band")
            XCTFail("The search should fail")
        } catch let error as AppError {
            XCTAssertTrue(error.localizedDescription.contains("limiting searches"), error.localizedDescription)
        }
    }

    func testStatsKnowGenresAndStreaks() {
        let now = Date(), day = 86_400.0
        let songs = ["a": song("a", "One", genre: "House"), "b": song("b", "Two", genre: "house")]
        let events = [0.0, 1, 2, 5].map { PlayEvent(songID: $0 == 1 ? "b" : "a", date: now.addingTimeInterval(-$0 * day), seconds: 60) }
        let stats = ListeningStats(events: events, songs: songs, now: now)
        XCTAssertEqual(stats.topGenres.map(\.name), ["House"])
        XCTAssertEqual(stats.different, 2)
        XCTAssertEqual(stats.streak, 3)
        XCTAssertEqual(ListeningStats(events: [], songs: [:]).streak, 0)
    }
}

@MainActor
final class LongPageTests: XCTestCase {
    /// Reads a public list of 500 songs live, and measures how long the app would ever leave a tap unanswered meanwhile.
    /// Build machines can be so busy that everything on them pauses, so the app's own work is what counts.
    func testReadingALongSpotifyPageKeepsTheAppSmooth() async throws {
        var longest = 0.0, busiest = 0.0
        let watch = Task { @MainActor in
            func worked() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000 }
            var last = ProcessInfo.processInfo.systemUptime, work = worked()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                let now = ProcessInfo.processInfo.systemUptime, done = worked()
                longest = max(longest, now - last)
                busiest = max(busiest, done - work)
                last = now
                work = done
            }
        }
        defer { watch.cancel() }
        let url = URL(string: "https://open.spotify.com/playlist/5Rrf7mqN8uus2AaQQQNdc1")!
        guard let list = try? await ListReader.tracks(at: url, on: .spotify, progress: { _, _ in }) else { throw XCTSkip("Spotify didn’t answer this machine") }
        XCTAssertGreaterThan(list.tracks.count, 100)
        XCTAssertLessThan(busiest, 2, "The app was busy for \(busiest) seconds at a stretch")
        XCTAssertLessThan(longest, 10, "The app stood still for \(longest) seconds")
    }
}
