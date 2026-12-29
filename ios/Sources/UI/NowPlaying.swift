import SwiftUI

struct NowPlayingView: View {
    enum Page: String, CaseIterable, Identifiable { case player = "Playing", queue = "Queue", lyrics = "Lyrics"; var id: Self { self } }
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @State private var page = Page.player
    @State private var width: CGFloat = 393

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IconButton(title: "Close", symbol: "chevron.down") { app.showsNowPlaying = false }
                Spacer()
                Text(app.dj == .running ? "Auto DJ · \(app.currentSection?.name ?? "Your queue")" : "Now Playing")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(app.dj == .running ? AnyShapeStyle(.dj) : AnyShapeStyle(.secondary)).lineLimit(1)
                Spacer()
                Color.clear.frame(width: 44, height: 44)   // keeps the title centred; a menu here would open over the video
            }
            .font(.title3).padding(.horizontal, 8)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)

            // Nothing may cover the video, so every control sits below it.
            VideoSlot(place: .full).frame(height: max(200, width * 9 / 16))

            if let song = app.currentSong {
                Picker("View", selection: $page) { ForEach(Page.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).padding(.horizontal, 20).padding(.vertical, 14)
                switch page {
                case .player: PlayerPage(song: song)
                case .queue: QueuePage()
                case .lyrics: LyricsPage(song: song)
                }
            } else {
                ContentUnavailableView("Nothing playing", systemImage: "music.note", description: Text("Pick a song to start."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .bottom) { ToastView() }
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityAction(.escape) { app.showsNowPlaying = false }
    }
}

private struct PlayerPage: View {
    let song: Song
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(WebPlayer.self) private var player

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(song.title).font(.title2.bold()).lineLimit(3)
                        Text(song.artist).font(.title3).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    Button { library.toggleLike(song.id) } label: {
                        Image(systemName: song.liked ? "heart.fill" : "heart").font(.title2).foregroundStyle(song.liked ? AnyShapeStyle(.accent) : AnyShapeStyle(.secondary)).controlTarget()
                    }
                    .accessibilityLabel(song.liked ? "Unlike" : "Like")
                    .sensoryFeedback(.selection, trigger: song.liked)
                    Menu { SongMenu(song: song) } label: { Image(systemName: "ellipsis").font(.title2).foregroundStyle(.secondary).controlTarget() }.accessibilityLabel("More")
                }
                if case .failed(let why) = player.status {
                    Label(why, systemImage: "exclamationmark.triangle").font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                } else if player.needsTap {
                    Label("Tap the video to start playing", systemImage: "hand.tap").font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                }
                Scrubber()
                transport
                DJPanel()
                extras
            }
            .padding(.horizontal, 20).padding(.bottom, 32)
        }
    }

    private var transport: some View {
        HStack {
            Button { app.queue.repeatMode = app.queue.repeatMode == .off ? .all : app.queue.repeatMode == .all ? .one : .off } label: {
                Image(systemName: app.queue.repeatMode == .one ? "repeat.1" : "repeat").foregroundStyle(app.queue.repeatMode == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.accent)).controlTarget()
            }
            .accessibilityLabel("Repeat").accessibilityValue(app.queue.repeatMode == .off ? "Off" : app.queue.repeatMode == .all ? "All" : "One song")
            Spacer()
            IconButton(title: "Previous song", symbol: "backward.fill") { app.back() }
            Spacer()
            PlayButton(size: .system(size: 44))
            Spacer()
            IconButton(title: "Next song", symbol: "forward.fill") { app.skip() }
            Spacer()
            IconButton(title: "Shuffle what’s next", symbol: "shuffle") { app.shuffleQueue(); app.say("Shuffled what’s next") }.foregroundStyle(.secondary).disabled(app.queue.upNext.count < 2)
        }
        .font(.title2).buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var extras: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { sleepMenu; radio }
            VStack(spacing: 12) { sleepMenu; radio }
        }
    }
    private var sleepMenu: some View {
        Menu {
            ForEach([15, 30, 45, 60], id: \.self) { m in Button("In \(m) minutes") { app.setSleep(.at(Date().addingTimeInterval(Double(m) * 60))) } }
            Button("At the end of this song") { app.setSleep(.endOfSong) }
            if app.sleep != nil { Button("Turn Off", role: .destructive) { app.setSleep(nil) } }
        } label: {
            pill("moon.zzz", on: app.sleep != nil) {
                switch app.sleep {
                case .at(let date): Text(date, style: .timer).monospacedDigit()
                case .endOfSong: Text("End of song")
                case nil: Text("Sleep Timer")
                }
            }
        }
        .accessibilityLabel("Sleep timer")
    }
    private var radio: some View {
        Button { app.startRadio(from: song) } label: { pill("dot.radiowaves.left.and.right", on: app.isBuildingRadio) { Text(app.isBuildingRadio ? "Building…" : "Song Radio") } }
            .disabled(app.isBuildingRadio)
    }
    private func pill<T: View>(_ symbol: String, on: Bool, @ViewBuilder text: () -> T) -> some View {
        HStack(spacing: 8) { Image(systemName: symbol); text() }
            .font(.subheadline.weight(.medium)).foregroundStyle(on ? AnyShapeStyle(.accent) : AnyShapeStyle(.primary)).lineLimit(1)
            .padding(.vertical, 12).padding(.horizontal, 14).frame(maxWidth: .infinity)
            .background(.quaternary, in: .rect(cornerRadius: 12))
    }
}

