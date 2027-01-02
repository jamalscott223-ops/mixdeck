import Foundation
import Observation

/// All comments the app shows: the user's own, which are saved in the library, and everybody's from the server if there is one.
/// Changes show at once. What the server has to know waits in `unsentComments` until it got there.
@MainActor @Observable
final class CommentBook {
    /// What the server said about one song.
    private struct Shelf {
        var key: String
        var all: [SongComment]
        var hasMore: Bool
        var read: Date
        var tops: Int { all.filter { $0.parent == nil }.count }
    }
    /// Seconds between two looks at the server while the comments are open.
    static let pause = 20.0

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let server: CommentServer?
    @ObservationIgnored var say: (String) -> Void = { _ in }
    private var shelves: [String: Shelf] = [:]
    /// Somebody else has the username, so nothing can be posted until the user chooses another.
    private(set) var nameIsTaken = false
    /// The server couldn't be reached the last time.
    private(set) var isOffline = false
    var order: CommentOrder = (CommentOrder(rawValue: UserDefaults.standard.string(forKey: "commentOrder") ?? "") ?? .newest) {
        didSet { UserDefaults.standard.set(order.rawValue, forKey: "commentOrder") }
    }
    @ObservationIgnored private var sending: Task<Void, Never>?
    /// The task the server is being told about right now. It can't be taken back any more.
    @ObservationIgnored private var inFlight: UUID?
    /// Counts what reached the server. A list asked for before that is out of date.
    @ObservationIgnored private var finished = 0

    init(library: Library, server: CommentServer?) {
        self.library = library
        self.server = server
    }

    /// Everybody sees the comments. Otherwise they stay on this iPhone.
    var isShared: Bool { server != nil }
    var username: String { library.data.username }

    // MARK: Reading

    func comments(on song: String) -> [SongComment] {
        let own = library.data.comments[song] ?? [], shelf = shelves[song]
        guard !own.isEmpty || shelf != nil else { return [] }
        var all = shelf?.all ?? []
        let known = Set(all.map(\.id))
        all += own.filter { !known.contains($0.id) }
        for task in library.data.unsentComments where task.song == song { task.apply(to: &all) }
        let blocked = Set(library.data.blockedPeople.map(\.id))
        if !blocked.isEmpty { all.removeAll { comment in comment.author.map { blocked.contains($0.id) } ?? false } }
        // Replies whose comment is gone have no place to show.
        let tops = Set(all.filter { $0.parent == nil }.map(\.id))
        all.removeAll { comment in comment.parent.map { !tops.contains($0) } ?? false }
        return all.sorted { ($0.at, $0.date) < ($1.at, $1.date) }
    }

    func name(of comment: SongComment) -> String { comment.author?.name ?? (username.isEmpty ? "You" : username) }
    /// Nothing has come from the server yet.
    func isWaiting(for song: String) -> Bool { isShared && shelves[song] == nil }
    func hasMore(on song: String) -> Bool { shelves[song]?.hasMore ?? false }
    func isUnsent(_ comment: SongComment) -> Bool { library.data.unsentComments.contains { $0.kind == .post && $0.comment == comment.id } }
    var hasUnsentPosts: Bool { library.data.unsentComments.contains { $0.kind == .post } }

    /// Reads what there is now, or the next part of a long list.
    func load(_ song: Song, more: Bool = false, ifOlderThan age: Double = 0) async {
        guard let server, let key = song.sharedID else { return }
        if age > 0, let shelf = shelves[song.id], shelf.key == key, Date().timeIntervalSince(shelf.read) < age { return }
        do {
            // A change that got there in the meantime makes the answer out of date, so it is asked for again.
            for _ in 0..<3 {
                let asked = order, before = finished
                let had = shelves[song.id].map { $0.key == key ? $0.tops : 0 } ?? 0
                let limit = more ? CommentServer.page : min(CommentServer.largestPage, max(CommentServer.page, had))
                let rows = try await server.comments(on: key, order: asked, skip: more ? had : 0, limit: limit)
                if Task.isCancelled { return }
                guard asked == order, before == finished else { continue }
                var all = rows, hasMore = rows.filter { $0.parent == nil }.count >= limit
                if let old = shelves[song.id], old.key == key, more || had > limit {
                    let new = Set(rows.map(\.id))
                    all = old.all.filter { !new.contains($0.id) } + rows
                    if !more { hasMore = old.hasMore }
                }
                if shelves.count > 20 { shelves = [:] }
                shelves[song.id] = Shelf(key: key, all: all, hasMore: hasMore, read: Date())
                break
            }
            if isOffline { isOffline = false }
        } catch is CancellationError {
        } catch { if !isOffline { isOffline = true } }
    }

