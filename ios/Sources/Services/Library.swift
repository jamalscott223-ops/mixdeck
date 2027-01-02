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
    var mixes: [DJMix] = DJMix.starters
    /// The ID of the mix in use. Anything unknown means the first.
    var chosenMix = ""
    /// Artists the user doesn't want Mixdeck to pick.
    var blocked: [String] = []
    /// Songs put aside for a while, and until when.
    var snoozed: [String: Date] = [:]
    /// Artists whose new albums come first on Home.
    var followed: [String] = []
    /// The user's own transitions, by `SongMix.key`.
    var songMixes: [String: SongMix] = [:]
    /// The user's comments, by song.
    var comments: [String: [SongComment]] = [:]
    /// The name next to the user's comments. Empty until the first one.
    var username = ""
    /// What the comment server hasn't been told yet, oldest first.
    var unsentComments: [CommentTask] = []
    /// People whose comments the user doesn't want to see.
    var blockedPeople: [SongComment.Person] = []
    /// A planned set is playing, so it goes on when the app is opened again.
    var setIsOn = false

    enum CodingKeys: String, CodingKey {
        case version, songs, library, playlists, sections, history, queue, imports, recentSearches, smart, plays, taste, genreChecked, mixes, chosenMix, blocked, snoozed, followed, songMixes, comments, username, unsentComments, blockedPeople, setIsOn
    }
    static let currentVersion = 1
}

extension Snapshot {
    /// Opens files from older and newer versions. Whatever is missing or damaged gets its default, and everything else is kept.
    init(from decoder: Decoder) throws {
        let r = try SafeReader(decoder, CodingKeys.self)
        guard r.has(.songs) || r.has(.library) || r.has(.playlists) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "This is not a Mixdeck library."))
        }
        version = r.value(.version, or: 1)
        songs = r.table(.songs)
        library = Self.unique(r.list(.library) ?? [])
        playlists = r.list(.playlists) ?? []
        sections = r.list(.sections) ?? DJSection.starters
        history = Self.unique(r.list(.history) ?? [])
        queue = r.value(.queue, or: PlayQueue())
        imports = r.list(.imports) ?? []
        recentSearches = r.list(.recentSearches) ?? []
        smart = r.list(.smart) ?? SmartPlaylist.starters
        plays = r.list(.plays) ?? []
        taste = r.value(.taste, or: Taste())
        genreChecked = Set(r.list(.genreChecked) ?? [])
        mixes = r.list(.mixes) ?? DJMix.starters
        chosenMix = r.value(.chosenMix, or: "")
        blocked = r.list(.blocked) ?? []
        snoozed = r.table(.snoozed)
        followed = r.list(.followed) ?? []
        songMixes = r.table(.songMixes)
        comments = r.table(.comments)
        username = r.value(.username, or: "")
        unsentComments = r.list(.unsentComments) ?? []
        blockedPeople = r.list(.blockedPeople) ?? []
        setIsOn = r.value(.setIsOn, or: false)
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }
    }

    var isEmpty: Bool { songs.isEmpty && playlists.isEmpty }

    /// Without the songs that were only ever seen in a search, a chart or a radio. They would pile up and slow down every save.
    func withoutStrays() -> Snapshot {
        var used = Set(library).union(history).union(playlists.flatMap(\.songIDs)).union(queue.items.map(\.songID)).union(plays.map(\.songID))
        for row in imports.flatMap(\.rows) { used.formUnion([row.chosen?.id, row.kept, row.track.videoID].compactMap { $0 }) }
        var tidy = self
        tidy.snoozed = snoozed.filter { $0.value > Date() }
        used.formUnion(tidy.snoozed.keys)
        used.formUnion(comments.keys)
        for pair in songMixes.keys.compactMap(SongMix.songs) { used.formUnion([pair.from, pair.to]) }
        tidy.songs = songs.filter { used.contains($0.key) || $0.value.liked || $0.value.taste != 0 }
        return tidy
    }
}

