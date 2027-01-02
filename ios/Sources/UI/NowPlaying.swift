import AVKit
import SwiftUI
import Translation

struct NowPlayingView: View {
    enum Page: String, CaseIterable, Identifiable { case player = "Playing", queue = "Queue", lyrics = "Lyrics", comments = "Comments"; var id: Self { self } }
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @Environment(VideoPlacement.self) private var placement
    @State private var page = Page.player

    /// The video also shows when it has to be tapped before it plays.
    private var showsVideo: Bool { app.currentSong != nil && (app.showsVideo || player.needsTap) }

    var body: some View {
        VStack(spacing: 0) {
            header
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // RootView draws the video on top of this page, so a panel has to stay below it.
        .overlay { PanelHost(isActive: app.showsNowPlaying).padding(.top, showsVideo ? placement.video.maxY : 0) }
        .overlay(alignment: .bottom) { ToastView() }
        .background { Backdrop(song: app.currentSong).ignoresSafeArea() }
        .accessibilityAction(.escape) { app.showsNowPlaying = false }
    }

    // MARK: Header

    private var header: some View {
        ZStack {
            source.padding(.horizontal, 104)   // keeps clear of the buttons and stays centred
            HStack(spacing: 0) {
                Button { app.showsNowPlaying = false } label: {
                    Image(systemName: "chevron.down").font(.body.weight(.semibold))
                        .frame(width: 34, height: 34).background(Color.primary.opacity(0.12), in: .circle)
                        .controlTarget()
                }
                .accessibilityLabel("Close")
                Spacer(minLength: 0)
                if app.currentSong != nil { videoToggle }
            }
            .buttonStyle(PressStyle())
        }
        .padding(.leading, Space.m).padding(.trailing, Space.margin)
        .frame(height: VideoPlacement.headerHeight)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.height > 40 { app.showsNowPlaying = false } })
        .dynamicTypeSize(...DynamicTypeSize.xLarge)   // the bar has a fixed height
    }

    @ViewBuilder private var source: some View {
        if app.dj == .running {
            Label(app.currentSection?.name ?? "Your queue", systemImage: "dial.medium")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.dj).lineLimit(1)
                .accessibilityLabel("Auto DJ, \(app.currentSection?.name ?? "your queue")")
        } else {
            let service = app.currentSong?.isOnSoundCloud == true ? "SoundCloud" : "YouTube"
            Text(service).font(.footnote.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityLabel("Playing from \(service)")
        }
    }

    private var videoToggle: some View {
        let isFinding = app.findingVideo != nil
        return Button { app.toggleVideo() } label: {
            HStack(spacing: 6) {
                if isFinding { ProgressView().controlSize(.mini) } else { Image(systemName: app.showsVideo ? "photo" : "play.rectangle") }
                Text(isFinding ? "Finding…" : app.showsVideo ? "Image" : "Video")
            }
            .font(.footnote.weight(.semibold)).lineLimit(1)
            .padding(.horizontal, Space.m).frame(height: 34)
            .background(Color.primary.opacity(0.12), in: .capsule)
            .frame(minHeight: 44).contentShape(.rect)
        }
        .disabled(isFinding)
        .accessibilityLabel(isFinding ? "Finding the Music Video" : app.showsVideo ? "Show Cover Art" : "Show Video")
    }

    // MARK: Pages

    @ViewBuilder private var content: some View {
        if let song = app.currentSong {
            VStack(spacing: 0) {
                Picker("View", selection: $page) { ForEach(Page.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, Space.margin)
                    .frame(height: VideoPlacement.pickerHeight)
                if showsVideo { still(of: song) }
                Group {
                    switch page {
                    case .player: PlayerPage(song: song, showsCover: !showsVideo) { page = $0 }
                    case .queue: QueuePage()
                    case .lyrics: LyricsPage(song: song)
                    case .comments: CommentsPage(song: song).id(song.id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if page != .player { PageControls(song: song) }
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

    /// Holds the video's place, and is what shows there until this page has finished opening.
    private func still(of song: Song) -> some View {
        RemoteImage(url: song.largeThumbnail, iconSize: 40, fallback: song.thumbnail)
            .frame(width: placement.video.width, height: placement.video.height)
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}

/// Play and skip stay within reach on the Queue and Lyrics pages.
private struct PageControls: View {
    let song: Song
    @Environment(AppModel.self) private var app
    var body: some View {
        HStack(spacing: Space.m) {
            SquareArt(song: song, size: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(.subheadline.weight(.semibold))
                Text(song.artist).font(.footnote).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                PlayButton(size: .title2)
                IconButton(title: "Next song", symbol: "forward.fill") { app.skip() }
            }
            .font(.title3).buttonStyle(.plain)
        }
        .padding(.leading, Space.margin).padding(.trailing, Space.m).padding(.vertical, Space.s)
        .background(.bar)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

/// The cover's colours, washed over the whole page. They fade downwards so the words stay readable.
private struct Backdrop: View {
    let song: Song?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Color(uiColor: .systemBackground)
            .overlay {
                if let song, !reduceTransparency {
                    RemoteImage(url: song.thumbnail)
                        .blur(radius: 80, opaque: true)
                        .saturation(1.5)
                        .brightness(scheme == .dark ? -0.15 : 0.1)
                        .opacity(scheme == .dark ? 0.6 : 0.3)
                        .mask {
                            LinearGradient(stops: [
                                Gradient.Stop(color: Color.black, location: 0),
                                Gradient.Stop(color: Color.black.opacity(0.5), location: 0.6),
                                Gradient.Stop(color: Color.black.opacity(0.25), location: 1),
                            ], startPoint: .top, endPoint: .bottom)
                        }
                }
            }
            .clipped()
            .accessibilityHidden(true)
    }
}

// MARK: - Player

private struct PlayerPage: View {
    let song: Song
    let showsCover: Bool
    let open: (NowPlayingView.Page) -> Void
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @Environment(Panels.self) private var panels
    @Environment(VideoPlacement.self) private var placement
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Smaller while a notice shows, so the controls and Auto DJ stay on screen.
    private var coverSize: CGFloat {
        let full = placement.coverSize(largeText: typeSize.isAccessibilitySize)
        if case .failed = player.status { return full * 0.6 }
        return full
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Space.xl) {
                if showsCover {
                    CoverArt(song: song, size: coverSize)
                        .contentShape(.rect)
                        .simultaneousGesture(DragGesture(minimumDistance: 30).onEnded { swiped($0.translation) })
                }
                VStack(spacing: Space.m) {
                    title
                    PlayerNotice(song: song)
                    Scrubber()
                    CommentLine(song: song) { open(.comments) }
                    Transport()
                    if app.dj == .off { MixBar() }
                    shortcuts
                }
                upNext
                if app.dj != .off { DJPanel() } else if app.isMixing { MixTeacher() }
                radio
            }
            .padding(.horizontal, Space.margin).padding(.top, showsCover ? Space.xs : Space.l).padding(.bottom, Space.xxl)
            // Pulling the page down closes it, like the bar above.
            .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView).minY > 110 } action: { if $0 { app.showsNowPlaying = false } }
        }
    }

    /// Left is the next song, right the one before.
    private func swiped(_ move: CGSize) {
        guard abs(move.width) > 60, abs(move.width) > abs(move.height) * 2 else { return }
        if move.width < 0 { app.skip() } else { app.back() }
    }

    private var title: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.title2.bold()).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    .accessibilityAddTraits(.isHeader)
                Button { app.openArtist(of: song) } label: {
                    Text(song.artist).font(.body).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 2 : 1).multilineTextAlignment(.leading)
                }
                .buttonStyle(PressStyle())
                .disabled(song.artist.isEmpty)
                .accessibilityHint("Opens the artist")
            }
            Spacer(minLength: Space.s)
            LikeButton(song: song)
            IconButton(title: "More", symbol: "ellipsis") { panels.show(.song(song, playlist: nil)) }
                .font(.title2).foregroundStyle(.secondary)
        }
        .padding(.trailing, -Space.s)   // lines the icons up with the margin; their touch targets are wider than they look
    }

    @ViewBuilder private var upNext: some View {
        if let next = app.queue.upNext.first.flatMap({ app.library.song($0.songID) }) {
            Button { open(.queue) } label: {
                HStack(spacing: Space.m) {
                    SquareArt(song: next, size: 48)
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
            PairMixCard(from: song, to: next)
        }
        if let pair = app.mixedPair { PairMixCard(from: pair.from, to: pair.to, isDone: true) }
    }

    private var shortcuts: some View {
        HStack(spacing: 0) {
            shortcut("Show Queue", "list.bullet") { open(.queue) }
            shortcut("Show Lyrics", "quote.bubble") { open(.lyrics) }
            RoutePicker(tint: .accent).frame(width: 44, height: 44).frame(maxWidth: .infinity)
            speed.frame(maxWidth: .infinity)
            sleepTimer.frame(maxWidth: .infinity)
        }
        .font(.title3)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
    private func shortcut(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        IconButton(title: title, symbol: symbol, action: action).buttonStyle(.plain).foregroundStyle(.secondary).frame(maxWidth: .infinity)
    }
    private var speed: some View {
        Button { panels.show(.speed) } label: {
            Text("\(player.rate.formatted())×").font(.subheadline.weight(.semibold)).monospacedDigit()
                .foregroundStyle(player.rate == 1 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.accent)).controlTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Playback speed")
        .accessibilityValue("\(player.rate.formatted()) times")
    }
    private var sleepTimer: some View {
        Button { panels.show(.sleep) } label: {
            HStack(spacing: Space.xs) {
                Image(systemName: app.sleep == nil ? "moon.zzz" : "moon.zzz.fill")
                if case .at(let date)? = app.sleep { Text(date, style: .timer).font(.caption.weight(.medium)).monospacedDigit().fixedSize() }
            }
            .foregroundStyle(app.sleep == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.accent))
            .controlTarget()
        }
        .buttonStyle(.plain)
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
            Label(app.isBuildingRadio ? "Building…" : "Song Radio", systemImage: "dot.radiowaves.left.and.right")
                .font(.subheadline.weight(.medium)).lineLimit(1)
                .foregroundStyle(app.isBuildingRadio ? AnyShapeStyle(.accent) : AnyShapeStyle(.primary))
                .padding(.horizontal, Space.m).frame(maxWidth: .infinity, minHeight: 48)
                .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 14))
        }
        .buttonStyle(PressStyle())
        .disabled(app.isBuildingRadio)
        .accessibilityHint("Replaces what’s next with similar songs")
    }
}

