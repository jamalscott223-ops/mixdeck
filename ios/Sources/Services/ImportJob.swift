import Foundation

/// One track in an import, with the video chosen for it.
struct ImportRow: Codable, Identifiable, Hashable {
    enum State: String, Codable { case waiting, matched, review, missing, skipped }
    var track: ImportedTrack
    var state: State = .waiting
    var candidates: [VideoCandidate] = []
    var chosen: VideoCandidate?
    var id: UUID { track.id }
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

    func count(_ state: ImportRow.State) -> Int { rows.reduce(0) { $0 + ($1.state == state ? 1 : 0) } }
    var isMatchingDone: Bool { !rows.contains { $0.state == .waiting } }
    var playable: [ImportRow] { rows.filter { $0.chosen != nil && $0.state != .skipped } }
}

struct ImportService {
    var youtube = YouTubeAPI()
    var send: HTTPSend = Net.live
    var readPlaylist: @MainActor (String) async throws -> [String] = { try await PlaylistReader.videoIDs(in: $0) }

    @MainActor
    func fetch(_ link: ImportLink, spotify: Spotify) async throws -> ImportedPlaylist {
        switch link {
        case .youtubePlaylist(let id): return try await youtubePlaylist(id)
        case .youtubeVideo(let id):
            let v = try await youtube.title(of: id)
            return ImportedPlaylist(name: v.title, source: "YouTube", tracks: [Self.track(v)])
        case .spotifyPlaylist(let id): return try await spotify.playlist(id)
        case .unsupported(let service): throw AppError.unsupported(service)
        case .shortLink(let url):
            let (_, http) = try await send(URLRequest(url: url))
            guard let final = http.url, let next = ImportLink.parse(final.absoluteString) else { throw AppError.invalidLink }
            if case .shortLink = next { throw AppError.message("This short link didn’t lead to a playlist. Copy the full link instead.") }
            return try await fetch(next, spotify: spotify)
        }
    }

    static func track(_ v: VideoCandidate) -> ImportedTrack {
        ImportedTrack(title: v.title, artist: YouTubeAPI.cleanChannel(v.channel), duration: v.duration, videoID: v.id)
    }

    @MainActor
    private func youtubePlaylist(_ id: String) async throws -> ImportedPlaylist {
        // Mixes ("RD…") only exist in the player, not in the Data API.
        if youtube.key() != nil, !id.hasPrefix("RD") {
            do { return try await youtube.playlist(id) }
            catch AppError.searchLimit {} catch AppError.badYouTubeKey(_) {}   // fall back to the player
        }
        let ids = try await readPlaylist(id)
        // Titles come one by one, a few at a time.
        var found: [Int: ImportedTrack] = [:]
        for start in stride(from: 0, to: ids.count, by: 8) {
            try Task.checkCancellation()
            await withTaskGroup(of: (Int, VideoCandidate?).self) { group in
                for i in start..<min(start + 8, ids.count) { group.addTask { [youtube] in (i, try? await youtube.title(of: ids[i])) } }
                for await (i, v) in group { if let v { found[i] = Self.track(v) } }
            }
        }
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

    /// Finds a video for one row. Songs already in the library cost no search.
    func match(_ row: ImportRow, library: [Song], text: String? = nil) async throws -> ImportRow {
        var row = row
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
        return row
    }
}