    // MARK: Changing

    func add(_ text: String, to song: String, at seconds: Double, answering parent: SongComment? = nil) {
        guard let text = SongComment.tidy(text) else { return }
        // A reply to a reply goes under the same comment, and stays on the phone if that one does.
        let isShared = self.isShared && (parent?.isShared ?? true)
        let place = parent?.at ?? seconds
        let new = SongComment(at: place.isFinite ? max(0, place) : 0, text: text, parent: parent.map { $0.parent ?? $0.id }, isShared: isShared)
        library.data.comments[song, default: []].append(new)
        if isShared { queue(.post, new.id, song) }
    }

    func change(_ id: UUID, on song: String, to text: String) {
        guard let text = SongComment.tidy(text), let old = own(id, on: song), old.text != text else { return }
        edit(id, on: song) { $0.text = text }
        guard old.isShared, !canTakeBack(id) else { return }   // a comment still waiting goes out as it is now
        library.data.unsentComments.removeAll { $0.comment == id && $0.kind == .edit && $0.id != inFlight }
        queue(.edit, id, song, text: text)
    }

    func delete(_ id: UUID, on song: String) {
        guard let old = own(id, on: song) else { return }
        let tellsServer = old.isShared && !canTakeBack(id)
        let gone = (library.data.comments[song] ?? []).filter { $0.id == id || $0.parent == id }
        let ids = Set(gone.map(\.id) + [id])
        let left = (library.data.comments[song] ?? []).filter { !ids.contains($0.id) }
        library.data.comments[song] = left.isEmpty ? nil : left
        library.data.unsentComments.removeAll { ids.contains($0.comment) && $0.id != inFlight }
        if tellsServer { queue(.delete, id, song) }
    }

    func toggleLike(_ comment: SongComment, on song: String) {
        guard comment.isShared else {
            return edit(comment.id, on: song) { $0.isLiked.toggle(); $0.likes = $0.isLiked ? 1 : 0 }
        }
        // A like that hasn't left yet is simply taken back.
        if let i = library.data.unsentComments.firstIndex(where: { $0.comment == comment.id && ($0.kind == .like || $0.kind == .unlike) && $0.id != inFlight }) {
            library.data.unsentComments.remove(at: i)
        } else { queue(comment.isLiked ? .unlike : .like, comment.id, song) }
    }

    /// Hides it here at once. The server hides it for everybody after three people did this.
    func report(_ comment: SongComment, on song: String) { queue(.report, comment.id, song) }

    func block(_ person: SongComment.Person) {
        if !library.data.blockedPeople.contains(where: { $0.id == person.id }) { library.data.blockedPeople.append(person) }
    }
    func unblock(_ person: SongComment.Person) { library.data.blockedPeople.removeAll { $0.id == person.id } }

    /// Comments from before there was a server stay private until the user says otherwise.
    func canShare(_ comment: SongComment, on song: String) -> Bool {
        guard isShared, !comment.isShared, comment.author == nil else { return false }
        guard let parent = comment.parent else { return true }
        return comments(on: song).first { $0.id == parent }?.isShared ?? false
    }
    func share(_ comment: SongComment, on song: String) {
        guard canShare(comment, on: song) else { return }
        edit(comment.id, on: song) { $0.isShared = true; $0.isLiked = false; $0.likes = 0 }
        queue(.post, comment.id, song)
    }

    /// Returns what is wrong with the name, or nil once it is saved.
    func setUsername(_ text: String) async -> String? {
        guard let name = Username.tidy(text) else { return Username.rule }
        if let server {
            do { try await server.claim(name) } catch CommentServer.Problem.nameTaken { return "That name is taken. Try another." } catch {
                // Without a connection it is claimed along with the first comment.
            }
        }
        library.data.username = name
        nameIsTaken = false
        sendSoon()
        return nil
    }

