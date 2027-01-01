import PhotosUI
import SwiftUI

/// The user says what they feel like, and Auto DJ plays it.
struct VibeBox: View {
    @Environment(AppModel.self) private var app
    @State private var words = ""
    private static let ideas = ["Chill night drive", "Gym hype", "2000s throwbacks", "Sad songs", "Party rap", "Focus beats"]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Image(systemName: "sparkles").foregroundStyle(.dj).accessibilityHidden(true)
                TextField("What do you feel like hearing?", text: $words).submitLabel(.go).onSubmit(go)
                    .accessibilityIdentifier("vibeField")
                if app.isFindingVibe {
                    ProgressView().frame(width: 44, height: 44)
                } else if !words.trimmingCharacters(in: .whitespaces).isEmpty {
                    IconButton(title: "Play this", symbol: "play.circle.fill", action: go).font(.title2).foregroundStyle(.dj)
                }
            }
            .frame(minHeight: 44)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.s) {
                    ForEach(Self.ideas, id: \.self) { idea in
                        Button(idea) { words = idea; go() }
                            .font(.footnote.weight(.medium))
                            .padding(.horizontal, Space.m).frame(minHeight: 36)
                            .background(Color.dj.opacity(0.16), in: .capsule)
                    }
                }
            }
            .disabled(app.isFindingVibe)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Space.l).padding(.vertical, Space.s)
        .background(.card, in: .rect(cornerRadius: 18))
    }

    private func go() {
        let wish = words
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        Task { await app.playVibe(wish) }
    }
}

/// One of the daily mixes.
struct ForYouPage: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        if let mix = app.discovery.mix(id) { content(mix) }
        else { ContentUnavailableView("This mix has changed", systemImage: "sparkles", description: Text("New ones are on Home.")) }
    }

    private func content(_ mix: ForYouMix) -> some View {
        let songs = library.songs(mix.songIDs), ids = songs.map(\.id)
        return List {
            VStack(spacing: Space.m) {
                Cover(songs: Array(songs.prefix(4)), width: 220)
                Text(mix.detail).font(.subheadline).foregroundStyle(.secondary)
                PlayShuffle(ids: ids)
            }
            .frame(maxWidth: .infinity)
            .listRowSeparator(.hidden)
            ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
                SongRow(song: song) { app.play(ids, startingAt: i) }
            }
        }
        .listStyle(.plain)
        .navigationTitle(mix.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Save as Playlist", systemImage: "plus") {
                library.save(ids)
                library.createPlaylist(mix.title, songs: ids)
                app.say("Saved as “\(mix.title)”")
            }
        }
    }
}

// MARK: - Artists and genres

/// The library by artist or by genre.
struct ArtistsView: View {
    enum Kind: String, CaseIterable, Identifiable { case artists = "Artists", genres = "Genres"; var id: Self { self } }
    private struct Group: Identifiable { let id: String; let name: String; let songs: [Song] }
    @Environment(Library.self) private var library
    @State private var kind = Kind.artists
    @State private var text = ""

