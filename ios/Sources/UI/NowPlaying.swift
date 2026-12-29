import SwiftUI

struct NowPlayingView: View {
    enum Page: String, CaseIterable, Identifiable { case player = "Playing", queue = "Queue", lyrics = "Lyrics"; var id: Self { self } }
    @Environment(AppModel.self) private var app
    @Environment(VideoPlacement.self) private var placement
    @State private var page = Page.player

    var body: some View {
        VStack(spacing: 0) {
            header
            // The video is drawn here by RootView. Nothing may cover it, so every control sits below.
            Color.black.frame(height: placement.full.height).accessibilityHidden(true)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay { PanelHost(isActive: app.showsNowPlaying) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) { ToastView() }
        .background { Backdrop(url: app.currentSong?.thumbnail).ignoresSafeArea() }
        .accessibilityAction(.escape) { app.showsNowPlaying = false }
    }

    private var header: some View {
        HStack(spacing: 0) {
            IconButton(title: "Close", symbol: "chevron.down") { app.showsNowPlaying = false }
            Group {
                if app.dj == .running {
                    Label(app.currentSection?.name ?? "Your queue", systemImage: "dial.medium").foregroundStyle(.dj)
                        .accessibilityLabel("Auto DJ, \(app.currentSection?.name ?? "your queue")")
                } else {
                    Text("Now Playing").foregroundStyle(.secondary)
                }
            }
            .font(.subheadline.weight(.semibold)).lineLimit(1)
            .frame(maxWidth: .infinity)
            Color.clear.frame(width: 44, height: 44)   // keeps the title centred; a menu here would open over the video
        }
        .font(.title3)
        .padding(.horizontal, Space.s)
        .frame(height: VideoPlacement.headerHeight)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.height > 40 { app.showsNowPlaying = false } })
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    @ViewBuilder private var content: some View {
        if let song = app.currentSong {
            VStack(spacing: 0) {
                Picker("View", selection: $page) { ForEach(Page.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, Space.margin).padding(.vertical, Space.m)
                switch page {
                case .player: PlayerPage(song: song) { page = .queue }
                case .queue: QueuePage()
                case .lyrics: LyricsPage(song: song)
                }
            }
        } else {
            ContentUnavailableView {
                Label("Nothing playing", systemImage: "music.note")
            } description: {
                Text("Pick a song to start.")
            } actions: {
                Button("Find a Song") { app.tab = .search; app.showsNowPlaying = false }.buttonStyle(.bordered)
            }
        }
    }
}

/// A soft wash of the thumbnail's colours behind the controls.
private struct Backdrop: View {
    let url: URL?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Color(uiColor: .systemBackground)
            .overlay {
                if !reduceTransparency {
                    RemoteImage(url: url)
                        .blur(radius: 70, opaque: true)
                        .opacity(scheme == .dark ? 0.32 : 0.18)
                        .mask { LinearGradient(colors: [Color.black, Color.black.opacity(0.35)], startPoint: .top, endPoint: .bottom) }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

// MARK: - Player

private struct PlayerPage: View {
    let song: Song
    let showQueue: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(Panels.self) private var panels
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: Space.xl) {
                VStack(spacing: Space.m) {
                    title
                    PlayerNotice(song: song)
                    Scrubber()
                    Transport()
                }
                upNext
                DJPanel()
                extras
            }
            .padding(.horizontal, Space.margin).padding(.top, Space.xs).padding(.bottom, Space.xxl)
        }
    }