private struct Scrubber: View {
    @Environment(WebPlayer.self) private var player
    @State private var dragging: Double?
    var body: some View {
        let length = max(player.duration, 1), now = min(dragging ?? player.position, length)
        VStack(spacing: 2) {
            Slider(value: Binding(get: { now }, set: { dragging = $0 }), in: 0...length) { editing in
                if !editing, let d = dragging { player.seek(to: d); dragging = nil }
            }
            .disabled(player.duration <= 0)
            .accessibilityLabel("Position").accessibilityValue("\(clock(now)) of \(clock(player.duration))")
            HStack { Text(clock(now)); Spacer(); Text("-" + clock(player.duration - now)) }
                .font(.caption).monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

/// Auto DJ on the player: the switch, what section is on, and the buttons that teach it.
private struct DJPanel: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DJSwitch()
            switch app.dj {
            case .running:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { teaching; Spacer(minLength: 0); nextSection }
                    VStack(alignment: .leading, spacing: 10) { HStack(spacing: 10) { teaching }; nextSection }
                    VStack(alignment: .leading, spacing: 10) { teaching; nextSection }
                }
                .buttonStyle(.bordered).tint(.dj).font(.subheadline)
            case .reviewing: Button("Review the planned set") { app.tab = .dj; app.showsNowPlaying = false }.font(.subheadline).tint(.dj)
            case .off: EmptyView()
            }
        }
        .padding(16)
        .background(Color.dj.opacity(0.12), in: .rect(cornerRadius: 16))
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
    var body: some View {
        Toggle(isOn: Binding(get: { app.dj != .off }, set: { on in
            app.setDJ(on)
            if on { app.tab = .dj; app.paths[.dj] = []; app.showsNowPlaying = false }
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Auto DJ").font(.headline)
                Text(app.dj == .off ? "Off. Only you change the queue." : app.dj == .reviewing ? "Waiting for you to start the set" : "On. Adding songs from your sections.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .tint(.dj)
        .accessibilityIdentifier("autoDJSwitch")
        .sensoryFeedback(.selection, trigger: app.dj != .off)
    }
}

struct QueuePage: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var editing = EditMode.inactive

    var body: some View {
        List {
            if let now = app.queue.current, let song = library.song(now.songID) {
                Section("Now") { SongRow(song: song) { app.togglePlay() } }
            }
            Section {
                ForEach(app.queue.upNext) { item in
                    SongRow(song: library.songOrUnknown(item.songID), note: item.djSection.flatMap { id in library.data.sections.first { $0.id == id }?.name }) { app.jump(to: item) }
                }
                .onMove { app.queue.moveUpNext(from: $0, to: $1) }
                .onDelete { offsets in let next = app.queue.upNext; app.queue.remove(Set(offsets.map { next[$0].id })) }
                if app.queue.upNext.isEmpty {
                    Text(app.dj == .running ? "Auto DJ adds more songs as this one ends." : "Nothing else is queued.").foregroundStyle(.secondary)
                }
            } header: {
                HStack {
                    Text("Up Next")
                    Spacer()
                    Button { withAnimation { editing = editing.isEditing ? .inactive : .active } } label: { Text(editing.isEditing ? "Done" : "Edit").controlTarget() }.disabled(app.queue.upNext.isEmpty)
                    Menu {
                        Button("Shuffle", systemImage: "shuffle") { app.shuffleQueue() }
                        Button("Save as Playlist", systemImage: "music.note.list") { saveAsPlaylist() }
                        Button("Clear Up Next", systemImage: "trash", role: .destructive) { app.queue.clearUpNext() }
                    } label: { Image(systemName: "ellipsis.circle").controlTarget() }
                    .accessibilityLabel("Queue options").disabled(app.queue.items.isEmpty)
                }
                .font(.subheadline).textCase(nil)
            }
        }
        .listStyle(.plain)
        .environment(\.editMode, $editing)
    }

    /// Saves straight away, because a naming alert would open over the video. Playlists can be renamed later.
    private func saveAsPlaylist() {
        var seen = Set<String>()
        let title = "Queue, \(Date().formatted(date: .abbreviated, time: .omitted))"
        library.createPlaylist(title, songs: app.queue.items.map(\.songID).filter { seen.insert($0).inserted })
        app.say("Saved as “\(title)”")
    }
}

private struct LyricsPage: View {
    enum Phase: Equatable { case loading, ready(Lyrics), none, failed(String) }
    let song: Song
    @Environment(Library.self) private var library
    @Environment(WebPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = Phase.loading
    @State private var attempt = 0

    var body: some View {
        Group {
            switch phase {
            case .loading: ProgressView("Looking for lyrics").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .none: ContentUnavailableView("No lyrics found", systemImage: "quote.bubble", description: Text("Correcting the title and artist in Song Details can help."))
            case .failed(let why): ContentUnavailableView { Label("Lyrics didn’t load", systemImage: "wifi.exclamationmark") } description: { Text(why) } actions: { Button("Try Again") { attempt += 1 }.buttonStyle(.bordered) }
            case .ready(.instrumental): ContentUnavailableView("Instrumental", systemImage: "pianokeys", description: Text("This song has no words."))
            case .ready(.plain(let text)): ScrollView { Text(text).font(.title3).lineSpacing(6).frame(maxWidth: .infinity, alignment: .leading).padding(20) }
            case .ready(.synced(let lines)): synced(lines)
            }
        }
        .task(id: "\(song.id)\(song.title)\(song.artist)\(attempt)") {
            phase = .loading
            do { phase = try await LyricsService().lyrics(for: song).map(Phase.ready) ?? .none }
            catch is CancellationError {} catch { phase = .failed(error.localizedDescription) }
        }
    }

    private func synced(_ lines: [LyricLine]) -> some View {
        let now = Lyrics.current(lines, at: player.position - song.lyricsOffset)
        return VStack(spacing: 0) {
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(lines) { line in
                            Button { player.seek(to: line.time + song.lyricsOffset) } label: {
                                Text(line.text.isEmpty ? "♪" : line.text).font(.title2.bold()).multilineTextAlignment(.leading)
                                    .foregroundStyle(line.id == now ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain).id(line.id).accessibilityHint("Jumps to this line")
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 24)
                }
                .onChange(of: now) { _, line in withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { scroll.scrollTo(line, anchor: .center) } }
            }
            Stepper(value: Binding(get: { song.lyricsOffset }, set: { v in library.edit(song.id) { $0.lyricsOffset = v } }), in: -60...60, step: 0.5) {
                Text("Timing \(song.lyricsOffset, format: .number.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0...1))) s").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.vertical, 8).background(.bar)
        }
    }
}
