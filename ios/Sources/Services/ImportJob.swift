import Foundation

/// One track in an import, with the video chosen for it.
struct ImportRow: Codable, Identifiable, Hashable {
    enum State: String, Codable { case waiting, matched, review, missing, skipped }
    var track: ImportedTrack
    var state: State = .waiting
    var candidates: [VideoCandidate] = []
    var chosen: VideoCandidate?
    /// The ID of a video that was chosen before its details got too old to keep.
    var kept: String?
    var id: UUID { track.id }

    enum CodingKeys: String, CodingKey { case track, state, candidates, chosen, kept }

    /// False when the video is already known, so only its details have to be read.
    var needsSearch: Bool { track.videoID == nil && kept == nil }

    /// The same song without anything YouTube said about it, except which video it was.
    func withoutDetails() -> ImportRow {
        var row = self
        // An unconfirmed match is searched for again. A song that wasn't found stays that way until the user tries it.
        row.kept = state == .review ? nil : chosen?.id ?? kept
        row.candidates = []
        row.chosen = nil
        if state == .matched || state == .review { row.state = .waiting }
        if track.videoID != nil {
            row.track.title = "YouTube video"
            row.track.artist = ""
            row.track.duration = nil
        }
        return row
    }
}

/// An import in progress. Saved with the library, so it survives closing the app or running out of searches.
struct ImportJob: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var source: String
    var url: URL?
    var rows: [ImportRow]
    var unavailable = 0
    var createdAt = Date()
    /// When YouTube's details were last cleared or first read. No detail in this import is older.
    var refreshedAt = Date()
    /// Set when some songs were already added, so the rest can join the same playlist.
    var playlistID: UUID?

    enum CodingKeys: String, CodingKey { case id, name, source, url, rows, unavailable, createdAt, refreshedAt, playlistID }

    func count(_ state: ImportRow.State) -> Int { rows.reduce(0) { $0 + ($1.state == state ? 1 : 0) } }
    var isMatchingDone: Bool { !rows.contains { $0.state == .waiting } }
    var playable: [ImportRow] { rows.filter { $0.chosen != nil && $0.state != .skipped } }
    /// Everything that can join a playlist now: songs with a video, and songs whose video is found when they play.
    var ready: [ImportRow] { rows.filter { $0.state == .waiting || ($0.chosen != nil && $0.state != .skipped) } }

    /// YouTube asks apps not to keep its details for more than 30 days without checking them again. This forgets old ones
    /// and sets their songs back to waiting. No import or song is dropped: chosen videos are kept by ID, which costs no
    /// search to look up again, and skipped songs stay skipped.
    static func withoutOldDetails(_ jobs: [ImportJob], now: Date = Date()) -> [ImportJob] {
        let cutoff = now.addingTimeInterval(-25 * 86400)
        return jobs.map { job -> ImportJob in
            guard job.refreshedAt < cutoff else { return job }
            var fresh = job
            fresh.refreshedAt = now
            fresh.rows = job.rows.map { $0.withoutDetails() }
            return fresh
        }
    }
}

// MARK: Reading saved data

// Tolerant like the rest of the library (see Models.swift): a missing or new field never drops an unfinished import.
// A new field also goes in its `CodingKeys`.

extension ImportRow {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        track = try r.need(.track)
        candidates = r.list(.candidates) ?? []
        chosen = r.maybe(.chosen)
        kept = r.maybe(.kept)
        let saved: State = r.value(.state, or: .waiting)
        // A match whose video could not be read is looked for again.
        state = chosen == nil && (saved == .matched || saved == .review) ? .waiting : saved
    }
}

extension ImportJob {
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        let created: Date = r.value(.createdAt, or: Date())
        id = r.value(.id, or: UUID())
        name = r.value(.name, or: "Imported Playlist")
        source = r.value(.source, or: "a saved import")
        url = r.maybe(.url)
        rows = r.list(.rows) ?? []
        unavailable = max(0, r.value(.unavailable, or: 0))
        createdAt = created
        refreshedAt = r.value(.refreshedAt, or: created)
        playlistID = r.maybe(.playlistID)
    }
}

/// Keeps an import matching while the user looks at other screens. One at a time, because imports share the day's searches.
@MainActor
enum MatchRunner {
    private static var current: (job: UUID, task: Task<Void, Never>)?

    static func start(_ id: UUID, in app: AppModel) {
        if let now = current, now.job == id, !now.task.isCancelled, app.matching.contains(id) { return }
        let before = current?.task
        before?.cancel()
        let task = Task {
            if let before { await before.value }   // its last search has to wind down first
            if !Task.isCancelled { await app.runMatching(id) }
        }
        current = (job: id, task: task)
    }