    private var title: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.title2.bold()).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                Text(song.artist).font(.body).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.s)
            LikeButton(song: song)
            IconButton(title: "More", symbol: "ellipsis") { panels.show(.song(song, playlist: nil)) }
                .font(.title2).foregroundStyle(.secondary)
        }
        .padding(.trailing, -Space.s)   // lines the icons up with the margin; their touch targets are wider than they look
    }

    @ViewBuilder private var upNext: some View {
        if let next = app.queue.upNext.first.flatMap({ app.library.song($0.songID) }) {
            Button(action: showQueue) {
                HStack(spacing: Space.m) {
                    Artwork(url: next.thumbnail, width: 64)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Up Next").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(next.title).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text(next.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(Space.m)
                .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 16))
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("Up next: \(next.title), \(next.artist)")
            .accessibilityHint("Shows the queue")
        }
    }

    private var extras: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.m) { sleepTimer; radio }
            VStack(spacing: Space.m) { sleepTimer; radio }
        }
    }
    private var sleepTimer: some View {
        Button { panels.show(.sleep) } label: {
            pill("moon.zzz", on: app.sleep != nil) {
                switch app.sleep {
                case .at(let date): Text(date, style: .timer).monospacedDigit()
                case .endOfSong: Text("End of song")
                case nil: Text("Sleep Timer")
                }
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Sleep timer")
        .accessibilityValue(sleepValue)
    }
    private var sleepValue: String {
        switch app.sleep {
        case .at(let date): "Stops at \(date.formatted(date: .omitted, time: .shortened))"
        case .endOfSong: "Stops after this song"
        case nil: "Off"
        }
    }
    private var radio: some View {
        Button { app.startRadio(from: song) } label: {
            pill("dot.radiowaves.left.and.right", on: app.isBuildingRadio) { Text(app.isBuildingRadio ? "Building…" : "Song Radio") }
        }
        .buttonStyle(PressStyle())
        .disabled(app.isBuildingRadio)
        .accessibilityHint("Replaces what’s next with similar songs")
    }
    private func pill<T: View>(_ symbol: String, on: Bool, @ViewBuilder text: () -> T) -> some View {
        HStack(spacing: Space.s) { Image(systemName: symbol); text() }
            .font(.subheadline.weight(.medium)).foregroundStyle(on ? AnyShapeStyle(.accent) : AnyShapeStyle(.primary)).lineLimit(1)
            .padding(.horizontal, Space.m).frame(maxWidth: .infinity, minHeight: 48)
            .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 14))
    }
}

/// Appears only when the user has to do something, or when a song won’t play.
private struct PlayerNotice: View {
    let song: Song
    @Environment(WebPlayer.self) private var player
    var body: some View {
        if case .failed(let why) = player.status {
            Notice(text: why, symbol: "exclamationmark.triangle.fill") {
                HStack(spacing: Space.m) {
                    Button("Try Again") { player.play() }
                    Link("Open in YouTube", destination: song.watchURL)
                }
                .buttonStyle(.bordered).font(.subheadline)
            }
        } else if player.needsTap {
            Notice(text: "Tap the video to start playing", symbol: "hand.tap.fill")
        }
    }
}

private struct LikeButton: View {
    let song: Song
    @Environment(Library.self) private var library
    @State private var taps = 0
    var body: some View {
        Button { taps += 1; library.toggleLike(song.id) } label: {
            Image(systemName: song.liked ? "heart.fill" : "heart").font(.title2)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(song.liked ? AnyShapeStyle(.accent) : AnyShapeStyle(.secondary)).controlTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(song.liked ? "Unlike" : "Like")
        .sensoryFeedback(.impact(weight: .medium), trigger: taps)
    }
}

private struct Transport: View {
    @Environment(AppModel.self) private var app
    @State private var skips = 0

    var body: some View {
        let mode = app.queue.repeatMode
        HStack(spacing: 0) {
            Button { app.queue.repeatMode = mode == .off ? .all : mode == .all ? .one : .off } label: {
                Image(systemName: mode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(mode == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.accent)).controlTarget()
            }
            .accessibilityLabel("Repeat").accessibilityValue(mode == .off ? "Off" : mode == .all ? "All" : "One song")
            .sensoryFeedback(.selection, trigger: mode)
            Spacer(minLength: 0)
            IconButton(title: "Previous song", symbol: "backward.fill") { skips += 1; app.back() }
            Spacer(minLength: 0)
            PlayButton(size: .system(size: 30, weight: .bold), filled: true)
            Spacer(minLength: 0)
            IconButton(title: "Next song", symbol: "forward.fill") { skips += 1; app.skip() }
            Spacer(minLength: 0)
            IconButton(title: "Shuffle what’s next", symbol: "shuffle") { app.shuffleQueue(); app.say("Shuffled what’s next") }
                .font(.title3).foregroundStyle(.secondary).disabled(app.queue.upNext.count < 2)
        }
        .font(.title).buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: skips)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)   // five controls have to share one line
    }
}

/// The only part of the player page that redraws as the song plays.
private struct Scrubber: View {
    @Environment(WebPlayer.self) private var player
    @State private var dragging: Double?