/// The large cover. It settles back a little while the music is paused.
private struct CoverArt: View {
    let song: Song
    let size: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group { if reduceMotion || !app.movingCovers || PowerSaver.shared.isOn { SquareArt(song: song, size: size) } else { DriftingArt(song: song, size: size) } }
            .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
            .scaleEffect(player.isPlaying || reduceMotion ? 1 : 0.88)
            .animation(reduceMotion ? nil : .spring(duration: 0.4), value: player.isPlaying)
            .frame(maxWidth: .infinity)
    }
}

/// The cover zooming and drifting slowly inside its frame. It only moves as the song does, so it rests when the music does, and
/// it is the only part that redraws for it.
private struct DriftingArt: View {
    let song: Song
    let size: CGFloat
    @Environment(WebPlayer.self) private var player
    /// Music heard, without jumps.
    @State private var time = 0.0
    var body: some View {
        let place = CoverDrift.at(time)
        RemoteImage(url: song.largeThumbnail, iconSize: max(12, size * 0.3), fallback: song.thumbnail)
            .frame(width: size, height: size)
            .scaleEffect(CGFloat(place.scale))
            .offset(x: size * CGFloat(place.x), y: size * CGFloat(place.y))
            .artworkEdge(radius: SquareArt.radius(for: size))
            .accessibilityHidden(true)
            .onChange(of: player.position) { old, new in
                let step = new - old
                guard player.status == .playing, step > 0, step < 2 else { return }
                withAnimation(.linear(duration: 0.5)) { time += step }
            }
    }
}

