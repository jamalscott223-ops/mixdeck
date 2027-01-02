import SwiftUI

// MARK: - Look

extension ShapeStyle where Self == Color {
    /// The main action colour, orange unless the user chose another. Dark enough for text on white, and bright on black.
    static var accent: Color { Theme.shared.accent }
    /// Blue deck: anything Auto DJ does.
    static var dj: Color { Color.deck(light: 0x086E88, dark: 0x45C6E3) }
    /// The fill behind cards and grey buttons.
    static var card: Color { Color(uiColor: .secondarySystemBackground) }
}

extension Color {
    static func deck(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { t in
            let v = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
}

/// One spacing scale for every screen.
enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    /// Side margin of scrolling screens.
    static let margin: CGFloat = 20
}

extension View {
    /// A 44-point touch target around an icon button.
    func controlTarget() -> some View { frame(minWidth: 44, minHeight: 44).contentShape(.rect) }
}

func clock(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.isFinite ? seconds : 0))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}
func spokenLength(_ seconds: Double) -> String {
    let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 60 ? [.hours, .minutes] : [.seconds]
    return Duration.seconds(max(0, seconds)).formatted(.units(allowed: units, width: .abbreviated))
}

// MARK: - Artwork

/// Thumbnails already shown this session, so scrolling back never flashes a placeholder.
@MainActor
private enum ImageStore {
    private static let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 200
        // A large cover takes almost 4 MB once decoded. Two hundred of those would make iOS close the app.
        c.totalCostLimit = 120 * 1024 * 1024
        return c
    }()

    static func cached(_ url: URL) -> UIImage? { cache.object(forKey: url as NSURL) }

    static func load(_ url: URL) async -> UIImage? {
        if let hit = cached(url) { return hit }
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, let raw = UIImage(data: data) else { return nil }
        let image = await raw.byPreparingForDisplay() ?? raw
        cache.setObject(image, forKey: url as NSURL, cost: Int(image.size.width * image.scale * image.size.height * image.scale) * 4)
        return image
    }
}

/// Stands in for a missing thumbnail. Each song keeps its own muted colour.
struct ArtworkPlaceholder: View {
    let seed: String
    var symbol = "music.note"
    var iconSize: CGFloat = 18

    private var hue: Double {
        var h = 7
        for c in seed.unicodeScalars { h = (h * 31 + Int(c.value)) % 360 }
        return Double(h) / 360
    }

    var body: some View {
        let top = Color(hue: hue, saturation: 0.30, brightness: 0.62), bottom = Color(hue: hue, saturation: 0.45, brightness: 0.36)
        LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay { Image(systemName: symbol).font(.system(size: iconSize, weight: .medium)).foregroundStyle(Color.white.opacity(0.75)) }
    }
}

/// A picture from the web that fills its frame and fades in once.
struct RemoteImage: View {
    let url: URL?
    var iconSize: CGFloat = 18
    /// Used when the first picture can't be loaded.
    var fallback: URL? = nil
    var symbol = "music.note"
    @State private var loadedURL: URL?
    @State private var loaded: UIImage?

    private var sources: [URL] { [url, fallback].compactMap { $0 } }

    private var image: UIImage? {
        let sources = self.sources
        if let loadedURL, sources.contains(loadedURL) { return loaded }
        for source in sources { if let hit = ImageStore.cached(source) { return hit } }
        return nil
    }

    var body: some View {
        let sources = self.sources
        ArtworkPlaceholder(seed: sources.first?.path() ?? "", symbol: symbol, iconSize: iconSize)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) } }
            .clipped()
            .task(id: sources) {
                for source in sources {
                    if let hit = ImageStore.cached(source) { loaded = hit; loadedURL = source; return }
                    let new = await ImageStore.load(source)
                    if Task.isCancelled { return }
                    if let new {
                        withAnimation(.easeOut(duration: 0.2)) { loaded = new; loadedURL = source }
                        return
                    }
                }
            }
    }
}

