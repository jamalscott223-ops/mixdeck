import Accessibility
import AVFoundation
import Foundation
import Network
import Observation
import SwiftUI

/// Connects the queue, the player, the library and Auto DJ.
@MainActor @Observable
final class AppModel {
    enum DJState: Equatable { case off, reviewing, running }
    enum Tab: Hashable { case home, search, playlists, dj, library }
    /// Every screen that can be pushed, from any tab.
    enum Route: Hashable {
        case playlist(UUID), smart(UUID), editSmart(UUID), songs, liked, history, stats, settings
        case artists, artist(String), genre(String), forYou(String), taste, sound
        case importStart, importJob(UUID), importRow(job: UUID, row: UUID)
        case mixes, sections, section(UUID), addToPlan(UUID), addToPlaylist(UUID), addToQueue, song(String)
        /// An album, playlist or artist found by a search or in the charts.
        case found(FoundList)
        /// YouTube's own search page.
        case youtube(String)
    }

    static let shared: AppModel = {
        let app = AppModel(library: Library(file: demoFile), player: WebPlayer())
        app.connectLockScreen()
        return app
    }()
    private static var demoFile: URL? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { return Demo.makeLibrary() }
        #endif
        return nil
    }

    let library: Library
    let player: WebPlayer
    let accounts = Accounts()
    let discovery = Discovery()
    var importer = ImportService()

    private(set) var dj: DJState = .off {
        didSet {
            guard dj != oldValue else { return }
            updateMixer()
            let isOn = dj == .running
            if library.data.setIsOn != isOn { library.data.setIsOn = isOn }
        }
    }
    /// The planned set, editable until each part is reached.
    var plan: [PlannedBlock] = []
    private(set) var toast: String?
    /// Takes back what the toast is about.
    private(set) var undo: (() -> Void)?
    /// Auto DJ is looking for music that fits the user's words.
    private(set) var isFindingVibe = false
    /// Nothing that plays counts for the history, the stats or Auto DJ.
    var isPrivate = UserDefaults.standard.bool(forKey: "isPrivate") { didSet { UserDefaults.standard.set(isPrivate, forKey: "isPrivate") } }
    var showsNowPlaying = false
    var tab = Tab.home
    var paths: [Tab: [Route]] = [:]
    /// Text waiting to be put in the import field. `startNow` means the user already chose to import it.
    var incomingLink: (text: String, startNow: Bool)?
    /// The user chose to import a file, so the import page opens the file picker.
    var wantsFile = false
    private(set) var sleep: SleepTimer?
    private(set) var isBuildingRadio = false
    /// The song whose video is being looked for right now.
    private(set) var finding: String?
    /// When Now Playing shows the video by itself.
    var videoChoice: MusicVideo.Choice = (MusicVideo.Choice(rawValue: UserDefaults.standard.string(forKey: "musicVideos") ?? "") ?? .automatic) {
        didSet { UserDefaults.standard.set(videoChoice.rawValue, forKey: "musicVideos"); ownChoice = nil }
    }
    /// What the user tapped in Now Playing, which counts for that song only.
    private var ownChoice: (item: UUID, shows: Bool)?
    /// What a song played before the user switched to its music video.
    @ObservationIgnored private var originals: [String: (video: String?, duration: Double?)] = [:]
    /// The song whose music video is being looked for.
    private(set) var findingVideo: String?
    /// The large cover drifts slowly while its song plays.
    var movingCovers = UserDefaults.standard.object(forKey: "movingCovers") == nil || UserDefaults.standard.bool(forKey: "movingCovers") {
        didSet { UserDefaults.standard.set(movingCovers, forKey: "movingCovers") }
    }
    /// Auto DJ on any song: it adds songs that fit whatever is playing. Off until the user turns it on, because only they change the queue.
    var isMixing = UserDefaults.standard.bool(forKey: "isMixing") {
        didSet {
            guard isMixing != oldValue else { return }
            UserDefaults.standard.set(isMixing, forKey: "isMixing")
            if isMixing { startMixing() } else { stopMixing() }
            updateMixer()
        }
    }
    /// The mix the user chose, with its settings.
    var mix: DJMix { library.data.mixes.first { $0.id.uuidString == library.data.chosenMix } ?? library.data.mixes.first ?? DJMix(name: "Mix") }
    private var justMixed: String?
    /// The song the mix began with.
    @ObservationIgnored private var mixSeed: String?
    /// What is popular now, for Home.
    private(set) var charts = Catalog.Charts()

    /// The song whose video is in the player.
    @ObservationIgnored private var loaded: String?
    @ObservationIgnored private var findTask: Task<Void, Never>?
    @ObservationIgnored private var videoTask: Task<Void, Never>?
    @ObservationIgnored private var lookups: [String: Task<String?, Error>] = [:]
    /// Other videos that fit a song, tried when YouTube refuses the first.
    @ObservationIgnored private var spares: [String: [String]] = [:]
    /// The upcoming song that was last looked up ahead of time.
    @ObservationIgnored private var prepared: String?
    @ObservationIgnored private let awake = KeepAwake()
    @ObservationIgnored private let lockScreen = LockScreen()
    @ObservationIgnored private var backgroundTask: Task<Void, Never>?
    @ObservationIgnored private var wantsMusic = false
    @ObservationIgnored private let network = NWPathMonitor()
    /// The user pressed Back, so songs that can't play are passed in that direction.
    @ObservationIgnored private var isGoingBack = false
    /// Videos YouTube refused, so a new search doesn't choose them again.
    @ObservationIgnored private var refusedVideos: Set<String> = []
    @ObservationIgnored private var refusals = 0
    /// Queue items YouTube has just refused, one after the other.
    @ObservationIgnored private var refusedItems: [QueueItem] = []
    /// YouTube is refusing everything, so nothing is skipped until something plays or the user picks a song.
    @ObservationIgnored private var youTubeRefuses = false
    @ObservationIgnored private var counted = false
    @ObservationIgnored private var rng = SystemRandomNumberGenerator()
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var sleepTask: Task<Void, Never>?
    @ObservationIgnored private var radioTask: Task<Void, Never>?
    @ObservationIgnored private var similarTask: Task<Void, Never>?
    /// The queue has run out and the music goes on as soon as similar songs arrive.
    @ObservationIgnored private var waitsForSimilar = false
    @ObservationIgnored private var genreTask: Task<Void, Never>?
    @ObservationIgnored private var heard = 0.0
    @ObservationIgnored private var lastPosition = 0.0
    /// Where the song was last jumped to, or started.
    @ObservationIgnored private var landed = 0.0
    /// The video that already got its second try after a hiccup.
    @ObservationIgnored private var retried: String?
    /// Where the last saved place in the song is.
    @ObservationIgnored private var placeSaved = 0.0
    private(set) var matching: Set<UUID> = []
    var matchProblem: AppError?

    init(library: Library, player: WebPlayer) {
        self.library = library
        self.player = player
        player.sound = SoundSettings.load()
        // A set that was playing when the app closed is still on.
        if library.data.setIsOn, queue.current != nil { dj = .running }
        if isMixing, queue.repeatMode == .all { queue.repeatMode = .off }   // Auto DJ would wait forever
        updateMixer()
        player.onEnded = { [weak self] in self?.songEnded() }
        player.onRefused = { [weak self] id, permanent in self?.refused(id, permanent) }
        player.onDuration = { [weak self] _, seconds in
            guard let self, let id = self.loaded else { return }
            self.library.edit(id) { if $0.duration == nil { $0.duration = seconds } }
            self.updateLockScreen()
        }
        player.onStatus = { [weak self] in self?.updateLockScreen(); self?.stayAwake() }
        player.onRemote = { [weak self] next in if next { self?.skip() } else { self?.back() } }
        player.onTime = { [weak self] now in self?.tick(now) }
        player.onQuiet = { [weak self] in self?.musicIsOver() }
        if let song = currentSong, let video = song.videoID { loaded = song.id; player.load(video, at: savedPlace(in: song), autoplay: false) }
    }

    // MARK: Picking up where the user left off

    private static let placeKey = "place"
    private func savePlace() {
        guard let id = loaded, player.videoID != nil else { return }
        placeSaved = player.position
        UserDefaults.standard.set(["song": id, "seconds": player.position] as [String: Any], forKey: Self.placeKey)
    }
    private func savedPlace(in song: Song) -> Double {
        guard let saved = UserDefaults.standard.dictionary(forKey: Self.placeKey), saved["song"] as? String == song.id, let seconds = saved["seconds"] as? Double else { return 0 }
        return Self.place(seconds, of: song.duration)
    }
    /// The first seconds and the very end aren't worth going back to.
    static func place(_ seconds: Double, of duration: Double?) -> Double {
        guard seconds > 10 else { return 0 }
        if let duration, duration > 0, seconds > duration - 15 { return 0 }
        return seconds
    }

    func say(_ text: String, undo: (() -> Void)? = nil) {
        toast = text
        self.undo = undo
        AccessibilityNotification.Announcement(text).post()
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(undo == nil ? 3 : 6))
            if !Task.isCancelled { self?.toast = nil; self?.undo = nil }
        }
    }
    func undoLast() {
        let action = undo
        toastTask?.cancel()
        toast = nil
        undo = nil
        action?()
    }
    /// Changes what is next in a way the user can take back.
    func changeQueue(_ message: String, _ change: (inout PlayQueue) -> Void) {
        let before = queue.upNext
        var new = queue
        change(&new)
        queue = new
        say(message) { [weak self] in
            guard let self else { return }
            let gone = Set(self.queue.items.prefix((self.queue.index ?? -1) + 1).map(\.id)), known = Set(before.map(\.id))
            self.queue.replaceUpNext(before.filter { !gone.contains($0.id) } + self.queue.upNext.filter { !known.contains($0.id) })
        }
    }

    func open(_ route: Route, in tab: Tab? = nil) {
        if let tab { self.tab = tab }
        showsNowPlaying = false
        guard paths[self.tab]?.last != route else { return }   // a quick double tap
        paths[self.tab, default: []].append(route)
    }

    /// Counts real listening time, ignoring seeks.
    private func tick(_ now: Double) {
        let step = now - lastPosition
        if step > 0, step < 2 { heard += step; clearRefusals() } else if step != 0 { landed = now }
        lastPosition = now
        if abs(now - placeSaved) > 10 { savePlace() }
        if heard > 2 { prepareNext(); blend(at: now) }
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
        if shuffled {
            let data = library.data
            let wanted = list.filter { id in data.songs[id].map { !data.isUnwanted($0) } ?? true }
            if !wanted.isEmpty { list = wanted }
        }
        guard !list.isEmpty else { return }
        undo = nil   // it would bring back a queue that is gone
        closeListen(skipped: true)
        clearRefusals()
        stopRadio()
        // Picking songs by hand is a manual choice, so an active set ends here.
        if dj == .running { setDJ(false) }
        mixSeed = nil
        var new = queue
        if shuffled { new.play(list, shuffledBy: { mixedUp($0) { $0.songID } }) } else { new.play(list, startingAt: i) }
        queue = new
        retryCurrent()
        startCurrent()
    }
    func play(_ song: Song) { play([song.id]) }

    func playNext(_ ids: [String]) {
        add(ids, ids.count == 1 ? "Playing next" : "Playing \(countOfSongs(ids.count)) next") { $0.insertNext($1) }
    }
    func addToQueue(_ ids: [String]) {
        add(ids, ids.count == 1 ? "Added to queue" : "Added \(countOfSongs(ids.count)) to queue") { $0.enqueue($1) }
    }
    private func add(_ ids: [String], _ message: String, _ change: (inout PlayQueue, [QueueItem]) -> Void) {
        guard !ids.isEmpty else { return }
        let idle = queue.current == nil, new = ids.map { QueueItem(songID: $0) }
        var changed = queue
        change(&changed, new)
        queue = changed
        if idle {
            say(message)
            startCurrent()
        } else {
            let added = Set(new.map(\.id))
            say(message) { [weak self] in self?.queue.remove(added) }
        }
    }

    func togglePlay() {
        if player.isPlaying || finding != nil { pause() }
        // The queue had run out, and songs were added since.
        else if player.status == .ended, queue.repeatMode != .one, !queue.upNext.isEmpty { queue.advance(automatic: false); startCurrent() }
        else if player.videoID == nil || player.status == .ended { startCurrent() }
        else { wantsMusic = true; player.play() }
    }
    func pause() {
        wantsMusic = false
        waitsForSimilar = false   // or the music would start again by itself, even after the sleep timer
        stopFinding()
        player.pause()
        savePlace()
    }
    func skip() {
        let plan = shortMix(5), pair = nextPair.map { SongMix.key($0.from.id, $0.to.id) }
        if !counted, heard > 0, heard < 30 { learn(Taste.skipped) }
        closeListen(skipped: true)
        clearRefusals()
        if queue.advance(automatic: false) != nil {
            if plan != nil { justMixed = pair }
            startCurrent(mixed: plan != nil, with: plan)
        } else if extendSet() { queue.advance(automatic: false); startCurrent() }
        else {
            pause()
            say(waitForSimilar() ? "Finding similar songs…" : "That was the last song in the queue")
        }
    }
    func back() {
        if player.position > 4 || queue.index == 0 { player.seek(to: 0) }
        else if queue.goBack() != nil { clearRefusals(); isGoingBack = true; startCurrent() }
    }
    func jump(to item: QueueItem) {
        closeListen(skipped: true)
        clearRefusals()
        if queue.jump(to: item.id) != nil { retryCurrent(); startCurrent() }
    }
    private func clearRefusals() { refusals = 0; refusedItems = []; youTubeRefuses = false; isGoingBack = false }
    /// A song the user picks always gets another try, even if YouTube refused it before.
    private func retryCurrent() {
        if let song = currentSong, song.unplayable { library.edit(song.id) { $0.unplayable = false } }
    }
    var isShuffled: Bool { queue.isShuffled }
    /// On mixes up what is next. Off puts what is left back in order.
    func toggleShuffle() {
        undo = nil   // it would bring back the order from before
        var new = queue
        if new.isShuffled { new.unshuffle() } else { new.shuffle { mixedUp($0) { $0.songID } } }
        queue = new
    }
    private func mixedUp<T>(_ items: [T], _ id: (T) -> String) -> [T] {
        let songs = library.data.songs, yesterday = Date().addingTimeInterval(-86_400)
        return Shuffler.order(items, artist: { songs[id($0)].map { MusicBrainz.mainArtist($0.artist).lowercased() } ?? "" },
                              isFresh: { (songs[id($0)]?.lastPlayed ?? .distantPast) < yesterday }, using: &rng)
    }
    /// A few seconds back or ahead.
    func nudge(_ seconds: Double) {
        guard player.duration > 0 else { return }
        player.seek(to: min(max(0, player.position + seconds), max(0, player.duration - 1)))
        updateLockScreen()
    }

    /// `mixed` is true when Auto DJ goes from one song into the next.
    private func startCurrent(mixed: Bool = false, with plan: SongMix? = nil, at start: Double? = nil) {
        stopFinding()
        videoTask?.cancel()
        findingVideo = nil
        guard let song = currentSong else { return player.stop() }
        counted = false
        heard = 0
        lastPosition = 0
        placeSaved = 0
        retried = nil
        wantsMusic = true
        waitsForSimilar = false
        if song.unplayable { return advanceAfterFailure(song) }
        if let video = song.videoID {
            loaded = song.id
            player.load(video, at: start ?? plan?.startAt ?? (mixed ? intro(of: song) : 0), fadesIn: mixed && mix.blend > 0, with: plan)
        } else { find(song) }
        stayAwake()
        updateLockScreen()
        extendIfRunningLow()
    }

    /// Where Auto DJ starts a song.
    private func intro(of song: Song) -> Double { picksNext && (song.duration ?? 0) > 90 ? Double(mix.intro) : 0 }

    // MARK: Finding videos

    /// Songs from other services get their YouTube video the first time they play.
    private func find(_ song: Song) {
        player.stop()
        finding = song.id
        findTask = Task { [weak self] in
            do {
                guard let video = try await self?.video(for: song) else {
                    guard let self, !Task.isCancelled, self.finding == song.id else { return }
                    self.finding = nil
                    return self.advanceAfterFailure(song, "Skipped “\(song.title)”: not found on YouTube")
                }
                guard let self, !Task.isCancelled, self.finding == song.id else { return }
                self.finding = nil
                self.loaded = song.id
                self.player.load(video)
            } catch {
                guard let self, !Task.isCancelled, self.finding == song.id else { return }
                self.finding = nil
                self.player.fail(error.localizedDescription)   // no connection, for example. Play tries again.
            }
        }
    }
    private func stopFinding() { findTask?.cancel(); finding = nil }

    private func video(for song: Song) async throws -> String? {
        if let known = library.song(song.id)?.videoID { return known }
        let work = lookups[song.id] ?? Task { [weak self] in try await self?.lookUp(song) }
        lookups[song.id] = work
        defer { lookups[song.id] = nil }
        return try await work.value
    }

    private func lookUp(_ song: Song) async throws -> String? {
        let track = ImportedTrack(title: song.title, artist: song.artist, duration: song.duration, soundCloud: song.soundCloud)
        let row = try await importer.match(ImportRow(track: track), library: [])
        let good = Matcher.rank(track, row.candidates.filter { !SoundCloud.isSong($0.id) }).filter { $0.score >= Matcher.maybe && !refusedVideos.contains($0.video.id) }.map(\.video.id)
        let isSure = row.state == .matched && !SoundCloud.isSong(row.chosen?.id)
        let original = song.soundCloud.flatMap { refusedVideos.contains($0) ? nil : $0 }
        guard let best = isSure ? good.first ?? original : original ?? good.first else { return nil }
        spares[song.id] = Array((good + [original].compactMap { $0 }).filter { $0 != best }.prefix(3))
        library.edit(song.id) { $0.video = best; $0.refreshedAt = Date() }
        return best
    }

    /// Looks up the next song while this one plays, so there is no wait between them.
    private func prepareNext() {
        guard let next = queue.upNext.first?.songID, next != prepared else { return }
        prepared = next
        guard let song = library.song(next), song.videoID == nil, !song.unplayable else { return }
        Task { [weak self] in
            do { _ = try await self?.video(for: song) } catch {
                // No connection, for example. Looks again in a while.
                try? await Task.sleep(for: .seconds(20))
                if self?.prepared == next { self?.prepared = nil }
            }
        }
    }

    // MARK: Music videos

    /// Whether Now Playing shows the video or the cover.
    var showsVideo: Bool {
        guard let item = queue.current else { return false }
        if let own = ownChoice, own.item == item.id { return own.shows }
        switch videoChoice {
        case .automatic: return player.picture == .video
        case .always: return true
        case .off: return false
        }
    }
    func toggleVideo() {
        guard let item = queue.current, let song = currentSong, findingVideo == nil else { return }
        // This upload is only a picture, so there is nothing to watch in it.
        if !showsVideo, player.picture == .picture { return findMusicVideo(for: song) }
        let wasShown = showsVideo
        ownChoice = (item: item.id, shows: !wasShown)
        // Back to the song as it was, not just to its cover: the music video can have talking and scenes in it.
        if wasShown, let original = originals.removeValue(forKey: song.id) {
            let id = original.video ?? song.id
            let others = (spares[song.id] ?? []).filter { $0 != id }
            spares[song.id] = others.isEmpty ? nil : others
            swap(song, to: id, saved: original.video, duration: original.duration, length: original.duration)
        }
    }
    /// Only ever after a tap, because the music video can sound different.
    private func findMusicVideo(for song: Song) {
        findingVideo = song.id
        videoTask = Task { [weak self] in
            guard let youtube = self?.importer.youtube else { return }
            do {
                let found = try await youtube.search(MusicVideo.query(for: song), limit: 10)
                guard let self, !Task.isCancelled, self.findingVideo == song.id else { return }
                self.findingVideo = nil
                guard let item = self.queue.current, let now = self.currentSong, now.id == song.id else { return }
                let avoided = self.refusedVideos.union([now.videoID].compactMap { $0 })
                guard let video = MusicVideo.pick(for: now, from: found, not: avoided) else { return self.say("No music video found") }
                self.ownChoice = (item: item.id, shows: true)
                self.change(now, to: video)
            } catch {
                guard let self, !Task.isCancelled, self.findingVideo == song.id else { return }
                self.findingVideo = nil
                self.say(error.localizedDescription)
            }
        }
    }
    /// Plays another upload of the song that is on, from the same place when both are equally long.
    private func change(_ song: Song, to video: VideoCandidate) {
        let earlier = [song.videoID].compactMap { $0 }
        if originals[song.id] == nil { originals[song.id] = (video: song.video, duration: song.duration) }
        // If YouTube refuses it, the song goes back to what it played before.
        spares[song.id] = earlier + (spares[song.id] ?? []).filter { $0 != video.id && !earlier.contains($0) }
        swap(song, to: video.id, saved: video.id, duration: nil, length: video.duration)
    }
    private func swap(_ song: Song, to id: String, saved: String?, duration: Double?, length: Double?) {
        let place = player.status != .ended && MusicVideo.isSameLength(length, player.duration) ? player.position : 0
        library.edit(song.id) { $0.video = saved; $0.duration = duration }
        loaded = song.id
        retried = nil
        lastPosition = place
        player.load(id, at: place, autoplay: player.isPlaying)
        updateLockScreen()
    }

    // MARK: Lock screen and background

    private func connectLockScreen() {
        lockScreen.connect(
            play: { [weak self] in if let self, !self.player.isPlaying, self.finding == nil { self.togglePlay() } },
            pause: { [weak self] in self?.pause() },
            toggle: { [weak self] in self?.togglePlay() },
            next: { [weak self] in self?.skip() },
            back: { [weak self] in self?.back() },
            seek: { [weak self] to in self?.player.seek(to: to); self?.updateLockScreen() })
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor [weak self] in self?.connectionIsBack() }
        }
        network.start(queue: .main)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            let options = AVAudioSession.InterruptionOptions(rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            guard type == .ended, options.contains(.shouldResume) else { return }
            Task { @MainActor [weak self] in self?.callIsOver() }
        }
    }
    /// Carries on after a tunnel or a lift, if the music stopped for want of a connection.
    private func connectionIsBack() {
        guard wantsMusic, finding == nil, !youTubeRefuses, case .failed = player.status else { return }
        if player.videoID == nil { startCurrent() } else { player.play() }
    }
    private func callIsOver() {
        if wantsMusic, player.status == .paused { player.play() }
    }
    /// Music that starts from the lock screen, or again after a call, needs the app kept awake as well.
    private func stayAwake() {
        if player.isPlaying || finding != nil, !awake.isOn, UIApplication.shared.applicationState == .background { enterBackground() }
    }
    private func updateLockScreen() {
        player.card = currentSong.map { PlayingCard($0) }
        lockScreen.show(currentSong, position: player.position, duration: player.duration, isPlaying: player.isPlaying || finding != nil, rate: player.rate)
    }

    /// Carries on when the phone locks or another app opens. iOS pauses a web page's video at that moment, so it is started again.
    func enterBackground() {
        guard player.isPlaying || finding != nil else { return }
        wantsMusic = true
        awake.start()
        backgroundTask?.cancel()
        backgroundTask = Task { [weak self] in
            for wait in [0.4, 0.8, 1.6, 3] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                if self.player.status == .paused, self.wantsMusic { self.player.play() }
            }
            // Paused for five minutes: let the phone rest.
            var quiet = 0
            while quiet < 10 {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                quiet = self.player.isPlaying || self.finding != nil ? 0 : quiet + 1
            }
            self?.awake.stop()
        }
    }
    func enterForeground() {
        backgroundTask?.cancel()
        awake.stop()
    }

    func loadCharts() async {
        guard charts.songs.isEmpty else { return }
        let new = await Catalog(send: importer.send).charts()
        if !new.songs.isEmpty || !new.albums.isEmpty { charts = new }
    }

    private func songEnded(with plan: SongMix? = nil) {
        clearRefusals()
        if !counted, heard > 30 { learn(Taste.finished) }
        closeListen(skipped: false)
        if sleep == .endOfSong { wantsMusic = false; setSleep(nil); return say("Sleep timer finished") }
        if queue.advance(automatic: true) != nil { startCurrent(mixed: picksNext, with: plan) }
        else if extendSet(), queue.advance(automatic: true) != nil { startCurrent() }
        else { _ = waitForSimilar() }
    }

    /// Updates listening history, which Auto DJ uses to tell familiar songs from new ones.
    private func closeListen(skipped: Bool) {
        guard !counted, player.videoID != nil, let id = loaded, !skipped || (player.position > 5 && heard > 0) else { return }
        counted = true
        if isPrivate { return }
        let heardEnough = !skipped || player.position > 60 || (player.duration > 0 && player.position > player.duration / 2)
        library.recordPlay(id, counted: heardEnough, seconds: heard)
        if skipped, player.position < 30 { library.edit(id) { $0.skipCount += 1 } }
    }

    private func refused(_ id: String, _ permanent: Bool) {
        guard permanent else { return tryOnceMore(id) }
        guard !youTubeRefuses, let item = queue.current, let song = library.song(item.songID), song.videoID == id else { return }
        // Its video was found on an earlier day and has been blocked since, so it is looked up again.
        if song.isFromElsewhere, spares[song.id] == nil {
            refusedVideos.insert(id)
            library.edit(song.id) { $0.video = nil }
            return startCurrent()
        }
        if let spare = spares[song.id]?.first {
            spares[song.id]?.removeFirst()
            refusedVideos.insert(id)
            ownChoice = nil
            let original = originals.removeValue(forKey: song.id)
            library.edit(song.id) {
                $0.video = spare
                if let original { $0.duration = original.duration }   // not the music video's
            }
            return startCurrent()
        }
        // A music video the user switched to on an earlier day. The song's own upload may still play.
        if !song.isFromElsewhere, let video = song.video, video != song.id {
            refusedVideos.insert(id)
            library.edit(song.id) { $0.video = nil; $0.duration = nil }
            return startCurrent()
        }
        refusedItems.append(item)
        // Three different songs in a row means YouTube is refusing this phone or network, not these songs.
        if Set(refusedItems.map(\.songID)).count >= 3 { return stopForYouTube() }
        library.edit(song.id) { $0.unplayable = true }
        advanceAfterFailure(song)
    }
    /// A slow connection or a hiccup in the player shouldn't end the music, above all with the phone locked.
    private func tryOnceMore(_ id: String) {
        guard wantsMusic, retried != id, player.videoID == id else { return }
        retried = id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, self.wantsMusic, self.player.videoID == id, case .failed = self.player.status else { return }
            self.player.play()
        }
    }
    /// Takes back the marks on songs that did nothing wrong, and returns to the one the user wanted.
    private func stopForYouTube() {
        for item in refusedItems {
            library.edit(item.songID) {
                $0.unplayable = false
                if $0.isFromElsewhere { $0.video = nil }   // the first choice was as good as any
            }
        }
        let first = refusedItems.first
        clearRefusals()
        refusedVideos = []
        youTubeRefuses = true
        guard let first, queue.jump(to: first.id) != nil else { return player.pause() }
        let problem = "YouTube isn’t playing videos here right now. Try again later or on another network."
        loaded = first.songID
        if let video = library.song(first.songID)?.videoID { player.show(video, problem: problem) } else { player.fail(problem) }
        say("YouTube isn’t playing videos right now")
    }
    private func advanceAfterFailure(_ song: Song, _ reason: String? = nil) {
        refusals += 1
        // Stop after several in a row rather than racing through the whole queue.
        guard refusals < 5 else { say("Several songs in a row can’t play here."); return halt(on: song) }
        say(reason ?? "Skipped “\(song.title)”: \(song.isOnSoundCloud ? "SoundCloud" : "YouTube") won’t play it here")
        if isGoingBack, queue.goBack() != nil { return startCurrent() }
        isGoingBack = false
        if queue.advance(automatic: false) != nil { startCurrent() }
        else if extendSet(), queue.advance(automatic: false) != nil { startCurrent() }
        else { halt(on: song) }
    }
    /// Stops without leaving an earlier video loaded behind the title of a song that can’t play.
    private func halt(on song: Song) {
        wantsMusic = false
        if player.videoID != nil, loaded == song.id { player.pause() } else { player.stop() }
    }

    // MARK: Auto DJ

    /// The on/off switch. Turning it off leaves the queue exactly as it is.
    func setDJ(_ on: Bool) {
        if on { if dj == .off { replan(); dj = .reviewing } }
        else { dj = .off; plan = [] }
    }

    /// The switch, turned off by hand while a set plays. Auto DJ goes on if it was on before.
    func endSet() {
        setDJ(false)
        addSimilar()
    }

    func replan() {
        let soon = Set(queue.upNext.map(\.songID) + [queue.current?.songID].compactMap { $0 })
        plan = DJPlanner.plan(sections: library.data.sections, songs: djSongs, avoiding: soon, taste: library.data.taste, using: &rng)
    }
    var plannedCount: Int { plan.reduce(0) { $0 + $1.items.count } }

    func addToPlan(_ songs: [String], block: UUID) {
        guard let i = plan.firstIndex(where: { $0.id == block }) else { return }
        plan[i].items += songs.map { QueueItem(songID: $0, djSection: block) }
    }

    /// Adds the plan to the queue and turns Auto DJ on. `now` puts the set ahead of songs already queued.
    func startSet(now: Bool = false) {
        guard dj == .reviewing, plannedCount > 0 else { return }
        // Auto DJ rests while the set plays and is back after it, so the user never has to turn it on again.
        if isMixing { dropPicks(); waitsForSimilar = false; mixSeed = nil }
        dj = .running
        let hadCurrent = queue.current != nil, finished = player.status == .ended
        let items = plan.flatMap(\.items)
        if now { queue.insertNext(items) } else { queue.append(items) }
        if !hadCurrent { return startCurrent() }
        if now { return skip() }
        if finished, queue.advance(automatic: false) != nil { return startCurrent() }
        if !player.isPlaying, finding == nil { togglePlay() }
        say("Your set starts after the songs already queued")
    }

    /// For Siri and Shortcuts, where the user asked to start straight away.
    func startDJNow() {
        guard dj != .running else { if !player.isPlaying, finding == nil { togglePlay() }; showsNowPlaying = true; return }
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
        let pick = DJPlanner.plan(sections: [single], songs: djSongs, avoiding: used, taste: library.data.taste, using: &rng).first?.items.first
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

    /// Auto DJ learns from listening: finishing a song counts for its artist, skipping it early counts against.
    private func learn(_ step: Double) {
        guard !isPrivate, let song = loaded.flatMap({ library.song($0) }) else { return }
        library.data.taste.learn(song, by: step)
        if step < 0 { dropDislikedPicks() }
    }
    private func dropDislikedPicks() {
        let data = library.data
        let bad = queue.upNext.filter { item in
            guard item.djSection != nil, let song = data.songs[item.songID] else { return false }
            return data.isUnwanted(song) || (item.djSection == DJMix.mark && data.taste.score(song) <= Self.unwanted)
        }
        if !bad.isEmpty { queue.remove(Set(bad.map(\.id))) }
    }
    /// Auto DJ doesn't play new songs that score this low.
    private static let unwanted = -0.25

    /// The library without what the user put aside.
    private var djSongs: [Song] {
        let data = library.data
        return data.blocked.isEmpty && data.snoozed.isEmpty ? library.librarySongs : library.librarySongs.filter { !data.isUnwanted($0) }
    }

    func block(artistOf song: Song) {
        let name = MusicBrainz.mainArtist(song.artist)
        guard !name.isEmpty, !library.data.isBlocked(artist: name) else { return }
        library.data.blocked.append(name)
        leaveOut(song)
        say("Mixdeck won’t pick \(name)") { [weak self] in self?.library.data.blocked.removeAll { $0 == name } }
    }
    func snooze(_ song: Song) {
        library.keep([song])
        library.data.snoozed[song.id] = Date().addingTimeInterval(30 * 86_400)
        leaveOut(song)
        say("Snoozed for 30 days") { [weak self] in self?.library.data.snoozed[song.id] = nil }
    }
    private func leaveOut(_ song: Song) {
        dropDislikedPicks()
        if isMixing || dj == .running, currentSong?.id == song.id { skip() }
    }

    func teach(more: Bool) {
        guard let song = currentSong else { return }
        library.edit(song.id) { $0.taste = min(3, max(-3, $0.taste + (more ? 1 : -1))) }
        library.data.taste.learn(song, more: more)
        say(more ? "Auto DJ will play more like this" : "Auto DJ will play less like this")
        if !more, dj == .running || isMixing { dropDislikedPicks(); skip() }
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
        clearRefusals()
        let now = queue.current?.djSection
        let passed = queue.upNext.prefix { $0.id != target.id }.filter { $0.djSection != nil && $0.djSection == now }
        queue.remove(Set(passed.map(\.id)))
        // Songs the user queued by hand still play first.
        if queue.advance(automatic: false) != nil { startCurrent() }
    }

    private func extendIfRunningLow() {
        if dj == .running { if queue.upNext.count < 2 { extendSet() } } else { addSimilar() }
    }

    /// Adds another round of the set. Only ever runs while Auto DJ is on.
    @discardableResult
    private func extendSet() -> Bool {
        guard dj == .running else { return false }
        let queued = queue.upNext.map(\.songID) + [queue.current?.songID].compactMap { $0 }
        let recent = Set(library.data.history.prefix(min(100, library.data.library.count / 2))).union(queued)
        let more = DJPlanner.plan(sections: library.data.sections, songs: djSongs, avoiding: recent, taste: library.data.taste, using: &rng)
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
            self.pause()
        }
    }

    // MARK: Song radio

    /// Plays the song, then adds one batch of similar ones. Nothing is added after that.
    func startRadio(from song: Song) {
        stopRadio()
        if dj == .running { setDJ(false) }   // a radio is the user's own choice of music
        library.keep([song])
        if currentSong?.id == song.id { queue.clearUpNext() } else { play([song.id]) }
        similarTask?.cancel()   // the radio brings its own songs
        similarTask = nil
        isBuildingRadio = true
        say("Building a radio from “\(song.title)”")
        radioTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.isBuildingRadio = false } }
            do {
                let tracks = try await SongRadio(send: self.importer.send).tracks(like: song)
                try Task.checkCancellation()
                var have = Set(self.queue.items.map(\.songID))
                let songs = self.library.songs(from: tracks), data = self.library.data
                self.queue.append(songIDs: songs.filter { !data.isUnwanted($0) && have.insert($0.id).inserted }.map(\.id))
            } catch {
                guard !(error is CancellationError), !Task.isCancelled else { return }
                self.addSimilarFromLibrary(to: song)
                self.say("Similar songs from your library")
            }
        }
    }

    /// Songs the user doesn't have yet, near the ones given.
    func newSongs(like seeds: [Song], avoiding: Set<String>, limit: Int) async -> [Song] {
        var tracks: [ImportedTrack] = []
        for seed in seeds { tracks += ((try? await SongRadio(send: importer.send).tracks(like: seed)) ?? []).prefix(15) }
        if Task.isCancelled { return [] }
        var have = avoiding
        let songs = library.songs(from: tracks), data = library.data
        let new = songs.filter { !$0.unplayable && !data.isUnwanted($0) && have.insert($0.id).inserted }
        return Array(DJMix.ranked(new, taste: data.taste, using: &rng).prefix(limit))
    }

    /// Plays what fits the user's own words, such as "chill r&b for a night drive", and lets Auto DJ carry on from there.
    func playVibe(_ words: String) async {
        let wish = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wish.isEmpty, !isFindingVibe else { return }
        isFindingVibe = true
        defer { isFindingVibe = false }
        let lists = (try? await Catalog(send: importer.send).youTubePlaylists("\(wish) songs")) ?? []
        for list in lists.prefix(4) {
            guard let link = ImportLink.parse(list.link), let found = try? await importer.fetch(link) else { continue }
            let songs = library.songs(from: found.tracks), data = library.data
            // Hour-long videos are whole mixes, not songs.
            let good = songs.filter { !$0.unplayable && !data.isUnwanted($0) && ($0.duration ?? 200) < 900 }
            guard good.count >= 5 else { continue }
            play(DJMix.ranked(good, taste: data.taste, using: &rng).prefix(50).map(\.id))
            isMixing = true
            showsNowPlaying = true
            return
        }
        say("Nothing found for “\(wish)”. Try other words.")
    }

    /// From the app icon's menu or Siri.
    func run(_ action: QuickAction) {
        switch action {
        case .liked:
            let ids = library.liked.map(\.id)
            if ids.isEmpty { say("You haven’t liked any songs yet") } else { play(ids, shuffled: true) }
        case .shuffle:
            if library.data.library.isEmpty { say("Your library is empty") } else { play(library.data.library, shuffled: true) }
        case .dj: startDJNow()
        case .search:
            showsNowPlaying = false
            paths[.search] = []
            tab = .search
        }
    }

    // MARK: Mixing on from any song

    /// Auto DJ is choosing the songs right now. It rests during a planned set.
    private var picksNext: Bool { isMixing && dj != .running }

    /// The repeat button. A queue that repeats never runs low, so with Auto DJ on only the song itself can repeat.
    func changeRepeat() {
        switch queue.repeatMode {
        case .off where isMixing:
            queue.repeatMode = .one
            say("Repeating this song. Auto DJ is still on.")
        case .off: queue.repeatMode = .all
        case .all: queue.repeatMode = .one
        case .one: queue.repeatMode = .off
        }
        addSimilar()
    }

    private func startMixing() {
        if dj != .off { setDJ(false) }
        mixSeed = currentSong?.id
        // A queue that repeats never runs low, so Auto DJ would wait forever.
        if queue.repeatMode != .off { queue.repeatMode = .off; say("Auto DJ is on. Repeat is off.") }
        addSimilar()
    }
    /// Off means off: whatever Auto DJ was still going to play leaves the queue. The song that is on carries on.
    private func stopMixing() {
        dropPicks()
        waitsForSimilar = false
    }
    private func dropPicks() {
        similarTask?.cancel()
        similarTask = nil
        queue.remove(Set(queue.upNext.filter { $0.djSection == DJMix.mark }.map(\.id)))
    }
    /// Picks again after the settings have changed.
    func remix() {
        guard isMixing else { return }
        dropPicks()
        addSimilar()
    }

    /// Auto DJ and saved mixes need a player that can play two songs at once.
    func updateMixer() { player.mixes = isMixing || dj == .running || !library.data.songMixes.isEmpty }

    /// The two songs of the last transition, while the second one plays.
    var mixedPair: (from: Song, to: Song)? {
        guard let pair = justMixed.flatMap(SongMix.songs), pair.to == currentSong?.id,
              let from = library.song(pair.from), let to = library.song(pair.to) else { return nil }
        return (from, to)
    }

    /// What the user saved for these two songs.
    func savedMix(_ from: String, _ to: String) -> SongMix? { library.data.songMixes[SongMix.key(from, to)] }
    /// Nil goes back to automatic.
    func saveMix(_ new: SongMix?, _ from: String, _ to: String) {
        library.data.songMixes[SongMix.key(from, to)] = new
        updateMixer()
    }
    /// The user's own mix first, then what Auto DJ does, then the plain crossfade. Nil means no overlap.
    func plannedMix(_ from: String, _ to: String) -> SongMix? {
        if let own = savedMix(from, to) { return own }
        if isMixing || dj == .running, mix.blend > 0 { return SongMix(seconds: Double(mix.blend)) }
        let crossfade = player.sound.crossfade
        return crossfade > 0 ? SongMix(style: .smooth, seconds: Double(crossfade), matchesBeat: false) : nil
    }
    /// Plays the moments before the transition, so the user can hear it. Works again right after it, to compare.
    func tryMix(_ from: String, _ to: String) {
        let isPlaying = currentSong?.id == from && queue.upNext.first?.songID == to
        let plan = savedMix(from, to) ?? plannedMix(from, to) ?? SongMix()
        let length = (isPlaying && player.duration > 0 ? player.duration : library.song(from)?.duration) ?? 0
        guard length > 45 else { return say("This song is too short to mix") }
        // Without Auto DJ or a saved mix nothing would happen at the end.
        if plannedMix(from, to) == nil { saveMix(plan, from, to) }
        let end = length - min(lead(plan) + outro(of: length), length / 3), place = max(0, min(plan.leaveAt ?? end, end) - 20)
        if isPlaying {
            player.seek(to: place)
            if !player.isPlaying { togglePlay() }
        } else if let now = queue.index, now > 0, queue.current?.songID == to, queue.items[now - 1].songID == from {
            queue.goBack()
            startCurrent(at: place)
        } else { return say("These two aren’t next to each other in the queue any more") }
        say("The mix starts in about 20 seconds")
    }

    /// Auto DJ is on in either form: picking songs itself, or playing a planned set.
    var djIsOn: Bool { isMixing || dj == .running }

    /// The song that is on and the one after it, when that one is ready to play.
    private var nextPair: (from: Song, to: Song)? {
        guard let from = currentSong, let to = queue.upNext.first.flatMap({ library.song($0.songID) }), to.videoID != nil, !to.unplayable else { return nil }
        return (from, to)
    }
    /// Seconds at the end that Auto DJ leaves out. Many videos end with credits, talking or silence, and a mix there is never heard.
    private func outro(of length: Double) -> Double { djIsOn && mix.leavesEarly ? min(20, length * 0.1) : 0 }

    /// What a mix needs of the song: its own length, and a moment before it to bring both songs to one tempo and wait for a bar.
    private func lead(_ plan: SongMix) -> Double { plan.seconds + (plan.matchesBeat && plan.seconds >= 8 ? 8 : 1.5) }

    /// Where in the song the next mix begins. Nil when there won't be one.
    var mixesAt: Double? {
        guard player.canOverlap, player.duration > 45, queue.repeatMode != .one, sleep != .endOfSong,
              let pair = nextPair, let plan = plannedMix(pair.from.id, pair.to.id) else { return nil }
        let end = player.duration - min(lead(plan) * player.rate + outro(of: player.duration), player.duration / 3)
        return plan.leaveAt.map { min($0, end) } ?? end
    }

    /// Goes into the next song a little early, as a DJ would. Any two songs will do, as long as the next one has been found.
    private func blend(at now: Double) {
        guard player.status == .playing, queue.repeatMode != .one, sleep != .endOfSong, let pair = nextPair, let video = pair.to.videoID,
              let plan = plannedMix(pair.from.id, pair.to.id) else { return }
        let overlaps = player.canOverlap
        // Without an overlap an early end is only a cut, so the song plays out, unless the user chose where to leave it.
        guard overlaps || plan.leaveAt != nil else { return }
        // After a jump it listens for a moment first, unless the song is nearly over. Without the sound there is nothing to mix.
        if overlaps, (0..<5).contains(now - landed), player.duration - now > 4 { return }
        // Lining the beats up takes a moment before the next song is heard.
        let early = overlaps ? lead(plan) * player.rate + outro(of: player.duration) : 0.2
        switch Handover.at(now, duration: player.duration, early: early, leaveAt: plan.leaveAt) {
        case .stay: break
        case .go:
            justMixed = overlaps ? SongMix.key(pair.from.id, pair.to.id) : nil
            songEnded(with: overlaps ? plan : nil)
        case .getReady:
            guard overlaps else { return }
            let start = plan.startAt ?? intro(of: pair.to)
            player.getReady(video, at: start, free: start == 0 && plan.startAt == nil)
        }
    }

    /// A mix that starts right away: for Next with Auto DJ on, and when the music ends before the video does.
    private func shortMix(_ longest: Double) -> SongMix? {
        guard djIsOn, mix.blend > 0, player.status == .playing, player.canOverlap, queue.repeatMode != .one, let pair = nextPair else { return nil }
        var plan = savedMix(pair.from.id, pair.to.id) ?? SongMix()
        plan.seconds = min(plan.seconds, longest)
        plan.leaveAt = nil
        return plan
    }
    var canMixNow: Bool { queue.repeatMode != .one && !player.isMixing && nextPair != nil }
    /// The button: the whole mix, now instead of near the end.
    func mixNow() {
        guard let pair = nextPair, let plan = shortMix(SongMix.lengths.upperBound), sleep != .endOfSong else { return skip() }
        justMixed = SongMix.key(pair.from.id, pair.to.id)
        var full = plan
        if savedMix(pair.from.id, pair.to.id) == nil { full.seconds = Double(mix.blend) }
        songEnded(with: full)
    }
    private func musicIsOver() {
        guard mix.leavesEarly, sleep != .endOfSong, player.duration > 90, player.position > player.duration * 0.6,
              let pair = nextPair, let plan = shortMix(2) else { return }
        justMixed = SongMix.key(pair.from.id, pair.to.id)
        songEnded(with: plan)
    }

    // MARK: Comments

    func comments(on song: String) -> [SongComment] { library.data.comments[song] ?? [] }
    func addComment(_ text: String, to song: String, at seconds: Double) {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SongComment.longest))
        guard !text.isEmpty else { return }
        var all = comments(on: song)
        all.append(SongComment(at: max(0, seconds), text: text))
        library.data.comments[song] = all.sorted { ($0.at, $0.date) < ($1.at, $1.date) }
    }
    func changeComment(_ id: UUID, on song: String, to text: String) {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SongComment.longest))
        guard !text.isEmpty, let i = library.data.comments[song]?.firstIndex(where: { $0.id == id }) else { return }
        library.data.comments[song]?[i].text = text
    }
    func deleteComment(_ id: UUID, on song: String) {
        let left = comments(on: song).filter { $0.id != id }
        library.data.comments[song] = left.isEmpty ? nil : left
    }

    /// Adds a few songs that fit behind the last one in the queue, while Auto DJ is mixing.
    private func addSimilar() {
        guard picksNext, !isBuildingRadio, similarTask == nil, queue.repeatMode != .all, queue.upNext.count < 3, let song = currentSong else { return }
        if mixSeed == nil { mixSeed = song.id }
        let mix = self.mix
        let model = mix.staysClose ? mixSeed.flatMap { library.song($0) } ?? song : song
        similarTask = Task { [weak self] in
            guard let send = self?.importer.send else { return }
            let tracks = mix.source == .library ? [] : (try? await SongRadio(send: send).tracks(like: model)) ?? []
            guard !Task.isCancelled, let self else { return }
            self.similarTask = nil
            let waited = self.waitsForSimilar
            self.waitsForSimilar = false
            guard self.picksNext else { return }
            guard self.currentSong?.id == song.id else { return self.addSimilar() }   // another song has started since
            if self.queue.upNext.count < 3 {
                let picks = self.picks(mix, new: tracks)
                self.queue.append(picks)
                if picks.isEmpty, !waited, self.queue.upNext.isEmpty { self.say(mix.source == .library ? "Nothing in your library fits this mix" : "Couldn’t find songs that fit yet") }
            }
            guard waited else { return }
            if self.queue.advance(automatic: false) != nil { self.startCurrent() } else { self.say("No similar songs found") }
        }
    }
    /// New songs and the user's own, as the mix asks. Nothing that is queued or was just played, and no artist the user doesn't want.
    private func picks(_ mix: DJMix, new tracks: [ImportedTrack]) -> [QueueItem] {
        let have = Set(queue.items.map(\.songID)).union(library.data.history.prefix(20))
        let found = library.songs(from: tracks), data = library.data, taste = data.taste
        let fresh = found.filter { !have.contains($0.id) && !$0.unplayable && !data.isUnwanted($0) && taste.score($0) > Self.unwanted }
        let new = DJMix.ranked(fresh, taste: taste, using: &rng).map(\.id)
        var own: [String] = []
        if mix.source != .new || new.isEmpty {
            let section = DJSection(name: "", minutes: 40, energy: mix.energy == 0 ? (currentSong?.energy ?? 3) : mix.energy, genre: mix.genre, familiarity: 0.7)
            own = DJPlanner.plan(sections: [section], songs: djSongs, avoiding: have, taste: taste, using: &rng).flatMap(\.items).map(\.songID)
        }
        // A few at a time, so what it learns shows soon.
        return DJMix.alternate(new, own).prefix(5).map { QueueItem(songID: $0, djSection: DJMix.mark) }
    }
    private func waitForSimilar() -> Bool {
        addSimilar()
        waitsForSimilar = similarTask != nil
        return waitsForSimilar
    }

    /// Opens the page of the song's main artist.
    func openArtist(of song: Song) {
        let name = MusicBrainz.mainArtist(song.artist)
        guard !name.isEmpty else { return }
        say("Opening \(name)")
        Task { [weak self] in
            guard let send = self?.importer.send else { return }
            let found = (try? await Catalog(send: send).artists(name)) ?? []
            guard let self else { return }
            guard let artist = found.first(where: { Matcher.words($0.title) == Matcher.words(name) }) ?? found.first else { return self.say("Couldn’t find \(name)") }
            self.open(.found(artist))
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
        let near = djSongs.filter { $0.id != song.id && !$0.unplayable }.map { ($0.id, closeness($0)) }.sorted { $0.1 > $1.1 }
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

    /// Matches found weeks ago are looked for again, because videos come and go.
    func dropOldMatches() {
        let kept = ImportJob.withoutOldDetails(library.data.imports)
        if kept != library.data.imports { library.data.imports = kept }
    }

    // MARK: Imports

    func receiveSharedLink() {
        guard let link = SharedInbox.take() else { return }
        openImport(link, startNow: true)
    }
    func openImport(_ link: String? = nil, startNow: Bool = false) {
        if let link { incomingLink = (link, startNow) }
        tab = .playlists
        showsNowPlaying = false
        paths[.playlists] = [.importStart]
    }

    /// Works through an import until it is done, the user leaves, or YouTube asks for a break.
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
                // Searches go at the pace of a person.
                if result.needsSearch, Matcher.known(row.track, in: owned) == nil { try await Task.sleep(for: .seconds(1)) }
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