@MainActor @Observable
final class Library {
    var data: Snapshot {
        didSet {
            listed = nil
            saved = nil
            isChanged = true
            scheduleSave()
        }
    }
    /// Set when the saved file could not be read. The old file is kept.
    private(set) var loadProblem = false
    /// Set when parts of the saved file could not be read and were left out. A copy of the file is kept.
    private(set) var loadDamage = false
    /// Set when saving fails, for example when the iPhone is full.
    private(set) var saveProblem = false

    @ObservationIgnored private let file: URL
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var isChanged = false
    /// The kind of copy still to be made of a file that could not be fully read. Nothing is saved over it before that.
    @ObservationIgnored private var copyFirst: String?
    /// Worked out when first needed and dropped on every change, because lists ask for them on every redraw.
    @ObservationIgnored private var listed: [Song]?
    @ObservationIgnored private var saved: Set<String>?
    /// Saves run here one at a time, so an older copy never lands after a newer one.
    @ObservationIgnored private let disk = DispatchQueue(label: "app.mixdeck.library", qos: .utility)

    init(file: URL? = nil) {
        let url = file ?? URL.applicationSupportDirectory.appending(path: "library.json")
        var loaded = Snapshot()
        var problem = false, damage = false
        if FileManager.default.fileExists(atPath: url.path) {
            do { (loaded, damage) = try Library.read(url) } catch { problem = true }
        }
        // A newer version may have saved things this one doesn't know about.
        let isNewer = loaded.version > Snapshot.currentVersion
        loaded.version = Snapshot.currentVersion
        // Only now, while no screen shows any of them. A file that needs a copy first is left as it is.
        if !problem, !damage, !isNewer { loaded = loaded.withoutStrays() }
        self.file = url
        data = loaded
        loadProblem = problem
        loadDamage = damage
        if problem || damage || isNewer {
            copyFirst = problem ? "unreadable" : damage ? "damaged" : "newer"
            isChanged = true
            if makeCopy() { scheduleSave() }
        }
    }

    private nonisolated static func read(_ file: URL) throws -> (data: Snapshot, isDamaged: Bool) {
        let log = DamageLog(), decoder = JSONDecoder()
        decoder.userInfo[DamageLog.key] = log
        let data = try decoder.decode(Snapshot.self, from: Data(contentsOf: file))
        return (data, log.count > 0)
    }

    /// True when it is safe to save over the file.
    private func makeCopy() -> Bool {
        guard let kind = copyFirst else { return true }
        let name = "library-\(kind)-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(4)).json"
        do { try FileManager.default.copyItem(at: file, to: file.deletingLastPathComponent().appending(path: name)) } catch {
            // Nothing to lose if the file is gone.
            if FileManager.default.fileExists(atPath: file.path) { return false }
        }
        copyFirst = nil
        return true
    }

