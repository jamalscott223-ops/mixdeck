import SwiftUI

func countOfSongs(_ n: Int) -> String { n == 1 ? "1 song" : "\(n.formatted()) songs" }

/// How the playlists on the Playlists screen are ordered.
enum PlaylistSort: String, CaseIterable, Identifiable {
    case recent = "Recently Added", name = "Name", size = "Most Songs"
    var id: Self { self }
    func sorted(_ all: [Playlist]) -> [Playlist] {
        switch self {
        case .recent: all
        case .name: all.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size: all.sorted { $0.songIDs.count > $1.songIDs.count }
        }
    }
}

/// The user's own music and listening. Playlists have a tab of their own.
struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        List {
            Section("Your Music") {
                link(.songs, "Songs", "music.note", count: library.data.library.count)
                link(.liked, "Liked", "heart", count: library.liked.count)
                link(.artists, "Artists and Genres", "music.mic", count: nil)
            }
            Section("Your Listening") {
                link(.history, "History", "clock", count: nil)
                link(.stats, "Your Stats", "chart.bar", count: nil)
            }
        }
        .listStyle(.plain)
        .headerProminence(.increased)
        .navigationTitle("Library")
        .toolbar { Button("Settings", systemImage: "gearshape") { app.open(.settings) } }
    }

    private func link(_ route: AppModel.Route, _ title: String, _ symbol: String, count: Int?) -> some View {
        NavigationLink(value: route) {
            HStack {
                Label { Text(title) } icon: { Image(systemName: symbol).foregroundStyle(.accent) }
                Spacer()
                if let count { Text(count, format: .number).foregroundStyle(.secondary).accessibilityLabel(countOfSongs(count)) }
            }
            .frame(minHeight: 44)
        }
    }
}

