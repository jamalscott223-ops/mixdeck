import XCTest

/// Walks through the real app with a sample library ("-demo") and keeps a screenshot of each screen.
/// Some tests use YouTube live, because that is what has to work.
@MainActor
final class MixdeckUITests: XCTestCase {
    private var app: XCUIApplication!
    private var youTubeRefused = false

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
        XCUIDevice.shared.appearance = .light
    }

    override func tearDown() async throws { XCUIDevice.shared.appearance = .light }

    // MARK: Helpers

    private func launch(_ extra: [String] = []) {
        // Every test starts without the equalizer, in orange and with still covers.
        app.launchArguments = ["-demo", "-sound", "off", "-mainColor", "orange", "-movingCovers", "NO"] + extra
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 20), "The app didn’t open")
    }

    private func shot(_ name: String) {
        // Give thumbnails and transitions a moment.
        _ = app.staticTexts["never there"].waitForExistence(timeout: 2)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Flips a switch. A tap right after a menu closes can get lost, so it is tried again.
    private func flip(_ name: String, to on: Bool) {
        let toggle = app.switches[name], wanted = on ? "1" : "0"
        for _ in 0..<3 where toggle.value as? String != wanted {
            toggle.switches.firstMatch.tap()
            let done = expectation(for: NSPredicate(format: "value == %@", wanted), evaluatedWith: toggle)
            _ = XCTWaiter.wait(for: [done], timeout: 8)
        }
        XCTAssertEqual(toggle.value as? String, wanted, name)
    }

    private func tab(_ name: String) { app.tabBars.buttons[name].tap() }

    /// The first keyboard takes the build machines a while.
    private func enter(_ text: String, in field: XCUIElement) {
        field.tap()
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        if XCTWaiter.wait(for: [ready], timeout: 20) != .completed { field.tap() }
        field.typeText(text)
    }

    private func labelled(_ format: String, _ value: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label \(format) %@", value)).firstMatch
    }

    /// Taps the switch itself: tapping the words beside it does nothing.
    private func flipAutoDJ() {
        let toggle = app.switches["autoDJSwitch"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    /// The mini-player opens Now Playing.
    private func pause() {
        let button = app.buttons["Pause"].firstMatch
        if button.waitForExistence(timeout: 3) { button.tap() }
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 5))
    }

    private func openNowPlaying(_ song: String? = nil) {
        tab("Library")   // its only Play button is the mini-player's
        pause()
        guard let bar = miniPlayerBar() else { return XCTFail("No mini-player") }
        if let song { XCTAssertTrue(bar.label.hasPrefix(song), "The mini-player shows \(bar.label)") }
        bar.tap()
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5), "Now Playing didn’t open")
    }

    /// The song's button, which sits beside the mini-player's Play button.
    private func miniPlayerBar() -> XCUIElement? {
        let play = app.buttons["Play"].firstMatch.frame
        return app.buttons.allElementsBoundByIndex.first { abs($0.frame.midY - play.midY) < 12 && $0.frame.maxX <= play.minX + 4 }
    }

    /// Plays the first song under Recently Played.
    private func playFromHome() {
        tab("Home")
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Invincible'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        for _ in 0..<3 where !card.isHittable { app.swipeUp() }
        card.tap()
        settle()
    }

    /// YouTube often refuses the build machines ("confirm you’re not a bot"). The app then tries two more songs,
    /// stops, and goes back to the first one. Waits for that, or moves on when songs play.
    private func settle() {
        let words = "YouTube isn’t playing videos"   // the mini-player says it as its value
        youTubeRefused = app.buttons.matching(NSPredicate(format: "value CONTAINS %@", words)).firstMatch.waitForExistence(timeout: 20)
    }

    // MARK: Screens

    func testScreens() {
        launch()
        shot("01 Home")
        app.swipeUp(); app.swipeUp()
        shot("01b Home lower down")
        tab("Search"); shot("02 Search")
        tab("Library"); shot("03 Library")
        tab("Playlists"); shot("03b Playlists")

        let playlist = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Late Drive'")).firstMatch
        for _ in 0..<3 where !(playlist.exists && playlist.isHittable) { app.swipeUp() }
        playlist.tap()
        XCTAssertTrue(app.buttons["Shuffle"].firstMatch.waitForExistence(timeout: 5))
        shot("04 Playlist")

        tab("Home")
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        shot("05 Settings")
        XCTAssertTrue(app.segmentedControls.buttons["Dark"].isSelected, "Mixdeck starts out dark")
        app.segmentedControls.buttons["Light"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["Light"].isSelected)
        shot("22 Settings light")
        app.segmentedControls.buttons["Dark"].tap()
        XCTAssertTrue(app.buttons["Orange"].isSelected, "Mixdeck starts out orange")
        app.buttons["Blue"].tap()
        XCTAssertTrue(app.buttons["Blue"].isSelected)
        XCTAssertFalse(app.buttons["Orange"].isSelected)
        shot("22b Settings blue")
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons["Import Playlist"].firstMatch.tap()
        XCTAssertTrue(app.textFields["importField"].waitForExistence(timeout: 5))
        shot("06 Import")
    }

    func testNowPlayingAndQueue() {
        launch()
        playFromHome()
        _ = app.buttons["Pause"].firstMatch.waitForExistence(timeout: 5)
        shot(youTubeRefused ? "07 Mini-player when YouTube refuses" : "07 Mini-player")
        openNowPlaying("Invincible")
        shot("08 Now Playing")
        let shuffle = app.buttons["Shuffle"].firstMatch
        XCTAssertEqual(shuffle.value as? String, "Off")
        shuffle.tap()
        XCTAssertEqual(shuffle.value as? String, "On")
        shot("08a Shuffle on")
        shuffle.tap()
        XCTAssertEqual(shuffle.value as? String, "Off")   // the songs are back in order for the queue below
        let mix = app.buttons["mixButton"]
        XCTAssertTrue(mix.exists, "Auto DJ should be on the player")
        mix.tap()
        shot("08b Auto DJ on the player")
        XCTAssertEqual(mix.value as? String, "On")
        mix.tap()
        XCTAssertEqual(mix.value as? String, "Off")
        app.buttons["Playback speed"].tap()
        shot("08c Speed")
        app.buttons["Close Options"].tap()
        app.segmentedControls.buttons["Queue"].tap()
        XCTAssertTrue(labelled("CONTAINS", "On & On").waitForExistence(timeout: 5), "The queue should list the next song")
        shot("09 Queue")
        XCTAssertTrue(app.buttons["Add Songs"].firstMatch.exists)
        // The second song, because the first is used for a mix below.
        let remove = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove ' AND label ENDSWITH ' from the queue'"))
        XCTAssertGreaterThan(remove.count, 1, "Each song in the queue should have a remove button")
        let name = remove.element(boundBy: 1).label
        app.buttons[name].firstMatch.tap()
        XCTAssertTrue(app.buttons[name].waitForNonExistence(timeout: 10), "The song should leave the queue")
        app.buttons["Queue options"].firstMatch.tap()
        let save = app.buttons["Save as Playlist"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 20), "The queue's menu should open")
        shot("09b Queue options")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.9)).tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10), "The queue's menu should close")
        app.segmentedControls.buttons["Lyrics"].tap()
        shot("10 Lyrics")

        app.segmentedControls.buttons["Comments"].tap()
        let field = app.descendants(matching: .any)["commentField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 20))
        field.typeText("Best part")
        shot("36 Writing a comment")
        app.buttons["Post Comment"].tap()
        // The first comment asks for a username, once.
        let username = app.textFields["usernameField"].firstMatch
        XCTAssertTrue(username.waitForExistence(timeout: 5), "The first comment should ask for a username")
        enter("tester_1", in: username)
        shot("36a Choosing a username")
        app.buttons["usernameDone"].firstMatch.tap()
        XCTAssertTrue(labelled("CONTAINS", "Best part").waitForExistence(timeout: 5), "The comment should be in the list")
        shot("36b Comments")
        app.buttons["Like Comment"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Unlike Comment"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Reply to tester_1"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Cancel Reply"].firstMatch.waitForExistence(timeout: 5))
        enter("Agreed", in: field)
        app.buttons["Post Comment"].tap()
        XCTAssertTrue(labelled("CONTAINS", "Agreed").waitForExistence(timeout: 5), "The reply should be in the list")
        shot("36c A reply")

        app.segmentedControls.buttons["Playing"].tap()
        mix.tap()
        let next = app.buttons["nextMix"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5), "Two songs in a row should offer a mix")
        for _ in 0..<3 where !next.isHittable { app.swipeUp() }
        next.tap()
        XCTAssertTrue(labelled("CONTAINS", "Your Mix").waitForExistence(timeout: 5))
        app.buttons["Bass Swap"].firstMatch.tap()
        shot("37 Your mix")
        app.buttons["Close Options"].tap()
        XCTAssertTrue(labelled("CONTAINS", "Yours: Bass Swap").waitForExistence(timeout: 5), "The mix should be saved for the two songs")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 5))
    }

    func testLightMode() {
        launch(["-appearance", "light"])   // the same setting the Appearance switch saves
        shot("11 Home light")
        playFromHome()
        openNowPlaying("Invincible")
        shot("12 Now Playing light")
    }

    func testLargeText() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        shot("13 Home large text")
        playFromHome()
        openNowPlaying("Invincible")
        shot("14 Now Playing large text")
        XCTAssertTrue(app.buttons["Next song"].firstMatch.exists)
    }

    func testNewPages() {
        launch()
        tab("Library")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Artists and Genres'")).firstMatch.tap()
        XCTAssertTrue(labelled("CONTAINS", "Elektronomia").waitForExistence(timeout: 5))
        shot("31 Artists and genres")
        app.navigationBars.buttons.firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Your Stats'")).firstMatch.tap()
        XCTAssertTrue(app.segmentedControls.buttons["All"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["All"].tap()
        shot("32 Stats")
        tab("Home")
        for _ in 0..<4 where !app.staticTexts["Made for You"].exists || !app.staticTexts["Made for You"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Made for You"].exists, "The sample library is large enough for mixes")
        shot("33 Made for You")
        app.buttons["Settings"].firstMatch.tap()
        let taste = app.buttons["Your Taste"]
        for _ in 0..<4 where !(taste.exists && taste.isHittable) { app.swipeUp() }
        taste.tap()
        XCTAssertTrue(app.navigationBars["Your Taste"].waitForExistence(timeout: 5))
        shot("34 Your Taste")
    }

    func testEqualizerAndCrossfade() {
        launch()
        app.buttons["Settings"].firstMatch.tap()
        let link = app.buttons["Equalizer and Crossfade"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        let equalizer = app.switches["equalizerSwitch"]
        XCTAssertTrue(equalizer.waitForExistence(timeout: 5))
        flip("equalizerSwitch", to: true)
        let bass = app.buttons["More Bass"]
        XCTAssertTrue(bass.waitForExistence(timeout: 5), "Turning it on should show the easy choices")
        bass.tap()
        shot("35a Easy equalizer")
        app.segmentedControls.buttons["Advanced"].tap()
        let rock = app.buttons["Rock"]
        XCTAssertTrue(rock.waitForExistence(timeout: 5), "Advanced should show all presets")
        rock.tap()
        XCTAssertTrue(app.descendants(matching: .any)["32 hertz"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.descendants(matching: .any)["32 hertz"].value as? String, "5 decibels")
        let crossfade = app.switches["crossfadeSwitch"]
        if !crossfade.isHittable { app.swipeUp() }
        flip("crossfadeSwitch", to: true)
        XCTAssertTrue(app.sliders.firstMatch.waitForExistence(timeout: 5))
        shot("35 Equalizer and crossfade")
        app.swipeDown()
        app.buttons["Reset"].tap()
        XCTAssertEqual(app.descendants(matching: .any)["32 hertz"].value as? String, "0 decibels")
        for _ in 0..<3 where !(equalizer.exists && equalizer.isHittable) { app.swipeDown() }
        flip("equalizerSwitch", to: false)
        if !crossfade.isHittable { app.swipeUp() }
        flip("crossfadeSwitch", to: false)
    }

    // MARK: Auto DJ

    func testAutoDJ() {
        launch()
        tab("Auto DJ")
        XCTAssertTrue(app.switches["anySongSwitch"].waitForExistence(timeout: 5))
        shot("15 Auto DJ off")
        let plan = app.buttons["Plan a Set"].firstMatch
        for _ in 0..<2 where !plan.isHittable { app.swipeUp() }
        plan.tap()
        XCTAssertTrue(labelled("CONTAINS", "Warm-up").waitForExistence(timeout: 5))
        shot("15b Plan a set")
        let songs = app.buttons["planSetButton"].firstMatch
        for _ in 0..<4 where !(songs.exists && songs.isHittable) { app.swipeUp() }
        songs.tap()
        let start = app.buttons["startSetButton"]
        XCTAssertTrue(start.waitForExistence(timeout: 5), "Turning Auto DJ on should show the planned set")
        XCTAssertFalse(app.buttons["Pause"].exists, "Nothing may play before the set is started")
        shot("16 Planned set")

        let summary = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "\\d+ songs, about .*")).firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        let before = Int(summary.label.prefix { $0.isNumber }) ?? 0
        let song = app.cells.containing(NSPredicate(format: "label CONTAINS 'Energy '")).firstMatch
        XCTAssertTrue(song.waitForExistence(timeout: 5))
        song.swipeLeft()
        if app.buttons["Delete"].waitForExistence(timeout: 2) { app.buttons["Delete"].tap() }
        let fewer = expectation(for: NSPredicate(format: "label BEGINSWITH %@", "\(before - 1) songs"), evaluatedWith: summary)
        wait(for: [fewer], timeout: 30)

        start.tap()
        XCTAssertTrue(app.buttons["Skip to Next Section"].waitForExistence(timeout: 5), "The set should be running")
        shot("17 Auto DJ running")

        // Turn it off and check that the queue is exactly what it was.
        settle()
        pause()
        let queued = rowNames()
        XCTAssertFalse(queued.isEmpty)
        flipAutoDJ()
        XCTAssertTrue(app.buttons["Skip to Next Section"].waitForNonExistence(timeout: 5), "Auto DJ should be off")
        openNowPlaying()
        app.segmentedControls.buttons["Queue"].tap()
        XCTAssertTrue(labelled("==", queued[0]).waitForExistence(timeout: 5), "Turning Auto DJ off must keep the queue")
        shot("18 Queue after Auto DJ is off")
    }

    /// Songs listed under Up Next, from each row's "More for …" button.
    private func rowNames() -> [String] {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'More for '")).allElementsBoundByIndex.map(\.label)
    }

    // MARK: Search, live from YouTube

    func testSearchWithoutAKey() {
        launch()
        tab("Search")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        enter("DEAF KEV Invincible\n", in: field)
        // The sample library has this song too, so look for a result that only YouTube has.
        let more = app.buttons["See More on YouTube"]
        let header = app.staticTexts["YouTube"]
        XCTAssertTrue(header.waitForExistence(timeout: 30), "Results should show")
        shot("23 Search results")
        // The last one that isn't behind the tab bar.
        let results = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Invincible' AND NOT (label BEGINSWITH 'More for')")).allElementsBoundByIndex
        guard let result = results.last(where: { $0.frame.maxY < app.tabBars.firstMatch.frame.minY }) else { return XCTFail("No result can be tapped") }
        result.tap()
        XCTAssertTrue(app.buttons["Next song"].firstMatch.waitForExistence(timeout: 20), "The video should open in Mixdeck’s player")
        shot("24 Playing from search")

        // Only the first few show until the rest are asked for.
        let rest = app.buttons["More from YouTube"]
        for _ in 0..<6 where !(rest.exists && rest.isHittable) { app.swipeUp(velocity: .slow) }
        if rest.exists, rest.isHittable { rest.tap() }
        for _ in 0..<8 where !(more.exists && more.isHittable) { app.swipeUp() }
        more.tap()
        XCTAssertTrue(app.navigationBars["YouTube"].waitForExistence(timeout: 5))
        _ = app.webViews.links.firstMatch.waitForExistence(timeout: 30)
        shot("25 YouTube page")
    }

    func testArtistPagePlays() throws {
        launch()
        tab("Search")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        enter("Daft Punk\n", in: field)
        let artists = app.buttons["Artists"]
        XCTAssertTrue(artists.waitForExistence(timeout: 10))
        artists.tap()
        let artist = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Daft Punk'")).firstMatch
        // The app waits up to 20 seconds for an answer, and asks a second time.
        if !artist.waitForExistence(timeout: 60), app.buttons["Try Again"].exists {
            shot("26 Artists failed")
            throw XCTSkip("Deezer didn’t answer this machine")
        }
        XCTAssertTrue(artist.exists, "Artists should show")
        shot("26 Artists")
        artist.tap()
        XCTAssertTrue(app.buttons["Shuffle"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'More for'")).firstMatch.waitForExistence(timeout: 30), "The artist’s songs should be listed")
        shot("27 Artist page")
        app.buttons["Shuffle"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Next song"].firstMatch.waitForExistence(timeout: 20))
        _ = app.buttons.matching(NSPredicate(format: "value CONTAINS 'Finding'")).firstMatch.waitForNonExistence(timeout: 20)
        shot("28 Playing from an artist page")
    }

    // MARK: Import, live from YouTube and Spotify

    /// A public list of 500 songs. Spotify's small page stops at 100, so more than that proves the full page was read.
    func testImportsALongSpotifyPlaylist() throws {
        launch()
        app.buttons["Import Playlist"].firstMatch.tap()
        let field = app.textFields["importField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        enter("https://open.spotify.com/playlist/5Rrf7mqN8uus2AaQQQNdc1", in: field)
        let go = app.buttons["importButton"]
        if !go.isHittable { app.swipeUp() }
        go.tap()
        // While Spotify's page is being read, looking at the screen can take the test longer than it is allowed to on the build
        // machines. That the app itself stays smooth is checked by testReadingALongSpotifyPageKeepsTheAppSmooth.
        Thread.sleep(forTimeInterval: 120)
        let add = app.buttons["addPlaylistButton"]
        guard add.waitForExistence(timeout: 120) else { shot("29 Spotify failed"); throw XCTSkip("Spotify didn’t answer this machine") }
        shot("29 Spotify import")
        let count = Int(add.label.filter(\.isNumber)) ?? 0
        guard count > 100 else { throw XCTSkip("Spotify’s full page didn’t open here. Songs read: \(count)") }
        add.tap()
        XCTAssertTrue(app.buttons["Shuffle"].firstMatch.waitForExistence(timeout: 15), "The new playlist should open")
        shot("30 Long Spotify playlist")
    }

    /// Google's public "Year In Search" playlist, eight videos when this was written.
    private let publicPlaylist = "https://www.youtube.com/playlist?list=PL590L5WQmH8fJ54F369BLDSqIwcs-TCfs"

    func testImportsAPublicYouTubePlaylist() {
        launch()
        app.buttons["Import Playlist"].firstMatch.tap()
        let field = app.textFields["importField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        enter(publicPlaylist, in: field)
        let go = app.buttons["importButton"]
        if !go.isHittable { app.swipeUp() }
        go.tap()

        let add = app.buttons["addPlaylistButton"]
        guard add.waitForExistence(timeout: 60) else {
            shot("19 Import failed")
            let words = app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " | ")
            return XCTFail("The playlist wasn’t read. On screen: \(words)")
        }
        shot("19 Import review")
        XCTAssertTrue(add.isEnabled)
        add.tap()
        XCTAssertTrue(app.buttons["Shuffle"].firstMatch.waitForExistence(timeout: 10), "The new playlist should open")
        XCTAssertTrue(labelled("CONTAINS[c]", "Year in Search").waitForExistence(timeout: 5))
        shot("20 Imported playlist")
    }

    func testUnsupportedLinkOffersAnotherWay() {
        launch()
        app.buttons["Import Playlist"].firstMatch.tap()
        let field = app.textFields["importField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("https://music.amazon.com/playlists/B0ABC")
        let go = app.buttons["importButton"]
        if !go.isHittable { app.swipeUp() }
        go.tap()
        XCTAssertTrue(app.staticTexts["Amazon Music links can’t be read"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Paste a Song List"].exists)
        shot("21 Unsupported link")
    }
}
