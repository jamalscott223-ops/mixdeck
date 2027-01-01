import SwiftUI

/// Opens the share sheet over whatever is on screen. The music carries on.
@MainActor
func openShareSheet(_ item: Any, in app: AppModel) {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard var top = scenes.first(where: { $0.activationState == .foregroundActive })?.keyWindow?.rootViewController else { return }
    while let next = top.presentedViewController { top = next }
    top.present(UIActivityViewController(activityItems: [item], applicationActivities: nil), animated: true)
}

struct PlaylistView: View {
    /// One line in the playlist. An import can hold the same song twice, so the ID also counts repeats.
    private struct Entry: Identifiable { let id: String; let position: Int; let songID: String }

    let id: UUID
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var editing = EditMode.inactive
    /// The entries picked while editing.
    @State private var selection = Set<String>()
    @State private var sort = SongSort.standard
    @State private var naming = false
    @State private var name = ""
    @State private var confirming = false
    @State private var text = ""
    @State private var prompt: PlaylistPrompt?

    private var query: String { text.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        if let playlist = library.playlist(id) { content(playlist) }
        else { ContentUnavailableView("Playlist deleted", systemImage: "music.note.list", description: Text("It’s no longer in your library.")) }
    }

    private func entries(_ p: Playlist) -> [Entry] {
        var seen: [String: Int] = [:]
        let all = p.songIDs.enumerated().map { position, song -> Entry in
            seen[song, default: 0] += 1
            return Entry(id: "\(song)#\(seen[song] ?? 0)", position: position, songID: song)
        }
        guard sort != .standard else { return all }
        return all.sorted { a, b in
            guard let x = library.song(a.songID), let y = library.song(b.songID) else { return false }
            return sort.inOrder(x, y)
        }
    }

    private func matching(_ list: [Entry]) -> [Entry] {
        let q = query
        guard !q.isEmpty else { return list }
        return list.filter { entry in
            guard let song = library.song(entry.songID) else { return false }
            return song.title.localizedStandardContains(q) || song.artist.localizedStandardContains(q)
        }
    }

