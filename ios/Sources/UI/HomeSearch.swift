import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    private var person: HomePerson {
        HomePerson(hasMusic: !library.data.library.isEmpty || !library.data.playlists.isEmpty,
                   hasPicks: !library.liked.isEmpty || library.data.playlists.contains { !$0.songIDs.isEmpty },
                   hasHistory: !library.data.history.isEmpty,
                   hasMixes: !mixes.isEmpty,
                   hasReleases: !app.discovery.releases.isEmpty,
                   plays: library.data.plays.count)
    }
    private var mixes: [ForYouMix] { [app.discovery.fresh].compactMap { $0 } + app.discovery.mixes }

    var body: some View {
        let blocks = person.blocks
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                notices
                ForEach(blocks, id: \.self) { view(of: $0) }
            }
            .padding(.top, Space.s).padding(.bottom, Space.xxl)
        }
        .navigationTitle(HomePerson.greeting(hour: Calendar.current.component(.hour, from: Date())))
        .toolbar {
            // Someone new has the large import card instead.
            if !blocks.contains(.welcome) {
                ToolbarItem(placement: .topBarTrailing) { Button("Import Playlist", systemImage: "square.and.arrow.down") { app.openImport() } }
            }
            ToolbarItem(placement: .topBarTrailing) { Button("Settings", systemImage: "gearshape") { app.open(.settings) } }
        }
        .task { await app.loadCharts() }
        .task(id: library.data.library.count) { app.discovery.load(app) }
    }

    @ViewBuilder private func view(of block: HomePerson.Block) -> some View {
        switch block {
        case .welcome: welcome
        case .quickPicks: quickPicks.padding(.horizontal, Space.margin)
        case .recent: shelf("Recently Played", library.data.history, all: .history)
        case .madeForYou: madeForYou
        case .releases: found("New from Your Artists", app.discovery.releases)
        case .topSongs: topSongs
        case .popularPlaylists: found("Popular Playlists", app.charts.playlists)
        case .topAlbums: found("Top Albums", app.charts.albums)
        case .vibe: VibeBox().padding(.horizontal, Space.margin)
        }
    }

    private var madeForYou: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ShelfTitle(title: "Made for You")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Space.l) { ForEach(mixes) { mix in MixCard(mix: mix) } }
                    .padding(.horizontal, Space.margin)
            }
        }
    }

    /// Liked and the playlists this person is most likely to want, one tap away in two columns.
    private var quickPicks: some View {
        let hasLiked = !library.liked.isEmpty
        let lists = HomePerson.picks(from: library.data.playlists, songs: library.data.songs, limit: hasLiked ? 5 : 6)
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: Space.s)], spacing: Space.s) {
            if hasLiked {
                QuickPick(title: "Liked", open: { app.open(.liked) }) {
                    Image(systemName: "heart.fill").font(.title3).foregroundStyle(Color.white)
                        .frame(width: 56, height: 56)
                        .background(LinearGradient(colors: [.dj, .accent], startPoint: .topLeading, endPoint: .bottomTrailing))
                }
            }
            ForEach(lists) { p in
                QuickPick(title: p.name, open: { app.open(.playlist(p.id)) }) { Cover(songs: library.songs(Array(p.songIDs.prefix(4))), picture: p.cover, width: 56) }
            }
        }
    }

    // MARK: Charts

    @ViewBuilder private var topSongs: some View {
        let tracks = app.charts.songs
        if !tracks.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                ShelfTitle(title: "Top Songs")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(64), spacing: 0), count: 4), spacing: Space.l) {
                        ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                            ChartRow(place: i + 1, track: t) { app.play(library.songs(from: tracks).map(\.id), startingAt: i) }
                        }
                    }
                    .padding(.horizontal, Space.margin)
                }
            }
        }
    }

    @ViewBuilder private func found(_ title: String, _ lists: [FoundList]) -> some View {
        if !lists.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                ShelfTitle(title: title)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Space.l) { ForEach(lists) { item in FoundCard(item: item) } }
                        .padding(.horizontal, Space.margin)
                }
            }
        }
    }

    @ViewBuilder private var notices: some View {
        if library.loadProblem || library.loadDamage || library.saveProblem {
            VStack(spacing: Space.m) {
                if library.loadProblem { Notice(text: "Your saved library couldn’t be read, so Mixdeck started fresh. The old file was kept on this iPhone.", symbol: "exclamationmark.triangle.fill") }
                if library.loadDamage { Notice(text: "Some saved items couldn’t be read and were left out. A copy of the old file was kept on this iPhone.", symbol: "exclamationmark.triangle.fill") }
                if library.saveProblem { Notice(text: "Changes aren’t being saved. Your iPhone may be out of space.", symbol: "externaldrive.badge.exclamationmark") }
            }
            .padding(.horizontal, Space.margin)
        }
    }

    private var welcome: some View {
        VStack(spacing: Space.m) {
            ImportCard()
            Tile(title: "Find a Song", detail: "Search YouTube, or paste a video link", symbol: "magnifyingglass", color: .dj) { app.tab = .search }
        }
        .padding(.horizontal, Space.margin)
    }

    /// Reads only the songs it shows, however large the library is.
    @ViewBuilder private func shelf(_ title: String, _ ids: [String], all: AppModel.Route) -> some View {
        let songs = library.songs(Array(ids.prefix(12)))
        if !songs.isEmpty {
            VStack(alignment: .leading, spacing: Space.xs) {
                ShelfTitle(title: title) { app.open(all) }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Space.l) {
                        ForEach(songs) { song in SongCard(song: song) { play(song, from: ids) } }
                    }
                    .padding(.horizontal, Space.margin)
                }
            }
        }
    }

    private func play(_ song: Song, from ids: [String]) {
        let known = ids.filter { library.song($0) != nil }
        app.play(known, startingAt: known.firstIndex(of: song.id) ?? 0)
    }
}