    var body: some View {
        let known = player.duration > 0
        let length = max(player.duration, 1)
        let now = min(max(0, dragging ?? player.position), length)
        VStack(spacing: 0) {
            Slider(value: Binding(get: { now }, set: { dragging = $0 }), in: 0...length) { editing in
                if !editing, let to = dragging { player.seek(to: to); dragging = nil }
            }
            .tint(.accent)
            .disabled(!known)
            HStack {
                Text(known ? clock(now) : "–:––")
                Spacer()
                Text(known ? "-" + clock(player.duration - now) : "–:––")
            }
            .font(.caption.weight(.medium)).monospacedDigit().foregroundStyle(.secondary)
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue(known ? "\(spoken(now)) of \(spoken(player.duration))" : "Loading")
        .accessibilityAdjustableAction { direction in
            guard known else { return }
            switch direction {
            case .increment: player.seek(to: min(player.duration, player.position + 15))
            case .decrement: player.seek(to: max(0, player.position - 15))
            @unknown default: break
            }
        }
        .onChange(of: player.videoID) { dragging = nil }
    }

    private func spoken(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}

// MARK: - Auto DJ

/// Auto DJ on the player: the switch, what section is on, and the buttons that teach it.
private struct DJPanel: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            DJSwitch()
            switch app.dj {
            case .running:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: Space.s) { teaching; Spacer(minLength: 0); nextSection }
                    VStack(alignment: .leading, spacing: Space.s) { HStack(spacing: Space.s) { teaching }; nextSection }
                    VStack(alignment: .leading, spacing: Space.s) { teaching; nextSection }
                }
                .buttonStyle(.bordered).tint(.dj).font(.subheadline.weight(.medium))
            case .reviewing:
                Button("Review the Planned Set") { app.tab = .dj; app.showsNowPlaying = false }
                    .buttonStyle(.bordered).tint(.dj).font(.subheadline.weight(.medium))
            case .off: EmptyView()
            }
        }
        .padding(Space.l)
        .background(Color.dj.opacity(0.12), in: .rect(cornerRadius: 20))
    }
    @ViewBuilder private var teaching: some View {
        Button("Less", systemImage: "hand.thumbsdown") { app.teach(more: false) }.accessibilityLabel("Less like this").fixedSize()
        Button("More", systemImage: "hand.thumbsup") { app.teach(more: true) }.accessibilityLabel("More like this").fixedSize()
    }
    private var nextSection: some View {
        Button("Next Section") { app.skipSection() }.disabled(!app.canSkipSection).fixedSize()
    }
}

struct DJSwitch: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Toggle(isOn: Binding(get: { app.dj != .off }, set: { turn($0) })) {
            HStack(spacing: Space.m) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: "dial.medium").font(.title3.weight(.semibold))
                        .foregroundStyle(app.dj == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.dj))
                        .frame(width: 40, height: 40)
                        .background(Color.dj.opacity(app.dj == .off ? 0.1 : 0.22), in: .circle)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto DJ").font(.headline)
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .tint(.dj)
        .accessibilityIdentifier("autoDJSwitch")
    }

    private var status: String {
        switch app.dj {
        case .off: "Off. Only you change the queue."
        case .reviewing: "Waiting for you to start the set"
        case .running: "On. Adding songs from your sections."
        }
    }

    private func turn(_ on: Bool) {
        let wasRunning = app.dj == .running
        app.setDJ(on)
        if on { app.tab = .dj; app.paths[.dj] = []; app.showsNowPlaying = false }
        else if wasRunning { app.say("Auto DJ is off. Your queue stays as it is.") }
    }
}

// MARK: - Queue