/// Apple's own button for choosing AirPlay speakers and headphones.
private struct RoutePicker: UIViewRepresentable {
    /// Passed in, so the button is updated when the user chooses another colour.
    let tint: Color
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.backgroundColor = .clear
        picker.tintColor = .secondaryLabel
        picker.activeTintColor = UIColor(tint)
        picker.prioritizesVideoDevices = false
        return picker
    }
    func updateUIView(_ view: AVRoutePickerView, context: Context) { view.activeTintColor = UIColor(tint) }
}

/// Appears only when the user has to do something, or when a song won’t play.
private struct PlayerNotice: View {
    let song: Song
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    var body: some View {
        if app.finding == song.id {
            HStack(spacing: Space.s) {
                ProgressView().controlSize(.small)
                Text("Finding it on YouTube…").font(.subheadline).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        } else if case .failed(let why) = player.status {
            Notice(text: why, symbol: "exclamationmark.triangle.fill") {
                HStack(spacing: Space.m) {
                    Button("Try Again") { app.togglePlay() }
                    Link(song.isOnSoundCloud ? "Open in SoundCloud" : "Open in YouTube", destination: song.watchURL)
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
            IconButton(title: "Shuffle what’s next", symbol: "shuffle") { app.shuffleQueue() }
                .font(.title3).foregroundStyle(.secondary).disabled(app.queue.upNext.count < 2)
            Spacer(minLength: 0)
            IconButton(title: "Previous song", symbol: "backward.fill") { skips += 1; app.back() }
            Spacer(minLength: 0)
            PlayButton(size: .system(size: 30, weight: .bold), filled: true)
            Spacer(minLength: 0)
            IconButton(title: "Next song", symbol: "forward.fill") { skips += 1; app.skip() }
            Spacer(minLength: 0)
            Button { app.changeRepeat() } label: {
                Image(systemName: mode == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(mode == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.accent)).controlTarget()
            }
            .accessibilityLabel("Repeat").accessibilityValue(mode == .off ? "Off" : mode == .all ? "All" : "One song")
            .sensoryFeedback(.selection, trigger: mode)
        }
        .font(.system(size: 32)).buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: skips)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)   // five controls have to share one line
    }
}

/// The only part of the player page that redraws as the song plays.
private struct Scrubber: View {
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @State private var dragging: Double?
    /// Where the song was when the finger went down.
    @State private var origin: Double?
    /// Turns false by itself when the page takes the touch away for scrolling, which `onEnded` never hears about.
    @GestureState private var isHeld = false