/// A square cover. YouTube thumbnails are cropped to their middle, like every music app does.
struct SquareArt: View {
    let url: URL?
    let size: CGFloat
    var fallback: URL? = nil
    var symbol = "music.note"

    /// Corners grow with the picture, so a big cover doesn't look sharp-edged.
    static func radius(for size: CGFloat) -> CGFloat { size > 100 ? 14 : 8 }

    init(url: URL?, size: CGFloat, fallback: URL? = nil, symbol: String = "music.note") {
        self.url = url
        self.size = size
        self.fallback = fallback
        self.symbol = symbol
    }

    /// The song's cover, sharper when it is shown large.
    init(song: Song, size: CGFloat) {
        self.init(url: size > 120 ? song.largeThumbnail : song.thumbnail, size: size, fallback: song.thumbnail)
    }

    var body: some View {
        RemoteImage(url: url, iconSize: max(12, size * 0.3), fallback: fallback, symbol: symbol)
            .frame(width: size, height: size)
            .artworkEdge(radius: Self.radius(for: size))
            .accessibilityHidden(true)
    }
}

/// A YouTube thumbnail, shown whole at its own 16:9 shape.
struct Artwork: View {
    let url: URL?
    let width: CGFloat
    var body: some View {
        RemoteImage(url: url, iconSize: max(12, width * 0.16))
            .frame(width: width, height: width * 9 / 16)
            .artworkEdge(radius: width > 100 ? 12 : 7)
            .accessibilityHidden(true)
    }
}

/// A square playlist cover made of up to four songs.
struct Cover: View {
    let songs: [Song]
    /// The file of a picture the user chose instead.
    var picture: String? = nil
    let width: CGFloat
    var body: some View {
        Group {
            if let image = picture.flatMap({ CoverStore.image($0) }) {
                Image(uiImage: image).resizable().scaledToFill().frame(width: width, height: width)
            } else if songs.count >= 4 {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow { tile(songs[0], width / 2); tile(songs[1], width / 2) }
                    GridRow { tile(songs[2], width / 2); tile(songs[3], width / 2) }
                }
            } else if let first = songs.first {
                tile(first, width)
            } else {
                ArtworkPlaceholder(seed: "", symbol: "music.note.list", iconSize: max(14, width * 0.26)).frame(width: width, height: width)
            }
        }
        .artworkEdge(radius: SquareArt.radius(for: width))
        .accessibilityHidden(true)
    }
    private func tile(_ s: Song, _ w: CGFloat) -> some View {
        RemoteImage(url: w >= 120 ? s.largeThumbnail : s.thumbnail, iconSize: max(10, w * 0.26), fallback: s.thumbnail)
            .frame(width: w, height: w)
    }
}

extension View {
    /// Rounded corners with a hairline, so dark thumbnails keep an edge in dark mode.
    func artworkEdge(radius: CGFloat) -> some View {
        clipShape(.rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5) }
    }
}

// MARK: - Buttons

/// An icon whose whole 44-point square responds to a tap, not just the drawing.
struct IconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol).controlTarget() }.accessibilityLabel(title)
    }
}

/// An icon over its name, so four of them fit in the bar below a selection.
struct BarLabel: View {
    let title: String
    let symbol: String
    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: symbol).frame(minHeight: 24).accessibilityHidden(true)
            Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(.rect)
    }
}

/// True while an item is set, for alerts about that item.
func isPresent<T>(_ item: Binding<T?>) -> Binding<Bool> {
    Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
}

/// A quiet press effect for cards and large controls.
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

struct PlayButton: View {
    let size: Font
    /// Draws the button as a solid disc, for Now Playing.
    var filled = false
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @State private var taps = 0

    private var isFinding: Bool { app.finding != nil && app.finding == app.queue.current?.songID }
    private var isLoading: Bool { isFinding || player.status == .loading && !player.needsTap }

    var body: some View {
        Button { taps += 1; app.togglePlay() } label: {
            if filled {
                Circle().fill(Color.primary).frame(width: 68, height: 68)
                    .overlay { glyph.foregroundStyle(Color(uiColor: .systemBackground)) }
                    .contentShape(.circle)
            } else {
                glyph.controlTarget()
            }
        }
        .accessibilityLabel(player.isPlaying || isFinding ? "Pause" : "Play")   // pausing also stops the search for a video
        .accessibilityValue(isLoading ? "Loading" : "")
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
    }

