import XCTest
@testable import Mixdeck

/// SoundCloud's part of Search. The results page is cut down from a real one. The song pages are written by hand with the fields Mixdeck reads.
final class SearchTests: XCTestCase {
    private let results = """
    <noscript><ul>
        <li><a href="/search">Search for Everything</a></li>
        <li><a href="/search/sounds">Search for Tracks</a></li>
        <li><a href="/search/sets">Search for Playlists</a></li>
    </ul>
      <ul>
          <li><h2><a href="/artist/night-drive">Night Drive</a></h2></li>
          <li><h2><a href="/artist">Artist</a></h2></li>
          <li><h2><a href="/artist/sets/album">Album</a></h2></li>
          <li><h2><a href="/user-1234/artist-night_drive">Artist - Night Drive (slowed &amp; reverb)</a></h2></li>
          <li><h2><a href="/artist/night-drive">Night Drive</a></h2></li>
      </ul>
    </noscript>
    """

    private func page(_ id: Int, _ title: String, policy: String = "ALLOW", embeds: String = "all") -> String {
        #"<script>window.__sc_hydration = [{"hydratable":"features","data":{}},{"hydratable":"sound","data":{"id":\#(id),"title":"\#(title)","duration":30000,"full_duration":181500,"policy":"\#(policy)","embeddable_by":"\#(embeds)","artwork_url":"https://i1.sndcdn.com/artworks-x-large.jpg","user":{"username":"Artist"}}}];</script>"#
    }
    private func links(_ names: String...) -> [URL] { names.compactMap { URL(string: "https://soundcloud.com/artist/\($0)") } }

    func testSoundCloudResultsAreRead() async throws {
        let web = FakeWeb { [results] _ in (200, results) }
        let found = try await Catalog(send: web.send).soundCloudSongs("night drive")
        XCTAssertEqual(found.map(\.absoluteString), ["https://soundcloud.com/artist/night-drive", "https://soundcloud.com/user-1234/artist-night_drive"],
                       "Only songs, each once, in SoundCloud's order")
        XCTAssertEqual(web.urls.first?.absoluteString, "https://soundcloud.com/search/sounds?q=night%20drive")
        let lists = try await Catalog(send: web.send).soundCloudPlaylists("night drive")
        XCTAssertEqual(lists.map(\.link), ["https://soundcloud.com/artist/sets/album"])
        XCTAssertEqual(lists.first?.detail, "artist")
    }

    func testNothingFoundIsNotAFault() async throws {
        let empty = FakeWeb { _ in (200, #"<ul><li><a href="/search/sounds">Search for Tracks</a></li></ul><ul></ul>"#) }
        let none = try await Catalog(send: empty.send).soundCloudSongs("zzz")
        XCTAssertTrue(none.isEmpty)
        let other = FakeWeb { _ in (200, "<html>Something else</html>") }
        do {
            _ = try await Catalog(send: other.send).soundCloudSongs("zzz")
            XCTFail("A page that can’t be read is not the same as no results")
        } catch { XCTAssertTrue(error is AppError) }
    }

    func testSongsAreReadInOrderWithoutPreviews() async throws {
        let web = FakeWeb { [self] url in
            switch url.lastPathComponent {
            case "one": return (200, page(11, "One"))
            case "preview": return (200, page(12, "Preview", policy: "SNIP"))
            case "blocked": return (200, page(13, "Blocked", policy: "BLOCK"))
            case "kept": return (200, page(14, "Kept", embeds: "none"))
            case "gone": return (404, "")
            default: return (200, page(15, "Singer - Two", policy: "MONETIZE"))
            }
        }
        let songs = try await Catalog(send: web.send).soundCloudSongs(at: links("one", "preview", "blocked", "kept", "gone", "two"))
        XCTAssertEqual(songs.map(\.soundCloud), [SoundCloud.id(11), SoundCloud.id(15)])
        XCTAssertEqual(songs.map(\.title), ["One", "Two"])
        XCTAssertEqual(songs.map(\.artist), ["Artist", "Singer"])
        XCTAssertEqual(songs.first?.duration, 181.5)
        XCTAssertEqual(songs.first?.art?.absoluteString, "https://i1.sndcdn.com/artworks-x-t300x300.jpg")
    }

    func testSongsThatCannotBeReadAtAllAreAProblem() async throws {
        let web = FakeWeb { _ in (404, "") }
        do {
            _ = try await Catalog(send: web.send).soundCloudSongs(at: links("one", "two"))
            XCTFail("The reading should fail")
        } catch { XCTAssertTrue(error is AppError) }
    }

    @MainActor
    func testASongPickedOnSoundCloudPlaysThere() throws {
        let art = URL(string: "https://i1.sndcdn.com/a-t300x300.jpg")
        let track = ImportedTrack(title: "One", artist: "Artist", duration: 181, art: art, soundCloud: SoundCloud.id(11))
        let new = try XCTUnwrap(Library.song(onSoundCloud: track, known: [:]))
        XCTAssertEqual(new.videoID, SoundCloud.id(11))
        XCTAssertTrue(new.isOnSoundCloud)
        XCTAssertEqual(new.thumbnail, art)
        var liked = new
        liked.liked = true
        XCTAssertEqual(Library.song(onSoundCloud: track, known: [liked.id: liked])?.liked, true, "A song the user has keeps what is known about it")
        XCTAssertNil(Library.song(onSoundCloud: ImportedTrack(title: "Two", artist: "Artist"), known: [:]))
    }
}
