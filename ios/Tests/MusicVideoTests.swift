import XCTest
@testable import Mixdeck

final class MusicVideoTests: XCTestCase {
    private let song = Song(id: "a", title: "Blinding Lights", artist: "The Weeknd", duration: 200)

    func testKinds() {
        func kind(_ title: String, _ channel: String = "The Weeknd") -> MusicVideo.Kind { MusicVideo.kind(title: title, channel: channel) }
        XCTAssertEqual(kind("Blinding Lights", "The Weeknd - Topic"), .picture)
        XCTAssertEqual(kind("Video Games", "Lana Del Rey - Topic"), .picture, "The channel decides first")
        XCTAssertEqual(kind("The Weeknd - Blinding Lights (Official Video)"), .video)
        XCTAssertEqual(kind("BTS 'Dynamite' Official MV"), .video)
        XCTAssertEqual(kind("IU 'Celebrity' M/V"), .video)
        XCTAssertEqual(kind("Song [Official Visualiser]"), .video)
        XCTAssertEqual(kind("Song (Official Audio Visualizer)"), .video)
        XCTAssertEqual(kind("Song (Official Audio)"), .picture)
        XCTAssertEqual(kind("Song (Lyrics)"), .unknown)
        XCTAssertEqual(kind("Song (Official Lyric Video)"), .unknown)
        XCTAssertEqual(kind("Song (Live at Wembley)"), .unknown)
        XCTAssertEqual(kind("DEAF KEV - Invincible"), .unknown)
        XCTAssertEqual(kind("", ""), .unknown)
    }

    func testPicksTheRealMusicVideo() {
        let videos = [
            VideoCandidate(id: "audio", title: "The Weeknd - Blinding Lights (Official Audio)", channel: "The Weeknd", duration: 201),
            VideoCandidate(id: "teaser", title: "The Weeknd - Blinding Lights (Official Video Teaser)", channel: "The Weeknd", duration: 50),
            VideoCandidate(id: "cover", title: "Blinding Lights (Cover Video)", channel: "Someone", duration: 200),
            VideoCandidate(id: "other", title: "The Weeknd - Starboy (Official Video)", channel: "The Weeknd", duration: 273),
            VideoCandidate(id: "real", title: "The Weeknd - Blinding Lights (Official Video)", channel: "The Weeknd", duration: 263),
        ]
        XCTAssertEqual(MusicVideo.pick(for: song, from: videos, not: [])?.id, "real", "However long it is")
        XCTAssertNil(MusicVideo.pick(for: song, from: videos, not: ["real"]))
        XCTAssertNil(MusicVideo.pick(for: song, from: [], not: []))
        XCTAssertEqual(MusicVideo.query(for: song), "The Weeknd Blinding Lights official music video")
    }

    func testCarriesOnOnlyInTheSameRecording() {
        XCTAssertTrue(MusicVideo.isSameLength(202, 200))
        XCTAssertFalse(MusicVideo.isSameLength(263, 200))
        XCTAssertFalse(MusicVideo.isSameLength(nil, 200))
        XCTAssertFalse(MusicVideo.isSameLength(2, 0), "The length isn’t known yet")
    }

    func testMovingCoverNeverShowsItsEdge() {
        XCTAssertEqual(CoverDrift.at(0).scale, 1)
        for second in 0..<600 {
            let place = CoverDrift.at(Double(second)), room = (place.scale - 1) / 2
            XCTAssertLessThanOrEqual(abs(place.x), room + 1e-9)
            XCTAssertLessThanOrEqual(abs(place.y), room + 1e-9)
            XCTAssertLessThan(place.scale, 1.2)
        }
    }

    func testSongCardIsSafeInAScript() throws {
        var odd = song
        odd.title = "\"Quotes\" \\ </script>\n’"
        odd.art = URL(string: "https://e-cdns-images.dzcdn.net/images/cover/x/250x250-000000-80-0-0.jpg")
        let card = PlayingCard(odd)
        XCTAssertEqual(card.art, ["https://e-cdns-images.dzcdn.net/images/cover/x/1000x1000-000000-80-0-0.jpg", "https://e-cdns-images.dzcdn.net/images/cover/x/250x250-000000-80-0-0.jpg"])
        let json = try XCTUnwrap(card.json)
        XCTAssertFalse(json.contains("</script>"))
        XCTAssertFalse(json.contains("\n"))
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(back["title"] as? String, odd.title)
        XCTAssertEqual(PlayingCard(Song(id: "x", title: "T", artist: "A", video: "soundcloud-1")).art, [], "No cover is fine")
    }