    @ViewBuilder private var glyph: some View {
        if isLoading {
            ProgressView().tint(filled ? Color(uiColor: .systemBackground) : Color.primary)
        } else {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace)).font(size)
        }
    }
}

/// Large primary button. Black text on the bright dark-mode colour, white on the deep light-mode one.
struct BigButtonStyle: ButtonStyle {
    var color: Color = .accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).multilineTextAlignment(.center)
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .padding(.vertical, 14).padding(.horizontal, Space.margin).frame(maxWidth: .infinity)
            .background(color, in: .rect(cornerRadius: 14))
            .contentShape(.rect)
            .opacity(enabled ? configuration.isPressed ? 0.75 : 1 : 0.4)
    }
}

/// The large button beside or below the main one.
struct QuietButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).multilineTextAlignment(.center)
            .foregroundStyle(.accent)
            .padding(.vertical, 14).padding(.horizontal, Space.margin).frame(maxWidth: .infinity)
            .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 14))
            .contentShape(.rect)
            .opacity(enabled ? configuration.isPressed ? 0.75 : 1 : 0.4)
    }
}

/// Shuffle, on or off. The dot shows that it is on without relying on the colour.
struct ShuffleButton: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        let isOn = app.isShuffled
        Button { app.toggleShuffle() } label: {
            Image(systemName: "shuffle")
                .foregroundStyle(isOn ? AnyShapeStyle(Color.green) : AnyShapeStyle(.secondary))
                .controlTarget()
                .overlay(alignment: .bottom) {
                    if isOn { Circle().fill(Color.green).frame(width: 5, height: 5).padding(.bottom, 3) }
                }
        }
        .buttonStyle(.plain)
        .disabled(!isOn && app.queue.upNext.count < 2)
        .accessibilityLabel("Shuffle").accessibilityValue(isOn ? "On" : "Off")
        .sensoryFeedback(.selection, trigger: isOn)
    }
}

