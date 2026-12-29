import Foundation
import Observation

/// Everything the user keeps, stored as one file on the iPhone.
struct Snapshot: Codable {
    var version = 1
    var songs: [String: Song] = [:]
    var library: [String] = []
    var playlists: [Playlist] = []
    var sections: [DJSection] = DJSection.starters
    var history: [String] = []
    var queue = PlayQueue()
    var imports: [ImportJob] = []
    var recentSearches: [String] = []
    var smart: [SmartPlaylist] = SmartPlaylist.starters
    var plays: [PlayEvent] = []
    var taste = Taste()
    /// Artists already looked up for a genre, so each is asked about once.
    var genreChecked: Set<String> = []
}

@MainActor @Observable
final class Library {
    var data: Snapshot { didSet { scheduleSave() } }
    /// Set when the saved file could not be read. The old file is kept.
    private(set) var loadProblem = false
    /// Set when saving fails, for example when the iPhone is full.
    private(set) var saveProblem = false

    @ObservationIgnored private let file: URL
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// Saves run here one at a time, so an older copy never lands after a newer one.
    @ObservationIgnored private let disk = DispatchQueue(label: "app.mixdeck.library", qos: .utility)

    init(file: URL? = nil) {
        let url = file ?? URL.applicationSupportDirectory.appending(path: "library.json")
        self.file = url
        var loaded = Snapshot()
        var problem = false
        if FileManager.default.fileExists(atPath: url.path) {
            do { loaded = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url)) }
            catch {
                problem = true
                try? FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appending(path: "library-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            }
        }
        data = loaded
        loadProblem = problem
    }

