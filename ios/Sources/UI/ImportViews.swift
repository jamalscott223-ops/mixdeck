import SwiftUI
import UniformTypeIdentifiers

private extension AppModel {
    /// Swaps one screen for another wherever it is open, so Back skips finished steps. False if it is no longer open.
    @discardableResult
    func replace(_ old: Route, with new: Route) -> Bool {
        for (tab, path) in paths {
            guard let i = path.lastIndex(of: old) else { continue }
            paths[tab] = Array(path.prefix(i)) + [new]
            return true
        }
        return false
    }
}

// MARK: - Paste a link

struct ImportView: View {
    enum Phase: Equatable { case idle, loading, failed(AppError) }
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var text = ""
    @State private var phase = Phase.idle
    @State private var task: Task<Void, Never>?
    @State private var showsList = false
    @State private var list = ""

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                linkSection
                statusSection { showsList = true; withAnimation { scroll.scrollTo("songList", anchor: .top) } }
                unfinished
                songList
                supported
            }
        }
        .navigationTitle("Import Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: takeIncoming)
        .onChange(of: app.incomingLink?.text) { takeIncoming() }
        .onChange(of: text) { if case .failed = phase { phase = .idle } }
    }

    private var linkSection: some View {
        Section {
            TextField("Paste a playlist link", text: $text)
                .font(.title3)
                .padding(.vertical, 10)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .onSubmit(start)
                .disabled(phase == .loading)
                .accessibilityIdentifier("importField")
            PasteButton(supportedContentTypes: [.url, .plainText], payloadAction: paste)
                .buttonBorderShape(.roundedRectangle)
                .disabled(phase == .loading)
            Button("Import", action: start)
                .buttonStyle(BigButtonStyle())
                .disabled(phase == .loading || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("importButton")
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
        } footer: {
            Text("In the other app, open the playlist, tap Share, then Copy Link.")
        }
    }

    @ViewBuilder private func statusSection(openList: @escaping () -> Void) -> some View {
        switch phase {
        case .idle: EmptyView()
        case .loading:
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Reading the playlist")
                    Spacer()
                    Button("Cancel") { task?.cancel(); phase = .idle }.buttonStyle(.borderless)
                }
            }
        case .failed(.needsSpotifySignIn): Section { signIn }
        case .failed(.unsupported(let service)): Section { unsupported(service, openList: openList) }
        case .failed(let error): Section { ProblemView(error: error, retry: start) }
        }
    }

    private var signIn: some View {
        ContentUnavailableView {
            Label(AppError.needsSpotifySignIn.title, systemImage: "lock")
        } description: {
            Text(AppError.needsSpotifySignIn.errorDescription ?? "")
        } actions: {
            Button("Sign In to Spotify", action: signInThenRetry).buttonStyle(.borderedProminent)
        }
    }

    private func unsupported(_ service: UnsupportedService, openList: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(AppError.unsupported(service).title, systemImage: "link")
        } description: {
            Text("\(service.reason)\n\n\(service.alternative)")
        } actions: {
            if service != .spotifyOther { Button("Paste a Song List", action: openList).buttonStyle(.borderedProminent) }
        }
    }

    @ViewBuilder private var unfinished: some View {
        if !library.data.imports.isEmpty {
            Section("Unfinished Imports") {
                ForEach(library.data.imports) { job in
                    Button { app.open(.importJob(job.id)) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.name).foregroundStyle(.primary)
                            Text(job.isMatchingDone ? "Ready to review" : "\(job.rows.count - job.count(.waiting)) of \(job.rows.count) checked")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var songList: some View {
        Section {
            DisclosureGroup("Paste a song list instead", isExpanded: $showsList) {
                TextField("Artist - Title, one song per line", text: $list, axis: .vertical)
                    .lineLimit(5...12)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Song list")
                Button("Import Song List", action: importList).disabled(TextList.parse(list).isEmpty)
            }
        }
        .id("songList")
    }

    private var supported: some View {
        Section("Which Links Work") {
            support("checkmark.circle", "YouTube and YouTube Music", "Public and unlisted playlists. No setup.")
            support("key", "Spotify", "Playlists made by people. Needs a one-time setup with a Premium account. Playlists made by Spotify are blocked.")
            support("xmark.circle", "Musi, Demus, Apple Music, SoundCloud, Deezer, TIDAL, Amazon Music", "Their links can’t be read. Paste the songs as a list instead.")
        }
    }

    private func support(_ symbol: String, _ name: String, _ detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: symbol).foregroundStyle(.secondary) }
        .accessibilityElement(children: .combine)
    }

    // MARK: Actions

    private func takeIncoming() {
        guard let incoming = app.incomingLink else { return }
        app.incomingLink = nil
        task?.cancel()
        text = incoming.text
        phase = .idle
        if incoming.startNow { start() }
    }

    private func paste(_ providers: [NSItemProvider]) {
        guard let p = providers.first else { return }
        if p.canLoadObject(ofClass: URL.self) {
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                guard let link = url?.absoluteString else { return }
                Task { @MainActor in use(link) }
            }
        } else {
            _ = p.loadObject(ofClass: String.self) { string, _ in
                guard let string else { return }
                Task { @MainActor in use(string) }
            }
        }
    }

    private func use(_ pasted: String) {
        text = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        start()
    }

    private func start() {
        task?.cancel()
        guard let link = ImportLink.parse(text) else { phase = .failed(.invalidLink); return }
        phase = .loading
        task = Task {
            do {
                let playlist = try await app.importer.fetch(link, spotify: app.spotify)
                try Task.checkCancellation()
                review(playlist, url: Self.address(text))
            } catch {
                show(error)
            }
        }
    }

    private func signInThenRetry() {
        app.player.pause()   // the sign-in page covers the video
        task?.cancel()
        task = Task {
            do {
                try await app.spotify.signIn()
                start()
            } catch {
                show(error)
            }
        }
    }

    private func show(_ error: Error) {
        // Closing the sign-in page or tapping Cancel is not a failure.
        if Task.isCancelled || error is CancellationError { return }
        phase = .failed(error as? AppError ?? .message(error.localizedDescription))
    }

    private func importList() {
        review(ImportedPlaylist(name: "Pasted Songs", source: "a pasted list", tracks: TextList.parse(list)), url: nil)
        list = ""
        showsList = false
    }

    private func review(_ playlist: ImportedPlaylist, url: URL?) {
        phase = .idle
        guard !playlist.tracks.isEmpty else { phase = .failed(.emptyPlaylist); return }
        let job = ImportService.job(from: playlist, url: url)
        library.update(job)
        text = ""
        if !app.replace(.importStart, with: .importJob(job.id)) { app.say("“\(job.name)” is ready to review in Import Playlist") }
    }

    /// The link itself, without any words a share sheet put around it.
    private static func address(_ text: String) -> URL? {
        text.split(whereSeparator: \.isWhitespace).map(String.init).first { $0.contains("://") }.flatMap { URL(string: $0) }
    }
}