private struct Tile: View {
    let title: String
    let detail: String
    let symbol: String
    let color: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Space.m) {
                Image(systemName: symbol)
                    .font(.title2.weight(.medium)).foregroundStyle(color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(Space.l)
            .background(color.opacity(0.12), in: .rect(cornerRadius: 18))
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

private struct ShelfTitle: View {
    let title: String
    var all: (() -> Void)?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.s)
            if let all { Button(action: all) { Text("See All").controlTarget() }.font(.subheadline).accessibilityLabel("See all, \(title)") }
        }
        .frame(minHeight: 44)
        .padding(.horizontal, Space.margin)
    }
}

/// Artwork with two lines under it. Grows a little with the text size.
private struct Card<Art: View>: View {
    let title: String
    let detail: String
    /// Space kept free beside the text for a button.
    var trailing: CGFloat = 0
    let width: CGFloat
    @ViewBuilder let art: Art
    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            art
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            .padding(.trailing, trailing)
        }
        .frame(width: width, alignment: .leading)
        .contentShape(.rect)
    }
}

private struct QuickPick<Art: View>: View {
    let title: String
    let open: () -> Void
    @ViewBuilder let art: Art
    var body: some View {
        Button(action: open) {
            HStack(spacing: Space.m) {
                art.frame(width: 56, height: 56)
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .background(Color(uiColor: .tertiarySystemFill))
            .clipShape(.rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(title)
    }
}

private struct ChartRow: View {
    let place: Int
    let track: ImportedTrack
    let play: () -> Void
    var body: some View {
        Button(action: play) {
            HStack(spacing: Space.m) {
                SquareArt(url: track.art, size: 52)
                Text(place, format: .number).font(.headline).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).lineLimit(1)
                    Text(track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .frame(width: 300, height: 64)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // the rows have a fixed height
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Number \(place), \(track.title), \(track.artist)")
        .accessibilityHint("Plays this song, then the rest of the chart")
    }
}

private struct FoundCard: View {
    let item: FoundList
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .subheadline) private var scaled: CGFloat = 152

    var body: some View {
        let width = min(scaled, 240)
        Button { app.open(.found(item)) } label: {
            Card(title: item.title, detail: item.detail, width: width) { SquareArt(url: item.artwork, size: width, symbol: "music.note.list") }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(item.title), \(item.detail)")
    }
}

private struct SongCard: View {
    let song: Song
    let play: () -> Void
    @Environment(Panels.self) private var panels
    @ScaledMetric(relativeTo: .subheadline) private var scaled: CGFloat = 152

    var body: some View {
        let width = min(scaled, 240)
        Button(action: play) {
            Card(title: song.title, detail: song.artist, trailing: 32, width: width) { SquareArt(song: song, size: width) }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(song.title), \(song.artist)")
        .accessibilityHint("Plays this song")
        .overlay(alignment: .topTrailing) {
            IconButton(title: "More for \(song.title)", symbol: "ellipsis") { panels.show(.song(song, playlist: nil)) }
                .foregroundStyle(.secondary)
                .padding(.top, width)
                .offset(x: Space.s)
        }
    }
}

private struct MixCard: View {
    let mix: ForYouMix
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @ScaledMetric(relativeTo: .subheadline) private var scaled: CGFloat = 152

    var body: some View {
        let width = min(scaled, 240)
        Button { app.open(.forYou(mix.id)) } label: {
            Card(title: mix.title, detail: mix.detail, width: width) { Cover(songs: library.songs(Array(mix.songIDs.prefix(4))), width: width) }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(mix.title), \(mix.detail)")
    }
}

struct ImportCard: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Bring your playlists").font(.title2.bold())
                Text("Paste a link from Spotify, Apple Music, SoundCloud, Musi or YouTube.").font(.subheadline).foregroundStyle(.secondary)
            }
            Button { app.openImport() } label: { Label("Import Playlist", systemImage: "square.and.arrow.down") }.buttonStyle(BigButtonStyle())
        }
        .padding(18)
        .background(Color.accent.opacity(0.1), in: .rect(cornerRadius: 18))
    }
}

// MARK: - Search

/// What the results list shows. Songs play at once; the others open as a page of songs.
private enum SearchScope: String, CaseIterable, Identifiable {
    case songs = "Songs", artists = "Artists", albums = "Albums", playlists = "Playlists"
    var id: Self { self }
}

struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @State private var scope = SearchScope.songs
    /// The words whose results are on screen. While the user types something else, suggestions show instead.
    @State private var asked = ""
    @State private var songs: [VideoCandidate] = []
    @State private var artists: [FoundList] = []
    @State private var albums: [FoundList] = []
    @State private var playlists: [FoundList] = []
    @State private var soundCloud: [FoundList] = []
    /// The first few results from YouTube show until the user asks for the rest, so SoundCloud's aren't far below.
    @State private var showsAll = false
    /// SoundCloud answers on its own, so it never holds up YouTube's results.
    @State private var cloudSongs: [ImportedTrack] = []
    /// Songs SoundCloud found whose pages haven't been read yet.
    @State private var cloudLinks: [URL] = []
    @State private var cloudBusy: Set<SearchScope> = []
    @State private var cloudDone: Set<SearchScope> = []
    @State private var cloudFailed = false
    @State private var cloudTasks: [Task<Void, Never>] = []
    @State private var loaded: Set<SearchScope> = []
    @State private var problem: AppError?
    @State private var task: Task<Void, Never>?
    @State private var suggestions: [String] = []
    /// Songs in the library that match, kept as IDs so a like or a new title shows straight away.
    @State private var local: [String] = []

    private var showsResults: Bool { !text.isEmpty && asked == text }
    private var isBlank: Bool { text.allSatisfy(\.isWhitespace) }

    var body: some View {
        List {
            if isBlank {
                recents
                browse
            } else if showsResults {
                if scope == .songs { inLibrary }
                online
            } else {
                typing
                inLibrary
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Search")
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists, albums or a link")
        .onSubmit(of: .search) { search(in: scope) }
        .safeAreaInset(edge: .top, spacing: 0) { if showsResults { scopes } }
        .onChange(of: text) { _, _ in
            guard !showsResults else { return }
            task?.cancel()
            problem = nil
            if isBlank { scope = .songs }   // a mood opens playlists, and the next search shouldn't stay there
            if !loaded.contains(scope) { asked = "" }   // stopped midway, so these words have to be searched again
        }
        .task(id: text) { await findLocal() }
        .task(id: text) { await suggest() }
        .autocorrectionDisabled()
    }

    // MARK: Before searching

    private struct Mood: Identifiable {
        let name: String, words: String, symbol: String, hue: Double
        var id: String { name }
        static let all = [
            Mood(name: "Hip-Hop", words: "hip hop hits", symbol: "music.mic", hue: 0.04),
            Mood(name: "R&B", words: "r&b hits", symbol: "heart.fill", hue: 0.93),
            Mood(name: "Pop", words: "pop hits", symbol: "star.fill", hue: 0.86),
            Mood(name: "Electronic", words: "electronic music", symbol: "waveform", hue: 0.54),
            Mood(name: "Rock", words: "rock hits", symbol: "guitars.fill", hue: 0.0),
            Mood(name: "Latin", words: "latin hits", symbol: "sun.max.fill", hue: 0.09),
            Mood(name: "Afrobeats", words: "afrobeats hits", symbol: "globe.europe.africa.fill", hue: 0.38),
            Mood(name: "Phonk", words: "phonk", symbol: "car.fill", hue: 0.76),
            Mood(name: "Chill", words: "chill music", symbol: "moon.stars.fill", hue: 0.62),
            Mood(name: "Workout", words: "workout music", symbol: "figure.run", hue: 0.33),
        ]
    }

    @ScaledMetric(relativeTo: .headline) private var tileWidth: CGFloat = 150

    private var browse: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text("Browse").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(tileWidth, 320)), spacing: Space.m)], spacing: Space.m) {
                ForEach(Mood.all) { mood in
                    Button { search(mood.words, in: .playlists) } label: { tile(mood) }
                        .buttonStyle(PressStyle())
                        .accessibilityLabel("\(mood.name) playlists")
                }
            }
        }
        .padding(.vertical, Space.s)
        .listRowInsets(EdgeInsets(top: Space.s, leading: Space.margin, bottom: Space.l, trailing: Space.margin))
        .listRowSeparator(.hidden)
    }

    private func tile(_ mood: Mood) -> some View {
        let top = Color(hue: mood.hue, saturation: 0.68, brightness: 0.62), bottom = Color(hue: mood.hue, saturation: 0.8, brightness: 0.38)
        return Text(mood.name)
            .font(.headline).foregroundStyle(Color.white)
            .padding(Space.m)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
            .background(alignment: .bottomTrailing) {
                Image(systemName: mood.symbol)
                    .font(.system(size: 46, weight: .bold)).foregroundStyle(Color.white.opacity(0.22))
                    .rotationEffect(.degrees(-14)).offset(x: 6, y: 8)
            }
            .background(LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
            .clipShape(.rect(cornerRadius: 14))
            .contentShape(.rect)
    }

    @ViewBuilder private var recents: some View {
        if !library.data.recentSearches.isEmpty {
            Section {
                ForEach(library.data.recentSearches.prefix(5), id: \.self) { r in wordsRow(r, symbol: "clock") }
                    .onDelete { library.data.recentSearches.remove(atOffsets: $0) }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer(minLength: 0)
                    Button { withAnimation(reduceMotion ? nil : .default) { library.data.recentSearches = [] } } label: { Text("Clear").controlTarget() }
                        .accessibilityLabel("Clear recent searches")
                }
                .font(.subheadline.weight(.semibold)).textCase(nil)
            }
        }
    }

    // MARK: While typing

    @ViewBuilder private var typing: some View {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if ImportLink.parse(typed) != nil {
            Button { search(in: .songs) } label: { Label("Open This Link", systemImage: "link").frame(minHeight: 44) }
        } else if !typed.isEmpty {
            wordsRow(typed, symbol: "magnifyingglass").fontWeight(.semibold)
            ForEach(suggestions.filter { $0.lowercased() != typed.lowercased() }, id: \.self) { s in
                HStack(spacing: 0) {
                    wordsRow(s, symbol: "magnifyingglass")
                    // Lets the user add to a suggestion before searching.
                    Button { text = s + " " } label: { Image(systemName: "arrow.up.left").foregroundStyle(.secondary).controlTarget() }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Put “\(s)” in the search field")
                }
            }
        }
    }

    private func wordsRow(_ words: String, symbol: String) -> some View {
        Button { search(words, in: scope) } label: {
            Label { Text(words).foregroundStyle(.primary).lineLimit(2) } icon: { Image(systemName: symbol).foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Searches for this")
    }

    @ViewBuilder private var inLibrary: some View {
        let found = library.songs(local)
        if !found.isEmpty { Section("In Your Library") { ForEach(found) { s in SongRow(song: s) { app.play(s) } } } }
    }

    // MARK: Results

    private var scopes: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.s) {
                ForEach(SearchScope.allCases) { s in
                    Button { search(in: s) } label: {
                        Text(s.rawValue).font(.subheadline.weight(.semibold))
                            .foregroundStyle(s == scope ? AnyShapeStyle(Color(uiColor: .systemBackground)) : AnyShapeStyle(.primary))
                            .padding(.horizontal, Space.l).padding(.vertical, 9)
                            .background(s == scope ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(uiColor: .tertiarySystemFill)), in: .capsule)
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityAddTraits(s == scope ? .isSelected : [])
                }
            }
            .padding(.horizontal, Space.margin)
        }
        .padding(.vertical, Space.xs)
        .background(.bar)
    }

    @ViewBuilder private var online: some View {
        // Either service is enough, so one failing doesn't hide the other.
        if let problem, scope != .playlists || soundCloud.isEmpty {
            ProblemView(error: problem) { search(in: scope) }.listRowSeparator(.hidden)
            if scope == .songs {
                onYouTube("Search on YouTube Instead")
                cloudResults
            }
        } else if problem == nil, !loaded.contains(scope) {
            Section {
                ForEach(0..<7, id: \.self) { _ in LoadingRow() }
            } header: { Text("Searching").accessibilityAddTraits(.updatesFrequently) }
            if scope == .songs, !cloudSongs.isEmpty { cloudResults }
        } else {
            switch scope {
            case .songs: songResults
            case .artists: lists(artists, header: "Artists", nothing: playlistsEmpty)
            case .albums: lists(albums, header: "Albums", nothing: playlistsEmpty)
            case .playlists:
                if playlists.isEmpty, soundCloud.isEmpty {
                    if cloudBusy.contains(.playlists) { ForEach(0..<7, id: \.self) { _ in LoadingRow() } } else { playlistsEmpty }
                } else {
                    lists(playlists, header: "YouTube", nothing: nil)
                    lists(soundCloud, header: "SoundCloud", nothing: nil)
                }
            }
        }
    }

    private var playlistsEmpty: AnyView { AnyView(ContentUnavailableView.search(text: text).listRowSeparator(.hidden)) }

    @ViewBuilder private var songResults: some View {
        if let top = songs.first {
            Section("Top Result") { TopResult(song: song(for: top)) { play(top) } }
            Section("YouTube") {
                ForEach(songs.dropFirst().prefix(showsAll ? songs.count : Self.few)) { v in SongRow(song: song(for: v)) { play(v) } }
                if !showsAll, songs.count > Self.few + 1 {
                    moreButton("More from YouTube") { showsAll = true }
                } else {
                    onYouTube("See More on YouTube")
                }
            }
            cloudResults
        } else {
            if cloudSongs.isEmpty, !cloudBusy.contains(.songs) { ContentUnavailableView.search(text: text).listRowSeparator(.hidden) }
            onYouTube("Search on YouTube Instead")
            cloudResults
        }
    }

    private static let few = 5

    @ViewBuilder private var cloudResults: some View {
        let isBusy = cloudBusy.contains(.songs)
        if isBusy || cloudFailed || !cloudSongs.isEmpty {
            Section("SoundCloud") {
                ForEach(cloudSongs) { t in
                    if let s = Library.song(onSoundCloud: t, known: library.data.songs) { SongRow(song: s) { play(s) } }
                }
                if isBusy {
                    ForEach(0..<3, id: \.self) { _ in LoadingRow() }
                } else if cloudFailed {
                    Text("SoundCloud isn’t answering right now.").foregroundStyle(.secondary)
                    Button { askSoundCloud(asked, for: .songs) } label: { Label("Try SoundCloud Again", systemImage: "arrow.clockwise").frame(minHeight: 44) }
                } else if !cloudLinks.isEmpty {
                    moreButton("More from SoundCloud") { askSoundCloud(asked, for: .songs) }
                }
            }
        }
    }

    private func moreButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: "chevron.down").frame(minHeight: 44) }
    }

    @ViewBuilder private func lists(_ found: [FoundList], header: String, nothing: AnyView?) -> some View {
        if found.isEmpty { if let nothing { nothing } } else {
            Section(header) {
                ForEach(found) { item in FoundListRow(item: item, isArtist: header == "Artists") { app.open(.found(item)) } }
            }
        }
    }

    private func onYouTube(_ title: String) -> some View {
        Button { app.open(.youtube(text)) } label: { Label(title, systemImage: "play.rectangle").frame(minHeight: 44) }
    }

    private func song(for v: VideoCandidate) -> Song {
        if let known = library.song(v.id) { return known }
        let tidy = YouTubeAPI.tidy(title: v.title, channel: v.channel)
        return Song(id: v.id, title: tidy.title, artist: tidy.artist, duration: v.duration)
    }

    // MARK: Actions

    private func play(_ v: VideoCandidate) {
        library.remember(v)
        app.play([v.id])
    }
    private func play(_ s: Song) {
        library.keep([s])
        app.play(s)
    }

    /// Waits for a pause in typing, because this looks through the whole library.
    private func findLocal() async {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { local = []; return }
        try? await Task.sleep(for: .milliseconds(150))
        if Task.isCancelled { return }
        var found: [String] = []
        for id in library.data.library {
            guard let s = library.song(id), s.title.localizedStandardContains(q) || s.artist.localizedStandardContains(q) else { continue }
            found.append(id)
            if found.count == 4 { break }
        }
        local = found
    }

    private func suggest() async {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count > 1, !showsResults, !q.contains("://") else { suggestions = []; return }
        try? await Task.sleep(for: .milliseconds(250))
        if Task.isCancelled { return }
        let found = await Catalog(send: app.importer.send).suggestions(q)
        if !Task.isCancelled { suggestions = found }
    }

    private func addRecent(_ q: String) {
        library.data.recentSearches = Array(([q] + library.data.recentSearches.filter { $0.caseInsensitiveCompare(q) != .orderedSame }).prefix(10))
    }

    /// Runs only when the user asks, because the services limit searches.
    private func search(_ words: String? = nil, in wanted: SearchScope) {
        let q = (words ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        // Results would otherwise load behind the keyboard after a tap on a suggestion.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let link = ImportLink.parse(q)
        var video: String?
        if case .youtubeVideo(let id)? = link { video = id }
        // Any other link belongs to the import screen.
        if link != nil, video == nil { return app.openImport(q, startNow: true) }
        // Nothing to do when these results are here already. A problem can only be with the others.
        if q == asked, loaded.contains(wanted) { text = q; problem = nil; scope = wanted; return }
        task?.cancel()
        problem = nil
        if q != asked {
            loaded = []; songs = []; artists = []; albums = []; playlists = []; soundCloud = []
            for old in cloudTasks { old.cancel() }
            cloudTasks = []; cloudBusy = []; cloudDone = []; cloudFailed = false; cloudSongs = []; cloudLinks = []
            showsAll = false
        }
        text = q
        asked = q
        scope = video == nil ? wanted : .songs
        let now = scope, catalog = Catalog(send: app.importer.send), youtube = app.importer.youtube
        if video == nil, now == .songs || now == .playlists, !cloudDone.contains(now) { askSoundCloud(q, for: now) }
        task = Task {
            do {
                switch now {
                case .songs:
                    let found: [VideoCandidate]
                    if let video { found = [try await youtube.title(of: video)] } else { found = try await youtube.search(q) }
                    try Task.checkCancellation()
                    songs = found
                case .artists:
                    let found = try await catalog.artists(q)
                    try Task.checkCancellation()
                    artists = found
                case .albums:
                    let found = try await catalog.albums(q)
                    try Task.checkCancellation()
                    albums = found
                case .playlists:
                    let found = try await catalog.youTubePlaylists(q)
                    try Task.checkCancellation()
                    playlists = found
                }
                loaded.insert(now)
                if video == nil { addRecent(q) }
            } catch {
                if Task.isCancelled || error is CancellationError || scope != now { return }
                problem = error as? AppError ?? .message(error.localizedDescription)
            }
        }
    }

    /// SoundCloud's share of a search, or the next few songs of one. Only new words stop it, not a look at another tab.
    private func askSoundCloud(_ q: String, for part: SearchScope) {
        guard !cloudBusy.contains(part) else { return }
        let catalog = Catalog(send: app.importer.send)
        cloudBusy.insert(part)
        if part == .songs { cloudFailed = false }
        cloudTasks.append(Task {
            do {
                if part == .songs { try await readCloudSongs(q, catalog) } else {
                    let found = try await catalog.soundCloudPlaylists(q)
                    try Task.checkCancellation()
                    soundCloud = found
                }
                cloudDone.insert(part)
            } catch {
                if Task.isCancelled { return }   // newer words have taken over
                if part == .songs { cloudFailed = true }
            }
            cloudBusy.remove(part)
        })
    }

    private func readCloudSongs(_ q: String, _ catalog: Catalog) async throws {
        if cloudLinks.isEmpty, cloudSongs.isEmpty {
            let links = try await catalog.soundCloudSongs(q)
            try Task.checkCancellation()
            cloudLinks = links
        }
        // Famous songs are often only previews there, so a few more may have to be read to have something to show.
        var added = 0
        while added < 3, !cloudLinks.isEmpty {
            let next = Array(cloudLinks.prefix(Self.few))
            let found = try await catalog.soundCloudSongs(at: next)
            try Task.checkCancellation()
            var have = Set(cloudSongs.compactMap(\.soundCloud))
            let new = found.filter { t in t.soundCloud.map { have.insert($0).inserted } ?? false }
            cloudSongs += new
            cloudLinks.removeFirst(next.count)
            added += new.count
        }
    }
}

