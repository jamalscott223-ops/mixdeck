import SwiftUI

@main
struct MixdeckApp: App {
    @State private var app = AppModel.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage(Appearance.key) private var appearance = Appearance.system

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(app.library)
                .environment(app.player)
                .tint(.accent)
                .preferredColorScheme(appearance.scheme)
                .onOpenURL { url in
                    guard url.host == "import", let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value else { return }
                    app.openImport(link)
                }
        }
        .onChange(of: phase, initial: true) { _, now in
            switch now {
            case .active:
                app.receiveSharedLink()
                app.fillGenres()
                Task { await app.refreshOldDetails() }
            case .background:
                // YouTube only allows playback while its video is on screen.
                app.player.pause()
                app.library.saveNow()
            default: break
            }
        }
        .onChange(of: app.player.isPlaying) { _, playing in UIApplication.shared.isIdleTimerDisabled = playing }
    }
}

/// Where the one YouTube video is drawn. Now Playing always puts it in the same place, so that spot is worked out
/// rather than measured: a page that is still sliding in can't drag the video with it.
@MainActor @Observable
final class VideoPlacement {
    /// Height of the bar above the video in Now Playing.
    static let headerHeight: CGFloat = 52

    /// The app's own area in screen coordinates. It starts below the status bar.
    var bounds = CGRect.zero
    /// The mini-player's video spot in screen coordinates. Nil until it has been on screen.
    var docked: CGRect?

    /// The spots below are measured from the corner of the app's area.
    var full: CGRect {
        let width = max(200, bounds.width)
        return CGRect(x: 0, y: Self.headerHeight, width: width, height: max(200, (width * 9 / 16).rounded()))
    }
    var mini: CGRect? { docked?.offsetBy(dx: -bounds.minX, dy: -bounds.minY) }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var placement = VideoPlacement()
    @State private var panels = Panels()

    private var showsVideo: Bool {
        guard app.currentSong != nil else { return false }
        return app.showsNowPlaying || (player.isPlaying || player.needsTap) && placement.docked != nil
    }

    /// While hidden, the video waits where Now Playing will show it, so it never flies in from the mini-player.
    private var videoFrame: CGRect {
        guard showsVideo, !app.showsNowPlaying, let mini = placement.mini else { return placement.full }
        return CGRect(x: mini.minX, y: mini.minY, width: max(200, mini.width), height: max(200, mini.height))
    }

    /// Slides well past the bottom edge, so nothing of the page is left when it is removed.
    private var pageTransition: AnyTransition {
        reduceMotion ? AnyTransition.opacity : AnyTransition.offset(y: placement.bounds.height + 200)
    }

    var body: some View {
        @Bindable var app = app
        let video = videoFrame
        ZStack(alignment: .topLeading) {
            TabView(selection: $app.tab) {
                tab(.home, "Home", "house") { HomeView() }
                tab(.search, "Search", "magnifyingglass") { SearchView() }
                tab(.dj, "Auto DJ", "dial.medium") { AutoDJView() }
                tab(.library, "Library", "square.stack") { LibraryView() }
            }
            .accessibilityHidden(app.showsNowPlaying)

            if app.showsNowPlaying {
                NowPlayingView()
                    .transition(pageTransition)
                    .zIndex(1)
            }

            // One player for the whole app: it moves between the mini-player and Now Playing without restarting.
            // It is the topmost view, so nothing Mixdeck draws can cover it.
            PlayerSurface(webView: player.webView)
                .frame(width: video.width, height: video.height)
                .offset(x: video.minX, y: video.minY)
                .animation(app.showsNowPlaying ? .easeOut(duration: 0.2) : nil) { $0.opacity(showsVideo ? 1 : 0) }
                .transaction { if reduceMotion { $0.animation = nil } }
                .allowsHitTesting(showsVideo)
                .accessibilityHidden(!showsVideo)
                .zIndex(2)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { placement.bounds = $0 }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.32), value: app.showsNowPlaying)
        .onChange(of: app.showsNowPlaying) { _, open in
            panels.close()
            // Now Playing is drawn over the tabs, so a search field underneath would keep its keyboard up.
            if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
        .onChange(of: app.tab) { panels.close() }
        .environment(placement)
        .environment(panels)
    }

    private func tab<Content: View>(_ id: AppModel.Tab, _ title: String, _ symbol: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        let path = Binding(get: { app.paths[id] ?? [] }, set: { app.paths[id] = $0 })
        return VStack(spacing: 0) {
            NavigationStack(path: path) {
                content().navigationDestination(for: AppModel.Route.self) { RouteView(route: $0) }
            }
            .overlay { PanelHost(isActive: app.tab == id && !app.showsNowPlaying) }
            .overlay(alignment: .bottom) { ToastView() }
            MiniPlayer(isActive: app.tab == id)
        }
        .tabItem { Label(title, systemImage: symbol) }
        .tag(id)
    }
}