// MARK: - Review matches

struct ImportReview: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", check = "Check", missing = "Not Found"
        var id: Self { self }
    }
    let jobID: UUID
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var filter = Filter.all
    @State private var run = 0
    @State private var confirmsDelete = false
    @State private var confirmsAdd = false

    var body: some View {
        if let job = library.job(jobID) {
            content(job)
        } else {
            ContentUnavailableView("This import is closed", systemImage: "checkmark.circle", description: Text("Anything you added is in your library."))
        }
    }

    private var isMatching: Bool { app.matching.contains(jobID) }
    /// Nothing is searched until the user has seen how many searches it may take.
    private func needsGoAhead(_ job: ImportJob) -> Bool { run == 0 && !job.rows.isEmpty && job.count(.waiting) == job.rows.count }

    private func content(_ job: ImportJob) -> some View {
        List {
            summary(job)
            if needsGoAhead(job) { goAhead(job) } else {
                if let problem = app.matchProblem, !job.isMatchingDone { banner(problem) }
                rows(job)
            }
        }
        .navigationTitle("Review Import")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Delete Import", systemImage: "trash", role: .destructive) { confirmsDelete = true } }
        .safeAreaInset(edge: .bottom) { if !needsGoAhead(job) { addButton(job) } }
        .task(id: run) {
            guard let now = library.job(jobID), !needsGoAhead(now), !now.isMatchingDone else { return }
            await app.runMatching(jobID)
        }
        .alert("Delete this import?", isPresented: $confirmsDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { delete() }
        } message: { Text("The matches found so far will be lost. Playlists you already added stay.") }
        .alert("Add without the rest?", isPresented: $confirmsAdd) {
            Button("Cancel", role: .cancel) {}
            Button("Add Playlist") { finish() }
        } message: { Text("\(countOfSongs(job.count(.waiting) + job.count(.missing))) without a video won’t be added.") }
    }

    private func summary(_ job: ImportJob) -> some View {
        Section {
            TextField("Playlist name", text: Binding(get: { library.job(jobID)?.name ?? "" }, set: rename)).font(.title3.bold())
            VStack(alignment: .leading, spacing: 8) {
                Text("\(countOfSongs(job.rows.count)) from \(job.source)").foregroundStyle(.secondary)
                if !job.isMatchingDone, !needsGoAhead(job) {
                    ProgressView(value: Double(job.rows.count - job.count(.waiting)), total: Double(max(1, job.rows.count))) {
                        Text(isMatching ? "Matching songs to YouTube" : "Matching paused")
                    } currentValueLabel: { Text("\(job.rows.count - job.count(.waiting)) of \(job.rows.count)") }
                }
                if !needsGoAhead(job) { counts(job) }
            }
            .font(.subheadline)
            if job.unavailable > 0 {
                Label("\(job.unavailable) entries were left out because \(job.source) lists them as deleted, private or not songs.", systemImage: "info.circle")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !job.isMatchingDone, !isMatching, !needsGoAhead(job), app.matchProblem == nil {
                Button("Resume Matching") { run += 1 }
            }
        }
    }

    private func counts(_ job: ImportJob) -> some View {
        let parts = [(job.count(.matched), "matched"), (job.count(.review), "to check"), (job.count(.missing), "not found"), (job.count(.skipped), "skipped")]
        return Text(parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: ", ")).foregroundStyle(.secondary)
    }

    private func goAhead(_ job: ImportJob) -> some View {
        let count = job.rows.count
        return Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("Find these songs on YouTube").font(.headline)
                Text("This may use up to \(count) of the 100 searches YouTube allows each day. Songs already in your library don’t use any.")
                if count > 100 { Text("That’s more than one day’s searches, so it will take about \((count + 99) / 100) days. Your progress is saved, and you can add what’s matched at any time.") }
                Button("Start Matching") { run += 1 }.buttonStyle(BigButtonStyle()).padding(.top, 4)
            }
            .padding(.vertical, 6)
        }
    }

    private func banner(_ problem: AppError) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label(problem.title, systemImage: "exclamationmark.circle").font(.headline)
                Text(problem.errorDescription ?? "").foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    switch problem {
                    case .needsYouTubeKey, .badYouTubeKey: Button("Open Settings") { app.open(.settings) }
                    default: EmptyView()
                    }
                    Button("Resume") { run += 1 }.disabled(isMatching)
                }
                .buttonStyle(.bordered)
            }
            .font(.subheadline)
            .padding(.vertical, 4)
        }
    }

    private func visible(_ job: ImportJob) -> [ImportRow] {
        switch filter {
        case .all: job.rows
        case .check: job.rows.filter { $0.state == .review }
        case .missing: job.rows.filter { $0.state == .missing }
        }
    }

    @ViewBuilder private func rows(_ job: ImportJob) -> some View {
        let shown = visible(job)
        Section {
            Picker("Show", selection: $filter) { ForEach(Filter.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
            if job.rows.isEmpty {
                ContentUnavailableView("No songs", systemImage: "music.note.list", description: Text("This import has nothing to add."))
            } else if job.isMatchingDone, job.playable.isEmpty, filter == .all {
                Label("None of these songs has a video yet. Open one to search with different words.", systemImage: "magnifyingglass").font(.subheadline)
            } else if shown.isEmpty {
                Text(filter == .check ? "Nothing needs checking." : "No songs are missing.").foregroundStyle(.secondary)
            }
            ForEach(shown) { row in
                Button { app.open(.importRow(job: jobID, row: row.id)) } label: { MatchRow(row: row) }.buttonStyle(.plain)
            }
        }
    }

    private func addButton(_ job: ImportJob) -> some View {
        let count = job.playable.count
        return Button("Add Playlist (\(count) \(count == 1 ? "song" : "songs"))") {
            if job.rows.contains(where: { $0.state == .waiting || $0.state == .missing }) { confirmsAdd = true } else { finish() }
        }
        .buttonStyle(BigButtonStyle())
        .disabled(count == 0)
        .accessibilityIdentifier("addPlaylistButton")
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.bar)
    }

    private func rename(_ name: String) {
        guard var job = library.job(jobID) else { return }
        job.name = name
        library.update(job)
    }

    private func finish() {
        guard let job = library.job(jobID) else { return }
        let playlist = library.finish(job)
        app.fillGenres()
        app.replace(.importJob(jobID), with: .playlist(playlist))
        app.say("Added “\(library.playlist(playlist)?.name ?? job.name)”")
    }

    private func delete() {
        dismiss()
        library.deleteJob(jobID)
    }
}