    private func own(_ id: UUID, on song: String) -> SongComment? { comments(on: song).first { $0.id == id && $0.author == nil } }
    private func edit(_ id: UUID, on song: String, _ change: (inout SongComment) -> Void) {
        guard var all = library.data.comments[song], let i = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[i])
        library.data.comments[song] = all
    }

    // MARK: Sending

    /// The server hasn't heard of the comment yet.
    private func canTakeBack(_ id: UUID) -> Bool { library.data.unsentComments.contains { $0.kind == .post && $0.comment == id && $0.id != inFlight } }

    private func queue(_ kind: CommentTask.Kind, _ id: UUID, _ song: String, text: String? = nil) {
        library.data.unsentComments.append(CommentTask(kind: kind, song: song, comment: id, text: text))
        sendSoon()
    }

    func sendSoon() {
        guard server != nil else { return }
        Task { await send() }
    }

    /// Tells the server everything that waits, in order. Whatever doesn't get there stays for the next time.
    func send() async {
        guard let server else { return }
        if let sending { return await sending.value }
        let task = Task { await self.sendAll(server) }   // goes on when the page that asked for it closes
        sending = task
        await task.value
        sending = nil
    }

    private func sendAll(_ server: CommentServer) async {
        defer { inFlight = nil }
        do {
            if server.isSignedIn, !username.isEmpty { try await claim(server) }   // it may have been changed offline
            while let task = library.data.unsentComments.first(where: { isReady($0) }) {
                inFlight = task.id
                do {
                    try await tell(server, task)
                    finish(task)
                } catch CommentServer.Problem.refused { drop(task) } catch CommentServer.Problem.missing { drop(task) }
                inFlight = nil
            }
            if isOffline { isOffline = false }
        } catch is CancellationError {
        } catch CommentServer.Problem.nameTaken {
            nameIsTaken = true
        } catch { if !isOffline { isOffline = true } }
    }

    private func claim(_ server: CommentServer) async throws {
        let name = username
        guard !name.isEmpty else { throw CommentServer.Problem.nameTaken }   // the comments page asks for one
        if server.session?.name != name { try await server.claim(name) }
        if nameIsTaken { nameIsTaken = false }
    }

    /// A song from another service is known by its video, which may not be found yet.
    private func isReady(_ task: CommentTask) -> Bool { task.kind != .post || library.song(task.song)?.sharedID != nil }

    private func tell(_ server: CommentServer, _ task: CommentTask) async throws {
        switch task.kind {
        case .post:
            guard let comment = library.data.comments[task.song]?.first(where: { $0.id == task.comment }), let key = library.song(task.song)?.sharedID else { return }
            try await claim(server)
            try await server.post(comment, on: key)
        case .edit: try await server.edit(task.comment, to: task.text ?? "")
        case .delete: try await server.delete(task.comment)
        case .like: try await server.like(task.comment, true)
        case .unlike: try await server.like(task.comment, false)
        case .report: try await server.report(task.comment)
        }
    }

    private func finish(_ task: CommentTask) {
        finished += 1
        if task.kind == .post {
            if let comment = library.data.comments[task.song]?.first(where: { $0.id == task.comment }), let shelf = shelves[task.song], !shelf.all.contains(where: { $0.id == comment.id }) {
                shelves[task.song]?.all.append(comment)
            }
        } else {
            if var all = shelves[task.song]?.all { task.apply(to: &all); shelves[task.song]?.all = all }
            if var all = library.data.comments[task.song], task.kind != .report {
                let before = all
                task.apply(to: &all)
                if all != before { library.data.comments[task.song] = all.isEmpty ? nil : all }
            }
        }
        library.data.unsentComments.removeAll { $0.id == task.id }
    }

    /// The server won't have it, so what was shown goes back to how it was.
    private func drop(_ task: CommentTask) {
        finished += 1
        guard task.kind == .post else {
            library.data.unsentComments.removeAll { $0.id == task.id }
            if task.kind == .edit { say("Your change couldn’t be saved") }
            return
        }
        library.data.unsentComments.removeAll { $0.comment == task.comment }
        let isReply = library.data.comments[task.song]?.first { $0.id == task.comment }?.parent != nil
        if isReply {
            let left = (library.data.comments[task.song] ?? []).filter { $0.id != task.comment }
            library.data.comments[task.song] = left.isEmpty ? nil : left
            say("Your reply couldn’t be posted. The comment may be gone.")
        } else {
            edit(task.comment, on: task.song) { $0.isShared = false }
            say("Your comment couldn’t be posted. It stays on this iPhone.")
        }
    }
}
