import SwiftUI

@main
struct MixdeckApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage(Appearance.key) private var appearance = Appearance.dark

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .environment(app.library)
                .environment(app.player)
                .preferredColorScheme(appearance.scheme)
                .onOpenURL { url in
                    guard url.host == "import", let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value else { return }
                    app.openImport(link)
                }
        }
        .onChange(of: phase, initial: true) { _, now in
            switch now {
            case .active:
                app.enterForeground()
                app.receiveSharedLink()
                app.fillGenres()
                app.dropOldMatches()
                Task { await app.accounts.refresh() }
            case .background:
                app.enterBackground()
                app.library.saveNow()
            default: break
            }
        }
    }
}

/// Where the one YouTube video is drawn in Now Playing. That spot is worked out rather than measured: a page that is
/// still sliding in can't drag the video with it.
@MainActor @Observable
final class VideoPlacement {
    /// Height of the bar with the close button.
    static let headerHeight: CGFloat = 52
    /// Height of the Playing, Queue and Lyrics switch below it.
    static let pickerHeight: CGFloat = 48

    /// The app's own area in screen coordinates. It starts below the status bar.
    var bounds = CGRect.zero

    /// The video's spot, measured from the corner of the app's area. YouTube needs at least 200 points each way.
    var video: CGRect {
        let width = max(200, bounds.width - 2 * Space.s)
        return CGRect(x: Space.s, y: Self.headerHeight + Self.pickerHeight, width: width, height: max(200, (width * 9 / 16).rounded()))
    }

    /// As large as it can be while the title and the buttons still fit below it.
    func coverSize(largeText: Bool) -> CGFloat {
        let room = bounds.height - Self.headerHeight - Self.pickerHeight - (largeText ? 420 : 372)
        return max(180, min(bounds.width - 2 * Space.margin, room))
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var placement = VideoPlacement()
    @State private var panels = Panels()
    /// Now Playing has finished sliding in.
    @State private var pageIsOpen = false
    /// The cover lies over the video while it is paused and for its first moments, when YouTube draws its own title and buttons on it.
    @State private var isCovered = true
    private var isResting: Bool {
        switch player.status {
        case .playing, .loading: false
        default: true
        }
    }

    /// The video is only seen in Now Playing: when the song has one to watch or the user asked for it, or when it has to be tapped.
    private var showsVideo: Bool {
        app.currentSong != nil && app.showsNowPlaying && pageIsOpen && (player.needsTap || (app.showsVideo && (!isCovered || player.adverts > 0)))
    }

    /// Tapping the tab that is already open goes back to its first page.
    private var tabs: Binding<AppModel.Tab> {
        Binding(get: { app.tab }, set: { if $0 == app.tab { app.paths[$0] = [] } else { app.tab = $0 } })
    }

    /// Slides well past the bottom edge, so nothing of the page is left when it is removed.
    private var pageTransition: AnyTransition {
        reduceMotion ? AnyTransition.opacity : AnyTransition.offset(y: placement.bounds.height + 200)
    }

    var body: some View {
        let video = placement.video
        ZStack(alignment: .topLeading) {
            TabView(selection: tabs) {
                tab(.home, "Home", "house") { HomeView() }
                tab(.search, "Search", "magnifyingglass") { SearchView() }
                tab(.playlists, "Playlists", "music.note.list") { PlaylistsView() }
                tab(.dj, "Auto DJ", "dial.medium") { AutoDJView() }
                tab(.library, "Library", "square.stack") { LibraryView() }
            }
            .accessibilityHidden(app.showsNowPlaying)

            if app.showsNowPlaying {
                NowPlayingView()
                    .transition(pageTransition)
                    .zIndex(1)
            }

            // One player for the whole app. It always stays in the same place at full strength and only moves in front of
            // or behind everything else, so the song never restarts.
            PlayerSurface(webView: player.webView)
                .frame(width: video.width, height: video.height)
                .clipShape(.rect(cornerRadius: 12))
                .offset(x: video.minX, y: video.minY)
                .allowsHitTesting(showsVideo && player.takesTaps)   // otherwise the tap lands on the picture below, which pauses
                .accessibilityHidden(!showsVideo)
                .zIndex(showsVideo ? 2 : -1)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { placement.bounds = $0 }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .snappy(duration: 0.32), value: app.showsNowPlaying)
        .onChange(of: app.showsNowPlaying) { _, open in
            panels.close()
            // Now Playing is drawn over the tabs, so a search field underneath would keep its keyboard up.
            if open { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        }
        .onChange(of: app.tab) { panels.close() }
        .task(id: app.showsNowPlaying) {
            pageIsOpen = false
            guard app.showsNowPlaying else { return }
            // Until the page has settled, a still picture stands where the video will be.
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 200 : 350))
            if !Task.isCancelled { pageIsOpen = true }
        }
        .task(id: "\(player.videoID ?? "") \(isResting)") {
            isCovered = true
            guard !isResting else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { isCovered = false }
        }
        .environment(placement)
        .environment(panels)
        .tint(.accent)   // here rather than on the scene, so a new colour shows at once
    }

