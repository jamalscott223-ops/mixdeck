import SwiftUI

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if library.loadProblem { Label("Your saved library couldn’t be read, so Mixdeck started fresh. The old file was kept on this iPhone.", systemImage: "exclamationmark.triangle").font(.callout).padding(.horizontal, 20) }
                if library.saveProblem { Label("Changes aren’t being saved. Your iPhone may be out of space.", systemImage: "externaldrive.badge.exclamationmark").font(.callout).padding(.horizontal, 20) }
                ImportCard().padding(.horizontal, 20)
                if !library.data.library.isEmpty { djCard.padding(.horizontal, 20) }
                shelf("Recently Played", library.recent, all: .history)
                if !library.data.playlists.isEmpty { playlists }
                shelf("Recently Added", library.librarySongs, all: .songs)
            }
            .padding(.vertical, 12)
        }
        .navigationTitle("Home")
        .toolbar { Button("Settings", systemImage: "gearshape") { app.open(.settings) } }
    }

    private var djCard: some View {
        Button { app.tab = .dj } label: {
            HStack(spacing: 16) {
                Image(systemName: "dial.medium").font(.system(size: 34, weight: .light)).foregroundStyle(.dj).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.dj == .running ? "Auto DJ is on" : "Let Auto DJ plan a set").font(.headline)
                    Text(app.dj == .running ? app.currentSection?.name ?? "Playing your queue first" : "\(library.data.sections.filter(\.isOn).count) sections, \(library.data.sections.filter(\.isOn).reduce(0) { $0 + $1.minutes }) minutes")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(18)
            .background(Color.dj.opacity(0.12), in: .rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func shelf(_ title: String, _ songs: [Song], all: AppModel.Route) -> some View {
        if !songs.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                ShelfTitle(title: title) { app.open(all) }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(songs.prefix(12)) { s in
                            Button { app.play(songs.map(\.id), startingAt: songs.firstIndex(of: s) ?? 0) } label: { Card(title: s.title, detail: s.artist) { Artwork(url: s.thumbnail, width: 168) } }
                                .buttonStyle(.plain)
                                .contextMenu { SongMenu(song: s) }
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    private var playlists: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfTitle(title: "Playlists") { app.tab = .library }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(library.data.playlists.prefix(12)) { p in
                        Button { app.open(.playlist(p.id)) } label: { Card(title: p.name, detail: countOfSongs(p.songIDs.count)) { Cover(songs: library.songs(Array(p.songIDs.prefix(4))), width: 168) } }
                            .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

private struct ShelfTitle: View {
    let title: String
    let all: () -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: all) { Text("See All").controlTarget() }.font(.subheadline).accessibilityLabel("See all, \(title)")
        }
        .padding(.horizontal, 20)
    }
}

private struct Card<Art: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let art: Art
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            art
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.subheadline.weight(.medium)).lineLimit(2).multilineTextAlignment(.leading)
                Text(detail).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: 168, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct ImportCard: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Bring your playlists").font(.title2.bold())
                Text("Paste a YouTube or Spotify link and review the matches.").font(.subheadline).foregroundStyle(.secondary)
            }
            Button { app.openImport() } label: { Label("Import Playlist", systemImage: "square.and.arrow.down") }.buttonStyle(BigButtonStyle())
        }
        .padding(18)
        .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 18))
    }
}

struct SearchView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var text = ""
    @State private var results: [VideoCandidate] = []
    @State private var searched = ""
    @State private var isLoading = false
    @State private var problem: AppError?
    @State private var task: Task<Void, Never>?

    private var local: [Song] {
        let q = text.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? [] : Array(library.librarySongs.filter { $0.title.localizedStandardContains(q) || $0.artist.localizedStandardContains(q) }.prefix(6))
    }

    var body: some View {
        List {
            let found = local
            if text.isEmpty { recents }
            if !found.isEmpty { Section("In Your Library") { ForEach(found) { s in SongRow(song: s) { app.play(s) } } } }
            if isLoading {
                HStack { Spacer(); ProgressView("Searching YouTube"); Spacer() }.listRowSeparator(.hidden).padding(.vertical, 32)
            } else if let problem {
                ProblemView(error: problem) { search() }.listRowSeparator(.hidden)
            } else if !results.isEmpty, searched == text {
                Section("YouTube") {
                    ForEach(results) { v in
                        let tidy = YouTubeAPI.tidy(title: v.title, channel: v.channel)
                        SongRow(song: library.song(v.id) ?? Song(id: v.id, title: tidy.title, artist: tidy.artist, duration: v.duration)) { library.remember(v); app.play([v.id]) }
                    }
                }
            } else if searched == text, !text.isEmpty {
                ContentUnavailableView.search(text: text).listRowSeparator(.hidden)
            } else if !text.isEmpty {
                Button { search() } label: { Label("Search YouTube for “\(text)”", systemImage: "magnifyingglass") }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Search")
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists or a YouTube link")
        .onSubmit(of: .search, search)
        .onChange(of: text) { if problem != nil { problem = nil } }
        .autocorrectionDisabled()
    }

    @ViewBuilder private var recents: some View {
        if library.data.recentSearches.isEmpty {
            ContentUnavailableView("Find a song", systemImage: "magnifyingglass", description: Text("Search YouTube, or paste a video link to play it.")).listRowSeparator(.hidden)
        } else {
            Section("Recent") {
                ForEach(library.data.recentSearches, id: \.self) { r in Button { text = r; search() } label: { Label(r, systemImage: "clock").foregroundStyle(.primary) } }
                    .onDelete { library.data.recentSearches.remove(atOffsets: $0) }
                Button("Clear Recent Searches") { library.data.recentSearches = [] }
            }
        }
    }

    /// Runs only when the user submits, because YouTube allows 100 searches a day.
    private func search() {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        task?.cancel()
        isLoading = false
        problem = nil
        results = []
        let link = ImportLink.parse(q)
        switch link {
        case .youtubeVideo, nil: break
        default: return app.openImport(q, startNow: true)
        }
        isLoading = true
        let asked = text
        task = Task {
            do {
                if case .youtubeVideo(let id) = link { results = [try await app.importer.youtube.title(of: id)] }
                else {
                    results = try await app.importer.youtube.search(q)
                    library.data.recentSearches = Array(([q] + library.data.recentSearches.filter { $0 != q }).prefix(10))
                }
                try Task.checkCancellation()
                searched = asked
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                problem = error as? AppError ?? .message(error.localizedDescription)
            }
            isLoading = false
        }
    }
}