    private func content(_ p: Playlist) -> some View {
        let list = entries(p), shown = matching(list)
        return List(selection: $selection) {
            if query.isEmpty {
                PlaylistHeader(playlist: p).listRowSeparator(.hidden).selectionDisabled()
                unfinished.selectionDisabled()
                if list.isEmpty { empty.listRowSeparator(.hidden) }
                else if !editing.isEditing { PlayShuffle(ids: list.map(\.songID)).listRowSeparator(.hidden).selectionDisabled() }
            } else if shown.isEmpty {
                ContentUnavailableView.search(text: text).listRowSeparator(.hidden)
            }
            rows(shown, of: list)
        }
        .listStyle(.plain)
        .environment(\.editMode, $editing)
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Find in this playlist")
        .navigationTitle(p.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar(p) }
        .safeAreaInset(edge: .bottom, spacing: 0) { if editing.isEditing { actions(shown) } }
        .modifier(PlaylistPrompts(prompt: $prompt))
        .alert("Rename Playlist", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { library.renamePlaylist(id, to: name) }
        }
        .alert("Delete “\(p.name)”?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Playlist", role: .destructive) { dismiss(); library.deletePlaylist(id) }
        } message: {
            Text("Its songs stay in your library.")
        }
    }

    /// Songs left over from an import that was added before it was finished.
    @ViewBuilder private var unfinished: some View {
        if let job = library.data.imports.first(where: { $0.playlistID == id }) {
            NavigationLink(value: AppModel.Route.importJob(job.id)) {
                Label("\(countOfSongs(job.rows.count)) still to find", systemImage: "square.and.arrow.down").font(.subheadline)
            }
        }
    }

    /// A tap always plays the whole playlist from that song, even when the list is filtered.
    private func rows(_ shown: [Entry], of list: [Entry]) -> some View {
        let canMove = sort == .standard && query.isEmpty
        return ForEach(shown) { entry in
            SongRow(song: library.songOrUnknown(entry.songID), playlist: id) {
                app.play(list.map(\.songID), startingAt: list.firstIndex { $0.id == entry.id } ?? 0)
            }
            .allowsHitTesting(!editing.isEditing)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Remove", systemImage: "minus.circle") { remove([entry.position]) }.tint(.red)
            }
            .moveDisabled(!canMove)
            .tag(entry.id)
        }
        .onMove { source, destination in if canMove { move(from: source, to: destination) } }
    }

    /// What can be done with the picked songs, in the order on screen.
    private func actions(_ shown: [Entry]) -> some View {
        let picked = shown.filter { selection.contains($0.id) }
        return HStack {
            Button { app.playNext(picked.map(\.songID)); finish() } label: { BarLabel(title: "Play Next", symbol: "text.insert") }
            Button { app.addToQueue(picked.map(\.songID)); finish() } label: { BarLabel(title: "Queue", symbol: "text.append") }
            Button(role: .destructive) { remove(Set(picked.map(\.position))); finish() } label: { BarLabel(title: "Remove", symbol: "minus.circle") }
        }
        .disabled(picked.isEmpty)
        .padding(.horizontal, Space.margin).padding(.vertical, 6)
        .background(.bar)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
    private func edit() {
        selection = []
        withAnimation { editing = .active }
    }
    private func finish() {
        selection = []
        withAnimation { editing = .inactive }
    }

    private func move(from source: IndexSet, to destination: Int) {
        library.editPlaylist(id) { $0.songIDs.moveItems(from: source, to: destination) }
    }
    private func remove(_ places: Set<Int>) {
        let before = library.playlist(id)?.songIDs ?? []
        library.editPlaylist(id) { p in
            p.songIDs = p.songIDs.enumerated().filter { !places.contains($0.offset) }.map(\.element)
        }
        app.say("Removed \(countOfSongs(places.count))") { library.editPlaylist(id) { $0.songIDs = before } }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No songs yet", systemImage: "music.note.list")
        } description: {
            Text("Add songs from your library, or use Add to Playlist on any song.")
        } actions: {
            Button("Add Songs") { app.open(.addToPlaylist(id)) }.buttonStyle(.bordered)
        }
    }

    @ToolbarContentBuilder private func toolbar(_ p: Playlist) -> some ToolbarContent {
        if editing.isEditing {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { finish() } }
        } else {
            ToolbarItem(placement: .topBarTrailing) { Button("Add Songs", systemImage: "plus") { app.open(.addToPlaylist(id)) } }
            ToolbarItem(placement: .topBarTrailing) {
                Menu { menu(p) } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Playlist options")
            }
        }
    }

    @ViewBuilder private func menu(_ p: Playlist) -> some View {
        Button("Play Next", systemImage: "text.insert") { app.playNext(p.songIDs) }.disabled(p.songIDs.isEmpty)
        Button("Add to Queue", systemImage: "text.append") { app.addToQueue(p.songIDs) }.disabled(p.songIDs.isEmpty)
        Button("Select Songs", systemImage: "checkmark.circle") { edit() }.disabled(p.songIDs.isEmpty)
        Button("Edit Songs", systemImage: "pencil") {
            sort = .standard   // songs are moved within the saved order
            text = ""
            edit()
        }
        .disabled(p.songIDs.isEmpty)
        SortMenu(sort: $sort, standard: "Playlist Order").pickerStyle(.menu)
        Button("Rename", systemImage: "character.cursor.ibeam") { name = p.name; naming = true }
        PlaylistTools(playlist: p, prompt: $prompt)
        Button("Share as Links", systemImage: "square.and.arrow.up") { openShareSheet(shareText(p), in: app) }.disabled(p.songIDs.isEmpty)
        Divider()
        Button("Delete Playlist", systemImage: "trash", role: .destructive) { confirming = true }
    }

    private func shareText(_ p: Playlist) -> String {
        let lines = library.songs(p.songIDs).map { s in (s.artist.isEmpty ? s.title : "\(s.artist) - \(s.title)") + "\n" + s.watchURL.absoluteString }
        return ([p.name] + lines).joined(separator: "\n\n")
    }
}

private struct PlaylistHeader: View {
    let playlist: Playlist
    @Environment(Library.self) private var library

    private var summary: String {
        let length = library.songs(playlist.songIDs).reduce(0) { $0 + $1.plannedDuration }
        return playlist.songIDs.isEmpty ? countOfSongs(0) : "\(countOfSongs(playlist.songIDs.count)) · \(spokenLength(length).replacingOccurrences(of: ", ", with: " "))"
    }

