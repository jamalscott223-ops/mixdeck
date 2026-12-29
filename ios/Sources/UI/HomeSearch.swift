import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                notices
                if library.data.library.isEmpty { welcome } else { shortcuts.padding(.horizontal, Space.margin) }
                shelf("Recently Played", library.data.history, all: .history)
                if !library.data.playlists.isEmpty { playlists }
                shelf("Recently Added", library.data.library, all: .songs)
            }
            .padding(.top, Space.s).padding(.bottom, Space.xxl)
        }
        .navigationTitle("Home")
        .toolbar { Button("Settings", systemImage: "gearshape") { app.open(.settings) } }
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

    private var shortcuts: some View {
        AdaptiveRow {
            Tile(title: "Import Playlist", detail: "From a YouTube or Spotify link", symbol: "square.and.arrow.down", color: .accent) { app.openImport() }
            Tile(title: app.dj == .running ? "Auto DJ Is On" : "Auto DJ", detail: djDetail, symbol: "dial.medium", color: .dj) { app.tab = .dj }
        }
    }
    private var djDetail: String {
        switch app.dj {
        case .running: return app.currentSection?.name ?? "Playing your queue first"
        case .reviewing: return "Your set is ready to start"
        case .off:
            let on = library.data.sections.filter(\.isOn)
            return on.isEmpty ? "Turn on a section to plan a set" : "Plan a \(spokenLength(Double(on.reduce(0) { $0 + $1.minutes }) * 60)) set"
        }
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

    private var playlists: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ShelfTitle(title: "Playlists") { app.tab = .library }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: Space.l) {
                    ForEach(library.data.playlists.prefix(12)) { p in PlaylistCard(playlist: p) }
                }
                .padding(.horizontal, Space.margin)
            }
        }
    }
}

/// Side by side when the text is small enough, stacked when it isn't.
private struct AdaptiveRow<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: Space.m) { content }
        } else {
            HStack(spacing: Space.m) { content }.fixedSize(horizontal: false, vertical: true)   // both as tall as the taller one
        }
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
                // Symbols differ in height. This one sets the height, so titles in neighbouring tiles line up.
                Image(systemName: "square.and.arrow.down").hidden()
                    .overlay { Image(systemName: symbol) }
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
    let all: () -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Spacer(minLength: Space.s)
            Button(action: all) { Text("See All").controlTarget() }.font(.subheadline).accessibilityLabel("See all, \(title)")
        }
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

private struct SongCard: View {
    let song: Song
    let play: () -> Void
    @Environment(Panels.self) private var panels
    @ScaledMetric(relativeTo: .subheadline) private var scaled: CGFloat = 176

    var body: some View {
        let width = min(scaled, 260)
        Button(action: play) {
            Card(title: song.title, detail: song.artist, trailing: 32, width: width) { Artwork(url: song.thumbnail, width: width) }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(song.title), \(song.artist)")
        .accessibilityHint("Plays this song")
        .overlay(alignment: .topTrailing) {
            IconButton(title: "More for \(song.title)", symbol: "ellipsis") { panels.show(.song(song, playlist: nil)) }
                .foregroundStyle(.secondary)
                .padding(.top, width * 9 / 16)
                .offset(x: Space.s)
        }
    }
}

private struct PlaylistCard: View {
    let playlist: Playlist
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @ScaledMetric(relativeTo: .subheadline) private var scaled: CGFloat = 176

    var body: some View {
        let width = min(scaled, 260)
        Button { app.open(.playlist(playlist.id)) } label: {
            Card(title: playlist.name, detail: countOfSongs(playlist.songIDs.count), width: width) {
                Cover(songs: library.songs(Array(playlist.songIDs.prefix(4))), width: width)
            }
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel("\(playlist.name), \(countOfSongs(playlist.songIDs.count))")
    }
}

struct ImportCard: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Bring your playlists").font(.title2.bold())
                Text("Paste a YouTube or Spotify link and review the matches.").font(.subheadline).foregroundStyle(.secondary)
            }
            Button { app.openImport() } label: { Label("Import Playlist", systemImage: "square.and.arrow.down") }.buttonStyle(BigButtonStyle())
        }
        .padding(18)
        .background(Color.accent.opacity(0.1), in: .rect(cornerRadius: 18))
    }
}

// MARK: - Search

struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var text = ""
    @State private var results: [VideoCandidate] = []
    @State private var searched = ""
    @State private var isLoading = false
    @State private var problem: AppError?
    @State private var task: Task<Void, Never>?
    /// Songs in the library that match, kept as IDs so a like or a new title shows straight away.
    @State private var local: [String] = []

    var body: some View {
        List {
            if text.isEmpty {
                recents
            } else {
                let found = library.songs(local)
                if !found.isEmpty { Section("In Your Library") { ForEach(found) { s in SongRow(song: s) { app.play(s) } } } }
                online
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .navigationTitle("Search")
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists or a YouTube link")
        .onSubmit(of: .search, search)
        .onChange(of: text) { _, new in
            if problem != nil { problem = nil }
            if new.isEmpty { task?.cancel(); isLoading = false }
        }
        .task(id: text) { await findLocal() }
        .autocorrectionDisabled()
    }

    @ViewBuilder private var online: some View {
        if isLoading {
            Section("YouTube") {
                HStack(spacing: Space.m) { ProgressView(); Text("Searching YouTube").foregroundStyle(.secondary) }
                    .frame(minHeight: 44).accessibilityElement(children: .combine)
                ForEach(0..<5, id: \.self) { _ in LoadingRow() }
            }
        } else if let problem {
            ProblemView(error: problem) { search() }.listRowSeparator(.hidden)
            onYouTube("Search on YouTube Instead")
        } else if searched == text, results.isEmpty {
            ContentUnavailableView.search(text: text).listRowSeparator(.hidden)
            onYouTube("Search on YouTube Instead")
        } else if searched == text {
            Section("YouTube") {
                ForEach(results) { v in SongRow(song: song(for: v)) { library.remember(v); app.play([v.id]) } }
                onYouTube("See More on YouTube")
            }
        } else {
            Button(action: search) { Label("Search YouTube for “\(text)”", systemImage: "magnifyingglass").frame(minHeight: 44) }
        }
    }

    private func onYouTube(_ title: String) -> some View {
        Button { app.open(.youtube(text)) } label: { Label(title, systemImage: "play.rectangle").frame(minHeight: 44) }
    }

    @ViewBuilder private var recents: some View {
        if library.data.recentSearches.isEmpty {
            ContentUnavailableView {
                Label("Find a song", systemImage: "magnifyingglass")
            } description: {
                Text("Type a song or artist, or paste a YouTube link.")
            }
            .listRowSeparator(.hidden)
        } else {
            Section {
                ForEach(library.data.recentSearches, id: \.self) { r in
                    Button { text = r; search() } label: {
                        Label { Text(r).foregroundStyle(.primary) } icon: { Image(systemName: "clock").foregroundStyle(.secondary) }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { library.data.recentSearches.remove(atOffsets: $0) }
            } header: {
                HStack {
                    Text("Recent")
                    Spacer(minLength: 0)
                    Button { withAnimation { library.data.recentSearches = [] } } label: { Text("Clear").controlTarget() }
                        .accessibilityLabel("Clear recent searches")
                }
                .font(.subheadline.weight(.semibold)).textCase(nil)
            }
        }
    }

    private func song(for v: VideoCandidate) -> Song {
        if let known = library.song(v.id) { return known }
        let tidy = YouTubeAPI.tidy(title: v.title, channel: v.channel)
        return Song(id: v.id, title: tidy.title, artist: tidy.artist, duration: v.duration)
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
            if found.count == 6 { break }
        }
        local = found
    }

    private func addRecent(_ q: String) {
        library.data.recentSearches = Array(([q] + library.data.recentSearches.filter { $0 != q }).prefix(10))
    }

    /// Runs only when the user submits, because YouTube allows 100 searches a day.
    private func search() {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        task?.cancel()
        isLoading = false
        problem = nil
        results = []
        searched = ""
        let link = ImportLink.parse(q)
        let video: String?
        if case .youtubeVideo(let id)? = link { video = id } else { video = nil }
        // Any other link belongs to the import screen.
        if link != nil, video == nil { return app.openImport(q, startNow: true) }
        // Without a key, YouTube's own page does the searching.
        if video == nil, (Keychain.get(.youtubeKey) ?? "").isEmpty {
            addRecent(q)
            return app.open(.youtube(q))
        }
        isLoading = true
        let asked = text
        task = Task {
            do {
                let found: [VideoCandidate]
                if let video { found = [try await app.importer.youtube.title(of: video)] }
                else { found = try await app.importer.youtube.search(q) }
                try Task.checkCancellation()
                results = found
                searched = asked
                if video == nil { addRecent(q) }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                problem = error as? AppError ?? .message(error.localizedDescription)
            }
            isLoading = false
        }
    }
}

/// The outline of a song row, shown while results load.
private struct LoadingRow: View {
    var body: some View {
        HStack(spacing: Space.m) {
            RoundedRectangle(cornerRadius: 7).fill(Color(uiColor: .tertiarySystemFill)).frame(width: 72, height: 40)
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