    var body: some View {
        let known = player.duration > 0
        let length = max(player.duration, 1)
        let now = min(max(0, dragging ?? player.position), length)
        VStack(spacing: 0) {
            GeometryReader { area in
                Capsule().fill(Color.primary.opacity(0.18))
                    .overlay(alignment: .leading) { Rectangle().fill(Color.accent).frame(width: area.size.width * CGFloat(known ? now / length : 0)) }
                    .overlay(alignment: .leading) {
                        // Where the comments are.
                        if known, let song = app.currentSong {
                            ForEach(app.comments(on: song.id)) { comment in
                                Circle().fill(.white).frame(width: 6, height: 6)
                                    .offset(x: area.size.width * CGFloat(min(1, comment.at / length)) - 3)
                            }
                        }
                    }
                    .clipShape(.capsule)
                    .frame(height: dragging == nil ? 8 : 14)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .gesture(drag(across: area.size.width, now: now, length: length), including: known ? .all : .none)
            }
            .frame(height: 36)
            .animation(.easeOut(duration: 0.15), value: dragging == nil)
            HStack(spacing: 0) {
                Text(known ? clock(now) : "–:––").frame(maxWidth: .infinity, alignment: .leading)
                jump(-10, "gobackward.10").disabled(!known)
                jump(10, "goforward.10").disabled(!known)
                Text(known ? "-" + clock(player.duration - now) : "–:––").frame(maxWidth: .infinity, alignment: .trailing)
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
        .onChange(of: player.videoID) { dragging = nil; origin = nil }
        .onChange(of: isHeld) { _, held in if !held { dragging = nil; origin = nil } }
    }

    /// Taller to the finger than it looks, so the page keeps its shape.
    private func jump(_ seconds: Double, _ symbol: String) -> some View {
        Button { app.nudge(seconds) } label: {
            Image(systemName: symbol).font(.body.weight(.medium)).frame(width: 52, height: 40).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.vertical, -10)
    }

    /// Moves by as much as the finger does, so touching the bar never makes the song jump.
    private func drag(across width: CGFloat, now: Double, length: Double) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($isHeld) { _, held, _ in held = true }
            .onChanged { move in
                let start = origin ?? now
                origin = start
                dragging = min(max(0, start + Double(move.translation.width / max(width, 1)) * length), length)
            }
            .onEnded { _ in
                if let to = dragging { player.seek(to: to) }
                dragging = nil
                origin = nil
            }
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
    @Environment(Library.self) private var library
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
                    Text("Planned Set").font(.headline)
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .tint(.dj)
        .disabled(needsSongs)
        .accessibilityIdentifier("autoDJSwitch")
    }

    /// Sets are made from the library, so there is nothing to plan while it is empty.
    private var needsSongs: Bool { app.dj == .off && library.data.library.isEmpty }

    private var status: String {
        if needsSongs { return "Add songs to your library first." }
        return switch app.dj {
        case .off: app.isMixing ? "Off. Auto DJ picks what’s next." : "Off. Only you change the queue."
        case .reviewing: "Waiting for you to start the set"
        case .running: "On. Adding songs from your sections."
        }
    }

    private func turn(_ on: Bool) {
        let wasRunning = app.dj == .running
        if on { app.setDJ(true) } else { app.endSet() }
        if on { app.tab = .dj; app.paths[.dj] = []; app.showsNowPlaying = false }
        else if wasRunning { app.say(app.isMixing ? "The set is off. Auto DJ goes on." : "Auto DJ is off. Your queue stays as it is.") }
    }
}

// MARK: - Queue

struct QueuePage: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var editing = EditMode.inactive