    private func tab<Content: View>(_ id: AppModel.Tab, _ title: String, _ symbol: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        let path = Binding(get: { app.paths[id] ?? [] }, set: { app.paths[id] = $0 })
        return VStack(spacing: 0) {
            NavigationStack(path: path) {
                content().navigationDestination(for: AppModel.Route.self) { RouteView(route: $0) }
            }
            .overlay { PanelHost(isActive: app.tab == id && !app.showsNowPlaying) }
            .overlay(alignment: .bottom) { ToastView() }
            MiniPlayer()
        }
        .background(Color(uiColor: .systemBackground))   // the video waits behind the tabs, so nothing may be see-through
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
        case .artists: ArtistsView()
        case .artist(let name): GroupView(name: name, isArtist: true)
        case .genre(let name): GroupView(name: name, isArtist: false)
        case .forYou(let id): ForYouPage(id: id)
        case .taste: TastePage()
        case .sound: SoundPage()
        case .settings: SettingsView()
        case .importStart: ImportView()
        case .importJob(let id): ImportReview(jobID: id)
        case .importRow(let job, let row): ImportRowView(jobID: job, rowID: row)
        case .mixes: MixSettings()
        case .sections: SectionsList()
        case .section(let id): SectionEditor(id: id)
        case .addToPlan(let id): SongPicker(title: "Add to Set") { app, songs in app.addToPlan(songs, block: id) }
        case .addToPlaylist(let id): SongPicker(title: "Add Songs") { app, songs in app.library.add(songs, to: id) }
        case .addToQueue: SongPicker(title: "Add to Queue") { app, songs in app.addToQueue(songs) }
        case .song(let id): SongDetails(id: id)
        case .youtube(let words): YouTubePage(words: words)
        case .found(let list): FoundListPage(item: list)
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

/// The song that is on, on a card that floats above the tab bar.
struct MiniPlayer: View {
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player

    var body: some View {
        if let song = app.currentSong { card(song) }
    }

    private func card(_ song: Song) -> some View {
        HStack(spacing: 0) {
            Button { app.showsNowPlaying = true } label: {
                HStack(spacing: Space.m) {
                    SquareArt(song: song, size: 44)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(song.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        detail(song)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(PressStyle())
            .accessibilityLabel("\(song.title), \(song.artist)")
            .accessibilityValue(message(song) ?? "")
            .accessibilityHint("Opens Now Playing")
            HStack(spacing: 0) {
                PlayButton(size: .title2)
                IconButton(title: "Next song", symbol: "forward.fill") { app.skip() }
            }
            .font(.title3).buttonStyle(.plain)
        }
        .padding(.leading, Space.s).padding(.trailing, Space.xs).padding(.vertical, Space.s)
        .highPriorityGesture(DragGesture(minimumDistance: 24).onEnded { swiped($0.translation) })
        .background(.card)
        .overlay(alignment: .bottom) { ProgressLine() }
        .clipShape(.rect(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .padding(.horizontal, Space.s).padding(.top, Space.xs).padding(.bottom, Space.s)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    /// Up opens Now Playing. Left and right change the song.
    private func swiped(_ move: CGSize) {
        if abs(move.height) > abs(move.width) { if move.height < -30 { app.showsNowPlaying = true } }
        else if move.width < -50 { app.skip() }
        else if move.width > 50 { app.back() }
    }

    /// The artist, unless there is something the user should know.
    @ViewBuilder private func detail(_ song: Song) -> some View {
        if let message = message(song) {
            Text(message).font(.footnote).foregroundStyle(.accent).lineLimit(2)
        } else {
            HStack(spacing: Space.xs) {
                if app.currentSection != nil { Image(systemName: "dial.medium").foregroundStyle(.dj) }
                Text(song.artist).foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.footnote)
        }
    }

    private func message(_ song: Song) -> String? {
        if app.finding == song.id { return "Finding it on YouTube…" }
        if case .failed(let why) = player.status { return why }
        return player.needsTap ? "Open to start the video" : nil
    }
}

/// How far the song is. On its own, so the rest of the mini-player isn't redrawn as time passes.
private struct ProgressLine: View {
    @Environment(WebPlayer.self) private var player
    var body: some View {
        let done = player.duration > 0 ? min(1, max(0, player.position / player.duration)) : 0
        Rectangle().fill(Color.primary.opacity(0.12))
            .overlay { Rectangle().fill(Color.accent).scaleEffect(x: CGFloat(done), anchor: .leading) }
            .frame(height: 2)
            .accessibilityHidden(true)
    }
}