    static func pause(_ id: UUID) {
        if let now = current, now.job == id { now.task.cancel() }
    }
}

struct ImportService {
    var youtube = YouTubeAPI(memory: SearchMemory.shared)
    var send: HTTPSend = Net.live
    /// Opens the full page of a list and reads all of it.
    var readPage: @MainActor (URL, MusicAccount, ImportProgress) async throws -> LongList = { try await ListReader.tracks(at: $0, on: $1, progress: $2) }
    /// Reads a YouTube playlist as its signed-in owner.
    var readYouTube: @MainActor (String, ImportProgress) async throws -> ImportedPlaylist = { try await YouTubeAccount.shared.playlist($0, progress: $1) }
    var offersYouTube: @MainActor () -> Bool = { YouTubeAccount.shared.isOffered }
    var isSignedIn: @MainActor (MusicAccount) async -> Bool = { await Accounts.current().contains($0) }
    var readPlaylist: @MainActor (String) async throws -> [String] = { try await PlaylistReader.videoIDs(in: $0) }

    @MainActor
    func fetch(_ link: ImportLink, progress: ImportProgress = { _, _ in }) async throws -> ImportedPlaylist {
        switch link {
        case .youtubePlaylist(let id): return try await youtubePlaylist(id, progress: progress)
        case .youtubeVideo(let id):
            let v = try await youtube.title(of: id)
            return ImportedPlaylist(name: v.title, source: "YouTube", tracks: [Self.track(v)])
        case .spotifyPlaylist(let id):
            guard let url = URL(string: "https://open.spotify.com/playlist/\(id)") else { throw AppError.invalidLink }
            // The small page answers at once but stops at 100 songs and has no covers. The full page has every song.
            var list: ImportedPlaylist
            do { list = try await SharePages(send: send).playlist(.spotify(.playlist, id), progress: progress) }
            catch AppError.notFound(_) { return try await owned(url, on: .spotify, progress: progress) }
            catch AppError.privatePlaylist(_) { return try await owned(url, on: .spotify, progress: progress) }
            if let whole = try? await readPage(url, .spotify, progress), whole.tracks.count >= list.tracks.count {
                list.tracks = whole.tracks
                list.unavailable = max(0, whole.total - whole.tracks.count)
            }
            try Task.checkCancellation()
            return list
        case .page(.appleMusic(let url)):
            var list = try await SharePages(send: send).playlist(.appleMusic(url), progress: progress)
            // The page's own data stops at 300 songs. The rest load while scrolling, for visitors too.
            if list.tracks.count + list.unavailable >= SharePages.visitorLimit["Apple Music", default: 0],
               let whole = try? await readPage(url, .appleMusic, progress), whole.tracks.count > list.tracks.count {
                list.tracks = whole.tracks
                list.unavailable = max(0, whole.total - whole.tracks.count)
            }
            try Task.checkCancellation()
            return list
        case .page(let page): return try await SharePages(send: send).playlist(page, progress: progress)
        case .account(let account, let url): return try await owned(url, on: account, progress: progress)
        case .unsupported(let service): throw AppError.unsupported(service)
        case .shortLink(let url):
            // iPhones refuse plain http, and the service redirects to https anyway.
            var address = URLComponents(url: url, resolvingAgainstBaseURL: false)
            address?.scheme = "https"
            let (_, http) = try await Net.patient(URLRequest(url: address?.url ?? url), with: send)
            guard let final = http.url, let next = ImportLink.parse(final.absoluteString) else { throw AppError.invalidLink }
            if case .shortLink = next { throw AppError.message("This short link didn’t lead to a playlist. Copy the full link instead.") }
            return try await fetch(next, progress: progress)
        }
    }

    /// A list only its owner can open.
    @MainActor
    private func owned(_ url: URL, on account: MusicAccount, progress: ImportProgress) async throws -> ImportedPlaylist {
        guard await isSignedIn(account) else { throw AppError.needsSignIn(account) }
        let whole = try await readPage(url, account, progress)
        return ImportedPlaylist(name: whole.name.isEmpty ? "\(account.name) playlist" : whole.name, source: account.name, tracks: whole.tracks,
                                unavailable: max(0, whole.total - whole.tracks.count))
    }

    static func track(_ v: VideoCandidate) -> ImportedTrack {
        ImportedTrack(title: v.title, artist: YouTubeAPI.cleanChannel(v.channel), duration: v.duration, videoID: v.id)
    }