/// The two buttons at the top of any list of songs.
struct PlayShuffle: View {
    let ids: [String]
    @Environment(AppModel.self) private var app
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.m) { play; shuffle }
            VStack(spacing: Space.m) { play; shuffle }
        }
        .disabled(ids.isEmpty)
    }
    private var play: some View {
        Button { app.play(ids) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(BigButtonStyle())
    }
    private var shuffle: some View {
        Button { app.play(ids, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }.buttonStyle(QuietButtonStyle())
    }
}

// MARK: - Songs

struct SongRow: View {
    let song: Song
    var note: String?
    var playlist: UUID?
    /// This row's place in the queue, which shows a button that takes it out.
    var queued: UUID?
    let play: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(Panels.self) private var panels
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isCurrent: Bool { app.queue.current?.songID == song.id }
    private var isFinding: Bool { app.finding == song.id }
    /// Large text needs the whole width for the title.
    private var length: String? {
        guard queued == nil, !typeSize.isAccessibilitySize, !song.unplayable, let seconds = song.duration, seconds > 0 else { return nil }
        return clock(seconds)
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: play) {
                HStack(spacing: Space.m) {
                    SquareArt(song: song, size: 52).overlay { if isFinding { FindingBadge() } else if isCurrent { PlayingBadge() } }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).font(.body.weight(isCurrent ? .semibold : .regular))
                            .foregroundStyle(isCurrent ? AnyShapeStyle(.accent) : AnyShapeStyle(.primary))
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                        if !detail.isEmpty {
                            Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if let length { Text(length).font(.footnote).monospacedDigit().foregroundStyle(.secondary) }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spoken)
            Button { panels.show(.song(song, playlist: playlist)) } label: { Image(systemName: "ellipsis").foregroundStyle(.secondary).controlTarget() }
                .buttonStyle(.borderless)
                .accessibilityLabel("More for \(song.title)")
            if let queued { removeButton(queued) }
        }
        .opacity(song.unplayable ? 0.55 : 1)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 8))
        .swipeActions(edge: .leading) {
            Button("Queue", systemImage: "text.append") { SongActions(song: song, app: app).addToQueue() }.tint(.accent)
            Button("Play Next", systemImage: "text.insert") { SongActions(song: song, app: app).playNext() }.tint(.gray)
        }
    }

    private func removeButton(_ id: UUID) -> some View {
        Button { withAnimation { app.changeQueue("Removed from the queue") { $0.remove([id]) } } } label: {
            Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).controlTarget()
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Remove \(song.title) from the queue")
    }

    private var detail: String {
        if song.unplayable { return "\(song.isOnSoundCloud ? "SoundCloud" : "YouTube") won’t play it here" }
        return [song.artist, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var spoken: String {
        let state = isFinding ? "finding it on YouTube" : isCurrent ? "now playing" : nil
        return [song.title, detail, length, state].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// Over the cover while the song's video is being looked up.
private struct FindingBadge: View {
    var body: some View {
        ProgressView().controlSize(.small).tint(Color.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.5), in: .rect(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

/// Moving bars over the cover of the song that is on.
private struct PlayingBadge: View {
    @Environment(WebPlayer.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Image(systemName: "waveform")
            .font(.headline).foregroundStyle(Color.white)
            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying && !reduceMotion && !PowerSaver.shared.isOn)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.opacity(0.5), in: .rect(cornerRadius: 8))
            .accessibilityHidden(true)
    }
}

/// What the user can do with one song, shared by the menu and the panel.
@MainActor
struct SongActions {
    let song: Song
    let app: AppModel

    /// Search results are not stored until the user does something with them.
    private func keep() { if app.library.song(song.id) == nil { app.library.data.songs[song.id] = song } }

    func playNext() { keep(); app.playNext([song.id]) }
    func addToQueue() { keep(); app.addToQueue([song.id]) }
    func startRadio() { app.startRadio(from: song) }
    func toggleLike() { keep(); app.library.toggleLike(song.id) }
    func openArtist() { app.openArtist(of: song) }
    func showDetails() { keep(); app.open(.song(song.id)) }
    func add(to playlist: Playlist) {
        keep()
        app.library.save([song.id])
        app.library.add([song.id], to: playlist.id)
        app.say(playlist.songIDs.contains(song.id) ? "Already in \(playlist.name)" : "Added to \(playlist.name)")
    }
    func addToNewPlaylist() {
        keep()
        app.library.save([song.id])
        app.open(.playlist(app.library.createPlaylist("New Playlist", songs: [song.id])))
    }
    func remove(from playlist: UUID) {
        let library = app.library, id = song.id
        guard let before = library.playlist(playlist)?.songIDs else { return }
        library.editPlaylist(playlist) { list in list.songIDs.removeAll { $0 == id } }
        app.say("Removed from playlist") { library.editPlaylist(playlist) { $0.songIDs = before } }
    }
    func save() { keep(); app.library.save([song.id]); app.say("Added to Library") }
    func unsave() { app.library.unsave([song.id]); app.say("Removed from Library") }
    func copyLink() { UIPasteboard.general.url = song.watchURL; app.say("Link copied") }

    func share() { openShareSheet(song.watchURL, in: app) }
    func snooze() { app.snooze(song) }
    func block() { keep(); app.block(artistOf: song) }
}

/// The same actions as a system menu.
struct SongMenu: View {
    let song: Song
    var playlist: UUID?
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        let actions = SongActions(song: song, app: app)
        Section {
            Button("Play Next", systemImage: "text.insert") { actions.playNext() }
            Button("Add to Queue", systemImage: "text.append") { actions.addToQueue() }
            Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { actions.startRadio() }
            Menu("Add to Playlist", systemImage: "music.note.list") {
                Button("New Playlist", systemImage: "plus") { actions.addToNewPlaylist() }
                ForEach(library.data.playlists) { p in Button(p.name) { actions.add(to: p) } }
            }
        }
        Section {
            Button(song.liked ? "Unlike" : "Like", systemImage: song.liked ? "heart.slash" : "heart") { actions.toggleLike() }
            Button("Song Details", systemImage: "info.circle") { actions.showDetails() }
            Button("Share", systemImage: "square.and.arrow.up") { actions.share() }
        }
        Section {
            if let playlist {
                Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) { actions.remove(from: playlist) }
            }
            if library.isSaved(song.id) {
                Button("Remove from Library", systemImage: "trash", role: .destructive) { actions.unsave() }
            } else {
                Button("Add to Library", systemImage: "plus") { actions.save() }
            }
        }
    }
}

// MARK: - Panels

/// Options shown inside the page. A panel covers the area above the mini-player. In Now Playing it stays below the video
/// while that is showing, because the video is drawn on top of the page.
@MainActor @Observable
final class Panels {
    enum Kind: Equatable { case song(Song, playlist: UUID?), mix(from: Song, to: Song), sleep, speed }
    private(set) var current: Kind?

    func show(_ kind: Kind) {
        // With the keyboard up there would be no room for the panel.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        current = kind
    }
    func close() { if current != nil { current = nil } }
}

/// Draws the open panel at the bottom of the area it is laid over.
struct PanelHost: View {
    let isActive: Bool
    @Environment(Panels.self) private var panels
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var slide: AnyTransition { reduceMotion ? AnyTransition.opacity : AnyTransition.move(edge: .bottom).combined(with: .opacity) }

    var body: some View {
        let open = isActive ? panels.current : nil
        ZStack(alignment: .bottom) {
            if let open {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .onTapGesture { panels.close() }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                card(open).transition(slide)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(open != nil)
        .animation(.snappy(duration: 0.28), value: open)
    }

    private func card(_ kind: Panels.Kind) -> some View {
        Group {
            switch kind {
            case .song(let song, let playlist): SongPanel(song: song, playlist: playlist)
            case .mix(let from, let to): MixPanel(from: from, to: to)
            case .sleep: SleepPanel()
            case .speed: SpeedPanel()
            }
        }
        .frame(maxWidth: .infinity)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(.rect(cornerRadius: 24))
        .shadow(color: .black.opacity(0.2), radius: 16, y: 4)
        .padding(.horizontal, Space.s).padding(.top, Space.s).padding(.bottom, Space.s)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { panels.close() }
        .onAppear { UIAccessibility.post(notification: .screenChanged, argument: nil) }
    }
}

private struct PanelRow: View {
    let title: String
    let symbol: String
    var role: ButtonRole?
    var isOn = false
    let action: () -> Void
    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: Space.l) {
                Image(systemName: symbol).frame(minWidth: 28).accessibilityHidden(true)
                Text(title).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if isOn { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.accent).accessibilityHidden(true) }
            }
            .foregroundStyle(role == .destructive ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary))
            .padding(.horizontal, Space.margin).padding(.vertical, Space.s).frame(minHeight: 48)
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Everything that can be done with one song.
private struct SongPanel: View {
    let song: Song
    let playlist: UUID?
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(Panels.self) private var panels
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var choosing = false

    private var live: Song { library.song(song.id) ?? song }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
        }
    }

    private var header: some View {
        HStack(spacing: Space.m) {
            SquareArt(song: live, size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(live.title).font(.headline).lineLimit(2)
                Text(live.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            IconButton(title: "Close Options", symbol: "xmark") { panels.close() }.foregroundStyle(.secondary)
        }
        .padding(.leading, Space.margin).padding(.trailing, Space.s).padding(.vertical, Space.m)
    }

    @ViewBuilder private var rows: some View {
        VStack(spacing: 0) { if choosing { playlists } else { actions } }.padding(.vertical, Space.xs)
    }

    /// Closes the panel first, so whatever the action opens isn't behind it.
    private func run(_ action: @escaping (SongActions) -> Void) -> () -> Void {
        return { panels.close(); action(SongActions(song: live, app: app)) }
    }

    @ViewBuilder private var actions: some View {
        let isLiked = live.liked
        if typeSize.isAccessibilitySize {
            PanelRow(title: "Play Next", symbol: "text.insert", action: run { $0.playNext() })
            PanelRow(title: "Add to Queue", symbol: "text.append", action: run { $0.addToQueue() })
            PanelRow(title: isLiked ? "Unlike" : "Like", symbol: isLiked ? "heart.fill" : "heart", action: run { $0.toggleLike() })
            PanelRow(title: "Share", symbol: "square.and.arrow.up", action: run { $0.share() })
        } else {
            HStack(spacing: Space.s) {
                tile("Play Next", "text.insert", run { $0.playNext() })
                tile("Queue", "text.append", run { $0.addToQueue() }).accessibilityLabel("Add to Queue")
                tile(isLiked ? "Unlike" : "Like", isLiked ? "heart.fill" : "heart", run { $0.toggleLike() })
                tile("Share", "square.and.arrow.up", run { $0.share() })
            }
            .padding(.horizontal, Space.l).padding(.vertical, Space.s)
        }
        PanelRow(title: "Add to Playlist", symbol: "music.note.list") { choosing = true }
        PanelRow(title: "Start Radio", symbol: "dot.radiowaves.left.and.right", action: run { $0.startRadio() })
        if !live.artist.isEmpty { PanelRow(title: "Go to Artist", symbol: "music.mic", action: run { $0.openArtist() }) }
        PanelRow(title: "Song Details", symbol: "info.circle", action: run { $0.showDetails() })
        PanelRow(title: "Copy Link", symbol: "link", action: run { $0.copyLink() })
        PanelRow(title: "Snooze for 30 Days", symbol: "moon.zzz", action: run { $0.snooze() })
        if !live.artist.isEmpty, !library.data.isBlocked(artist: live.artist) {
            PanelRow(title: "Never Pick \(MusicBrainz.mainArtist(live.artist))", symbol: "nosign", action: run { $0.block() })
        }
        if let playlist {
            PanelRow(title: "Remove from Playlist", symbol: "minus.circle", role: .destructive, action: run { $0.remove(from: playlist) })
        }
        if library.isSaved(song.id) {
            PanelRow(title: "Remove from Library", symbol: "trash", role: .destructive, action: run { $0.unsave() })
        } else {
            PanelRow(title: "Add to Library", symbol: "plus", action: run { $0.save() })
        }
    }

    @ViewBuilder private var playlists: some View {
        PanelRow(title: "Back", symbol: "chevron.left") { choosing = false }
        PanelRow(title: "New Playlist", symbol: "plus", action: run { $0.addToNewPlaylist() })
        ForEach(library.data.playlists) { p in
            PanelRow(title: p.name, symbol: "music.note.list", isOn: p.songIDs.contains(song.id), action: run { $0.add(to: p) })
        }
    }

    private func tile(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title3).frame(height: 24)
                Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).padding(.vertical, Space.m)
            .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 12))
        }
        .buttonStyle(PressStyle())
    }
}