struct RouteView: View {
    let route: AppModel.Route
    var body: some View {
        switch route {
        case .playlist(let id): PlaylistView(id: id)
        case .smart(let id): SmartPlaylistView(id: id)
        case .editSmart(let id): SmartEditor(id: id)
        case .songs: SongsView(kind: .all)
        case .liked: SongsView(kind: .liked)
        case .history: SongsView(kind: .history)
        case .stats: StatsView()
        case .settings: SettingsView()
        case .importStart: ImportView()
        case .importJob(let id): ImportReview(jobID: id)
        case .importRow(let job, let row): ImportRowView(jobID: job, rowID: row)
        case .sections: SectionsList()
        case .section(let id): SectionEditor(id: id)
        case .addToPlan(let id): SongPicker(title: "Add to Set") { app, songs in app.addToPlan(songs, block: id) }
        case .addToPlaylist(let id): SongPicker(title: "Add Songs") { app, songs in app.library.add(songs, to: id) }
        case .song(let id): SongDetails(id: id)
        case .youtube(let words): YouTubePage(words: words)
        case .youtubeFor(let job, let row, let words): YouTubePage(words: words, importing: (job: job, row: row))
        }
    }
}

/// Holds the web view. It is never rebuilt, so playback carries on while the layout changes.
struct PlayerSurface: UIViewRepresentable {
    let webView: UIView
    func makeUIView(context: Context) -> UIView {
        let box = UIView()
        box.backgroundColor = .black
        webView.frame = box.bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        box.addSubview(webView)
        return box
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

/// Marks the spot in the mini-player that the video should fill.
struct VideoSlot: View {
    /// Each tab has its own mini-player. Only the one on screen places the video.
    let isActive: Bool
    @Environment(VideoPlacement.self) private var placement
    @State private var frame = CGRect.zero

    var body: some View {
        Color.black
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { new in
                frame = new
                report(new)
            }
            .onChange(of: isActive, initial: true) { report(frame) }
            .accessibilityHidden(true)
    }

    private func report(_ new: CGRect) {
        if isActive, new.width > 0 { placement.docked = new }
    }
}

/// Small while paused. While playing it makes room for the video, which YouTube needs on screen at 200 points or more.
struct MiniPlayer: View {
    let isActive: Bool
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player

    var body: some View {
        if let song = app.currentSong {
            VStack(spacing: 0) {
                Divider()
                if player.isPlaying || player.needsTap { docked(song) } else { bar(song) }
            }
            .background(.bar)
        }
    }

    private func docked(_ song: Song) -> some View {
        HStack(spacing: Space.m) {
            VideoSlot(isActive: isActive).frame(width: 200, height: 200)
            VStack(alignment: .leading, spacing: Space.s) {
                Button { app.showsNowPlaying = true } label: {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Image(systemName: "chevron.up").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                        titles(song, lines: 3)
                        if player.needsTap {
                            Text("Tap the video to start").font(.footnote).foregroundStyle(.accent)
                        } else if let section = app.currentSection {
                            Label(section.name, systemImage: "dial.medium").font(.footnote.weight(.medium)).foregroundStyle(.dj).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .contentShape(.rect)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("\(song.title), \(song.artist)")
                .accessibilityHint("Opens Now Playing")
                HStack(spacing: Space.xs) {
                    PlayButton(size: .title)
                    IconButton(title: "Next song", symbol: "forward.fill") { app.skip() }
                }
                .font(.title3).buttonStyle(.plain)
            }
            .padding(.vertical, Space.m).padding(.trailing, Space.m)
        }
        .frame(height: 200)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func bar(_ song: Song) -> some View {
        HStack(spacing: 0) {
            Button { app.showsNowPlaying = true } label: {
                HStack(spacing: Space.m) {
                    Artwork(url: song.thumbnail, width: 71)
                    VStack(alignment: .leading, spacing: 1) {
                        titles(song, lines: 1)
                        if case .failed(let why) = player.status { Text(why).font(.caption).foregroundStyle(.accent).lineLimit(2) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("\(song.title), \(song.artist)")
            .accessibilityValue(problem ?? "")
            .accessibilityHint("Opens Now Playing")
            HStack(spacing: 0) {
                PlayButton(size: .title2)
                IconButton(title: "Next song", symbol: "forward.fill") { app.skip() }
            }
            .font(.body).buttonStyle(.plain)
        }
        .padding(.leading, Space.l).padding(.trailing, Space.s).padding(.vertical, Space.s)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var problem: String? { if case .failed(let why) = player.status { why } else { nil } }

    private func titles(_ song: Song, lines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(lines)
            Text(song.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        }
        .multilineTextAlignment(.leading)
    }
}
