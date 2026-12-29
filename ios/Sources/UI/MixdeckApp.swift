import SwiftUI

@main
struct MixdeckApp: App {
    @State private var app = AppModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(app.library)
                .environment(app.player)
                .tint(.accent)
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

/// Where the one YouTube video should be drawn, in screen coordinates. Now Playing and the mini-player each
/// report their own spot, so the one sliding away can't drag the video with it.
@MainActor @Observable
final class VideoPlacement {
    var docked = CGRect(x: 0, y: 0, width: 200, height: 200)
    var full: CGRect?
    /// The root view's own corner, which sits below the status bar.
    var origin = CGPoint.zero
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var placement = VideoPlacement()

    private var showsVideo: Bool { app.currentSong != nil && (app.showsNowPlaying || player.isPlaying || player.needsTap) }

    private var videoFrame: CGRect {
        let spot = app.showsNowPlaying ? placement.full ?? placement.docked : placement.docked
        return spot.offsetBy(dx: -placement.origin.x, dy: -placement.origin.y)
    }

    var body: some View {
        @Bindable var app = app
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
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                    .zIndex(1)
            }

            // One player for the whole app: it moves between the mini-player and Now Playing without restarting.
            PlayerSurface(webView: player.webView)
                .frame(width: max(200, videoFrame.width), height: max(200, videoFrame.height))
                .offset(x: videoFrame.minX, y: videoFrame.minY)
                .opacity(showsVideo ? 1 : 0)
                .allowsHitTesting(showsVideo)
                .accessibilityHidden(!showsVideo)
                .zIndex(2)
        }
        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { placement.origin = $0 }
        .onChange(of: app.showsNowPlaying) { _, open in
            // Now Playing is drawn over the tabs, so a search field underneath would keep its keyboard up.
            if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
        .environment(placement)
        .animation(reduceMotion ? nil : .snappy(duration: 0.32), value: app.showsNowPlaying)
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: showsVideo)
    }

    private func tab<Content: View>(_ id: AppModel.Tab, _ title: String, _ symbol: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        let path = Binding(get: { app.paths[id] ?? [] }, set: { app.paths[id] = $0 })
        return VStack(spacing: 0) {
            NavigationStack(path: path) {
                content().navigationDestination(for: AppModel.Route.self) { RouteView(route: $0) }
            }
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

/// Marks the spot the video should fill.
struct VideoSlot: View {
    enum Place { case docked, full }
    let place: Place
    var isActive = true
    @Environment(AppModel.self) private var app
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
        guard new != .zero else { return }
        switch place {
        case .docked: if isActive { placement.docked = new }
        case .full: if app.showsNowPlaying { placement.full = new }
        }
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
        HStack(spacing: 14) {
            VideoSlot(place: .docked, isActive: isActive).frame(width: 200, height: 200)
            VStack(alignment: .leading, spacing: 4) {
                Spacer(minLength: 0)
                titles(song)
                if player.needsTap { Text("Tap the video to start").font(.footnote).foregroundStyle(.secondary) }
                else if let section = app.currentSection { Text(section.name).font(.footnote.weight(.medium)).foregroundStyle(Color.dj).lineLimit(1) }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    PlayButton(size: .title)
                    IconButton(title: "Next song", symbol: "forward.fill") { app.skip() }
                }
                .font(.title3)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 12)
            .contentShape(.rect)
            .onTapGesture { app.showsNowPlaying = true }
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: "Open Now Playing") { app.showsNowPlaying = true }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func bar(_ song: Song) -> some View {
        HStack(spacing: 12) {
            Button { app.showsNowPlaying = true } label: {
                HStack(spacing: 12) {
                    Artwork(url: song.thumbnail, width: 64)
                    VStack(alignment: .leading, spacing: 1) {
                        titles(song)
                        if case .failed(let why) = player.status { Text(why).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(song.title), \(song.artist)")
            .accessibilityHint("Opens Now Playing")
            PlayButton(size: .title2)
        }
        .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 8)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func titles(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(2)
            Text(song.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}
