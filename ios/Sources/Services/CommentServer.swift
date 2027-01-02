import Foundation

/// Everybody's comments, in a Supabase project that the app's owner sets up with docs/comments-server.sql. Nobody has to sign up:
/// the first comment, like or report makes an anonymous account there, which holds nothing but the username.
@MainActor
final class CommentServer {
    struct Session: Codable, Equatable {
        var access: String
        var refresh: String
        var expires: Date
        /// The username the server has for this account.
        var name: String?
    }
    enum Problem: Error, Equatable {
        case nameTaken
        /// The server said no, and will say so again.
        case refused
        /// Worth another try later.
        case busy
        /// The account, the username or the comment isn't there any more.
        case missing
    }

    /// Comments read at once, without their replies. The server gives 200 at most.
    static let page = 100
    static let largestPage = 200

    var send: HTTPSend = Net.live
    private let base: String
    private let key: String
    private let item: String?
    private(set) var session: Session? { didSet { if let item { Keychain.save(session, as: item) } } }
    private var joining: Task<Session, Error>?

    /// Nil in a build made without a server.
    static func configured() -> CommentServer? {
        let info = Bundle.main
        return CommentServer(url: info.object(forInfoDictionaryKey: "CommentsURL") as? String ?? "", key: info.object(forInfoDictionaryKey: "CommentsKey") as? String ?? "")
    }

    /// Tests don't keep their sign-in.
    init?(url: String, key: String, session: Session? = nil, keeps: Bool = true) {
        var address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while address.hasSuffix("/") { address.removeLast() }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // A secret key would let anybody with the app change everything.
        guard let parts = URL(string: address), parts.scheme == "https", let host = parts.host(), !host.isEmpty, !key.isEmpty, !key.hasPrefix("sb_secret_") else { return nil }
        base = address
        self.key = key
        let item = keeps ? "comments-" + host : nil
        self.item = item
        let saved: Session? = session == nil ? item.flatMap { Keychain.load($0) } : nil
        self.session = session ?? saved
    }

    var isSignedIn: Bool { session != nil }

    // MARK: Comments

    private struct Row: Decodable {
        let id: UUID
        let parent: UUID?
        let at_seconds: Double
        let body: String
        let created: Double
        let author: String
        let username: String
        let likes: Int
        let liked: Bool
        let mine: Bool
    }

    /// Comments on a song with their replies. `skip` counts comments, not replies.
    func comments(on song: String, order: CommentOrder, skip: Int, limit: Int) async throws -> [SongComment] {
        let body: [String: Any] = ["p_song": song, "p_sort": order == .time ? "time" : "new", "p_skip": skip, "p_limit": limit]
        let (data, status) = try await call("POST", "/rest/v1/rpc/song_comments", body: body, needsAccount: false)
        guard status == 200, let rows = try? JSONDecoder().decode([Row].self, from: data) else { throw Problem.busy }
        return rows.map { row in
            SongComment(id: row.id, at: row.at_seconds, text: row.body, date: Date(timeIntervalSince1970: row.created),
                        author: row.mine ? nil : SongComment.Person(id: row.author, name: row.username),
                        parent: row.parent, likes: row.likes, isLiked: row.liked, isShared: true)
        }
    }

    /// Takes a username for this account, or changes it.
    func claim(_ name: String) async throws {
        do {
            guard try await write("POST", "/rest/v1/rpc/set_username", body: ["p_name": name]) else { throw Problem.nameTaken }
        } catch Problem.refused { throw Problem.nameTaken }
        session?.name = name
    }

