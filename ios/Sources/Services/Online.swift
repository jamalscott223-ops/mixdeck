import Foundation

/// Lyrics from LRCLIB, a community database.
struct LyricsService {
    var send: HTTPSend = Net.live
    private struct Reply: Decodable { let duration: Double?; let instrumental: Bool?; let plainLyrics: String?; let syncedLyrics: String? }

    func lyrics(for song: Song) async throws -> Lyrics? {
        let q = ["artist_name": song.artist, "track_name": song.title]
        let (data, http) = try await Net.patient(Net.named(Net.url("https://lrclib.net/api/search", q)), with: send)
        guard http.statusCode == 200, let all = try? JSONDecoder().decode([Reply].self, from: data) else {
            throw AppError.message("The lyrics service isn’t answering. Try again later.")
        }
        // The closest length is most likely the same recording. Synced lines win when lengths are similar.
        func rank(_ r: Reply) -> Double {
            let off = song.duration.flatMap { d in r.duration.map { abs($0 - d) } } ?? 30
            return off + (r.syncedLyrics == nil ? 20 : 0)
        }
        guard let best = all.min(by: { rank($0) < rank($1) }) else { return nil }
        if let s = best.syncedLyrics.map(Lyrics.parse), !s.isEmpty { return .synced(s) }
        if let p = best.plainLyrics, !p.isEmpty { return .plain(p) }
        return best.instrumental == true ? .instrumental : nil
    }
}

/// Artist IDs and genres from MusicBrainz. It asks for at most one request a second.
actor MusicBrainz {
    static let shared = MusicBrainz()
    private let send: HTTPSend
    private var next = Date.distantPast
    init(send: @escaping HTTPSend = Net.live) { self.send = send }

    struct Artist: Decodable {
        struct Tag: Decodable { let count: Int; let name: String }
        let id: String; let score: Int?; let name: String; let tags: [Tag]?
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        for attempt in 0..<3 {
            let wait = next.timeIntervalSinceNow
            next = max(next, Date()).addingTimeInterval(1.1)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
            let (data, http) = try await send(Net.named(url))
            if http.statusCode == 200, let v = try? JSONDecoder().decode(T.self, from: data) { return v }
            guard http.statusCode == 503, attempt < 2 else { break }
            try await Task.sleep(for: .seconds(2))
        }
        throw AppError.message("MusicBrainz is busy. Try again in a minute.")
    }

    func artist(_ name: String) async throws -> Artist? {
        struct Reply: Decodable { let artists: [Artist] }
        let safe = name.replacingOccurrences(of: "\\", with: " ").replacingOccurrences(of: "\"", with: " ")
        let r: Reply = try await get(Net.url("https://musicbrainz.org/ws/2/artist", ["query": "artist:\"\(safe)\"", "limit": "1", "fmt": "json"]))
        return r.artists.first { ($0.score ?? 0) >= 90 }
    }

    func recording(_ id: String) async throws -> ImportedTrack {
        struct Reply: Decodable {
            struct Credit: Decodable { let name: String }
            let title: String; let length: Double?; let credit: [Credit]?
            enum CodingKeys: String, CodingKey { case title, length, credit = "artist-credit" }
        }
        let r: Reply = try await get(Net.url("https://musicbrainz.org/ws/2/recording/\(id)", ["inc": "artist-credits", "fmt": "json"]))
        return ImportedTrack(title: r.title, artist: (r.credit ?? []).map(\.name).joined(separator: ", "), duration: r.length.map { $0 / 1000 })
    }

    /// The most used tag that says something about energy, else the most used one.
    static func genre(from tags: [Artist.Tag]?) -> String? {
        let sorted = (tags ?? []).filter { $0.count > 0 }.sorted { $0.count > $1.count }
        return (sorted.first { DJPlanner.estimatedEnergy(genre: $0.name) != nil } ?? sorted.first)?.name
    }

    /// The main artist of "A, B & C" or "A feat. B".
    static func mainArtist(_ s: String) -> String {
        var name = s
        for cut in [",", " feat", " ft.", " & ", " x "] {
            if let r = name.range(of: cut, options: .caseInsensitive), r.lowerBound > name.startIndex { name = String(name[..<r.lowerBound]) }
        }
        return name.trimmingCharacters(in: .whitespaces)
    }
}

/// Songs by similar artists from ListenBrainz, using the user's own free token.
struct SongRadio {
    var token: () -> String? = { Keychain.get(.listenBrainzToken) }
    var send: HTTPSend = Net.live
    var musicBrainz = MusicBrainz.shared
    private struct Pick: Decodable { let recording_mbid: String; let similar_artist_name: String? }
    private struct Info: Decodable {
        struct Recording: Decodable { let name: String?; let length: Double? }
        struct Artist: Decodable { let name: String? }
        let recording: Recording?; let artist: Artist?
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        guard let token = token(), !token.isEmpty else { throw AppError.message("Add your ListenBrainz token in Settings.") }
        var r = Net.named(url)
        r.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        let (data, http) = try await Net.patient(r, with: send)
        if http.statusCode == 401 { throw AppError.message("ListenBrainz didn’t accept the token. Check it in Settings.") }
        if http.statusCode == 429 { throw AppError.message("ListenBrainz is limiting requests. Try again in a minute.") }
        guard http.statusCode == 200, let v = try? JSONDecoder().decode(T.self, from: data) else { throw AppError.message("ListenBrainz isn’t answering right now.") }
        return v
    }

    /// Up to `count` tracks, one artist at a time so nobody dominates.
    func tracks(like song: Song, count: Int = 12) async throws -> [ImportedTrack] {
        let name = MusicBrainz.mainArtist(song.artist)
        guard !name.isEmpty, let artist = try await musicBrainz.artist(name) else {
            throw AppError.message("Couldn’t find “\(song.artist)” to build a radio from.")
        }
        let byArtist: [String: [Pick]] = try await get(Net.url("https://api.listenbrainz.org/1/lb-radio/artist/\(artist.id)", [
            "mode": "easy", "max_similar_artists": "\(count)", "max_recordings_per_artist": "3", "pop_begin": "40", "pop_end": "100"]))
        var piles = byArtist.values.map { $0.shuffled() }.shuffled()
        var picks: [Pick] = []
        while picks.count < count, piles.contains(where: { !$0.isEmpty }) {
            for i in piles.indices where !piles[i].isEmpty && picks.count < count { picks.append(piles[i].removeFirst()) }
        }
        guard !picks.isEmpty else { throw AppError.message("ListenBrainz has no similar songs for \(name) yet.") }
        let ids = picks.map(\.recording_mbid).joined(separator: ",")
        let info: [String: Info] = (try? await get(Net.url("https://api.listenbrainz.org/1/metadata/recording/", ["recording_mbids": ids, "inc": "artist"]))) ?? [:]
        var out: [ImportedTrack] = []
        for p in picks {
            if let i = info[p.recording_mbid], let title = i.recording?.name {
                out.append(ImportedTrack(title: title, artist: i.artist?.name ?? p.similar_artist_name ?? "", duration: i.recording?.length.map { $0 / 1000 }))
            } else if let t = try? await musicBrainz.recording(p.recording_mbid) { out.append(t) }
        }
        return out
    }
}