    var body: some View {
        VStack(spacing: Space.l) {
            Cover(songs: library.songs(Array(playlist.songIDs.prefix(4))), picture: playlist.cover, width: 240)
                .shadow(color: .black.opacity(0.3), radius: 18, y: 8)
            VStack(spacing: 4) {
                Text(playlist.name).font(.title.bold()).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
                Text(summary).font(.subheadline).foregroundStyle(.secondary)
                attribution
                if let note = playlist.note { Text(note).font(.subheadline).multilineTextAlignment(.center).padding(.top, Space.xs) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var attribution: some View {
        if let source = playlist.source {
            if let url = playlist.sourceURL, url.scheme == "https" {
                Link(destination: url) { Label("Imported from \(source)", systemImage: "arrow.up.right.square") }.font(.subheadline).buttonStyle(.borderless)
            } else {
                Text("Imported from \(source)").font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Smart playlists

struct SmartPlaylistView: View {
    let id: UUID
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        if let smart = library.data.smart.first(where: { $0.id == id }) { content(smart) }
        else { ContentUnavailableView("Smart playlist deleted", systemImage: "sparkles") }
    }

    private func content(_ smart: SmartPlaylist) -> some View {
        let songs = smart.songs(from: library.librarySongs)
        return List {
            if !songs.isEmpty {
                PlayShuffle(ids: songs.map(\.id)).listRowSeparator(.hidden)
                ForEach(songs) { song in
                    SongRow(song: song, note: note(song, smart.order)) { app.play(songs.map(\.id), startingAt: songs.firstIndex { $0.id == song.id } ?? 0) }
                }
            }
        }
        .listStyle(.plain)
        .overlay { if songs.isEmpty { empty(smart) } }
        .navigationTitle(smart.name)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Edit Rules", systemImage: "slider.horizontal.3") { app.open(.editSmart(id)) }
                    Button("Play Next", systemImage: "text.insert") { app.playNext(songs.map(\.id)) }.disabled(songs.isEmpty)
                    Button("Add to Queue", systemImage: "text.append") { app.addToQueue(songs.map(\.id)) }.disabled(songs.isEmpty)
                    Button("Save as Playlist", systemImage: "music.note.list") {
                        app.open(.playlist(library.createPlaylist(smart.name, songs: songs.map(\.id))))
                    }
                    .disabled(songs.isEmpty)
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("Smart playlist options")
            }
        }
    }

    private func note(_ song: Song, _ order: SmartPlaylist.Order) -> String? {
        switch order {
        case .mostPlayed: song.playCount == 1 ? "1 play" : "\(song.playCount) plays"
        case .notPlayedLately: song.lastPlayed.map { "Played \($0.formatted(.relative(presentation: .named)))" }
        case .recentlyAdded, .neverPlayed: nil
        }
    }

    private func emptyReason(_ order: SmartPlaylist.Order) -> String {
        switch order {
        case .mostPlayed: "Songs appear here once you’ve played them."
        case .notPlayedLately: "Songs appear here two weeks after you last played them."
        case .recentlyAdded, .neverPlayed: "No songs in your library match these rules."
        }
    }

    private func empty(_ smart: SmartPlaylist) -> some View {
        ContentUnavailableView {
            Label("Nothing fits yet", systemImage: smart.order.symbol)
        } description: {
            Text(emptyReason(smart.order))
        } actions: {
            Button("Edit Rules") { app.open(.editSmart(id)) }.buttonStyle(.bordered)
        }
    }
}

struct SmartEditor: View {
    let id: UUID
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var confirming = false

    var body: some View {
        if let smart = library.data.smart.first(where: { $0.id == id }) { form(smart) }
        else { ContentUnavailableView("Smart playlist deleted", systemImage: "sparkles") }
    }

    private func edit(_ change: (inout SmartPlaylist) -> Void) {
        guard let i = library.data.smart.firstIndex(where: { $0.id == id }) else { return }
        change(&library.data.smart[i])
    }
    private func binding<T>(_ smart: SmartPlaylist, _ key: WritableKeyPath<SmartPlaylist, T>) -> Binding<T> {
        Binding(get: { library.data.smart.first { $0.id == id }?[keyPath: key] ?? smart[keyPath: key] }, set: { v in edit { $0[keyPath: key] = v } })
    }

    private func form(_ smart: SmartPlaylist) -> some View {
        Form {
            Section("Name") { TextField("Name", text: binding(smart, \.name)) }
            Section("Songs") {
                Picker("Show", selection: binding(smart, \.order)) { ForEach(SmartPlaylist.Order.allCases) { Text($0.label).tag($0) } }
                Toggle("Liked songs only", isOn: binding(smart, \.likedOnly))
                Stepper("Up to \(smart.limit) songs", value: binding(smart, \.limit), in: 10...200, step: 10)
            }
            GenreSection(genre: binding(smart, \.genre), footer: "Leave empty for any genre.")
            energy(smart)
            Section {
                LabeledContent("Songs that fit now", value: "\(smart.songs(from: library.librarySongs).count)")
                Button("Delete Smart Playlist", role: .destructive) { confirming = true }
            }
        }
        .navigationTitle("Edit Smart Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { edit { $0.name = Library.clean($0.name, fallback: "Smart Playlist") } }
        .alert("Delete “\(smart.name)”?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Smart Playlist", role: .destructive) {
                app.paths[app.tab]?.removeAll { $0 == .smart(id) || $0 == .editSmart(id) }
                library.data.smart.removeAll { $0.id == id }
            }
        }
    }

    private func energy(_ smart: SmartPlaylist) -> some View {
        Section {
            Stepper(value: Binding(get: { smart.minEnergy }, set: { v in edit { $0.minEnergy = v; $0.maxEnergy = max(v, $0.maxEnergy) } }), in: 1...5) {
                LabeledContent("Lowest") { EnergyMeter(level: smart.minEnergy) }
            }
            Stepper(value: Binding(get: { smart.maxEnergy }, set: { v in edit { $0.maxEnergy = v; $0.minEnergy = min(v, $0.minEnergy) } }), in: 1...5) {
                LabeledContent("Highest") { EnergyMeter(level: smart.maxEnergy) }
            }
        } header: {
            Text("Energy")
        } footer: {
            Text(smart.minEnergy > 1 || smart.maxEnergy < 5 ? "Songs without an energy level are left out." : "Any energy.")
        }
    }
}

/// A genre field with the genres already in the library one tap away.
private struct GenreSection: View {
    @Binding var genre: String
    let footer: String
    @Environment(Library.self) private var library

    private var known: [String] { Set(library.librarySongs.compactMap(\.genre).filter { !$0.isEmpty }).sorted() }

    var body: some View {
        let options = known
        Section {
            HStack {
                TextField("Genre", text: $genre).autocorrectionDisabled()
                if !options.isEmpty {
                    Menu { ForEach(options, id: \.self) { g in Button(g.capitalized) { genre = g } } } label: { Image(systemName: "chevron.up.chevron.down").controlTarget() }
                        .accessibilityLabel("Choose from your genres")
                }
            }
        } header: {
            Text("Genre")
        } footer: {
            Text(footer)
        }
    }
}

// MARK: Stats

struct StatsView: View {
    enum Span: String, CaseIterable, Identifiable { case week = "Week", month = "Month", year = "Year", all = "All"; var id: Self { self } }
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var span = Span.week

    private var stats: ListeningStats {
        let part: Calendar.Component? = span == .week ? .weekOfYear : span == .month ? .month : span == .year ? .year : nil
        let start = part.flatMap { Calendar.current.dateInterval(of: $0, for: Date())?.start }
        return ListeningStats(events: library.data.plays, songs: library.data.songs, since: start)
    }

    var body: some View {
        let now = stats
        List {
            Picker("Period", selection: $span) { ForEach(Span.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            if now.plays == 0 {
                ContentUnavailableView(span == .all ? "No listening yet" : "Nothing played this \(span.rawValue.lowercased())", systemImage: "chart.bar", description: Text("Your top songs and artists show up here after you listen in Mixdeck."))
                    .listRowBackground(Color.clear)
            } else {
                summary(now)
                if !now.topSongs.isEmpty { songs(now.topSongs) }
                if !now.topArtists.isEmpty { artists(now.topArtists) }
                if !now.topGenres.isEmpty {
                    Section("Top Genres") { ForEach(Array(now.topGenres.enumerated()), id: \.element.id) { i, entry in RankRow(rank: i + 1, entry: entry) } }
                }
            }
        }
        .navigationTitle("Your Stats")
        .toolbar {
            Button("Share Recap", systemImage: "square.and.arrow.up") { RecapCard.share(recapName, now, in: app) }.disabled(now.plays == 0)
        }
    }

    private var recapName: String {
        switch span {
        case .week: "Week"
        case .month: Date().formatted(.dateTime.month(.wide))
        case .year: Date().formatted(.dateTime.year())
        case .all: "Life"
        }
    }

    private func summary(_ s: ListeningStats) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(spokenLength(s.seconds)).font(.largeTitle.bold())
                Text("listened, \(s.plays == 1 ? "1 play" : "\(s.plays) plays")").foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            LabeledContent("Different songs", value: s.different.formatted())
            LabeledContent("Days in a row", value: s.streak.formatted())
        } footer: {
            Text("Tap a song or an artist to play it. Counts only what you play in Mixdeck. It never leaves your iPhone unless you export a backup.")
        }
    }

    private func songs(_ list: [ListeningStats.Entry]) -> some View {
        Section("Top Songs") {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, entry in
                Button { app.play(list.map(\.id), startingAt: i) } label: { RankRow(rank: i + 1, entry: entry, song: library.song(entry.id)) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Plays your top songs from here")
            }
        }
    }
    private func artists(_ list: [ListeningStats.Entry]) -> some View {
        Section("Top Artists") {
            ForEach(Array(list.enumerated()), id: \.element.id) { i, entry in
                Button { playArtist(entry) } label: { RankRow(rank: i + 1, entry: entry) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Plays this artist’s songs from your library")
            }
        }
    }
    private func playArtist(_ entry: ListeningStats.Entry) {
        let ids = library.librarySongs.filter { $0.artist.lowercased() == entry.id }.map(\.id)
        if ids.isEmpty { app.say("No songs by \(entry.name) in your library") } else { app.play(ids, shuffled: true) }
    }
}

private struct RankRow: View {
    let rank: Int
    let entry: ListeningStats.Entry
    var song: Song?
    var body: some View {
        HStack(spacing: 12) {
            Text(rank, format: .number).font(.headline).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 24, alignment: .leading)
            if let song { SquareArt(song: song, size: 48) }
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name).lineLimit(2)
                if !entry.detail.isEmpty { Text(entry.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 1) {
                Text(spokenLength(entry.seconds)).font(.subheadline).monospacedDigit()
                Text(entry.plays == 1 ? "1 play" : "\(entry.plays) plays").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: Song details

struct SongDetails: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var title = ""
    @State private var artist = ""
    @State private var genre = ""
    @State private var loadedGenre = ""
    @State private var isLoaded = false

    var body: some View {
        if let song = library.song(id) { form(song) }
        else { ContentUnavailableView("Song not found", systemImage: "music.note") }
    }

    private func form(_ song: Song) -> some View {
        Form {
            Section {
                SquareArt(song: song, size: 220).frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            Section("Song") {
                LabeledContent("Title") { TextField("Title", text: $title, axis: .vertical).multilineTextAlignment(.trailing) }
                LabeledContent("Artist") { TextField("Artist", text: $artist).multilineTextAlignment(.trailing) }
            }
            GenreSection(genre: $genre, footer: "Auto DJ sections and smart playlists can filter by genre.")
            energy(song)
            facts(song)
            Section {
                Link(destination: song.watchURL) { Label(song.isOnSoundCloud ? "Open in SoundCloud" : "Open in YouTube", systemImage: "arrow.up.right.square") }
                if song.unplayable {
                    Button("Try Playing Again", systemImage: "arrow.clockwise") { library.edit(id) { $0.unplayable = false }; app.play([id]) }
                }
            } footer: {
                if song.unplayable { Text(song.isOnSoundCloud ? "SoundCloud didn’t play this song last time." : "YouTube didn’t allow this video outside its own app last time.") }
            }
        }
        .navigationTitle("Song Details")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !isLoaded else { return }
            isLoaded = true
            title = song.title; artist = song.artist; genre = song.genre ?? ""; loadedGenre = genre
        }
        .onSubmit(commit)
        .onDisappear(perform: commit)
    }

    private func energy(_ song: Song) -> some View {
        Section {
            Picker("Energy", selection: Binding(get: { song.energy }, set: { v in library.edit(id) { $0.energy = v } })) {
                Text("Not set").tag(Int?.none)
                ForEach(1...5, id: \.self) { n in Text(Self.energyName(n)).tag(Int?.some(n)) }
            }
        } footer: {
            Text("Auto DJ uses this to fit songs to sections. It starts as an estimate from the genre.")
        }
    }
    private static func energyName(_ n: Int) -> String { ["1, calm", "2, easy", "3, steady", "4, lively", "5, intense"][n - 1] }

    private func facts(_ song: Song) -> some View {
        Section("Listening") {
            LabeledContent("Plays", value: "\(song.playCount)")
            if let last = song.lastPlayed { LabeledContent("Last played", value: last.formatted(date: .abbreviated, time: .omitted)) }
            if let length = song.duration { LabeledContent("Length", value: clock(length)) }
            LabeledContent("Auto DJ", value: tasteName(song.taste))
            if song.taste != 0 { Button("Forget Preference for This Song") { library.edit(id) { $0.taste = 0 } } }
        }
    }

    private func tasteName(_ taste: Int) -> String { taste > 0 ? "Plays it more" : taste < 0 ? "Plays it less" : "No preference" }

    private func commit() {
        guard isLoaded else { return }
        library.edit(id) { s in
            s.title = Library.clean(title, fallback: s.title)
            s.artist = Library.clean(artist, fallback: s.artist)
            // A genre looked up while this screen was open is kept unless the user changed the field.
            guard genre != loadedGenre else { return }
            let g = genre.trimmingCharacters(in: .whitespacesAndNewlines)
            s.genre = g.isEmpty ? nil : g
        }
    }
}