private struct MatchRow: View {
    let row: ImportRow

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(row.state == .review ? AnyShapeStyle(.accent) : AnyShapeStyle(.secondary)).frame(minWidth: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.track.title).lineLimit(2)
                if !row.track.artist.isEmpty { Text(row.track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                Text(result).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.track.title), \(row.track.artist)")
        .accessibilityValue("\(status). \(result)")
        .accessibilityAddTraits(.isButton)
    }

    private var symbol: String {
        switch row.state {
        case .waiting: "circle.dashed"
        case .matched: "checkmark.circle.fill"
        case .review: "questionmark.circle"
        case .missing: "xmark.circle"
        case .skipped: "minus.circle"
        }
    }
    private var status: String {
        switch row.state {
        case .waiting: "Waiting"
        case .matched: "Matched"
        case .review: "Check this match"
        case .missing: "Not found"
        case .skipped: "Skipped"
        }
    }
    private var result: String {
        switch row.state {
        case .waiting: return "Waiting to be matched"
        case .missing: return "Not found. Tap to search again."
        case .skipped: return "Skipped"
        case .matched, .review:
            guard let v = row.chosen else { return status }
            if v.id == row.track.videoID { return v.duration.map(clock) ?? "YouTube video" }
            return "\(row.state == .review ? "Check: " : "")\(videoDetail(v, withTitle: true))"
        }
    }
}