    func testFrameScriptsKnowTheApp() throws {
        for script in FrameScripts.sources(for: try XCTUnwrap(URL(string: "https://app.test"))) {
            // A script that talks to the page names it. The others only tell the app.
            XCTAssertEqual(script.contains("'https://app.test'"), script.contains("var app"))
            XCTAssertFalse(script.contains("%APP%"))
        }
    }
}

@MainActor
final class MusicVideoSwitchTests: XCTestCase {
    private func makeApp(results: String) -> AppModel {
        let library = Library(file: URL.temporaryDirectory.appending(path: "test-\(UUID().uuidString)").appending(path: "library.json"))
        // A song that plays on SoundCloud is only a picture.
        library.data.songs["a"] = Song(id: "a", title: "Blinding Lights", artist: "The Weeknd", duration: 200, video: "soundcloud-7")
        let app = AppModel(library: library, player: WebPlayer())
        let web = FakeWeb { _ in (200, results) }
        app.importer = ImportService(youtube: YouTubeAPI(send: web.send), send: web.send)
        app.videoChoice = .automatic
        return app
    }
    private func searched(_ app: AppModel) async {
        for _ in 0..<100 where app.findingVideo != nil { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(app.findingVideo)
    }

    func testSwitchesToTheMusicVideoAndBackWhenItIsRefused() async {
        let app = makeApp(results: #"<script>var ytInitialData = {"a":[{"videoRenderer":{"videoId":"abcdefghijk","title":{"runs":[{"text":"The Weeknd - Blinding Lights (Official Video)"}]},"ownerText":{"runs":[{"text":"The Weeknd"}]},"lengthText":{"simpleText":"4:23"}}}]};</script>"#)
        app.play(["a"])
        XCTAssertEqual(app.player.picture, .picture)
        XCTAssertFalse(app.showsVideo)
        app.toggleVideo()
        XCTAssertEqual(app.findingVideo, "a")
        await searched(app)
        XCTAssertEqual(app.library.song("a")?.videoID, "abcdefghijk")
        XCTAssertEqual(app.player.videoID, "abcdefghijk")
        XCTAssertTrue(app.showsVideo)
        app.player.onRefused("abcdefghijk", true)
        XCTAssertEqual(app.library.song("a")?.videoID, "soundcloud-7", "The song goes back to what it played before")
        XCTAssertEqual(app.library.song("a")?.unplayable, false)
        XCTAssertFalse(app.showsVideo)
    }

    func testImageGoesBackToTheSongItself() async {
        let app = makeApp(results: #"<script>var ytInitialData = {"a":[{"videoRenderer":{"videoId":"abcdefghijk","title":{"runs":[{"text":"The Weeknd - Blinding Lights (Official Video)"}]},"ownerText":{"runs":[{"text":"The Weeknd"}]},"lengthText":{"simpleText":"4:23"}}}]};</script>"#)
        app.play(["a"])
        app.toggleVideo()
        await searched(app)
        XCTAssertEqual(app.player.videoID, "abcdefghijk")
        app.toggleVideo()
        XCTAssertFalse(app.showsVideo)
        XCTAssertEqual(app.player.videoID, "soundcloud-7")
        XCTAssertEqual(app.library.song("a")?.videoID, "soundcloud-7")
        XCTAssertEqual(app.library.song("a")?.duration, 200)
    }

    func testSaysWhenThereIsNone() async {
        let app = makeApp(results: #"<script>var ytInitialData = {"a":[]};</script>"#)
        app.play(["a"])
        app.toggleVideo()
        await searched(app)
        XCTAssertEqual(app.toast, "No music video found")
        XCTAssertEqual(app.library.song("a")?.videoID, "soundcloud-7")
        XCTAssertFalse(app.showsVideo)
    }

    func testAMusicVideoFromAnEarlierDayFallsBackToTheSong() {
        let app = makeApp(results: "")
        app.library.edit("a") { $0.video = "abcdefghijk" }
        app.play(["a"])
        app.player.onRefused("abcdefghijk", true)
        XCTAssertEqual(app.library.song("a")?.videoID, "a")
        XCTAssertEqual(app.library.song("a")?.unplayable, false)
    }

    func testChoices() {
        let app = makeApp(results: "")
        app.library.data.songs["b"] = Song(id: "b", title: "Other", artist: "Band")
        app.play(["b", "a"])
        XCTAssertFalse(app.showsVideo, "Not known yet")
        app.toggleVideo()
        XCTAssertTrue(app.showsVideo)
        app.skip()
        XCTAssertFalse(app.showsVideo, "A tap counts for one song")
        app.videoChoice = .always
        XCTAssertTrue(app.showsVideo)
        app.toggleVideo()
        XCTAssertFalse(app.showsVideo)
        app.videoChoice = .off
        XCTAssertFalse(app.showsVideo)
        app.videoChoice = .automatic
    }
}
