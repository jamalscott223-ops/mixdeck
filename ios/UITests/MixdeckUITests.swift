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
        app.launchArguments = ["-demo"] + extra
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

    private func tab(_ name: String) { app.tabBars.buttons[name].tap() }

    private func labelled(_ format: String, _ value: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label \(format) %@", value)).firstMatch
    }

    /// Taps the switch itself: tapping the words beside it does nothing.
    private func flipAutoDJ() {
        let toggle = app.switches["autoDJSwitch"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }

    /// Pausing folds the mini-player into its small bar, which opens Now Playing.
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
        if !card.isHittable { app.swipeUp() }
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
        tab("Search"); shot("02 Search")
        tab("Library"); shot("03 Library")

        let playlist = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Late Drive'")).firstMatch
        for _ in 0..<3 where !(playlist.exists && playlist.isHittable) { app.swipeUp() }
        playlist.tap()
        XCTAssertTrue(app.buttons["Shuffle"].firstMatch.waitForExistence(timeout: 5))
        shot("04 Playlist")

        tab("Home")
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        shot("05 Settings")
        app.segmentedControls.buttons["Dark"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["Dark"].isSelected)
        shot("22 Settings dark")
        app.segmentedControls.buttons["Automatic"].tap()
        app.navigationBars.buttons.firstMatch.tap()

        app.buttons["Import Playlist"].firstMatch.tap()
        XCTAssertTrue(app.textFields["importField"].waitForExistence(timeout: 5))
        shot("06 Import")
    }

    func testNowPlayingAndQueue() {
        launch()
        playFromHome()
        _ = app.buttons["Pause"].firstMatch.waitForExistence(timeout: 5)
        shot(youTubeRefused ? "07 Mini-player when YouTube refuses" : "07 Mini-player with video")
        openNowPlaying("Invincible")
        shot("08 Now Playing")
        app.segmentedControls.buttons["Queue"].tap()
        XCTAssertTrue(labelled("CONTAINS", "On & On").waitForExistence(timeout: 5), "The queue should list the next song")
        shot("09 Queue")
        app.segmentedControls.buttons["Lyrics"].tap()
        shot("10 Lyrics")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.tabBars.buttons["Home"].waitForExistence(timeout: 5))
    }

    func testDarkMode() {
        launch(["-appearance", "dark"])   // the same setting the Appearance switch saves
        shot("11 Home dark")
        playFromHome()
        openNowPlaying("Invincible")
        shot("12 Now Playing dark")
    }

    func testLargeText() {
        launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        shot("13 Home large text")
        playFromHome()
        openNowPlaying("Invincible")
        shot("14 Now Playing large text")
        XCTAssertTrue(app.buttons["Next song"].firstMatch.exists)
    }

    // MARK: Auto DJ

    func testAutoDJ() {
        launch()
        tab("Auto DJ")
        XCTAssertTrue(labelled("CONTAINS", "Warm-up").waitForExistence(timeout: 5))
        shot("15 Auto DJ off")

        flipAutoDJ()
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
        wait(for: [fewer], timeout: 5)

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

    // MARK: Search without a key, live from YouTube

    func testSearchWithoutAKey() {
        launch()
        tab("Search")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("DEAF KEV Invincible\n")
        // The sample library has this song too, so look for a result that only YouTube has.
        let more = app.buttons["See More on YouTube"]
        let header = app.staticTexts["YouTube"]
        XCTAssertTrue(header.waitForExistence(timeout: 30), "Results should show without a key")
        shot("23 Search results")
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Invincible' AND NOT (label BEGINSWITH 'More for')")).allElementsBoundByIndex.last
        XCTAssertNotNil(result)
        if result?.isHittable == true { result?.tap() }
        XCTAssertTrue(app.buttons["Next song"].firstMatch.waitForExistence(timeout: 20), "The video should open in Mixdeck’s player")
        shot("24 Playing from search")

        for _ in 0..<8 where !(more.exists && more.isHittable) { app.swipeUp() }
        more.tap()
        XCTAssertTrue(app.navigationBars["YouTube"].waitForExistence(timeout: 5))
        _ = app.webViews.links.firstMatch.waitForExistence(timeout: 30)
        shot("25 YouTube page")
    }

    // MARK: Import, live from YouTube

    /// Google's public "Year In Search" playlist, eight videos when this was written.
    private let publicPlaylist = "https://www.youtube.com/playlist?list=PL590L5WQmH8fJ54F369BLDSqIwcs-TCfs"

    func testImportsAPublicYouTubePlaylist() {
        launch()
        app.buttons["Import Playlist"].firstMatch.tap()
        let field = app.textFields["importField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(publicPlaylist)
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
        field.typeText("https://feelthemusi.com/playlist/nck0f")
        let go = app.buttons["importButton"]
        if !go.isHittable { app.swipeUp() }
        go.tap()
        XCTAssertTrue(app.staticTexts["Musi links can’t be read"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Paste a Song List"].exists)
        shot("21 Unsupported link")
    }
}