struct QueuePage: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var editing = EditMode.inactive

    var body: some View {
        let next = app.queue.upNext
        VStack(spacing: 0) {
            controls(count: next.count)
            Divider()
            List {
                if let now = app.queue.current, let song = library.song(now.songID) {
                    Section("Now") { SongRow(song: song) { app.togglePlay() } }
                }
                Section("Up Next") {
                    ForEach(next) { row($0) }
                        .onMove { app.queue.moveUpNext(from: $0, to: $1) }
                        .onDelete { offsets in app.queue.remove(Set(offsets.map { next[$0].id })) }
                    if next.isEmpty {
                        Text(app.dj == .running ? "Auto DJ adds more songs as this one ends." : "Nothing else is queued. Swipe a song right anywhere in Mixdeck to add it.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .listStyle(.plain)
            .environment(\.editMode, $editing)
        }
        .onChange(of: next.isEmpty) { _, empty in if empty { editing = .inactive } }
    }

    private func controls(count: Int) -> some View {
        HStack(spacing: Space.xs) {
            Text(count == 0 ? "Queue" : "\(countOfSongs(count)) next").font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            IconButton(title: "Shuffle what’s next", symbol: "shuffle") { app.shuffleQueue(); app.say("Shuffled what’s next") }.disabled(count < 2)
            Menu {
                Button("Save as Playlist", systemImage: "music.note.list") { saveAsPlaylist() }
                Button("Clear Up Next", systemImage: "trash", role: .destructive) { withAnimation { app.queue.clearUpNext() } }.disabled(count == 0)
            } label: { Image(systemName: "ellipsis").controlTarget() }
                .accessibilityLabel("Queue options").disabled(app.queue.items.isEmpty)
            Button { withAnimation { editing = editing.isEditing ? .inactive : .active } } label: {
                Text(editing.isEditing ? "Done" : "Edit").fontWeight(editing.isEditing ? .semibold : .regular).controlTarget()
            }
            .disabled(count == 0)
        }
        .padding(.leading, Space.margin).padding(.trailing, Space.m)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func row(_ item: QueueItem) -> some View {
        SongRow(song: library.songOrUnknown(item.songID), note: sectionName(item)) { app.jump(to: item) }
            .swipeActions(edge: .trailing) {
                Button("Delete", systemImage: "trash", role: .destructive) { app.queue.remove([item.id]) }
            }
    }

    private func sectionName(_ item: QueueItem) -> String? {
        guard let id = item.djSection else { return nil }
        return library.data.sections.first { $0.id == id }?.name
    }

    /// Saves straight away, because a naming alert would open over the video. Playlists can be renamed later.
    private func saveAsPlaylist() {
        var seen = Set<String>()
        let title = "Queue, \(Date().formatted(date: .abbreviated, time: .omitted))"
        library.createPlaylist(title, songs: app.queue.items.map(\.songID).filter { seen.insert($0).inserted })
        app.say("Saved as “\(title)”")
    }
}

// MARK: - Lyrics

private struct LyricsPage: View {
    enum Phase: Equatable { case loading, ready(Lyrics), missing, failed(String) }
    let song: Song
    @Environment(AppModel.self) private var app
    @State private var phase = Phase.loading
    @State private var attempt = 0

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView("Looking for lyrics")
            case .missing:
                ContentUnavailableView {
                    Label("No lyrics found", systemImage: "quote.bubble")
                } description: {
                    Text("Correcting the title and artist can help.")
                } actions: {
                    Button("Song Details") { app.open(.song(song.id)) }.buttonStyle(.bordered)
                }
            case .failed(let why):
                ContentUnavailableView {
                    Label("Lyrics didn’t load", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(why)
                } actions: {
                    Button("Try Again") { attempt += 1 }.buttonStyle(.bordered)
                }
            case .ready(.instrumental):
                ContentUnavailableView("Instrumental", systemImage: "pianokeys", description: Text("This song has no words."))
            case .ready(.plain(let text)):
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        Text(text).font(.title3.weight(.medium)).lineSpacing(6)
                        Text("Lyrics from LRCLIB").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.margin)
                }
            case .ready(.synced(let lines)):
                SyncedLyrics(song: song, lines: lines)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(song.id)\(song.title)\(song.artist)\(attempt)") {
            phase = .loading
            do {
                if let found = try await LyricsService().lyrics(for: song) { phase = .ready(found) } else { phase = .missing }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }
}

private struct SyncedLyrics: View {
    let song: Song
    let lines: [LyricLine]
    @Environment(Library.self) private var library
    @Environment(WebPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var current: Int?

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Space.l) {
                        ForEach(lines) { line in lineButton(line) }
                        Text("Lyrics from LRCLIB").font(.footnote).foregroundStyle(.secondary).padding(.top, Space.l)
                    }
                    .padding(.horizontal, Space.margin).padding(.vertical, Space.xl)
                }
                .onChange(of: current) { _, line in
                    guard let line else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { scroll.scrollTo(line, anchor: .center) }
                }
            }
            timing
        }
        .background { LineTracker(lines: lines, offset: song.lyricsOffset, current: $current) }
    }

    private func lineButton(_ line: LyricLine) -> some View {
        let isOn = line.id == current
        return Button { player.seek(to: max(0, line.time + song.lyricsOffset)) } label: {
            Text(line.text.isEmpty ? "♪" : line.text).font(.title2.bold()).multilineTextAlignment(.leading)
                .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .opacity(isOn ? 1 : 0.75)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .id(line.id)
        .accessibilityLabel(line.text.isEmpty ? "Instrumental" : line.text)
        .accessibilityHint("Jumps to this line")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var timing: some View {
        Stepper(value: Binding(get: { song.lyricsOffset }, set: { v in library.edit(song.id) { $0.lyricsOffset = v } }), in: -60...60, step: 0.5) {
            Text(song.lyricsOffset == 0 ? "Lyrics early or late?" : "Lyrics shifted \(song.lyricsOffset.formatted(.number.precision(.fractionLength(0...1)))) s")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, Space.margin).padding(.vertical, Space.s)
        .background(.bar)
    }
}

/// Follows the playback clock on its own, so the list of lines only redraws when the line changes.
private struct LineTracker: View {
    let lines: [LyricLine]
    let offset: Double
    @Binding var current: Int?
    @Environment(WebPlayer.self) private var player
    var body: some View {
        let now = Lyrics.current(lines, at: player.position - offset)
        Color.clear.onChange(of: now, initial: true) { _, line in current = line }
    }
}
