import SwiftUI

extension ShapeStyle where Self == Color {
    /// Orange deck: the main action colour, dark enough for text on white.
    static var accent: Color { Color.deck(light: 0xB34700, dark: 0xFF8A33) }
    /// Blue deck: anything Auto DJ does.
    static var dj: Color { Color.deck(light: 0x086E88, dark: 0x45C6E3) }
}

extension Color {
    static func deck(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { t in
            let v = t.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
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
    Duration.seconds(max(0, seconds)).formatted(.units(allowed: seconds >= 60 ? [.hours, .minutes] : [.seconds], width: .abbreviated))
}

/// A YouTube thumbnail, shown whole at its own 16:9 shape.
struct Artwork: View {
    let url: URL?
    let width: CGFloat
    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image { image.resizable().scaledToFit() }
            else { Rectangle().fill(.quaternary).overlay { Image(systemName: "music.note").foregroundStyle(.secondary) } }
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(.rect(cornerRadius: width > 100 ? 10 : 6))
        .accessibilityHidden(true)
    }
}

/// Up to four thumbnails in a grid that keeps their shape.
struct Cover: View {
    let songs: [Song]
    let width: CGFloat
    var body: some View {
        Group {
            if songs.count >= 4 {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(0..<2, id: \.self) { row in
                        GridRow { ForEach(0..<2, id: \.self) { col in tile(songs[row * 2 + col], width / 2) } }
                    }
                }
            } else if let first = songs.first { tile(first, width) }
            else { Rectangle().fill(.quaternary).frame(width: width, height: width * 9 / 16).overlay { Image(systemName: "music.note.list").font(.title2).foregroundStyle(.secondary) } }
        }
        .clipShape(.rect(cornerRadius: width > 100 ? 12 : 6))
        .accessibilityHidden(true)
    }
    private func tile(_ s: Song, _ w: CGFloat) -> some View {
        AsyncImage(url: s.thumbnail) { $0.resizable().scaledToFit() } placeholder: { Rectangle().fill(.quaternary) }.frame(width: w, height: w * 9 / 16)
    }
}

/// An icon whose whole 44-point square responds to a tap, not just the drawing.
struct IconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol).controlTarget() }.accessibilityLabel(title)
    }
}

/// True while an item is set, for alerts about that item.
func isPresent<T>(_ item: Binding<T?>) -> Binding<Bool> {
    Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
}

struct PlayButton: View {
    let size: Font
    @Environment(AppModel.self) private var app
    @Environment(WebPlayer.self) private var player
    var body: some View {
        Button { app.togglePlay() } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
                .font(size)
                .controlTarget()
        }
        .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
    }
}

struct SongRow: View {
    let song: Song
    var note: String?
    var playlist: UUID?
    let play: () -> Void
    @Environment(AppModel.self) private var app

    private var isCurrent: Bool { app.currentSong?.id == song.id }