struct PlaylistsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @AppStorage("playlistSort") private var sort = PlaylistSort.recent
    @State private var find = ""
    @State private var naming = false
    @State private var name = ""
    @State private var renaming: Playlist?
    @State private var deleting: Playlist?
    @State private var deletingSmart: SmartPlaylist?
    @State private var discarding: ImportJob?
    @State private var prompt: PlaylistPrompt?

    private var isNew: Bool { library.data.playlists.isEmpty && library.data.imports.isEmpty }

    var body: some View {
        list
            .navigationTitle("Playlists")
            .toolbar { toolbar }
            .modifier(PlaylistPrompts(prompt: $prompt))
            .alert("New Playlist", isPresented: $naming) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Create") { app.open(.playlist(library.createPlaylist(name))) }
            }
            .alert("Rename Playlist", isPresented: isPresent($renaming), presenting: renaming) { p in
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { library.renamePlaylist(p.id, to: name) }
            }
            .alert("Delete “\(deleting?.name ?? "")”?", isPresented: isPresent($deleting), presenting: deleting) { p in
                Button("Cancel", role: .cancel) {}
                Button("Delete Playlist", role: .destructive) { library.deletePlaylist(p.id) }
            } message: { _ in
                Text("Its songs stay in your library.")
            }
    }

    private var list: some View {
        List {
            if !library.data.imports.isEmpty { imports }
            if isNew {
                ImportCard()
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowSeparator(.hidden)
                Button(action: newPlaylist) { Label("New Playlist", systemImage: "plus") }.buttonStyle(QuietButtonStyle())
                    .listRowSeparator(.hidden)
            } else {
                actions.listRowSeparator(.hidden)
            }
            if !library.data.playlists.isEmpty { playlists }
            if !library.data.playlists.isEmpty || !library.data.library.isEmpty { smart }
        }
        .listStyle(.plain)
        .headerProminence(.increased)
        .scrollDismissesKeyboard(.immediately)
        .alert("Delete “\(deletingSmart?.name ?? "")”?", isPresented: isPresent($deletingSmart), presenting: deletingSmart) { s in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { library.data.smart.removeAll { $0.id == s.id } }
        } message: { _ in
            Text("Its songs stay in your library.")
        }
        .alert("Delete this import?", isPresented: isPresent($discarding), presenting: discarding) { job in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { MatchRunner.pause(job.id); library.deleteJob(job.id) }
        } message: { _ in
            Text("The matches found so far will be lost.")
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Section {
                    Button("New Playlist", systemImage: "plus", action: newPlaylist)
                    Button("New Smart Playlist", systemImage: "sparkles", action: newSmart)
                }
                Section {
                    Button("Add from Spotify", systemImage: "waveform.circle") { app.openImport() }
                    Button("Add from YouTube", systemImage: "play.rectangle") { app.openImport() }
                    Button("Add from Musi", systemImage: "music.note") { app.openImport() }
                    Button("Add from Another App", systemImage: "square.and.arrow.down") { app.openImport() }
                    Button("Import a File", systemImage: "doc") { app.wantsFile = true; app.openImport() }
                }
                if library.data.playlists.count > 1 {
                    Picker(selection: $sort) {
                        ForEach(PlaylistSort.allCases) { Text($0.rawValue).tag($0) }
                    } label: { Label("Sort Playlists", systemImage: "arrow.up.arrow.down") }
                    .pickerStyle(.menu)
                }
            } label: { Image(systemName: "plus") }
            .accessibilityLabel("Add")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Settings", systemImage: "gearshape") { app.open(.settings) }
        }
    }

    private func newPlaylist() { name = ""; naming = true }
    private func newSmart() {
        let new = SmartPlaylist(name: "New Smart Playlist", order: .recentlyAdded)
        library.data.smart.append(new)
        app.open(.editSmart(new.id))
    }

    private var imports: some View {
        Section("Imports in Progress") {
            ForEach(library.data.imports) { job in
                NavigationLink(value: AppModel.Route.importJob(job.id)) { ImportJobRow(job: job, isMatching: app.matching.contains(job.id)) }
                    .swipeActions(allowsFullSwipe: false) { Button("Delete", systemImage: "trash") { discarding = job }.tint(.red) }
            }
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.m) { importButton; newButton }
            VStack(spacing: Space.m) { importButton; newButton }
        }
    }
    private var importButton: some View {
        // Short enough to fit beside the other one.
        Button { app.openImport() } label: { Label("Import", systemImage: "square.and.arrow.down") }.buttonStyle(BigButtonStyle())
            .accessibilityLabel("Import Playlist")
    }
    private var newButton: some View {
        Button(action: newPlaylist) { Label("New Playlist", systemImage: "plus") }.buttonStyle(QuietButtonStyle())
    }

    private var shownPlaylists: [Playlist] {
        let q = find.trimmingCharacters(in: .whitespaces)
        let all = library.data.playlists
        let list = sort.sorted(q.isEmpty ? all : all.filter { $0.name.localizedStandardContains(q) })
        return list.filter(\.isPinned) + list.filter { !$0.isPinned }
    }

    private var playlists: some View {
        let shown = shownPlaylists
        return Section("Your Playlists") {
            if library.data.playlists.count > 8 || !find.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Find a playlist", text: $find).autocorrectionDisabled().submitLabel(.done)
                    if !find.isEmpty {
                        Button { find = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).controlTarget() }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Clear")
                    }
                }
                .frame(minHeight: 44)
            }
            if shown.isEmpty {
                Text("No playlist has “\(find)” in its name.").foregroundStyle(.secondary)
            }
            // Pinned playlists stay at the top, also those in a folder. A search looks through everything.
            ForEach(shown.filter { !find.isEmpty || $0.isPinned || $0.folder == nil }) { p in playlistLink(p) }
            if find.isEmpty {
                ForEach(library.folders, id: \.self) { name in
                    let inside = shown.filter { $0.folder == name && !$0.isPinned }
                    if !inside.isEmpty {
                        DisclosureGroup { ForEach(inside) { p in playlistLink(p) } } label: {
                            Label { Text(name) } icon: { Image(systemName: "folder").foregroundStyle(.accent) }.frame(minHeight: 44)
                        }
                    }
                }
            }
        }
    }

    private func rename(_ p: Playlist) { name = p.name; renaming = p }

    private func playlistLink(_ p: Playlist) -> some View {
        NavigationLink(value: AppModel.Route.playlist(p.id)) { PlaylistRow(playlist: p) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Delete", systemImage: "trash") { deleting = p }.tint(.red)
                Button("Rename", systemImage: "pencil") { rename(p) }
            }
            .swipeActions(edge: .leading) {
                Button("Queue", systemImage: "text.append") { app.addToQueue(p.songIDs) }.tint(.accent).disabled(p.songIDs.isEmpty)
                Button("Play Next", systemImage: "text.insert") { app.playNext(p.songIDs) }.tint(.gray).disabled(p.songIDs.isEmpty)
                Button(p.isPinned ? "Unpin" : "Pin", systemImage: p.isPinned ? "pin.slash" : "pin") { library.editPlaylist(p.id) { $0.isPinned.toggle() } }.tint(.dj)
            }
            .contextMenu {
                Button("Play", systemImage: "play") { app.play(p.songIDs) }.disabled(p.songIDs.isEmpty)
                Button("Shuffle", systemImage: "shuffle") { app.play(p.songIDs, shuffled: true) }.disabled(p.songIDs.isEmpty)
                Button("Play Next", systemImage: "text.insert") { app.playNext(p.songIDs) }.disabled(p.songIDs.isEmpty)
                Button("Add to Queue", systemImage: "text.append") { app.addToQueue(p.songIDs) }.disabled(p.songIDs.isEmpty)
                Button("Rename", systemImage: "pencil") { rename(p) }
                PlaylistTools(playlist: p, prompt: $prompt)
                Button("Delete Playlist", systemImage: "trash", role: .destructive) { deleting = p }
            }
    }

    private var smart: some View {
        Section {
            ForEach(library.data.smart) { s in
                NavigationLink(value: AppModel.Route.smart(s.id)) { SmartRow(smart: s) }
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Delete", systemImage: "trash") { deletingSmart = s }.tint(.red)
                        Button("Edit", systemImage: "slider.horizontal.3") { app.open(.editSmart(s.id)) }
                    }
            }
            Button(action: newSmart) { Label("New Smart Playlist", systemImage: "plus").frame(minHeight: 32) }
        } header: {
            Text("Smart Playlists")
        } footer: {
            Text("These fill themselves as you listen.")
        }
    }
}