/// How fast the song plays.
private struct SpeedPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    @Environment(Panels.self) private var panels
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Speed and Sound").font(.headline)
                Spacer(minLength: 0)
                IconButton(title: "Close Options", symbol: "xmark") { panels.close() }.foregroundStyle(.secondary)
            }
            .padding(.leading, Space.margin).padding(.trailing, Space.s).padding(.vertical, Space.m)
            Divider()
            VStack(spacing: 0) {
                ForEach(WebPlayer.rates, id: \.self) { rate in
                    PanelRow(title: rate == 1 ? "Normal" : "\(rate.formatted())×", symbol: "gauge.with.dots.needle.50percent", isOn: player.rate == rate) {
                        player.setRate(rate)
                        panels.close()
                    }
                }
                Divider()
                PanelRow(title: "Equalizer and Crossfade", symbol: "slider.vertical.3") { panels.close(); app.open(.sound) }
            }
            .padding(.vertical, Space.xs)
        }
    }
}

private struct SleepPanel: View {
    @Environment(AppModel.self) private var app
    @Environment(Panels.self) private var panels
    @AppStorage("sleepMinutes") private var minutes = 90

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sleep Timer").font(.headline)
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                IconButton(title: "Close Options", symbol: "xmark") { panels.close() }.foregroundStyle(.secondary)
            }
            .padding(.leading, Space.margin).padding(.trailing, Space.s).padding(.vertical, Space.m)
            Divider()
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
        }
    }

    private var status: String {
        switch app.sleep {
        case .at(let date): "Music stops at \(date.formatted(date: .omitted, time: .shortened))"
        case .endOfSong: "Music stops after this song"
        case nil: "Choose when the music stops"
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach([15, 30, 45, 60], id: \.self) { m in
                PanelRow(title: "In \(m) minutes", symbol: "clock") { choose(.at(Date().addingTimeInterval(Double(m) * 60))) }
            }
            HStack(spacing: 0) {
                PanelRow(title: "In \(minutes) minutes", symbol: "slider.horizontal.3") { choose(.at(Date().addingTimeInterval(Double(minutes) * 60))) }
                Stepper("Your own time", value: $minutes, in: 5...720, step: 5).labelsHidden().padding(.trailing, Space.margin)
            }
            PanelRow(title: "At the end of this song", symbol: "music.note", isOn: app.sleep == .endOfSong) { choose(.endOfSong) }
            if app.sleep != nil { PanelRow(title: "Turn Off", symbol: "moon.zzz", role: .destructive) { choose(nil) } }
        }
        .padding(.vertical, Space.xs)
    }

    private func choose(_ timer: SleepTimer?) { app.setSleep(timer); panels.close() }
}