    func post(_ comment: SongComment, on song: String) async throws {
        var body: [String: Any] = ["id": Self.text(comment.id), "song": song, "at_seconds": comment.at, "body": comment.text]
        if let parent = comment.parent { body["parent"] = Self.text(parent) }
        // One that is there already arrived the first time, and only the answer got lost.
        do { _ = try await write("POST", "/rest/v1/comments", body: body) } catch Problem.missing {
            session?.name = nil   // the server doesn't know the username any more, so it is told again next time
            throw Problem.busy
        }
    }
    func edit(_ id: UUID, to text: String) async throws {
        _ = try await write("PATCH", "/rest/v1/comments", ["id": "eq." + Self.text(id)], body: ["body": text])
    }
    func delete(_ id: UUID) async throws {
        _ = try await write("PATCH", "/rest/v1/comments", ["id": "eq." + Self.text(id)], body: ["deleted": true])
    }
    func like(_ id: UUID, _ on: Bool) async throws {
        if on { _ = try await write("POST", "/rest/v1/likes", body: ["comment": Self.text(id)]) }
        else { _ = try await write("DELETE", "/rest/v1/likes", ["comment": "eq." + Self.text(id)]) }
    }
    func report(_ id: UUID) async throws {
        _ = try await write("POST", "/rest/v1/reports", body: ["comment": Self.text(id)])
    }

    // MARK: Requests

    private static func text(_ id: UUID) -> String { id.uuidString.lowercased() }

    private func request(_ method: String, _ path: String, _ query: [String: String], body: [String: Any]?, token: String?) throws -> URLRequest {
        var request = URLRequest(url: Net.url(base + path, query))
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "apikey")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    /// Reading works without an account. A sign-in the server no longer accepts is renewed once.
    private func call(_ method: String, _ path: String, _ query: [String: String] = [:], body: [String: Any]? = nil, needsAccount: Bool = true) async throws -> (Data, Int) {
        var refused: String?
        while true {
            var token: String?
            if needsAccount || session != nil { token = try await signedIn(insteadOf: refused).access }
            let (data, http) = try await send(request(method, path, query, body: body, token: token))
            if http.statusCode == 401, refused == nil, let token {
                refused = token
                continue
            }
            return (data, http.statusCode)
        }
    }

    /// False when the same thing was there already.
    private func write(_ method: String, _ path: String, _ query: [String: String] = [:], body: [String: Any]? = nil) async throws -> Bool {
        struct Fault: Decodable { let code: String? }
        let (data, status) = try await call(method, path, query, body: body)
        if (200..<300).contains(status) { return true }
        let code = (try? JSONDecoder().decode(Fault.self, from: data))?.code ?? ""
        if code == "23505" { return false }          // must be unique
        if code == "23503" { throw Problem.missing }   // points at something that is gone
        // A code from PostgREST itself means the project isn't set up or is waking up.
        if code.hasPrefix("PGRST") || [401, 408, 429].contains(status) || !(400..<500).contains(status) { throw Problem.busy }
        throw Problem.refused
    }

    // MARK: Anonymous account

    /// Renews at most once at a time, because each refresh token works only once.
    private func signedIn(insteadOf refused: String? = nil) async throws -> Session {
        if let session, session.expires > Date(), session.access != refused { return session }
        if let joining { return try await joining.value }
        let task = Task { try await self.join() }
        joining = task
        defer { joining = nil }
        return try await task.value
    }

    private func join() async throws -> Session {
        if let old = session {
            let (data, http) = try await send(request("POST", "/auth/v1/token", ["grant_type": "refresh_token"], body: ["refresh_token": old.refresh], token: nil))
            if http.statusCode == 200 { return try keep(data, name: old.name) }
            guard Self.isGone(data), (400..<500).contains(http.statusCode) else { throw Problem.busy }
            session = nil
        }
        let (data, http) = try await send(request("POST", "/auth/v1/signup", [:], body: ["data": [String: String]()], token: nil))
        guard (200..<300).contains(http.statusCode) else { throw Problem.busy }
        return try keep(data, name: nil)
    }

    private func keep(_ data: Data, name: String?) throws -> Session {
        struct Reply: Decodable { let access_token: String; let refresh_token: String; let expires_in: Double }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw Problem.busy }
        let new = Session(access: reply.access_token, refresh: reply.refresh_token, expires: Date().addingTimeInterval(reply.expires_in - 60), name: name)
        session = new
        return new
    }

    /// Only these mean the account is lost. Anything else may be a passing problem, and giving up the account would give up the username.
    private static func isGone(_ data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self)
        return ["refresh_token_not_found", "refresh_token_already_used", "session_not_found", "session_expired", "user_not_found", "invalid_grant"].contains { text.contains($0) }
    }
}
