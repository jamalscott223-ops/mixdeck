import Accessibility
import Foundation
import Observation
import SwiftUI

/// Connects the queue, the player, the library and Auto DJ.
@MainActor @Observable
final class AppModel {
    enum DJState: Equatable { case off, reviewing, running }
    enum Tab: Hashable { case home, search, dj, library }
    /// Every screen that can be pushed, from any tab.
    enum Route: Hashable {
        case playlist(UUID), smart(UUID), editSmart(UUID), songs, liked, history, stats, settings
        case importStart, importJob(UUID), importRow(job: UUID, row: UUID)
        case sections, section(UUID), addToPlan(UUID), addToPlaylist(UUID), song(String)
        /// YouTube's own search page. `youtubeFor` chooses the video for one imported song.
        case youtube(String), youtubeFor(job: UUID, row: UUID, words: String)
    }

    static let shared = AppModel(library: Library(file: demoFile), player: WebPlayer())
    private static var demoFile: URL? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { return Demo.makeLibrary() }
        #endif
        return nil
    }

    let library: Library
    let player: WebPlayer
    let spotify = Spotify()
    var importer = ImportService()

    private(set) var dj: DJState = .off
    /// The planned set, editable until each part is reached.
    var plan: [PlannedBlock] = []
    private(set) var toast: String?
    var showsNowPlaying = false
    var tab = Tab.home
    var paths: [Tab: [Route]] = [:]
    /// Text waiting to be put in the import field. `startNow` means the user already chose to import it.
    var incomingLink: (text: String, startNow: Bool)?
    private(set) var sleep: SleepTimer?
    private(set) var isBuildingRadio = false

    @ObservationIgnored private var refusals = 0
    /// Queue items YouTube has just refused, one after the other.
    @ObservationIgnored private var refusedItems: [QueueItem] = []
    /// YouTube is refusing everything, so nothing is skipped until something plays or the user picks a song.
    @ObservationIgnored private var youTubeRefuses = false
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var counted = false
    @ObservationIgnored private var rng = SystemRandomNumberGenerator()
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    @ObservationIgnored private var genreTask: Task<Void, Never>?
    @ObservationIgnored private var heard = 0.0
    @ObservationIgnored private var lastPosition = 0.0
    private(set) var matching: Set<UUID> = []
    var matchProblem: AppError?

    init(library: Library, player: WebPlayer) {
        self.library = library
        self.player = player
        player.onEnded = { [weak self] in self?.songEnded() }
        player.onRefused = { [weak self] id, permanent in self?.refused(id, permanent) }
        player.onDuration = { [weak self] id, seconds in self?.library.edit(id) { if $0.duration == nil { $0.duration = seconds } } }
        player.onTime = { [weak self] now in self?.tick(now) }
        if let song = currentSong { player.load(song.id, autoplay: false) }
    }

    func say(_ text: String) {
        toast = text
        AccessibilityNotification.Announcement(text).post()
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    func open(_ route: Route, in tab: Tab? = nil) {
        if let tab { self.tab = tab }
        showsNowPlaying = false
        paths[self.tab, default: []].append(route)
    }

    /// Counts real listening time, ignoring seeks.
    private func tick(_ now: Double) {
        let step = now - lastPosition
        if step > 0, step < 2 { heard += step; clearRefusals() }
        lastPosition = now
    }

    var queue: PlayQueue {
        get { library.data.queue }
        set { library.data.queue = newValue }
    }
    var currentSong: Song? { queue.current.flatMap { library.song($0.songID) } }
    var currentSection: DJSection? { queue.current?.djSection.flatMap { id in library.data.sections.first { $0.id == id } } }

    // MARK: Playback

    func play(_ ids: [String], startingAt i: Int = 0, shuffled: Bool = false) {
        var list = ids
        var start = i
        if shuffled { list.shuffle(using: &rng); start = 0 }
        guard !list.isEmpty else { return }
        closeListen(skipped: true)
        clearRefusals()
        stopRadio()
        // Picking songs by hand is a manual choice, so an active set ends here.
        if dj == .running { setDJ(false) }
        queue.play(list, startingAt: start)
        retryCurrent()
        startCurrent()
    }
    func play(_ song: Song) { play([song.id]) }

    func playNext(_ ids: [String]) { let idle = queue.current == nil; queue.playNext(ids); say("Playing next"); if idle { startCurrent() } }
    func addToQueue(_ ids: [String]) { let idle = queue.current == nil; queue.append(songIDs: ids); say("Added to queue"); if idle { startCurrent() } }

    func togglePlay() {
        if player.isPlaying { player.pause() }
        else if player.videoID == nil || player.status == .ended { startCurrent() }
        else { player.play() }
    }
    func skip() {
        closeListen(skipped: true)
        clearRefusals()
        if queue.advance(automatic: false) != nil { startCurrent() } else if extendSet() { queue.advance(automatic: false); startCurrent() } else { player.pause() }
    }
    func back() {
        if player.position > 4 || queue.index == 0 { player.seek(to: 0) }
        else if queue.goBack() != nil { startCurrent() }
    }
    func jump(to item: QueueItem) {
        closeListen(skipped: true)
        clearRefusals()
        if queue.jump(to: item.id) != nil { retryCurrent(); startCurrent() }
    }
    private func clearRefusals() { refusals = 0; refusedItems = []; youTubeRefuses = false }
    /// A song the user picks always gets another try, even if YouTube refused it before.
    private func retryCurrent() {
        if let song = currentSong, song.unplayable { library.edit(song.id) { $0.unplayable = false } }
    }
    func shuffleQueue() { queue.shuffleUpNext(using: &rng) }

    private func startCurrent() {
        guard let song = currentSong else { return player.stop() }
        counted = false
        heard = 0
        lastPosition = 0
        if song.unplayable { return advanceAfterFailure(song) }
        player.load(song.id)
        extendIfRunningLow()
    }

    private func songEnded() {
        clearRefusals()
        closeListen(skipped: false)
        if sleep == .endOfSong { setSleep(nil); return say("Sleep timer finished") }
        if queue.advance(automatic: true) != nil { startCurrent() }
        else if extendSet(), queue.advance(automatic: true) != nil { startCurrent() }
    }

    /// Updates listening history, which Auto DJ uses to tell familiar songs from new ones.
    private func closeListen(skipped: Bool) {
        guard !counted, let id = player.videoID, player.position > 5 || !skipped else { return }
        counted = true
        let heardEnough = !skipped || player.position > 60 || (player.duration > 0 && player.position > player.duration / 2)
        library.recordPlay(id, counted: heardEnough, seconds: heard)
        if skipped, player.position < 30 { library.edit(id) { $0.skipCount += 1 } }
    }

    private func refused(_ id: String, _ permanent: Bool) {
        guard permanent, !youTubeRefuses, let song = library.song(id), let item = queue.current, item.songID == id else { return }
        refusedItems.append(item)
        // Three different songs in a row means YouTube is refusing this phone or network, not these songs.
        if Set(refusedItems.map(\.songID)).count >= 3 { return stopForYouTube() }
        library.edit(id) { $0.unplayable = true }
        advanceAfterFailure(song)
    }
    /// Takes back the marks on songs that did nothing wrong, and returns to the one the user wanted.
    private func stopForYouTube() {
        for item in refusedItems { library.edit(item.songID) { $0.unplayable = false } }
        let first = refusedItems.first
        clearRefusals()
        youTubeRefuses = true
        guard let first, queue.jump(to: first.id) != nil else { return player.pause() }
        player.show(first.songID, problem: "YouTube isn’t playing videos here right now. Try again later or on another network.")
        say("YouTube isn’t playing videos right now")
    }
    private func advanceAfterFailure(_ song: Song) {
        refusals += 1
        // Stop after several in a row rather than racing through the whole queue.
        guard refusals < 5 else { say("Several songs in a row can’t play here."); return halt(on: song) }
        say("Skipped “\(song.title)”: YouTube won’t play it here")
        if queue.advance(automatic: false) != nil { startCurrent() }
        else if extendSet(), queue.advance(automatic: false) != nil { startCurrent() }
        else { halt(on: song) }
    }
    /// Stops without leaving an earlier video loaded behind the title of a song that can’t play.
    private func halt(on song: Song) {
        if player.videoID == song.id { player.pause() } else { player.stop() }
    }

    // MARK: Auto DJ

    /// The on/off switch. Turning it off leaves the queue exactly as it is.
    func setDJ(_ on: Bool) {
        if on { if dj == .off { replan(); dj = .reviewing } }
        else { dj = .off; plan = [] }
    }

    func replan() {
        let soon = Set(queue.upNext.map(\.songID) + [queue.current?.songID].compactMap { $0 })
        plan = DJPlanner.plan(sections: library.data.sections, songs: library.librarySongs, avoiding: soon, taste: library.data.taste, using: &rng)
    }
    var plannedCount: Int { plan.reduce(0) { $0 + $1.items.count } }

    func addToPlan(_ songs: [String], block: UUID) {
        guard let i = plan.firstIndex(where: { $0.id == block }) else { return }
        plan[i].items += songs.map { QueueItem(songID: $0, djSection: block) }
    }

    /// Adds the plan to the queue and turns Auto DJ on. `now` puts the set ahead of songs already queued.
    func startSet(now: Bool = false) {
        guard dj == .reviewing, plannedCount > 0 else { return }
        dj = .running
        let hadCurrent = queue.current != nil, finished = player.status == .ended
        let items = plan.flatMap(\.items)
        if now { queue.insertNext(items) } else { queue.append(items) }
        if !hadCurrent { return startCurrent() }
        if now { return skip() }
        if finished, queue.advance(automatic: false) != nil { return startCurrent() }
        if !player.isPlaying { togglePlay() }
        say("Your set starts after the songs already queued")
    }

    /// For Siri and Shortcuts, where the user asked to start straight away.
    func startDJNow() {
        guard dj != .running else { if !player.isPlaying { togglePlay() }; showsNowPlaying = true; return }
        replan()
        guard plannedCount > 0 else { tab = .dj; return say("Add some songs first, then start Auto DJ") }
        dj = .reviewing
        // Asked for now, so the set does not wait behind paused songs. Those play after it.
        startSet(now: !player.isPlaying)
        showsNowPlaying = true
    }

    /// Replaces one planned song with another that fits its section.
    func swapPlanned(_ item: QueueItem, in block: UUID) {
        guard let b = plan.firstIndex(where: { $0.id == block }), let i = plan[b].items.firstIndex(where: { $0.id == item.id }) else { return }
        var single = plan[b].section
        single.minutes = 3
        let used = Set(plan.flatMap { $0.items.map(\.songID) } + queue.items.map(\.songID))
        let pick = DJPlanner.plan(sections: [single], songs: library.librarySongs, avoiding: used, taste: library.data.taste, using: &rng).first?.items.first
        guard let pick else { return say("No other song fits this section") }
        plan[b].items[i] = QueueItem(songID: pick.songID, djSection: block)
    }

    /// Swaps everything Auto DJ has lined up for a fresh plan, using the current sections. Songs the user queued stay.
    func refreshSet() {
        guard dj == .running else { return }
        queue.clearUpcomingDJ()
        extendSet()
        say("Rebuilt the rest of your set")
    }

    func teach(more: Bool) {
        guard let song = currentSong else { return }
        library.edit(song.id) { $0.taste = min(3, max(-3, $0.taste + (more ? 1 : -1))) }
        library.data.taste.learn(song, more: more)
        say(more ? "Auto DJ will play more like this" : "Auto DJ will play less like this")
        if !more, dj == .running { skip() }
    }

    /// Jumps to the first song of the next section.
    var canSkipSection: Bool { dj == .running && nextSectionItem != nil }
    private var nextSectionItem: QueueItem? {
        let now = queue.current?.djSection
        return queue.upNext.first { $0.djSection != nil && $0.djSection != now }
    }
    func skipSection() {
        guard let target = nextSectionItem else { return }
        closeListen(skipped: true)
        let now = queue.current?.djSection
        let passed = queue.upNext.prefix { $0.id != target.id }.filter { $0.djSection != nil && $0.djSection == now }
        queue.remove(Set(passed.map(\.id)))
        // Songs the user queued by hand still play first.
        if queue.advance(automatic: false) != nil { startCurrent() }
    }

    private func extendIfRunningLow() { if dj == .running, queue.upNext.count < 2 { extendSet() } }

    /// Adds another round of the set. Only ever runs while Auto DJ is on.
    @discardableResult
    private func extendSet() -> Bool {
        guard dj == .running else { return false }
        let queued = queue.upNext.map(\.songID) + [queue.current?.songID].compactMap { $0 }
        let recent = Set(library.data.history.prefix(min(100, library.data.library.count / 2))).union(queued)
        let more = DJPlanner.plan(sections: library.data.sections, songs: library.librarySongs, avoiding: recent, taste: library.data.taste, using: &rng)
        let items = more.flatMap(\.items)
        guard !items.isEmpty else { return false }
        queue.append(items)
        return true
    }

    // MARK: Sleep timer

    func setSleep(_ timer: SleepTimer?) {
        sleepTask?.cancel()
        sleep = timer
        guard case .at(let date) = timer else { return }
        sleepTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            self.sleep = nil
            self.player.pause()
        }
    }

    // MARK: Song radio

    /// Plays the song, then adds one batch of similar ones. Nothing is added after that.
    func startRadio(from song: Song) {
        stopRadio()
        if dj == .running { setDJ(false) }   // a radio is the user's own choice of music
        library.remember(VideoCandidate(id: song.id, title: song.title, channel: song.artist, duration: song.duration))
        if currentSong?.id == song.id { queue.clearUpNext() } else { play([song.id]) }
        let hasToken = !(Keychain.get(.listenBrainzToken) ?? "").isEmpty, hasKey = !(Keychain.get(.youtubeKey) ?? "").isEmpty
        guard hasToken, hasKey else {
            addSimilarFromLibrary(to: song)
            return say("Similar songs from your library. Add a ListenBrainz token and YouTube key in Settings for new ones.")
        }
        isBuildingRadio = true
        say("Building a radio from “\(song.title)”")
        radioTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.isBuildingRadio = false } }
            var added = 0
            do {
                for track in try await SongRadio().tracks(like: song) {
                    let row = try await self.importer.match(ImportRow(track: track), library: self.library.librarySongs)
                    try Task.checkCancellation()
                    guard row.state == .matched, let v = row.chosen, !self.queue.items.contains(where: { $0.songID == v.id }) else { continue }
                    self.library.remember(v)
                    self.queue.append(songIDs: [v.id])
                    added += 1
                }
                if added == 0 { self.addSimilarFromLibrary(to: song) }
            } catch {
                guard !(error is CancellationError), !Task.isCancelled else { return }
                if added == 0 { self.addSimilarFromLibrary(to: song) }
                self.say(error.localizedDescription)
            }
        }
    }

    private func stopRadio() { radioTask?.cancel(); isBuildingRadio = false }

    private func addSimilarFromLibrary(to song: Song) {
        func closeness(_ s: Song) -> Double {
            var c = Double.random(in: 0..<0.5)
            if s.artist.lowercased() == song.artist.lowercased() { c += 1 }
            if let g = song.genre?.lowercased(), s.genre?.lowercased() == g { c += 1.5 }
            if let a = s.energy, let b = song.energy { c += 1 - Double(abs(a - b)) * 0.4 }
            return c + library.data.taste.score(s) * 0.5
        }
        let near = library.librarySongs.filter { $0.id != song.id && !$0.unplayable }.map { ($0.id, closeness($0)) }.sorted { $0.1 > $1.1 }
        queue.append(songIDs: near.prefix(15).map(\.0))
    }

    // MARK: Upkeep

    /// Looks up missing genres, one artist a second, so Auto DJ sections can use them.
    func fillGenres() {
        guard genreTask == nil else { return }
        genreTask = Task { [weak self] in
            defer { self?.genreTask = nil }
            while !Task.isCancelled, let self {
                let checked = self.library.data.genreChecked
                var todo: [String: (name: String, ids: [String])] = [:]
                for s in self.library.librarySongs where s.genre == nil && !s.artist.isEmpty {
                    let name = MusicBrainz.mainArtist(s.artist), key = name.lowercased()
                    if !checked.contains(key) { todo[key, default: (name: name, ids: [])].ids.append(s.id) }
                }
                if todo.isEmpty { return }
                // Applied in batches, because every change redraws lists and saves the library.
                var done: [GenreResult] = []
                for (key, artist) in todo {
                    do {
                        let found = try await MusicBrainz.shared.artist(artist.name)
                        done.append(GenreResult(key: key, genre: MusicBrainz.genre(from: found?.tags), ids: artist.ids))
                    } catch { return self.apply(done) }   // busy or offline: try again later
                    if done.count == 25 { self.apply(done); done = [] }
                }
                self.apply(done)
            }
        }
    }

    private struct GenreResult { let key: String; let genre: String?; let ids: [String] }

    private func apply(_ results: [GenreResult]) {
        guard !results.isEmpty else { return }
        var data = library.data
        for artist in results {
            data.genreChecked.insert(artist.key)
            guard let genre = artist.genre else { continue }
            for id in artist.ids {
                guard var s = data.songs[id], s.genre == nil else { continue }
                s.genre = genre
                if s.energy == nil { s.energy = DJPlanner.estimatedEnergy(genre: genre) }
                data.songs[id] = s
            }
        }
        library.data = data
    }

    /// YouTube asks apps not to keep its details for more than 30 days without checking them again.
    func refreshOldDetails() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let kept = ImportJob.withoutOldDetails(library.data.imports)
        if kept != library.data.imports { library.data.imports = kept }
        let old = library.data.songs.values.filter { $0.refreshedAt < Date().addingTimeInterval(-25 * 86400) }.map(\.id)
        guard !old.isEmpty, importer.youtube.key() != nil, let fresh = try? await importer.youtube.videos(old) else { return }
        // One change to the library, because every change redraws lists and saves.
        var data = library.data
        for id in old {
            guard var s = data.songs[id] else { continue }
            s.refreshedAt = Date()
            s.unplayable = fresh[id] == nil
            if let d = fresh[id]?.duration { s.duration = d }
            data.songs[id] = s
        }
        library.data = data
    }

    // MARK: Imports

    func receiveSharedLink() {
        guard let link = SharedInbox.take() else { return }
        openImport(link, startNow: true)
    }
    func openImport(_ link: String? = nil, startNow: Bool = false) {
        if let link { incomingLink = (link, startNow) }
        tab = .library
        showsNowPlaying = false
        paths[.library] = [.importStart]
    }

    /// Works through an import until it is done, the user leaves, or YouTube's search limit is reached.
    func runMatching(_ id: UUID) async {
        guard !matching.contains(id) else { return }
        matching.insert(id)
        matchProblem = nil
        defer { matching.remove(id) }
        let owned = library.librarySongs
        while let job = library.job(id), let row = job.rows.first(where: { $0.state == .waiting }) {
            if Task.isCancelled { return }
            do {
                let result = try await importer.match(row, library: owned)
                // The user may have chosen a match themselves during the search.
                guard library.job(id)?.rows.first(where: { $0.id == row.id })?.state == .waiting else { continue }
                replace(result, in: id)
            } catch is CancellationError { return }
            catch { matchProblem = error as? AppError ?? .message(error.localizedDescription); return }
        }
    }

    /// Tries one row again, optionally with the user's own words.
    func retry(_ rowID: UUID, in id: UUID, text: String? = nil) async throws {
        guard let row = library.job(id)?.rows.first(where: { $0.id == rowID }) else { return }
        replace(try await importer.match(row, library: [], text: text), in: id)
    }

    func choose(_ v: VideoCandidate, for rowID: UUID, in id: UUID) {
        guard var row = library.job(id)?.rows.first(where: { $0.id == rowID }) else { return }
        row.chosen = v
        row.state = .matched
        replace(row, in: id)
    }
    /// Goes back to the import once a video was chosen on YouTube's page.
    func closeYouTubePick() {
        guard var path = paths[tab], case .youtubeFor = path.last else { return }
        path.removeLast()
        if case .importRow = path.last { path.removeLast() }
        paths[tab] = path
    }
    func skipRow(_ rowID: UUID, in id: UUID) {
        guard var row = library.job(id)?.rows.first(where: { $0.id == rowID }) else { return }
        row.state = .skipped
        replace(row, in: id)
    }
    private func replace(_ row: ImportRow, in id: UUID) {
        guard var job = library.job(id), let i = job.rows.firstIndex(where: { $0.id == row.id }) else { return }
        job.rows[i] = row
        library.update(job)
    }
}