    var body: some View {
        @Bindable var app = app
        let next = app.queue.upNext
        VStack(spacing: 0) {
            controls(count: next.count)
            shortcuts(count: next.count)
            Divider()
            List {
                if let now = app.queue.current, let song = library.song(now.songID) {
                    Section("Now") { SongRow(song: song) { app.togglePlay() } }.listRowBackground(Color.clear)
                }
                Section(upNextTitle(next)) {
                    ForEach(next) { row($0) }
                        .onMove { app.queue.moveUpNext(from: $0, to: $1) }
                        .onDelete { offsets in remove(Set(offsets.map { next[$0].id })) }
                    if next.isEmpty {
                        Text(app.dj == .running ? "Auto DJ adds more songs as this one ends." : "Nothing else is queued. Tap Add Songs, or swipe a song right anywhere in Mixdeck.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Color.clear)
                if app.dj != .running {
                    Section {
                        Toggle(isOn: $app.isMixing) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Auto DJ")
                                Text("Keeps adding songs that fit.").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .tint(.dj)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, $editing)
        }
        .onChange(of: next.isEmpty) { _, empty in if empty { editing = .inactive } }
    }

    private func controls(count: Int) -> some View {
        HStack(spacing: Space.xs) {
            Text(count == 0 ? "Queue" : "\(countOfSongs(count)) next").font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            IconButton(title: "Shuffle what’s next", symbol: "shuffle") { app.shuffleQueue() }.disabled(count < 2)
            Menu {
                Button("Save as Playlist", systemImage: "music.note.list") { saveAsPlaylist() }
                Button("Clear Up Next", systemImage: "trash", role: .destructive) { clear() }.disabled(count == 0)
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

    /// The two things people do most here, one tap away.
    private func shortcuts(count: Int) -> some View {
        HStack(spacing: Space.s) {
            Button { app.open(.addToQueue) } label: { shortcut("Add Songs", "plus") }
            Button { clear() } label: { shortcut("Clear", "trash") }
                .accessibilityLabel("Clear Up Next")
                .disabled(count == 0).opacity(count == 0 ? 0.4 : 1)
        }
        .buttonStyle(PressStyle())
        .padding(.horizontal, Space.margin).padding(.bottom, Space.s)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
    private func shortcut(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, Space.s).frame(maxWidth: .infinity, minHeight: 44)
            .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 12))
    }
    private func clear() { withAnimation { app.changeQueue("Cleared what’s next") { $0.clearUpNext() } } }

    private func row(_ item: QueueItem) -> some View {
        SongRow(song: library.songOrUnknown(item.songID), note: sectionName(item), queued: editing.isEditing ? nil : item.id) { app.jump(to: item) }
            .swipeActions(edge: .trailing) {
                Button("Delete", systemImage: "trash", role: .destructive) { remove([item.id]) }
            }
    }

    private func remove(_ ids: Set<UUID>) { app.changeQueue("Removed from the queue") { $0.remove(ids) } }
    private func upNextTitle(_ next: [QueueItem]) -> String {
        let seconds = next.reduce(0.0) { $0 + (library.song($1.songID)?.plannedDuration ?? 0) }
        return next.isEmpty ? "Up Next" : "Up Next · \(spokenLength(seconds))"
    }

    private func sectionName(_ item: QueueItem) -> String? {
        guard let id = item.djSection else { return nil }
        if id == DJMix.mark { return "Auto DJ" }
        return library.data.sections.first { $0.id == id }?.name
    }

    /// Saves straight away, without asking for a name. Playlists can be renamed later.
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
    @Environment(\.openURL) private var openURL
    @State private var phase = Phase.loading
    @State private var attempt = 0
    @State private var translating = false
    /// 0 small, 1 normal, 2 large.
    @AppStorage("lyricsSize") private var size = 1

    private var words: String? {
        switch phase {
        case .ready(.plain(let text)): text
        case .ready(.synced(let lines)): lines.map(\.text).joined(separator: "\n")
        default: nil
        }
    }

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
                    Button("Search the Web") { openURL(LyricsService.webSearch(for: song)) }.buttonStyle(.bordered)
                        .accessibilityHint("Opens your browser")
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
                GuessedLyrics(song: song, text: text, size: size)
            case .ready(.synced(let lines)):
                MovingLyrics(song: song, lines: lines, size: size)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) { if let words { options(words) } }
        .modifier(Translator(isPresented: $translating, text: words ?? ""))
        .task(id: "\(song.id)\(song.title)\(song.artist)\(attempt)") {
            phase = .loading
            do {
                let found = try await LyricsService().lyrics(for: song)
                if Task.isCancelled { return }   // another song is on by now
                if let found { phase = .ready(found) } else { phase = .missing }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func options(_ words: String) -> some View {
        Menu {
            if Translator.isAvailable { Button("Translate", systemImage: "translate") { translating = true } }
            Button("Share Lyrics", systemImage: "square.and.arrow.up") { openShareSheet("\(song.title)\n\(song.artist)\n\n\(words)", in: app) }
            Button("Copy Lyrics", systemImage: "doc.on.doc") { UIPasteboard.general.string = words; app.say("Lyrics copied") }
            Picker("Text Size", selection: $size) { Text("Small").tag(0); Text("Normal").tag(1); Text("Large").tag(2) }.pickerStyle(.menu)
        } label: {
            Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 36, height: 36).background(.thinMaterial, in: .circle).controlTarget()
        }
        .accessibilityLabel("Lyrics options")
        .padding(.trailing, Space.m)
    }
}

/// Apple's own translation sheet, on iPhones that have it.
private struct Translator: ViewModifier {
    @Binding var isPresented: Bool
    let text: String
    static var isAvailable: Bool { if #available(iOS 17.4, *) { return true } else { return false } }
    func body(content: Content) -> some View {
        if #available(iOS 17.4, *) { content.translationPresentation(isPresented: $isPresented, text: text) } else { content }
    }
}

/// Plain lyrics moving along by guessed times. Without any length to spread them over they stand still.
private struct GuessedLyrics: View {
    let song: Song
    let text: String
    let size: Int
    /// The length of what is playing, once the player knows it.
    @State private var heard: Double?

    var body: some View {
        let lines = Lyrics.guess(text, length: heard ?? song.duration ?? 0)
        Group {
            if lines.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.xl) {
                        Text(text).font((size == 0 ? Font.body : size == 1 ? .title3 : .title).weight(.medium)).lineSpacing(6).textSelection(.enabled)
                        Text("Lyrics from LRCLIB").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.margin)
                }
            } else {
                MovingLyrics(song: song, lines: lines, size: size, isGuess: true)
            }
        }
        .background { LengthReader(length: $heard) }
    }
}

/// Reads the player's length on its own, so the lyrics are only laid out again when it changes.
private struct LengthReader: View {
    @Binding var length: Double?
    @Environment(WebPlayer.self) private var player
    var body: some View {
        let now = player.duration > 0 ? player.duration : nil
        Color.clear.onChange(of: now, initial: true) { _, new in length = new }
    }
}

private struct MovingLyrics: View {
    let song: Song
    let lines: [LyricLine]
    /// 0 small, 1 normal, 2 large.
    let size: Int
    /// The times are worked out, not known.
    var isGuess = false
    @Environment(Library.self) private var library
    @Environment(WebPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var current: Int?
    /// The page stays where the user scrolled it until then.
    @State private var resting = Date.distantPast

    private var font: Font { size == 0 ? .title3 : size == 1 ? .title2 : .largeTitle }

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
                .modifier(HandScroll { isScrolling in rest(while: isScrolling) })
                .onChange(of: current) { if resting <= Date() { follow(scroll) } }
                .task(id: resting) {
                    // Back to the song a little after the last touch.
                    let wait = resting.timeIntervalSinceNow
                    guard wait > 0, resting != .distantFuture else { return }
                    try? await Task.sleep(for: .seconds(wait))
                    if !Task.isCancelled { follow(scroll) }
                }
            }
            timing
        }
        .background { LineTracker(lines: lines, offset: song.lyricsOffset, current: $current) }
    }

    private func follow(_ scroll: ScrollViewProxy) {
        guard let current else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.45)) { scroll.scrollTo(current, anchor: .center) }
    }