private func videoDetail(_ v: VideoCandidate, withTitle: Bool) -> String {
    [withTitle ? v.title : nil, v.channel, v.duration.map(clock)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
}

// MARK: - One song

struct ImportRowView: View {
    let jobID: UUID
    let rowID: UUID
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var words = ""
    @State private var isSearching = false
    @State private var problem: AppError?
    @State private var task: Task<Void, Never>?

    private var row: ImportRow? { library.job(jobID)?.rows.first { $0.id == rowID } }

    var body: some View {
        if let row {
            Form {
                source(row)
                search(row)
                results(row)
                Section {
                    Button("Skip This Song", role: .destructive) { app.skipRow(rowID, in: jobID); dismiss() }.disabled(row.state == .skipped)
                } footer: { Text("Skipped songs aren’t added. Choose a video to bring one back.") }
            }
            .navigationTitle("Choose a Video")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if words.isEmpty { words = [row.track.artist, row.track.title].filter { !$0.isEmpty }.joined(separator: " ") } }
            .onDisappear { task?.cancel(); isSearching = false }
        } else {
            ContentUnavailableView("Import finished", systemImage: "checkmark.circle")
        }
    }

    private func source(_ row: ImportRow) -> some View {
        Section("Looking For") {
            VStack(alignment: .leading, spacing: 3) {
                Text(row.track.title).font(.headline)
                Text([row.track.artist, row.track.duration.map(clock) ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func search(_ row: ImportRow) -> some View {
        Section {
            TextField("Song, artist or YouTube link", text: $words)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit(retry)
            Button(row.candidates.isEmpty ? "Search" : "Search Again", action: retry)
                .disabled(isSearching || words.trimmingCharacters(in: .whitespaces).isEmpty)
        } footer: {
            Text("Each search uses one of the 100 YouTube allows a day. Pasting a video link uses none.")
        }
    }

    @ViewBuilder private func results(_ row: ImportRow) -> some View {
        Section("YouTube Videos") {
            if isSearching {
                HStack(spacing: 12) { ProgressView(); Text("Searching YouTube") }
            } else if let problem {
                ProblemView(error: problem, retry: retry)
            } else if row.candidates.isEmpty {
                Text(row.state == .waiting ? "Not searched yet." : "No videos found. Try fewer words, or paste a video link.").foregroundStyle(.secondary)
            } else {
                ForEach(row.candidates) { v in candidate(v, isChosen: row.chosen?.id == v.id && row.state != .skipped) }
            }
        }
    }

    private func candidate(_ v: VideoCandidate, isChosen: Bool) -> some View {
        Button { app.choose(v, for: rowID, in: jobID); dismiss() } label: {
            HStack(spacing: 12) {
                Artwork(url: URL(string: "https://i.ytimg.com/vi/\(v.id)/mqdefault.jpg"), width: 88)
                VStack(alignment: .leading, spacing: 2) {
                    Text(v.title).font(.subheadline).lineLimit(3)
                    Text(videoDetail(v, withTitle: false)).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                if isChosen { Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.accent) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(v.title), \(videoDetail(v, withTitle: false))")
        .accessibilityHint("Uses this video")
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }

    private func retry() {
        let query = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        task?.cancel()
        problem = nil
        isSearching = true
        task = Task {
            do {
                if case .youtubeVideo(let id) = ImportLink.parse(query) {
                    let video = try await app.importer.youtube.title(of: id)
                    try Task.checkCancellation()
                    app.choose(video, for: rowID, in: jobID)
                    dismiss()
                } else {
                    try await app.retry(rowID, in: jobID, text: query)
                }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                problem = error as? AppError ?? .message(error.localizedDescription)
            }
            isSearching = false
        }
    }
}