    @MainActor
    private func youtubePlaylist(_ id: String, progress: ImportProgress) async throws -> ImportedPlaylist {
        // Mixes ("RD…") only exist in the player.
        if !id.hasPrefix("RD") {
            if await isSignedIn(.youtube) {
                do { return try await readYouTube(id, progress) }
                catch is CancellationError { throw CancellationError() }
                catch where id == YouTubeAccount.likedID { throw error }
                catch {}   // someone else's playlist may still be public
            } else if id == YouTubeAccount.likedID, offersYouTube() { throw AppError.needsSignIn(.youtube) }
            // The page has no limit and names every song. The player below lists 200 at most.
            do { if let whole = try await SharePages(send: send).youTubePlaylist(id, progress: progress) { return whole } }
            catch let error as AppError where error == .privatePlaylist("YouTube") || error == .notFound("YouTube") {
                let signedIn = await isSignedIn(.youtube)
                if offersYouTube(), !signedIn { throw AppError.needsSignIn(.youtube) }
                // The player explains it better.
            }
        }
        let ids = try await readPlaylist(id)
        // Titles come one by one, a few at a time.
        var found: [Int: ImportedTrack] = [:]
        for start in stride(from: 0, to: ids.count, by: 8) {
            try Task.checkCancellation()
            progress(start, ids.count)
            try await withThrowingTaskGroup(of: (Int, VideoCandidate?).self) { group in
                for i in start..<min(start + 8, ids.count) {
                    group.addTask { [youtube] in
                        let video = try await youtube.lookUp(ids[i])
                        return (i, video)
                    }
                }
                for try await (i, video) in group {
                    if let video { found[i] = Self.track(video) }
                }
            }
        }
        progress(ids.count, ids.count)
        guard !found.isEmpty else { throw AppError.message("None of the songs in this playlist can be played in other apps.") }
        return ImportedPlaylist(name: await youtube.playlistName(id) ?? "YouTube playlist", source: "YouTube", tracks: found.sorted { $0.key < $1.key }.map(\.value), unavailable: ids.count - found.count)
    }

    /// Starts a job. Tracks that already are YouTube videos need no matching.
    static func job(from p: ImportedPlaylist, url: URL?) -> ImportJob {
        let rows = p.tracks.map { t -> ImportRow in
            guard let id = t.videoID else { return ImportRow(track: t) }
            let v = VideoCandidate(id: id, title: t.title, channel: t.artist, duration: t.duration)
            return ImportRow(track: t, state: .matched, candidates: [v], chosen: v)
        }
        return ImportJob(name: p.name, source: p.source, url: url, rows: rows, unavailable: p.unavailable)
    }

    /// Finds a video for one row. Known videos and songs already in the library cost no search.
    func match(_ row: ImportRow, library: [Song], text: String? = nil) async throws -> ImportRow {
        var row = row
        let chosenBefore = row.kept ?? row.track.videoID
        row.kept = nil
        if text == nil, let id = chosenBefore, id == row.track.soundCloud, let original = row.track.original {
            row.candidates = [original]; row.chosen = original; row.state = .matched
            return row
        }
        if text == nil, let id = chosenBefore {
            let video = try await youtube.lookUp(id)
            if let video {
                row.candidates = [video]; row.chosen = video; row.state = .matched
                if id == row.track.videoID {
                    row.track.title = video.title
                    row.track.artist = YouTubeAPI.cleanChannel(video.channel)
                    row.track.duration = video.duration
                }
                return row
            }
            if row.track.videoID != nil {
                row.candidates = []; row.chosen = nil; row.state = .missing
                return row
            }
        }
        if text == nil, let known = Matcher.known(row.track, in: library) {
            let v = VideoCandidate(id: known.id, title: known.title, channel: known.artist, duration: known.duration)
            row.candidates = [v]; row.chosen = v; row.state = .matched
            return row
        }
        let query = text ?? [row.track.artist, row.track.title].filter { !$0.isEmpty }.joined(separator: " ")
        let ranked = Matcher.rank(row.track, try await youtube.search(query, limit: 10))
        row.candidates = ranked.map(\.video)
        switch ranked.first?.score ?? 0 {
        case Matcher.sure...: row.chosen = ranked[0].video; row.state = .matched
        case Matcher.maybe...: row.chosen = ranked[0].video; row.state = .review
        default: row.chosen = nil; row.state = .missing
        }
        if let original = row.track.original {
            row.candidates.append(original)
            // YouTube's version can have the equalizer and full mixing. The real song beats one that may be wrong, though.
            if text == nil, row.state != .matched { row.chosen = original; row.state = .matched }
        }
        return row
    }
}