    private func rest(while isScrolling: Bool) {
        let until = isScrolling ? Date.distantFuture : Date().addingTimeInterval(4)
        // A drag reports every small move. Redrawing for each would make the scrolling stutter.
        if abs(until.timeIntervalSince(resting)) > 0.3 { resting = until }
    }

    private func lineButton(_ line: LyricLine) -> some View {
        let isOn = line.id == current, isPast = line.id < (current ?? 0)
        return Button {
            resting = .distantPast
            player.seek(to: max(0, line.time + song.lyricsOffset))
        } label: {
            Text(line.text.isEmpty ? "♪" : line.text).font(font.bold()).multilineTextAlignment(.leading)
                .opacity(isOn ? 1 : isPast ? 0.45 : 0.6)
                // Scaled rather than set in a larger font, so lines never wrap differently as the song moves on.
                .scaleEffect(isOn || reduceMotion ? 1 : 0.92, anchor: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: isOn)
        }
        .buttonStyle(.plain)
        .id(line.id)
        .accessibilityLabel(line.text.isEmpty ? "Instrumental" : line.text)
        .accessibilityHint("Jumps to this line")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var timing: some View {
        Stepper(value: Binding(get: { song.lyricsOffset }, set: { v in library.edit(song.id) { $0.lyricsOffset = v } }), in: -60...60, step: 0.5) {
            Text(timingText).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.horizontal, Space.margin).padding(.vertical, Space.s)
        .background(.bar)
    }

    private var timingText: String {
        guard song.lyricsOffset == 0 else { return "Lyrics shifted \(song.lyricsOffset.formatted(.number.precision(.fractionLength(0...1)))) s" }
        return isGuess ? "The timing is a guess. Early or late?" : "Lyrics early or late?"
    }
}

/// Tells when the user scrolls by hand, and when that ends. Scrolling by the app itself doesn't count.
private struct HandScroll: ViewModifier {
    let changed: (Bool) -> Void
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { old, new in
                let was = old == .interacting || old == .decelerating, isNow = new == .interacting || new == .decelerating
                if was != isNow { changed(isNow) }
            }
        } else {
            // The scroll view takes the drag over and its end is never told, so the start has to do.
            content.simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in changed(false) })
        }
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