    private func scheduleSave() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            // Checking an import changes something every second, so those changes are saved together.
            try? await Task.sleep(for: .seconds(self?.data.imports.isEmpty == false ? 10 : 1))
            guard !Task.isCancelled, let self else { return }
            self.saving = nil
            guard self.makeCopy() else { return self.saveFinished(false) }
            self.isChanged = false
            let copy = self.data, target = self.file
            self.disk.async {
                let ok = Library.write(copy, to: target)
                Task { @MainActor in self.saveFinished(ok) }
            }
        }
    }

    private func saveFinished(_ ok: Bool) {
        if !ok { isChanged = true }
        if saveProblem == ok { saveProblem = !ok }
    }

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
        guard isChanged else {
            disk.sync {}   // wait for a save that is still being written
            return
        }
        guard makeCopy() else { return saveFinished(false) }
        isChanged = false
        let copy = data, target = file
        let ok = disk.sync { Library.write(copy, to: target) }
        saveFinished(ok)
    }

    // MARK: Songs

    func song(_ id: String) -> Song? { data.songs[id] }
    func songs(_ ids: [String]) -> [Song] { let all = data.songs; return ids.compactMap { all[$0] } }
    /// Always gives a list something to show, even if an entry is damaged.
    func songOrUnknown(_ id: String) -> Song { data.songs[id] ?? Song(id: id, title: "Unknown song", artist: "") }
    var librarySongs: [Song] {
        // Read every time, so views still notice changes.
        let ids = data.library, all = data.songs
        if let listed { return listed }
        let list = ids.compactMap { all[$0] }
        listed = list
        return list
    }
    func isSaved(_ id: String) -> Bool {
        let ids = data.library
        if let saved { return saved.contains(id) }
        let set = Set(ids)
        saved = set
        return set.contains(id)
    }

    /// Remembers a video's details without adding it to the library.
    @discardableResult
    func remember(_ v: VideoCandidate) -> Song {
        let s = Self.song(for: v, known: data.songs[v.id])
        if data.songs[v.id] != s { data.songs[v.id] = s }
        return s
    }

    /// A song from a list on another service, whether or not its video is known.
    static func song(for t: ImportedTrack, known: [String: Song]) -> Song {
        var s: Song
        if let id = t.videoID {
            s = song(for: VideoCandidate(id: id, title: t.title, channel: t.artist, duration: t.duration), known: known[id])
        } else {
            let id = Song.elsewhereID(title: t.title, artist: t.artist)
            s = known[id] ?? Song(id: id, title: t.title, artist: t.artist, duration: t.duration)
        }
        if s.art == nil { s.art = t.art }
        if s.soundCloud == nil { s.soundCloud = t.soundCloud }
        return s
    }

    /// A song picked on SoundCloud itself. It plays there even when YouTube has it too.
    static func song(onSoundCloud t: ImportedTrack, known: [String: Song]) -> Song? {
        guard let id = t.soundCloud else { return nil }
        var s = known[id] ?? Song(id: id, title: t.title, artist: t.artist, duration: t.duration)
        if s.duration == nil { s.duration = t.duration }
        if s.art == nil { s.art = t.art }
        if s.soundCloud == nil { s.soundCloud = id }
        return s
    }

    /// The songs of a list from elsewhere, remembered but not added to the library. One the user already has is used as it is.
    func songs(from tracks: [ImportedTrack]) -> [Song] {
        let owned = librarySongs, all = data.songs
        let list = tracks.map { Matcher.known($0, in: owned) ?? Self.song(for: $0, known: all) }
        keep(list)
        return list
    }

    /// Remembers songs without adding them to the library, in one change.
    func keep(_ new: [Song]) {
        var songs = data.songs
        for s in new where songs[s.id] == nil { songs[s.id] = s }
        if songs.count != data.songs.count { data.songs = songs }
    }

    private static func song(for v: VideoCandidate, known: Song?) -> Song {
        var s: Song
        if let known { s = known } else {
            let tidy = YouTubeAPI.tidy(title: v.title, channel: v.channel)
            s = Song(id: v.id, title: tidy.title, artist: tidy.artist)
        }
        if s.duration == nil { s.duration = v.duration }
        return s
    }

    func edit(_ id: String, _ change: (inout Song) -> Void) {
        guard var s = data.songs[id] else { return }
        change(&s)
        if s != data.songs[id] { data.songs[id] = s }
    }

    func save(_ ids: [String]) {
        var have = Set(data.library)
        let new = ids.filter { have.insert($0).inserted }
        if !new.isEmpty { data.library.insert(contentsOf: new, at: 0) }
    }

    /// Removes songs from the library. Playlists keep them.
    func unsave(_ ids: Set<String>) {
        data.library.removeAll { ids.contains($0) }
        for id in ids { edit(id) { $0.liked = false } }
    }

    func toggleLike(_ id: String) {
        edit(id) { $0.liked.toggle() }
        guard let song = song(id), song.liked else { return }
        save([id])
        data.taste.learn(song, by: Taste.liked)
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

    /// A copy of everything except sign-ins, which belong to the websites.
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
        guard let found = try? Library.read(url), !(found.isDamaged && found.data.isEmpty) else {
            throw AppError.message("That file isn’t a Mixdeck backup.")
        }
        let current = data, old = file.deletingLastPathComponent().appending(path: "library-before-restore.json")
        guard disk.sync(execute: { Library.write(current, to: old) }) else {
            throw AppError.message("Your current library couldn’t be kept safe first, so nothing was changed. Your iPhone may be out of space.")
        }
        var new = found.data
        new.version = Snapshot.currentVersion
        new.setIsOn = current.setIsOn   // about what is playing now, not about the backup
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
        var p = data.playlists[i]
        change(&p)
        if p != data.playlists[i] { data.playlists[i] = p }
    }
    func renamePlaylist(_ id: UUID, to name: String) { editPlaylist(id) { $0.name = Self.clean(name, fallback: $0.name) } }
    func add(_ ids: [String], to id: UUID) {
        editPlaylist(id) { p in
            var have = Set(p.songIDs)
            p.songIDs += ids.filter { have.insert($0).inserted }
        }
    }
    /// A copy right after the original, for trying something out.
    func duplicatePlaylist(_ id: UUID) {
        guard let i = data.playlists.firstIndex(where: { $0.id == id }) else { return }
        var copy = data.playlists[i]
        copy.id = UUID()
        copy.name = Self.clean("\(copy.name) Copy", fallback: "Playlist Copy")
        copy.createdAt = Date()
        copy.isPinned = false
        copy.cover = nil   // the picture belongs to the original
        copy.source = nil
        copy.sourceURL = nil
        data.playlists.insert(copy, at: i + 1)
    }
    /// Keeps the first of each song. Two uploads of one song count as the same.
    @discardableResult
    func removeDuplicates(in id: UUID) -> Int {
        guard let list = playlist(id) else { return 0 }
        var seen = Set<String>()
        let kept = list.songIDs.filter { songID in seen.insert(song(songID).flatMap { Matcher.identity($0) } ?? songID).inserted }
        editPlaylist(id) { $0.songIDs = kept }
        return list.songIDs.count - kept.count
    }
    /// Names of the folders in use.
    var folders: [String] { Set(data.playlists.compactMap(\.folder)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    func deletePlaylist(_ id: UUID) { CoverStore.remove(playlist(id)?.cover); data.playlists.removeAll { $0.id == id } }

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
        // Worked out on a copy and stored once, so a playlist of thousands is one change instead of thousands.
        let owned = librarySongs
        var songs = data.songs
        let ids = job.ready.compactMap { row -> String? in
            guard let v = row.chosen else {
                // Not looked up yet. It joins as it is, and its video is found when it is about to play.
                var track = row.track
                track.videoID = track.videoID ?? row.kept
                let s = Matcher.known(track, in: owned) ?? Self.song(for: track, known: songs)
                guard seen.insert(s.id).inserted else { return nil }
                songs[s.id] = s
                return s.id
            }
            guard seen.insert(v.id).inserted else { return nil }
            var s = Self.song(for: v, known: songs[v.id])
            // The source's names are cleaner than video titles.
            if s.art == nil { s.art = row.track.art }
            if s.soundCloud == nil { s.soundCloud = row.track.soundCloud }
            if row.track.videoID == nil { s.title = row.track.title; if !row.track.artist.isEmpty { s.artist = row.track.artist } }
            songs[v.id] = s
            return v.id
        }
        data.songs = songs
        save(ids)
        deleteJob(job.id)
        return createPlaylist(job.name, songs: ids, source: job.source, url: job.url)
    }
}