    private var groups: [Group] {
        var found: [String: [Song]] = [:], names: [String: String] = [:]
        for song in library.librarySongs {
            let name = kind == .artists ? MusicBrainz.mainArtist(song.artist) : song.genre?.capitalized ?? ""
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            found[key, default: []].append(song)
            if names[key] == nil { names[key] = name }
        }
        let q = text.trimmingCharacters(in: .whitespaces)
        return found.map { Group(id: $0.key, name: names[$0.key] ?? $0.key, songs: $0.value) }
            .filter { q.isEmpty || $0.name.localizedStandardContains(q) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let shown = groups
        List {
            Picker("Show", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).listRowSeparator(.hidden)
            ForEach(shown) { group in
                NavigationLink(value: kind == .artists ? AppModel.Route.artist(group.id) : AppModel.Route.genre(group.id)) {
                    HStack(spacing: Space.m) {
                        Cover(songs: Array(group.songs.prefix(kind == .artists ? 1 : 4)), width: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name).lineLimit(2)
                            Text(countOfSongs(group.songs.count)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .listStyle(.plain)
        .overlay { if shown.isEmpty { ContentUnavailableView(kind == .artists ? "No artists" : "No genres yet", systemImage: "music.mic") } }
        .navigationTitle(kind.rawValue)
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Filter by name")
    }
}

/// The user's songs by one artist, or of one genre.
struct GroupView: View {
    let name: String
    let isArtist: Bool
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    private var songs: [Song] {
        library.librarySongs.filter { (isArtist ? MusicBrainz.mainArtist($0.artist) : $0.genre ?? "").lowercased() == name }
    }

    var body: some View {
        let songs = self.songs, ids = songs.map(\.id)
        let title = isArtist ? songs.first.map { MusicBrainz.mainArtist($0.artist) } ?? name.capitalized : name.capitalized
        List {
            if !songs.isEmpty {
                PlayShuffle(ids: ids).listRowSeparator(.hidden)
                if isArtist, let first = songs.first {
                    Button { app.openArtist(of: first) } label: { Label("More by \(title)", systemImage: "music.mic").frame(minHeight: 32) }
                }
            }
            ForEach(songs) { song in SongRow(song: song) { app.play(ids, startingAt: ids.firstIndex(of: song.id) ?? 0) } }
        }
        .listStyle(.plain)
        .overlay { if songs.isEmpty { ContentUnavailableView("No songs", systemImage: "music.note") } }
        .navigationTitle(title)
    }
}

// MARK: - Taste

/// What Auto DJ has learned, open to changes.
struct TastePage: View {
    private struct Row: Identifiable { let id: String; let name: String; let value: Double }
    @Environment(Library.self) private var library

    var body: some View {
        let data = library.data
        let snoozed = data.snoozed.filter { $0.value > Date() }.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        List {
            if data.taste.isEmpty {
                Text("Nothing yet. Auto DJ learns from what you finish, skip and like.").foregroundStyle(.secondary)
            }
            section("Artists", rows(data.taste.artists, names: artistNames)) { key, value in library.data.taste.artists[key] = value }
            section("Genres", rows(data.taste.genres, names: [:])) { key, value in library.data.taste.genres[key] = value }
            Section {
                ForEach(data.blocked, id: \.self) { Text($0) }.onDelete { library.data.blocked.remove(atOffsets: $0) }
                if data.blocked.isEmpty { Text("None").foregroundStyle(.secondary) }
            } header: { Text("Artists Mixdeck Never Picks") } footer: {
                Text("Add one from the ••• menu of any song. Swipe left to allow it again. You can still play these yourself.")
            }
            Section("Snoozed Songs") {
                ForEach(snoozed, id: \.key) { id, until in
                    LabeledContent(library.songOrUnknown(id).title, value: "until \(until.formatted(.dateTime.day().month()))")
                }
                .onDelete { places in for i in places { library.data.snoozed[snoozed[i].key] = nil } }
                if snoozed.isEmpty { Text("None").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Your Taste")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Taste is kept in small letters. This finds how the user's songs write the names.
    private var artistNames: [String: String] {
        var names: [String: String] = [:]
        for song in library.data.songs.values { let name = MusicBrainz.mainArtist(song.artist); names[name.lowercased()] = name }
        return names
    }

    private func rows(_ table: [String: Double], names: [String: String]) -> [Row] {
        let all = table.filter { abs($0.value) > 0.01 }.map { Row(id: $0.key, name: names[$0.key] ?? $0.key.capitalized, value: $0.value) }
        return all.sorted { ($0.value, $1.name) > ($1.value, $0.name) }
    }

    @ViewBuilder private func section(_ title: String, _ rows: [Row], set: @escaping (String, Double?) -> Void) -> some View {
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    Picker(row.name, selection: Binding(get: { Self.level(row.value) }, set: { set(row.id, Double($0) / 2) })) {
                        Text("A lot more").tag(2)
                        Text("More").tag(1)
                        Text("Normal").tag(0)
                        Text("Less").tag(-1)
                        Text("A lot less").tag(-2)
                    }
                }
                .onDelete { places in for i in places { set(rows[i].id, nil) } }
            } header: { Text(title) }
        }
    }
    private static func level(_ value: Double) -> Int { min(2, max(-2, Int((value * 2).rounded()))) }
}

// MARK: - Recap

/// A picture of the user's listening to send to friends.
struct RecapCard: View {
    let title: String
    let stats: ListeningStats
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 2) {
                Text("My \(title) in Music").font(.system(size: 30, weight: .heavy))
                Text("\(spokenLength(stats.seconds)) · \(countOfSongs(stats.different))").font(.system(size: 17, weight: .medium)).opacity(0.85)
            }
            list("Top Songs", stats.topSongs)
            list("Top Artists", stats.topArtists)
            if let genre = stats.topGenres.first { Text("Top genre: \(genre.name)").font(.system(size: 17, weight: .semibold)) }
            Text("Mixdeck").font(.system(size: 14, weight: .bold)).opacity(0.7)
        }
        .foregroundStyle(Color.white)
        .padding(28)
        .frame(width: 390, alignment: .leading)
        .background(LinearGradient(colors: [Color(red: 0.03, green: 0.32, blue: 0.42), Color(red: 0.55, green: 0.2, blue: 0.02)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
    private func list(_ name: String, _ entries: [ListeningStats.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.system(size: 15, weight: .bold)).opacity(0.75)
            ForEach(Array(entries.prefix(5).enumerated()), id: \.offset) { i, entry in
                Text("\(i + 1)  \(entry.name)").font(.system(size: 19, weight: .semibold)).lineLimit(1)
            }
        }
    }

    @MainActor static func share(_ title: String, _ stats: ListeningStats, in app: AppModel) {
        let renderer = ImageRenderer(content: RecapCard(title: title, stats: stats))
        renderer.scale = 3
        if let image = renderer.uiImage { openShareSheet(image, in: app) } else { app.say("The picture couldn’t be made") }
    }
}

// MARK: - Playlist extras

/// Questions about a playlist that need more than a tap.
enum PlaylistPrompt: Equatable { case note(UUID), folder(UUID), cover(UUID) }

/// Pin, folders, copies and the look of a playlist, as menu items.
struct PlaylistTools: View {
    let playlist: Playlist
    @Binding var prompt: PlaylistPrompt?
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        Button(playlist.isPinned ? "Unpin" : "Pin to Top", systemImage: playlist.isPinned ? "pin.slash" : "pin") {
            library.editPlaylist(playlist.id) { $0.isPinned.toggle() }
        }
        Menu("Folder", systemImage: "folder") {
            ForEach(library.folders, id: \.self) { name in
                Button { library.editPlaylist(playlist.id) { $0.folder = name } } label: {
                    if playlist.folder == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            Button("New Folder", systemImage: "folder.badge.plus") { prompt = .folder(playlist.id) }
            if playlist.folder != nil { Button("Take Out of Folder", systemImage: "folder.badge.minus") { library.editPlaylist(playlist.id) { $0.folder = nil } } }
        }
        Button(playlist.note == nil ? "Add a Note" : "Edit Note", systemImage: "note.text") { prompt = .note(playlist.id) }
        Button("Choose Cover", systemImage: "photo") { prompt = .cover(playlist.id) }
        if playlist.cover != nil {
            Button("Remove Cover", systemImage: "photo.badge.minus") {
                CoverStore.remove(playlist.cover)
                library.editPlaylist(playlist.id) { $0.cover = nil }
            }
        }
        Button("Duplicate", systemImage: "plus.square.on.square") { library.duplicatePlaylist(playlist.id); app.say("Made a copy of “\(playlist.name)”") }
        Button("Remove Duplicates", systemImage: "square.stack.3d.down.right") { removeDuplicates() }.disabled(playlist.songIDs.count < 2)
    }

    private func removeDuplicates() {
        let before = playlist.songIDs, id = playlist.id
        let gone = library.removeDuplicates(in: id)
        if gone == 0 { app.say("No duplicates found") }
        else { app.say("Removed \(countOfSongs(gone))") { library.editPlaylist(id) { $0.songIDs = before } } }
    }
}

/// Asks what `PlaylistTools` needs to know.
struct PlaylistPrompts: ViewModifier {
    @Binding var prompt: PlaylistPrompt?
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var text = ""
    @State private var photo: PhotosPickerItem?
    /// The playlist the photo is for, kept after the picker has closed.
    @State private var target: UUID?

    private var notes: Binding<Bool> { Binding(get: { if case .note = prompt { true } else { false } }, set: { if !$0 { prompt = nil } }) }
    private var folders: Binding<Bool> { Binding(get: { if case .folder = prompt { true } else { false } }, set: { if !$0 { prompt = nil } }) }
    private var covers: Binding<Bool> { Binding(get: { if case .cover = prompt { true } else { false } }, set: { if !$0 { prompt = nil } }) }

    func body(content: Content) -> some View {
        content
            .onChange(of: prompt) { _, now in
                switch now {
                case .note(let id): target = id; text = library.playlist(id)?.note ?? ""
                case .folder(let id): target = id; text = ""
                case .cover(let id): target = id
                case nil: break
                }
            }
            .alert("Note", isPresented: notes) {
                TextField("What is this playlist for?", text: $text, axis: .vertical)
                Button("Cancel", role: .cancel) {}
                Button("Save") { edit { $0.note = clean } }
            }
            .alert("New Folder", isPresented: folders) {
                TextField("Name", text: $text)
                Button("Cancel", role: .cancel) {}
                Button("Create") { if let name = clean { edit { $0.folder = name } } }
            }
            .photosPicker(isPresented: covers, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item, let id = target else { return }
                photo = nil
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self), let name = CoverStore.save(data) else { return app.say("That picture couldn’t be used") }
                    CoverStore.remove(library.playlist(id)?.cover)
                    library.editPlaylist(id) { $0.cover = name }
                }
            }
    }

    private var clean: String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(300))
    }
    private func edit(_ change: (inout Playlist) -> Void) { if let target { library.editPlaylist(target, change) } }
}
