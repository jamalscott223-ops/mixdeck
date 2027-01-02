import XCTest
@testable import Mixdeck

/// A small comment server in memory. It answers as the schema in docs/comments-server.sql would.
private final class CommentWeb {
    struct Asked { let method: String; let path: String; let query: String; let body: [String: Any]; let token: String? }
    private(set) var asked: [Asked] = []
    var isOffline = false
    /// What a path answers instead of the usual. Nil is the usual.
    var reply: (Asked) -> (Int, String)? = { _ in nil }
    var rows: [[String: Any]] = []
    private var tokens = 0

    var send: HTTPSend {
        { [self] request in
            if isOffline { throw AppError.offline }
            let url = request.url!
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            let token = request.value(forHTTPHeaderField: "Authorization")?.replacingOccurrences(of: "Bearer ", with: "")
            XCTAssertEqual(request.value(forHTTPHeaderField: "apikey"), "public")
            let ask = Asked(method: request.httpMethod ?? "", path: url.path(), query: url.query() ?? "", body: body, token: token)
            asked.append(ask)
            let (status, text) = reply(ask) ?? usual(ask)
            return (Data(text.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func usual(_ ask: Asked) -> (Int, String) {
        if ask.path.hasPrefix("/auth/v1/") {
            tokens += 1
            return (200, #"{"access_token":"t\#(tokens)","refresh_token":"r\#(tokens)","expires_in":3600,"user":{"id":"me"}}"#)
        }
        if ask.path == "/rest/v1/rpc/song_comments" {
            return (200, String(decoding: (try? JSONSerialization.data(withJSONObject: rows)) ?? Data(), as: UTF8.self))
        }
        return (ask.method == "POST" ? 201 : 204, "")
    }

    func count(_ method: String, _ path: String) -> Int { asked.filter { $0.method == method && $0.path == path }.count }
    func last(_ path: String) -> Asked? { asked.last { $0.path == path } }

    static func row(_ id: UUID = UUID(), _ text: String, at: Double = 10, parent: UUID? = nil, by name: String = "ann", likes: Int = 0, liked: Bool = false, mine: Bool = false) -> [String: Any] {
        var row: [String: Any] = ["id": id.uuidString.lowercased(), "at_seconds": at, "body": text, "created": 1_800_000_000.5, "author": "id-" + name,
                                  "username": name, "likes": likes, "liked": liked, "mine": mine]
        if let parent { row["parent"] = parent.uuidString.lowercased() } else { row["parent"] = NSNull() }
        return row
    }
}

@MainActor
final class CommentTests: XCTestCase {
    private let id = "dQw4w9WgXcQ"
    private let comments = "/rest/v1/comments"
    private let rpc = "/rest/v1/rpc/song_comments"
    private var song: Song { Song(id: id, title: "Song", artist: "Band") }

    private func makeLibrary() -> Library {
        let library = Library(file: URL.temporaryDirectory.appending(path: "comments-\(UUID().uuidString)").appending(path: "library.json"))
        library.data.songs[id] = song
        return library
    }
    private func makeServer(_ web: CommentWeb, _ session: CommentServer.Session? = nil) throws -> CommentServer {
        let server = try XCTUnwrap(CommentServer(url: "https://example.supabase.co/", key: "public", session: session, keeps: false))
        server.send = web.send
        return server
    }
    private func makeBook(_ web: CommentWeb, name: String = "me") throws -> (CommentBook, Library, CommentServer) {
        let library = makeLibrary(), server = try makeServer(web)
        library.data.username = name
        let book = CommentBook(library: library, server: server)
        book.order = .newest
        return (book, library, server)
    }

    // MARK: On the phone only

    func testOldCommentsStillOpen() throws {
        let old = #"{"songs":{"a":{"id":"a","title":"One"}},"comments":{"a":[{"id":"00000000-0000-0000-0000-000000000001","at":61,"text":"Here","date":1000}]}}"#
        let data = try JSONDecoder().decode(Snapshot.self, from: Data(old.utf8))
        let comment = try XCTUnwrap(data.comments["a"]?.first)
        XCTAssertEqual(comment.text, "Here")
        XCTAssertEqual(comment.at, 61)
        XCTAssertEqual(comment.date, Date(timeIntervalSinceReferenceDate: 1000))
        XCTAssertNil(comment.author)
        XCTAssertFalse(comment.isShared, "What was written for the user alone stays that way")
        XCTAssertEqual(data.username, "")
    }

    func testWithoutAServerEverythingStaysHere() async throws {
        let library = makeLibrary(), book = CommentBook(library: library, server: nil)
        XCTAssertFalse(book.isShared)
        book.add(" First \n", to: id, at: 30)
        book.add("   ", to: id, at: 30)
        let top = try XCTUnwrap(book.comments(on: id).first)
        XCTAssertEqual(top.text, "First")
        book.add("Reply", to: id, at: 99, answering: top)
        let reply = try XCTUnwrap(book.comments(on: id).first { $0.parent != nil })
        XCTAssertEqual(reply.at, 30, "A reply belongs to the same moment")
        book.add("Deeper", to: id, at: 99, answering: reply)
        XCTAssertEqual(CommentThread.threads(book.comments(on: id), .newest).first?.replies.map(\.text), ["Reply", "Deeper"], "Replies are one level deep")
        book.toggleLike(top, on: id)
        XCTAssertEqual(book.comments(on: id).first { $0.id == top.id }?.likes, 1)
        book.change(top.id, on: id, to: "Changed")
        XCTAssertEqual(book.comments(on: id).first { $0.id == top.id }?.text, "Changed")
        book.delete(top.id, on: id)
        XCTAssertTrue(book.comments(on: id).isEmpty, "Replies go with their comment")
        XCTAssertNil(library.data.comments[id])
        XCTAssertTrue(library.data.unsentComments.isEmpty)
        let problem = await book.setUsername("no spaces")
        XCTAssertEqual(problem, Username.rule)
        let fine = await book.setUsername("@Dj_1.x")
        XCTAssertNil(fine)
        XCTAssertEqual(book.username, "Dj_1.x")
    }

    func testUsernames() {
        for name in ["ab", "Dj_1.x", String(repeating: "a", count: 20)] { XCTAssertEqual(Username.tidy(name), name) }
        for name in ["", "a", "__", "two words", "é2", "a-b", String(repeating: "a", count: 21)] { XCTAssertNil(Username.tidy(name), name) }
        XCTAssertEqual(Username.initial("_ann"), "A")
        XCTAssertEqual(Username.hue("Ann"), Username.hue("ann"))
    }

    func testMarksAndOrder() {
        let a = SongComment(at: 10, text: "a", date: Date(timeIntervalSince1970: 3)), b = SongComment(at: 11, text: "b", date: Date(timeIntervalSince1970: 1), likes: 4)
        let c = SongComment(at: 90, text: "c", date: Date(timeIntervalSince1970: 2)), reply = SongComment(at: 50, text: "r", parent: a.id), late = SongComment(at: 200, text: "late")
        let all = [a, b, c, reply, late]
        XCTAssertEqual(SongComment.marks(all, length: 100, slots: 10).map(\.text), ["b", "c"])
        XCTAssertEqual(SongComment.marks(all, length: 0, slots: 10), [])
        XCTAssertEqual(CommentThread.threads([a, b, c, reply], .newest).map(\.top.text), ["a", "c", "b"])
        XCTAssertEqual(CommentThread.threads([a, b, c, reply], .time).map(\.top.text), ["a", "b", "c"])
        XCTAssertNil(SongComment.current(all, at: 51), "Replies don’t pop up")
    }

    func testSongsAreKnownByTheirVideo() {
        XCTAssertEqual(song.sharedID, id)
        var other = Song(id: Song.elsewhereID(title: "A", artist: "B"), title: "A", artist: "B")
        XCTAssertNil(other.sharedID)
        other.video = SoundCloud.id(7)
        XCTAssertEqual(other.sharedID, "soundcloud-7")
    }

    // MARK: With a server

    func testNotConfigured() {
        XCTAssertNil(CommentServer(url: "", key: "", keeps: false))
        XCTAssertNil(CommentServer(url: "https://example.supabase.co", key: "", keeps: false))
        XCTAssertNil(CommentServer(url: "http://example.supabase.co", key: "public", keeps: false))
        XCTAssertNil(CommentServer(url: "https://example.supabase.co", key: "sb_secret_x", keeps: false), "A secret key must never be in the app")
    }

    func testLoading() async throws {
        let web = CommentWeb(), (book, library, _) = try makeBook(web), top = UUID()
        web.rows = [CommentWeb.row(top, "Drop!", likes: 3, liked: true), CommentWeb.row("Yes", parent: top, by: "bob"), CommentWeb.row("Mine", mine: true)]
        XCTAssertTrue(book.isWaiting(for: id))
        await book.load(song)
        XCTAssertFalse(book.isWaiting(for: id))
        let all = book.comments(on: id)
        XCTAssertEqual(all.count, 3)
        let first = try XCTUnwrap(all.first { $0.id == top })
        XCTAssertEqual(first.author, SongComment.Person(id: "id-ann", name: "ann"))
        XCTAssertEqual(first.likes, 3)
        XCTAssertTrue(first.isLiked)
        XCTAssertNil(all.first { $0.text == "Mine" }?.author)
        XCTAssertFalse(book.hasMore(on: id))
        let ask = try XCTUnwrap(web.last(rpc))
        XCTAssertEqual(ask.body["p_song"] as? String, id)
        XCTAssertNil(ask.token, "Reading needs no account")
        XCTAssertEqual(web.asked.count, 1)
        XCTAssertNil(library.data.comments[id], "Other people’s comments aren’t saved")
        await book.load(song, ifOlderThan: 60)
        XCTAssertEqual(web.asked.count, 1, "They were read a moment ago")

        book.block(SongComment.Person(id: "id-ann", name: "ann"))
        XCTAssertEqual(book.comments(on: id).map(\.text), ["Mine"], "Replies to a blocked person’s comment go with it")
        book.unblock(SongComment.Person(id: "id-ann", name: "ann"))
        XCTAssertEqual(book.comments(on: id).count, 3)
    }

    func testLongLists() async throws {
        let web = CommentWeb(), (book, _, _) = try makeBook(web)
        web.rows = (0..<CommentServer.page).map { CommentWeb.row("\($0)") }
        await book.load(song)
        XCTAssertTrue(book.hasMore(on: id))
        web.rows = [CommentWeb.row("last")]
        await book.load(song, more: true)
        XCTAssertEqual(web.last(rpc)?.body["p_skip"] as? Int, CommentServer.page)
        XCTAssertEqual(book.comments(on: id).count, CommentServer.page + 1)
        XCTAssertFalse(book.hasMore(on: id))
    }

    func testPostingMakesAnAccountAndAName() async throws {
        let web = CommentWeb(), (book, library, server) = try makeBook(web)
        await book.load(song)
        book.add("Nice", to: id, at: 12)
        XCTAssertEqual(book.comments(on: id).map(\.text), ["Nice"], "It shows at once")
        await book.send()
        XCTAssertEqual(web.asked.map(\.path), [rpc, "/auth/v1/signup", "/rest/v1/rpc/set_username", comments])
        XCTAssertEqual(server.session?.name, "me")
        let sent = try XCTUnwrap(web.last(comments))
        XCTAssertEqual(sent.token, "t1")
        XCTAssertEqual(Set(sent.body.keys), ["id", "song", "at_seconds", "body"], "Nothing else is sent")
        XCTAssertEqual(sent.body["body"] as? String, "Nice")
        XCTAssertTrue(library.data.unsentComments.isEmpty)
        XCTAssertEqual(book.comments(on: id).count, 1)

        book.add("Again", to: id, at: 20)
        await book.send()
        XCTAssertEqual(web.count("POST", "/auth/v1/signup"), 1)
        XCTAssertEqual(web.count("POST", "/rest/v1/rpc/set_username"), 1)
    }

    func testRepliesLikesEditsReportsAndDeleting() async throws {
        let web = CommentWeb(), (book, library, _) = try makeBook(web), top = UUID()
        web.rows = [CommentWeb.row(top, "Drop!", at: 40, likes: 1)]
        await book.load(song)
        let theirs = try XCTUnwrap(book.comments(on: id).first)
        book.add("@ann yes", to: id, at: 3, answering: theirs)
        await book.send()
        XCTAssertEqual(web.last(comments)?.body["parent"] as? String, top.uuidString.lowercased())
        XCTAssertEqual(web.last(comments)?.body["at_seconds"] as? Double, 40)

        book.toggleLike(theirs, on: id)
        XCTAssertEqual(book.comments(on: id).first { $0.id == top }?.likes, 2)
        await book.send()
        XCTAssertEqual(web.count("POST", "/rest/v1/likes"), 1)
        let liked = try XCTUnwrap(book.comments(on: id).first { $0.id == top })
        XCTAssertTrue(liked.isLiked)
        XCTAssertEqual(liked.likes, 2, "Counted once")
        book.toggleLike(liked, on: id)
        await book.send()
        XCTAssertEqual(web.last("/rest/v1/likes")?.method, "DELETE")
        XCTAssertEqual(web.last("/rest/v1/likes")?.query, "comment=eq." + top.uuidString.lowercased())
        XCTAssertEqual(book.comments(on: id).first { $0.id == top }?.likes, 1)

        let mine = try XCTUnwrap(book.comments(on: id).first { $0.author == nil })
        book.change(mine.id, on: id, to: "@ann no")
        await book.send()
        XCTAssertEqual(web.last(comments)?.method, "PATCH")
        XCTAssertEqual(web.last(comments)?.body["body"] as? String, "@ann no")
        XCTAssertEqual(book.comments(on: id).first { $0.id == mine.id }?.text, "@ann no")
        book.change(top, on: id, to: "Not mine")
        XCTAssertTrue(library.data.unsentComments.isEmpty, "Only one’s own can be changed")
        book.delete(mine.id, on: id)
        await book.send()
        XCTAssertEqual(web.last(comments)?.body["deleted"] as? Bool, true)
        XCTAssertEqual(book.comments(on: id).map(\.id), [top])

        book.report(theirs, on: id)
        XCTAssertTrue(book.comments(on: id).isEmpty, "Gone at once for whoever reports it")
        await book.send()
        XCTAssertEqual(web.count("POST", "/rest/v1/reports"), 1)
        XCTAssertTrue(book.comments(on: id).isEmpty)
    }

    func testOfflineCommentsWait() async throws {
        let web = CommentWeb(), (book, library, _) = try makeBook(web)
        web.isOffline = true
        book.add("Later", to: id, at: 12)
        book.add("Never mind", to: id, at: 13)
        await book.send()
        XCTAssertTrue(book.isOffline)
        XCTAssertEqual(library.data.unsentComments.map(\.kind), [.post, .post])
        let all = book.comments(on: id)
        XCTAssertEqual(all.map(\.text), ["Later", "Never mind"])
        XCTAssertTrue(book.isUnsent(all[0]))
        book.change(all[0].id, on: id, to: "Now")
        book.delete(all[1].id, on: id)
        XCTAssertEqual(library.data.unsentComments.count, 1, "The server never has to hear about these two changes")

        let saved = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(library.data))
        XCTAssertEqual(saved.unsentComments, library.data.unsentComments, "They survive closing the app")

        web.isOffline = false
        await book.send()
        XCTAssertFalse(book.isOffline)
        XCTAssertTrue(library.data.unsentComments.isEmpty)
        XCTAssertEqual(web.count("POST", comments), 1)
        XCTAssertEqual(web.last(comments)?.body["body"] as? String, "Now")
    }

    func testAnswerThatGotLostIsNotPostedTwice() async throws {
        let web = CommentWeb(), (book, library, _) = try makeBook(web)
        web.reply = { $0.path == "/rest/v1/comments" ? (409, #"{"code":"23505","message":"duplicate key"}"#) : nil }
        book.add("Once", to: id, at: 1)
        await book.send()
        XCTAssertTrue(library.data.unsentComments.isEmpty)
        XCTAssertEqual(library.data.comments[id]?.first?.isShared, true)
    }

    func testTooFastWaitsAndRefusedStaysHere() async throws {
        let web = CommentWeb(), (book, library, _) = try makeBook(web)
        var said: [String] = []
        book.say = { said.append($0) }
        web.reply = { $0.path == "/rest/v1/comments" ? (429, #"{"code":"PT429","message":"Too fast"}"#) : nil }
        book.add("Eleven", to: id, at: 1)
        await book.send()
        XCTAssertEqual(library.data.unsentComments.count, 1)
        web.reply = { $0.path == "/rest/v1/comments" ? (400, #"{"code":"23514","message":"check"}"#) : nil }
        await book.send()
        XCTAssertTrue(library.data.unsentComments.isEmpty)
        XCTAssertEqual(book.comments(on: id).first?.isShared, false, "The words aren’t lost")
        XCTAssertEqual(said.count, 1)
    }

    func testTakenNames() async throws {
        let web = CommentWeb(), (book, library, _) = try makeBook(web, name: "")
        web.reply = { $0.path.hasSuffix("set_username") && $0.body["p_name"] as? String == "ann" ? (409, #"{"code":"23505"}"#) : nil }
        let problem = await book.setUsername("ann")
        XCTAssertNotNil(problem)
        XCTAssertEqual(book.username, "")
        // Chosen without a connection, and taken when it comes back.
        library.data.username = "ann"
        book.add("Hi", to: id, at: 1)
        await book.send()
        XCTAssertTrue(book.nameIsTaken)
        XCTAssertEqual(library.data.unsentComments.count, 1)
        let fine = await book.setUsername("ann2")
        XCTAssertNil(fine)
        await book.send()
        XCTAssertFalse(book.nameIsTaken)
        XCTAssertTrue(library.data.unsentComments.isEmpty)
    }

    func testTokenIsRenewedOnce() async throws {
        let web = CommentWeb()
        let old = CommentServer.Session(access: "old", refresh: "r", expires: .distantPast, name: "me"), server = try makeServer(web, old)
        async let one: Void = server.like(UUID(), true)
        async let two: Void = server.like(UUID(), true)
        _ = try await (one, two)
        XCTAssertEqual(web.count("POST", "/auth/v1/token"), 1, "A refresh token works only once")
        XCTAssertEqual(web.last("/auth/v1/token")?.body["refresh_token"] as? String, "r")
        XCTAssertEqual(server.session?.name, "me")

        // Refused although it looked fresh.
        web.reply = { $0.token == "t1" ? (401, #"{"code":"PGRST303"}"#) : nil }
        try await server.like(UUID(), true)
        XCTAssertEqual(server.session?.access, "t2")
        XCTAssertEqual(web.count("POST", "/auth/v1/signup"), 0)
    }

    func testAccountIsOnlyGivenUpWhenItIsGone() async throws {
        let web = CommentWeb()
        let old = CommentServer.Session(access: "old", refresh: "r", expires: .distantPast, name: "me"), server = try makeServer(web, old)
        web.reply = { $0.path == "/auth/v1/token" ? (503, "") : nil }
        do { try await server.like(UUID(), true); XCTFail("Expected an error") } catch { XCTAssertEqual(error as? CommentServer.Problem, .busy) }
        XCTAssertEqual(server.session, old)
        web.reply = { $0.path == "/auth/v1/token" ? (400, #"{"code":400,"error_code":"refresh_token_not_found","msg":"Invalid Refresh Token"}"#) : nil }
        try await server.like(UUID(), true)
        XCTAssertEqual(web.count("POST", "/auth/v1/signup"), 1)
        XCTAssertNil(server.session?.name, "The new account has to take a username first")
    }

    func testOlderCommentsAreSharedOnlyWhenAsked() async throws {
        let web = CommentWeb(), (book, library, _) = try makeBook(web)
        library.data.comments[id] = [SongComment(at: 5, text: "Private")]
        await book.load(song)
        await book.send()
        XCTAssertEqual(web.count("POST", comments), 0)
        let comment = try XCTUnwrap(book.comments(on: id).first)
        XCTAssertTrue(book.canShare(comment, on: id))
        book.share(comment, on: id)
        await book.send()
        XCTAssertEqual(web.last(comments)?.body["body"] as? String, "Private")
        let shared = try XCTUnwrap(book.comments(on: id).first)
        XCTAssertFalse(book.canShare(shared, on: id))
    }
}