private struct SmartRow: View {
    let smart: SmartPlaylist
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(smart.name).lineLimit(2)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: smart.order.symbol).foregroundStyle(.accent) }
        .accessibilityElement(children: .combine)
    }
    private var detail: String {
        var parts = [smart.order.label]
        if smart.likedOnly { parts.append("liked") }
        if !smart.genre.isEmpty { parts.append(smart.genre) }
        return parts.joined(separator: " · ")
    }
}

private struct PlaylistRow: View {
    let playlist: Playlist
    @Environment(Library.self) private var library
    var body: some View {
        HStack(spacing: 12) {
            Cover(songs: library.songs(Array(playlist.songIDs.prefix(4))), picture: playlist.cover, width: 64)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.xs) {
                    Text(playlist.name).fontWeight(.medium).lineLimit(2)
                    if playlist.isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.accent).accessibilityLabel("Pinned") }
                }
                Text([countOfSongs(playlist.songIDs.count), playlist.source].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct ImportJobRow: View {
    let job: ImportJob
    let isMatching: Bool

    private var detail: String {
        let waiting = job.count(.waiting), review = job.count(.review), missing = job.count(.missing)
        if isMatching, waiting > 0 { return "Matching, \(waiting) left" }
        var parts: [String] = []
        if waiting > 0 { parts.append("\(waiting) not matched yet") }
        if review > 0 { parts.append("\(review) to check") }
        if missing > 0 { parts.append("\(missing) not found") }
        return parts.isEmpty ? "Ready to add" : parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(job.name).fontWeight(.medium).lineLimit(2)
            if !job.isMatchingDone {
                ProgressView(value: Double(job.rows.count - job.count(.waiting)), total: Double(max(1, job.rows.count))).accessibilityHidden(true)
            }
            Text("\(job.source) · \(detail)").font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// Ways to look at a list of songs. Sorting never changes the saved order.
enum SongSort: String, CaseIterable, Identifiable {
    case standard, title, artist, plays, recent, length
    var id: Self { self }
    func label(standard name: String) -> String {
        switch self {
        case .standard: name
        case .title: "Title"
        case .artist: "Artist"
        case .plays: "Most Played"
        case .recent: "Last Played"
        case .length: "Length"
        }
    }
    func inOrder(_ a: Song, _ b: Song) -> Bool {
        switch self {
        case .standard: false
        case .title: a.title.localizedStandardCompare(b.title) == .orderedAscending
        case .artist: a.artist.localizedStandardCompare(b.artist) == .orderedAscending
        case .plays: a.playCount > b.playCount
        case .recent: (a.lastPlayed ?? .distantPast) > (b.lastPlayed ?? .distantPast)
        case .length: (a.duration ?? 0) < (b.duration ?? 0)
        }
    }
}

struct SortMenu: View {
    @Binding var sort: SongSort
    let standard: String
    var body: some View {
        Picker(selection: $sort) {
            ForEach(SongSort.allCases) { Text($0.label(standard: standard)).tag($0) }
        } label: { Label("Sort By", systemImage: "arrow.up.arrow.down") }
    }
}

struct SongsView: View {
    enum Kind { case all, liked, history }
    let kind: Kind
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var text = ""
    @State private var sort = SongSort.standard
    @State private var editing = EditMode.inactive
    @State private var selection = Set<String>()
    /// Songs waiting for the user to confirm.
    @State private var leaving = Set<String>()
    @State private var confirming = false
    @State private var clearing = false

    private var title: String { kind == .all ? "Songs" : kind == .liked ? "Liked" : "History" }
    private var source: [Song] { kind == .all ? library.librarySongs : kind == .liked ? library.liked : library.recent }
    private var shown: [Song] {
        let q = text.trimmingCharacters(in: .whitespaces)
        let found = q.isEmpty ? source : source.filter { $0.title.localizedStandardContains(q) || $0.artist.localizedStandardContains(q) }
        return sort == .standard ? found : found.sorted(by: sort.inOrder)
    }

    var body: some View {
        let songs = shown
        List(selection: $selection) {
            if !songs.isEmpty, !editing.isEditing {
                PlayShuffle(ids: songs.map(\.id)).listRowSeparator(.hidden).selectionDisabled()
            }
            ForEach(songs) { song in
                SongRow(song: song) { play(song, in: songs) }
                    .allowsHitTesting(!editing.isEditing)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(removeWord, systemImage: kind == .liked ? "heart.slash" : "trash") { askToRemove([song.id]) }.tint(.red)
                    }
                    .tag(song.id)
            }
        }
        .listStyle(.plain)
        .overlay { if songs.isEmpty { empty } }
        .environment(\.editMode, $editing)
        .navigationTitle(title)
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Filter by title or artist")
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom, spacing: 0) { if editing.isEditing { actions } }
        .alert("\(removeLabel): \(countOfSongs(leaving.count))?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button(removeLabel, role: .destructive) { remove() }
        } message: { Text(removeNote) }
        .alert("Clear your history?", isPresented: $clearing) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { library.data.history = [] }
        } message: { Text("Your play counts and stats stay.") }
    }

    private func play(_ song: Song, in songs: [Song]) {
        app.play(songs.map(\.id), startingAt: songs.firstIndex { $0.id == song.id } ?? 0)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                SortMenu(sort: $sort, standard: kind == .history ? "Recently Played" : "Recently Added").pickerStyle(.inline)
                Button("Save as Playlist", systemImage: "music.note.list") {
                    let ids = shown.map(\.id)
                    library.save(ids)
                    app.open(.playlist(library.createPlaylist(text.isEmpty ? title : text, songs: ids)))
                }
                .disabled(shown.isEmpty)
                if kind == .history { Button("Clear History", systemImage: "trash", role: .destructive) { clearing = true }.disabled(source.isEmpty) }
            } label: { Image(systemName: "arrow.up.arrow.down") }
            .accessibilityLabel("Sort")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button(editing.isEditing ? "Done" : "Select") {
                withAnimation { editing = editing.isEditing ? .inactive : .active }
                selection = []
            }
            .disabled(source.isEmpty)
        }
    }

    @ViewBuilder private var empty: some View {
        if !source.isEmpty { ContentUnavailableView.search(text: text) }
        else {
            switch kind {
            case .all: ContentUnavailableView("No songs yet", systemImage: "music.note", description: Text("Songs you add or import show up here."))
            case .liked: ContentUnavailableView("No liked songs", systemImage: "heart", description: Text("Tap the heart in Now Playing to keep a song here."))
            case .history: ContentUnavailableView("Nothing played yet", systemImage: "clock", description: Text("Songs you play show up here."))
            }
        }
    }

    // MARK: Selection

    /// Keeps the order on screen rather than the order of tapping.
    private var picked: [String] { shown.map(\.id).filter(selection.contains) }

    private var actions: some View {
        HStack {
            Menu {
                Button("New Playlist", systemImage: "plus") {
                    let ids = picked
                    library.save(ids)
                    finish()
                    app.open(.playlist(library.createPlaylist("New Playlist", songs: ids)))
                }
                ForEach(library.data.playlists) { p in
                    Button(p.name) { library.save(picked); library.add(picked, to: p.id); app.say("Added to \(p.name)"); finish() }
                }
            } label: { BarLabel(title: "Playlist", symbol: "music.note.list") }
            Button { app.playNext(picked); finish() } label: { BarLabel(title: "Play Next", symbol: "text.insert") }
            Button { app.addToQueue(picked); finish() } label: { BarLabel(title: "Queue", symbol: "text.append") }
            Button(role: .destructive) { askToRemove(Set(picked)) } label: { BarLabel(title: removeWord, symbol: "trash") }
        }
        .disabled(selection.isEmpty)
        .padding(.horizontal, 20).padding(.vertical, 6)
        .background(.bar)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var removeLabel: String { kind == .all ? "Remove from Library" : kind == .liked ? "Unlike" : "Remove from History" }
    private var removeWord: String { kind == .liked ? "Unlike" : "Remove" }
    private var removeNote: String {
        switch kind {
        case .all: "Playlists keep their songs."
        case .liked: "Unliked songs stay in your library."
        case .history: "Your play counts and stats stay."
        }
    }
    private func askToRemove(_ ids: Set<String>) {
        leaving = ids
        confirming = true
    }
    private func remove() {
        let ids = leaving
        switch kind {
        case .all: library.unsave(ids)
        case .liked: for id in ids { library.edit(id) { $0.liked = false } }
        case .history: library.data.history.removeAll { ids.contains($0) }
        }
        finish()
    }
    private func finish() {
        selection = []
        withAnimation { editing = .inactive }
    }
}