    var body: some View {
        HStack(spacing: 12) {
            Button(action: play) {
                HStack(spacing: 12) {
                    Artwork(url: song.thumbnail, width: 72)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).font(.body).foregroundStyle(isCurrent ? AnyShapeStyle(.accent) : AnyShapeStyle(.primary)).lineLimit(2)
                        Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(song.title), \(song.artist)\(isCurrent ? ", now playing" : "")\(song.unplayable ? ", can’t play here" : "")")
            .accessibilityAddTraits(.isButton)
            Menu { SongMenu(song: song, playlist: playlist) } label: { Image(systemName: "ellipsis").foregroundStyle(.secondary).controlTarget() }
                .accessibilityLabel("More for \(song.title)")
        }
        .opacity(song.unplayable ? 0.55 : 1)
        .contextMenu { SongMenu(song: song, playlist: playlist) }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 8))
        .swipeActions(edge: .leading) { 
            Button("Queue", systemImage: "text.append") {
                // A search result is not stored yet, and the queue can only play songs it can look up.
                if app.library.song(song.id) == nil { app.library.data.songs[song.id] = song }
                app.addToQueue([song.id])
            }
            .tint(.accent)
        }
    }

    private var detail: String {
        if song.unplayable { return "Can’t play outside YouTube" }
        return [song.artist, note ?? song.duration.map(clock)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct SongMenu: View {
    let song: Song
    var playlist: UUID?
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        Button("Play Next", systemImage: "text.insert") { keep(); app.playNext([song.id]) }
        Button("Add to Queue", systemImage: "text.append") { keep(); app.addToQueue([song.id]) }
        Button("Start Radio", systemImage: "dot.radiowaves.left.and.right") { app.startRadio(from: song) }
        Menu("Add to Playlist", systemImage: "music.note.list") {
            Button("New Playlist", systemImage: "plus") {
                keep(); library.save([song.id])
                app.open(.playlist(library.createPlaylist("New Playlist", songs: [song.id])))
            }
            ForEach(library.data.playlists) { p in
                Button(p.name) { keep(); library.save([song.id]); library.add([song.id], to: p.id); app.say("Added to \(p.name)") }
            }
        }
        Divider()
        Button(song.liked ? "Unlike" : "Like", systemImage: song.liked ? "heart.slash" : "heart") { keep(); library.toggleLike(song.id) }
        Button("Song Details", systemImage: "info.circle") { keep(); app.open(.song(song.id)) }
        ShareLink(item: song.watchURL)
        Divider()
        if let playlist {
            Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) { library.editPlaylist(playlist) { $0.songIDs.removeAll { $0 == song.id } } }
        }
        if library.isSaved(song.id) {
            Button("Remove from Library", systemImage: "trash", role: .destructive) { library.unsave([song.id]); app.say("Removed from Library") }
        } else {
            Button("Add to Library", systemImage: "plus") { keep(); library.save([song.id]); app.say("Added to Library") }
        }
    }
    /// Search results are not stored until the user does something with them.
    private func keep() { if library.song(song.id) == nil { library.data.songs[song.id] = song } }
}

struct ToastView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Group {
            if let text = app.toast {
                Text(text).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, 11)
                    .background(.thickMaterial, in: .rect(cornerRadius: 20))
                    .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                    .padding(.horizontal, 24).padding(.bottom, 12)
                    .transition(.opacity)
                    .accessibilityHidden(true)   // announced when it appears
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: app.toast)
        .allowsHitTesting(false)
    }
}

/// Large primary button. Black text on the bright dark-mode orange, white on the deep light-mode one.
struct BigButtonStyle: ButtonStyle {
    var color: Color = .accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).multilineTextAlignment(.center)
            .foregroundStyle(scheme == .dark ? .black : .white)
            .padding(.vertical, 14).padding(.horizontal, 20).frame(maxWidth: .infinity)
            .background(color, in: .rect(cornerRadius: 14))
            .opacity(enabled ? configuration.isPressed ? 0.75 : 1 : 0.4)
    }
}

/// The two buttons at the top of any list of songs.
struct PlayShuffle: View {
    let ids: [String]
    @Environment(AppModel.self) private var app
    var body: some View {
        HStack(spacing: 12) {
            Button { app.play(ids) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(BigButtonStyle())
            Button { app.play(ids, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle").font(.headline).padding(.vertical, 14).frame(maxWidth: .infinity).background(.quaternary, in: .rect(cornerRadius: 14)) }
                .buttonStyle(.plain)
        }
        .disabled(ids.isEmpty)
    }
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
            switch error {
            case .needsYouTubeKey, .badYouTubeKey, .needsSpotifySetup, .spotifyConfig:
                Button("Open Settings") { app.open(.settings) }.buttonStyle(.borderedProminent)
            default:
                if let retry { Button("Try Again", action: retry).buttonStyle(.bordered) }
            }
        }
    }
    private var symbol: String {
        switch error {
        case .offline: "wifi.slash"
        case .privatePlaylist, .needsSpotifySignIn, .editorialPlaylist: "lock"
        case .needsYouTubeKey, .badYouTubeKey, .needsSpotifySetup, .spotifyConfig: "key"
        case .searchLimit: "hourglass"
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