// MARK: - Messages

struct ToastView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if let text = app.toast {
                HStack(spacing: Space.m) {
                    Text(text).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                        .accessibilityHidden(true)   // announced when it appears
                    if app.undo != nil {
                        Button("Undo") { withAnimation { app.undoLast() } }.font(.subheadline.weight(.bold)).foregroundStyle(.accent).frame(minHeight: 32)
                    }
                }
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .background(.thickMaterial, in: .rect(cornerRadius: 20))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                    .padding(.horizontal, Space.xl).padding(.bottom, Space.m)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: app.toast)
        .allowsHitTesting(app.undo != nil)
    }
}

/// A short message inside a page, with room for buttons that help.
struct Notice<Actions: View>: View {
    let text: String
    let symbol: String
    @ViewBuilder let actions: Actions
    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                Image(systemName: symbol).foregroundStyle(.accent).accessibilityHidden(true)
                Text(text).font(.subheadline)
                Spacer(minLength: 0)
            }
            actions
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.card, in: .rect(cornerRadius: 14))
    }
}

extension Notice where Actions == EmptyView {
    init(text: String, symbol: String) { self.init(text: text, symbol: symbol) { EmptyView() } }
}

/// Says what went wrong and offers the step that fixes it.
struct ProblemView: View {
    let error: AppError
    var retry: (() -> Void)?
    @Environment(AppModel.self) private var app
    var body: some View {
        ContentUnavailableView {
            Label(error.title, systemImage: symbol)
        } description: {
            Text(error.errorDescription ?? "")
        } actions: {
            if case .needsSignIn = error { Button("Open Settings") { app.open(.settings) }.buttonStyle(.bordered) }
            else if let retry { Button("Try Again", action: retry).buttonStyle(.bordered) }
        }
    }
    private var symbol: String {
        switch error {
        case .offline: "wifi.slash"
        case .privatePlaylist, .needsSignIn: "lock"
        case .unsupported, .invalidLink: "link"
        case .emptyPlaylist, .notFound: "music.note.list"
        case .message: "exclamationmark.triangle"
        }
    }
}

struct EnergyMeter: View {
    let level: Int
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...5, id: \.self) { i in
                Capsule().fill(i <= level ? AnyShapeStyle(.dj) : AnyShapeStyle(.quaternary)).frame(width: 3, height: 4 + CGFloat(i) * 2.4)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Energy \(level) of 5")
    }
}