/// Chooses several library songs for a playlist or a set.
struct SongPicker: View {
    let title: String
    let add: (AppModel, [String]) -> Void
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var picked: [String] = []

    private var shown: [Song] {
        let q = text.trimmingCharacters(in: .whitespaces)
        return library.librarySongs.filter { !$0.unplayable && (q.isEmpty || $0.title.localizedStandardContains(q) || $0.artist.localizedStandardContains(q)) }
    }

    var body: some View {
        let songs = shown, chosen = Set(picked)
        List(songs) { song in row(song, isOn: chosen.contains(song.id)) }
            .listStyle(.plain)
            .overlay {
                if songs.isEmpty {
                    if text.isEmpty { ContentUnavailableView("No songs to add", systemImage: "music.note", description: Text("Import a playlist or add songs from Search first.")) }
                    else { ContentUnavailableView.search(text: text) }
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Filter your library")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.isEmpty ? "Add" : "Add \(picked.count)") { add(app, picked); dismiss() }.disabled(picked.isEmpty)
                }
            }
    }

    private func row(_ song: Song, isOn: Bool) -> some View {
        Button {
            if isOn { picked.removeAll { $0 == song.id } } else { picked.append(song.id) }
        } label: {
            HStack(spacing: 12) {
                SquareArt(song: song, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title).lineLimit(2)
                    Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(isOn ? AnyShapeStyle(.accent) : AnyShapeStyle(.tertiary))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(song.title), \(song.artist)")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}