/// The best match, large enough to recognise at a glance.
private struct TopResult: View {
    let song: Song
    let play: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(Panels.self) private var panels
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isCurrent: Bool { app.queue.current?.songID == song.id }

    var body: some View {
        Button(action: play) {
            VStack(alignment: .leading, spacing: 0) {
                RemoteImage(url: song.thumbnail, iconSize: 40)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .accessibilityHidden(true)
                HStack(spacing: Space.m) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(song.title).font(.title3.bold()).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                            .foregroundStyle(isCurrent ? AnyShapeStyle(.accent) : AnyShapeStyle(.primary))
                        Text([song.artist, song.duration.map(clock) ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    Image(systemName: isCurrent ? "waveform" : "play.fill")
                        .font(.title3).foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 46, height: 46).background(Color.accent, in: .circle)
                        .accessibilityHidden(true)
                }
                .padding(Space.l)
            }
            .background(.card)
            .clipShape(.rect(cornerRadius: 18))
            .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("Top result: \(song.title), \(song.artist)")
        .accessibilityHint("Plays this song")
        .overlay(alignment: .topTrailing) {
            IconButton(title: "More for \(song.title)", symbol: "ellipsis") { panels.show(.song(song, playlist: nil)) }
                .buttonStyle(.plain).foregroundStyle(Color.white)
                .background(Color.black.opacity(0.5), in: .circle).padding(Space.s)
        }
        .listRowInsets(EdgeInsets(top: Space.xs, leading: Space.margin, bottom: Space.m, trailing: Space.margin))
        .listRowSeparator(.hidden)
    }
}

struct FoundListRow: View {
    let item: FoundList
    let isArtist: Bool
    let open: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: open) {
            HStack(spacing: Space.m) {
                if isArtist {
                    RemoteImage(url: item.artwork).frame(width: 60, height: 60).clipShape(.circle).accessibilityHidden(true)
                } else {
                    SquareArt(url: item.artwork, size: 60, symbol: "music.note.list")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                    if !item.detail.isEmpty { Text(item.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .frame(minHeight: 52).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows its songs")
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
    }
}

/// The outline of a song row, shown while results load.
private struct LoadingRow: View {
    var body: some View {
        HStack(spacing: Space.m) {
            RoundedRectangle(cornerRadius: 7).fill(Color(uiColor: .tertiarySystemFill)).frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: Space.s) {
                Capsule().fill(Color(uiColor: .tertiarySystemFill)).frame(maxWidth: 190).frame(height: 12)
                Capsule().fill(Color(uiColor: .tertiarySystemFill)).frame(width: 110, height: 10)
            }
            Spacer(minLength: 0)
        }
        .listRowSeparator(.hidden)
        .accessibilityHidden(true)
    }
}

// MARK: - An album, playlist or artist from elsewhere

/// The songs of something found online. It plays straight away and can be saved to the library.
struct FoundListPage: View {
    let item: FoundList
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var list: ImportedPlaylist?
    @State private var ids: [String] = []
    @State private var problem: AppError?
    @State private var attempt = 0
    @State private var albums: [FoundList] = []
    @State private var similar: [FoundList] = []

    private var isArtist: Bool { item.detail == "Artist" }
    /// The playlist this was saved as, also when that was on an earlier visit.
    private var saved: UUID? {
        guard let url = URL(string: item.link) else { return nil }
        return library.data.playlists.first { $0.sourceURL == url }?.id
    }

    var body: some View {
        List {
            header.listRowSeparator(.hidden)
            if let problem {
                ProblemView(error: problem) { attempt += 1 }.listRowSeparator(.hidden)
            } else if list == nil {
                ForEach(0..<7, id: \.self) { _ in LoadingRow() }
            } else {
                // A list can hold the same song twice, so rows are known by their place.
                ForEach(Array(library.songs(ids).enumerated()), id: \.offset) { i, song in
                    SongRow(song: song) { app.play(ids, startingAt: i) }
                }
            }
            shelf("Albums", albums)
            shelf("Fans Also Like", similar)
        }
        .listStyle(.plain)
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: attempt) { await load() }
        .task {
            guard isArtist, albums.isEmpty, similar.isEmpty else { return }
            let more = await Catalog(send: app.importer.send).more(about: item)
            if !Task.isCancelled { albums = more.albums; similar = more.similar }
        }
    }

    @ViewBuilder private func shelf(_ title: String, _ lists: [FoundList]) -> some View {
        if !lists.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ShelfTitle(title: title)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: Space.l) { ForEach(lists) { FoundCard(item: $0) } }.padding(.horizontal, Space.margin)
                }
            }
            .listRowInsets(EdgeInsets(top: Space.m, leading: 0, bottom: Space.m, trailing: 0))
            .listRowSeparator(.hidden)
        }
    }

    private var isFollowed: Bool { library.data.followed.contains(item.title) }
    private func follow() {
        if isFollowed { library.data.followed.removeAll { $0 == item.title } } else { library.data.followed.append(item.title) }
        app.say(isFollowed ? "New music by \(item.title) shows up on Home" : "No longer following \(item.title)")
    }

    private var header: some View {
        VStack(spacing: Space.l) {
            if isArtist {
                RemoteImage(url: item.artwork, iconSize: 60).frame(width: 200, height: 200).clipShape(.circle).accessibilityHidden(true)
            } else {
                SquareArt(url: item.artwork ?? library.songs(ids).first?.thumbnail, size: 232, symbol: "music.note.list")
            }
            VStack(spacing: Space.xs) {
                Text(item.title).font(.title2.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                Text([item.detail, summary].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            PlayShuffle(ids: ids)
            Button(action: save) {
                Label(saved == nil ? "Add to Library" : "Open in Library", systemImage: saved == nil ? "plus.circle" : "checkmark.circle.fill").controlTarget()
            }
            .buttonStyle(.borderless)
            .disabled(ids.isEmpty)
            if isArtist {
                Button(action: follow) { Label(isFollowed ? "Following" : "Follow", systemImage: isFollowed ? "bell.fill" : "bell").controlTarget() }
                    .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Space.s)
    }
    private var summary: String { list == nil ? "" : countOfSongs(ids.count) }

    private func load() async {
        guard list == nil else { return }
        problem = nil
        do {
            guard let link = ImportLink.parse(item.link) else { throw AppError.invalidLink }
            let found = try await app.importer.fetch(link)
            try Task.checkCancellation()
            ids = library.songs(from: found.tracks).map(\.id)
            list = found
        } catch {
            if Task.isCancelled || error is CancellationError { return }
            problem = error as? AppError ?? .message(error.localizedDescription)
        }
    }

    private func save() {
        if let saved { return app.open(.playlist(saved)) }
        guard var list else { return }
        list.name = item.title
        library.finish(ImportService.job(from: list, url: URL(string: item.link)))
        app.fillGenres()
        app.say("Added “\(item.title)”")
    }
}