    private func scheduleSave() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.saving = nil
            let copy = self.data, target = self.file
            self.disk.async {
                let ok = Library.write(copy, to: target)
                Task { @MainActor in self.saveFinished(ok) }
            }
        }
    }

    private func saveFinished(_ ok: Bool) { if saveProblem == ok { saveProblem = !ok } }

    private nonisolated static func write(_ data: Snapshot, to file: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(data).write(to: file, options: .atomic)
            return true
        } catch { return false }
    }

    /// Saves before returning, for when the app is about to be suspended.

    func saveNow() {
        saving?.cancel()
        saving = nil
        let copy = data, target = file
        saveFinished(disk.sync { Library.write(copy, to: target) })
    }

    // MARK: Songs

    func song(_ id: String) -> Song? { data.songs[id] }
    func songs(_ ids: [String]) -> [Song] { let all = data.songs; return ids.compactMap { all[$0] } }
    /// Always gives a list something to show, even if an entry is damaged.
    func songOrUnknown(_ id: String) -> Song { data.songs[id] ?? Song(id: id, title: "Unknown song", artist: "") }
    var librarySongs: [Song] { songs(data.library) }
    func isSaved(_ id: String) -> Bool { data.library.contains(id) }

    /// Remembers a video's details without adding it to the library.
    @discardableResult
    func remember(_ v: VideoCandidate) -> Song {
        let tidy = YouTubeAPI.tidy(title: v.title, channel: v.channel)
        var s = data.songs[v.id] ?? Song(id: v.id, title: tidy.title, artist: tidy.artist)
        if s.duration == nil { s.duration = v.duration }
        data.songs[v.id] = s
        return s
    }

    func edit(_ id: String, _ change: (inout Song) -> Void) {
        guard var s = data.songs[id] else { return }
        change(&s)
        if s != data.songs[id] { data.songs[id] = s }
    }

    func save(_ ids: [String]) {
        let have = Set(data.library)
        data.library.insert(contentsOf: ids.filter { !have.contains($0) }, at: 0)
    }

    /// Removes songs from the library. Playlists keep them.
    func unsave(_ ids: Set<String>) {
        data.library.removeAll { ids.contains($0) }
        for id in ids { edit(id) { $0.liked = false } }
    }

    func toggleLike(_ id: String) {
        edit(id) { $0.liked.toggle() }
        if song(id)?.liked == true { save([id]) }
    }

    var liked: [Song] { librarySongs.filter(\.liked) }
    var recent: [Song] { songs(data.history) }

    func recordPlay(_ id: String, counted: Bool, seconds: Double = 0) {
        if seconds >= 1 {
            data.plays.append(PlayEvent(songID: id, date: Date(), seconds: seconds))
            if data.plays.count > 20_000 { data.plays.removeFirst(data.plays.count - 20_000) }
        }
        edit(id) { $0.lastPlayed = Date(); if counted { $0.playCount += 1 } }
        data.history.removeAll { $0 == id }
        data.history.insert(id, at: 0)
        if data.history.count > 200 { data.history.removeLast(data.history.count - 200) }
    }

    // MARK: Backup

    /// A copy of everything except keys and sign-ins, which stay in the Keychain.
    func exportBackup() throws -> URL {
        let day = Date().formatted(.iso8601.year().month().day())
        let url = URL.temporaryDirectory.appending(path: "Mixdeck backup \(day).json")
        try JSONEncoder().encode(data).write(to: url, options: .atomic)
        return url
    }

    /// Replaces the library with a backup. The current one is kept beside it in case this was a mistake.
    func restore(from url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let new = try? JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: url)) else {
            throw AppError.message("That file isn’t a Mixdeck backup.")
        }
        saveNow()
        let old = file.deletingLastPathComponent().appending(path: "library-before-restore.json")
        try? FileManager.default.removeItem(at: old)
        try? FileManager.default.copyItem(at: file, to: old)
        data = new
        saveNow()
    }

    // MARK: Playlists

    func playlist(_ id: UUID) -> Playlist? { data.playlists.first { $0.id == id } }

    @discardableResult
    func createPlaylist(_ name: String, songs ids: [String] = [], source: String? = nil, url: URL? = nil) -> UUID {
        let p = Playlist(name: Self.clean(name, fallback: "New Playlist"), songIDs: ids, source: source, sourceURL: url)
        data.playlists.insert(p, at: 0)
        return p.id
    }
    func editPlaylist(_ id: UUID, _ change: (inout Playlist) -> Void) {
        guard let i = data.playlists.firstIndex(where: { $0.id == id }) else { return }
        change(&data.playlists[i])
    }
    func renamePlaylist(_ id: UUID, to name: String) { editPlaylist(id) { $0.name = Self.clean(name, fallback: $0.name) } }
    func add(_ ids: [String], to id: UUID) {
        editPlaylist(id) { p in
            let have = Set(p.songIDs)
            p.songIDs += ids.filter { !have.contains($0) }
        }
    }
    func deletePlaylist(_ id: UUID) { data.playlists.removeAll { $0.id == id } }

    static func clean(_ s: String, fallback: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? fallback : String(t.prefix(100))
    }

    // MARK: Imports

    func job(_ id: UUID) -> ImportJob? { data.imports.first { $0.id == id } }
    func update(_ job: ImportJob) {
        if let i = data.imports.firstIndex(where: { $0.id == job.id }) { data.imports[i] = job } else { data.imports.insert(job, at: 0) }
    }
    func deleteJob(_ id: UUID) { data.imports.removeAll { $0.id == id } }

    /// Turns a reviewed import into a playlist, keeping the original order.
    @discardableResult
    func finish(_ job: ImportJob) -> UUID {
        var seen = Set<String>()
        let ids = job.playable.compactMap { row -> String? in
            guard let v = row.chosen, seen.insert(v.id).inserted else { return nil }
            remember(v)
            // The source's names are cleaner than video titles.
            if row.track.videoID == nil { edit(v.id) { $0.title = row.track.title; if !row.track.artist.isEmpty { $0.artist = row.track.artist } } }
            return v.id
        }
        save(ids)
        deleteJob(job.id)
        return createPlaylist(job.name, songs: ids, source: job.source, url: job.url)
    }
}
