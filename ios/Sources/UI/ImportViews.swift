import Accessibility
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

private func announce(_ text: String) { AccessibilityNotification.Announcement(text).post() }

// MARK: - Paste a link

struct ImportView: View {
    enum Phase: Equatable { case idle, loading(done: Int, total: Int), failed(AppError) }
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    /// The text of the last attempt, so its error stays until the user changes the link.
    @State private var tried = ""
    @State private var phase = Phase.idle
    @State private var task: Task<Void, Never>?
    @State private var showsList = false
    @State private var list = ""
    @State private var discarding: ImportJob?
    /// The service whose website is open.
    @State private var browsing: MusicAccount?
    @State private var choosesFile = false
    @FocusState private var isTyping: Bool

    var body: some View {
        ScrollViewReader { scroll in
            Form {
                linkSection
                problemSection { openList(scroll) }
                yours
                unfinished
                songList
                supported
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .fileImporter(isPresented: $choosesFile, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            if case .success(let url) = result { importFile(url) }
        }
        .sheet(item: $browsing, onDismiss: retryAfterSignIn) { account in
            AccountSheet(account: account) { link in text = link; start() }
        }
        .navigationTitle("Import Playlist")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: appeared)
        .onChange(of: app.incomingLink?.text) { takeIncoming() }
        .onChange(of: text) { if text != tried, case .failed = phase { phase = .idle } }
        .alert("Delete this import?", isPresented: isPresent($discarding), presenting: discarding) { job in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { MatchRunner.pause(job.id); library.deleteJob(job.id) }
        } message: { _ in
            Text("The matches found so far will be lost. Playlists you already added stay.")
        }
    }

    // MARK: Link

    private var linkSection: some View {
        Section {
            HStack(spacing: 4) {
                TextField("Paste a playlist link", text: $text)
                    .font(.title3)
                    .padding(.vertical, 10)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($isTyping)
                    .onSubmit { start() }
                    .disabled(isLoading)
                    .accessibilityIdentifier("importField")
                if !text.isEmpty, !isLoading {
                    Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).controlTarget() }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear link")
                }
            }
            if case .loading(let done, let total) = phase { progress(done, total) } else { buttons }
        } footer: {
            Text("In the other app, open the playlist, tap Share, then Copy Link. You review the songs before anything is added.")
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("Import") { start() }
            .buttonStyle(BigButtonStyle())
            .disabled(isBlank)
            .accessibilityIdentifier("importButton")
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 6, trailing: 16))
        HStack(spacing: 12) {
            Text("Copied a link already?").font(.subheadline).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            PasteButton(supportedContentTypes: [.url, .plainText], payloadAction: { providers in paste(providers) })
                .buttonBorderShape(.capsule)
        }
        .frame(minHeight: 44)
    }

    private func progress(_ done: Int, _ total: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if total == 0 { ProgressView() }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reading the playlist").font(.headline)
                    if total > 0 { Text("\(done) of \(total) songs").font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
                Button { cancel() } label: { Text("Cancel").controlTarget() }.buttonStyle(.borderless)
            }
            if total > 0 { ProgressView(value: Double(min(done, total)), total: Double(total)).accessibilityHidden(true) }
        }
        .padding(.vertical, 4)
    }

    private var isLoading: Bool { if case .loading = phase { return true } else { return false } }
    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    // MARK: Problems

    @ViewBuilder private func problemSection(openList: @escaping () -> Void) -> some View {
        if case .failed(let error) = phase {
            Section {
                switch error {
                case .needsSignIn(let account): signIn(account)
                case .unsupported(let service): unsupported(service, openList: openList)
                default: ProblemView(error: error, retry: { start() })
                }
            }
        }
    }

    private func signIn(_ account: MusicAccount) -> some View {
        let problem = AppError.needsSignIn(account)
        return ContentUnavailableView {
            Label(problem.title, systemImage: "lock")
        } description: {
            Text(problem.errorDescription ?? "")
        } actions: {
            Button("Sign In") { browsing = account }.buttonStyle(.bordered)
        }
    }

    private var yours: some View {
        Section {
            ForEach(MusicAccount.offered) { account in AccountRow(account: account) { browsing = account } }
        } header: {
            Text("From Your Account")
        } footer: {
            Text("You sign in on the service’s own page. Mixdeck never sees your password.")
        }
    }

    private func unsupported(_ service: UnsupportedService, openList: @escaping () -> Void) -> some View {
        ContentUnavailableView {
            Label(AppError.unsupported(service).title, systemImage: "link")
        } description: {
            Text("\(service.reason)\n\n\(service.alternative)")
        } actions: {
            if service != .notAPlaylist { Button("Paste a Song List", action: openList).buttonStyle(.bordered) }
        }
    }

    // MARK: Other sections

    @ViewBuilder private var unfinished: some View {
        if !library.data.imports.isEmpty {
            Section("Unfinished Imports") {
                ForEach(library.data.imports) { job in
                    NavigationLink(value: AppModel.Route.importJob(job.id)) { ImportJobRow(job: job, isMatching: app.matching.contains(job.id)) }
                        .swipeActions(allowsFullSwipe: false) { Button("Delete", systemImage: "trash") { discarding = job }.tint(.red) }
                }
            }
        }
    }

    private var songList: some View {
        let count = TextList.parse(list).count
        return Section {
            DisclosureGroup("Use a song list or file", isExpanded: $showsList) {
                Button("Choose a CSV or Text File", systemImage: "doc") { choosesFile = true }
                TextField("Artist - Title, one song per line", text: $list, axis: .vertical)
                    .lineLimit(5...12)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Song list")
                Button(count == 0 ? "Import Song List" : "Import \(countOfSongs(count))") { importList() }.disabled(count == 0)
            }
        }
        .id("songList")
    }

    private var supported: some View {
        Section("Which Links Work") {
            support("checkmark.circle.fill", "YouTube and YouTube Music", YouTubeAccount.shared.isOffered ? "Any playlist. Sign in for private ones." : "Public and unlisted playlists. No setup.")
            support("checkmark.circle.fill", "Spotify", "Playlists, albums and songs. Sign in for private ones.")
            support("checkmark.circle.fill", "Apple Music", "Playlists, albums and songs. Sign in for private ones.")
            support("checkmark.circle.fill", "Musi, SoundCloud, Deezer and TIDAL", "Public playlists. No setup.")
            support("doc.on.clipboard", "Demus and Amazon Music", "Their links can’t be read. Paste the songs as a list instead.")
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

    private func appeared() {
        if app.incomingLink != nil { return takeIncoming() }
        if app.wantsFile { app.wantsFile = false; choosesFile = true }
    }

    private func openList(_ scroll: ScrollViewProxy) {
        showsList = true
        withAnimation(reduceMotion ? nil : .default) { scroll.scrollTo("songList", anchor: .top) }
    }

    private func takeIncoming() {
        guard let incoming = app.incomingLink else { return }
        app.incomingLink = nil
        task?.cancel()
        text = incoming.text
        tried = ""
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

    /// A copied link starts at once. Several lines without a link are a song list.
    private func use(_ pasted: String) {
        let clean = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.contains("\n"), !clean.contains("://") {
            list = clean
            showsList = true
            return
        }
        text = clean
        start()
    }

    private func cancel() {
        task?.cancel()
        phase = .idle
    }

    private func start() {
        guard !isBlank else { return }
        task?.cancel()
        isTyping = false
        tried = text
        guard let link = ImportLink.parse(text) else { return fail(.invalidLink) }
        let address = Self.address(text)
        phase = .loading(done: 0, total: 0)
        announce("Reading the playlist")
        task = Task {
            do {
                let playlist = try await app.importer.fetch(link, progress: { done, total in
                    if !Task.isCancelled { phase = .loading(done: done, total: total) }
                })
                try Task.checkCancellation()
                review(playlist, url: address)
            } catch {
                show(error)
            }
        }
    }

    /// Back from the sign-in page: carry on where the user left off.
    private func retryAfterSignIn() {
        guard case .failed(.needsSignIn(let account)) = phase else { return }
        Task {
            await app.accounts.refresh()
            if app.accounts.signedIn.contains(account), phase == .failed(.needsSignIn(account)) { start() }
        }
    }

    private func show(_ error: Error) {
        // Tapping Cancel is not a failure.
        if Task.isCancelled || error is CancellationError { return }
        fail(error as? AppError ?? AppError.message(error.localizedDescription))
    }

    private func fail(_ error: AppError) {
        phase = .failed(error)
        announce(error.title)
    }

    private func importList() {
        review(ImportedPlaylist(name: "Pasted Songs", source: "a pasted list", tracks: TextList.parse(list)), url: nil)
        list = ""
        showsList = false
    }

    private func importFile(_ url: URL) {
        let isOpen = url.startAccessingSecurityScopedResource()
        defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return fail(.message("That file couldn’t be opened.")) }
        let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ")
        review(ImportedPlaylist(name: name, source: "a file", tracks: TextList.parse(String(decoding: data, as: UTF8.self))), url: nil)
        showsList = false
    }

    private func review(_ playlist: ImportedPlaylist, url: URL?) {
        guard !playlist.tracks.isEmpty else { return fail(.emptyPlaylist) }
        phase = .idle
        let titles = playlist.tracks.map(\.title)
        // The same playlist pasted again picks up where it was left, so no search is spent twice.
        let earlier = library.data.imports.first { $0.name == playlist.name && $0.source == playlist.source && $0.rows.map(\.track.title) == titles }
        let job = earlier ?? ImportService.job(from: playlist, url: url)
        if earlier == nil { library.update(job) }
        text = ""
        tried = ""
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var filter = Filter.all
    @State private var hasStarted = false
    @State private var isPaused = false
    @State private var confirmsDelete = false
    @State private var confirmsAdd = false
    @FocusState private var isNaming: Bool

    var body: some View {
        if let job = library.job(jobID) {
            content(job)
        } else {
            ContentUnavailableView("This import is closed", systemImage: "checkmark.circle", description: Text("Anything you added is in your library."))
        }
    }

    private var isMatching: Bool { app.matching.contains(jobID) }
    /// Nothing is searched until the user asks for it.
    private func needsGoAhead(_ job: ImportJob) -> Bool { !hasStarted && !isMatching && job.count(.waiting) == job.rows.count && job.rows.contains(where: \.needsSearch) }

    private func content(_ job: ImportJob) -> some View {
        List {
            summary(job)
            if needsGoAhead(job) { goAhead(job) } else if let problem = app.matchProblem, !job.isMatchingDone, !isMatching { banner(problem) }
            rows(job)
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Review Import")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Delete Import", systemImage: "trash") { confirmsDelete = true } }
        // The keyboard leaves too little room for the button on a small iPhone.
        .safeAreaInset(edge: .bottom) { if !isNaming { addButton(job) } }
        .onAppear(perform: appeared)
        .onChange(of: job.isMatchingDone) { _, done in if done { announce("Matching finished. \(counts(job))") } }
        .alert("Delete this import?", isPresented: $confirmsDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { delete() }
        } message: { Text("The matches found so far will be lost. Playlists you already added stay.") }
        .alert("Some songs weren’t found", isPresented: $confirmsAdd) {
            Button("Add and Keep the Rest for Later") { add(keepingRest: true) }
            Button("Add Without Them") { add(keepingRest: false) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("\(countOfSongs(job.count(.missing))) can’t be added yet. If you keep them, find them later under Import Playlist and they join the same playlist.") }
    }

    // MARK: Summary

    private func summary(_ job: ImportJob) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                TextField("Playlist name", text: Binding(get: { library.job(jobID)?.name ?? "" }, set: { rename($0) }))
                    .font(.title2.bold())
                    .focused($isNaming)
                    .submitLabel(.done)
                    .frame(minHeight: 44)
                Text("\(countOfSongs(job.rows.count)) from \(job.source)").font(.subheadline).foregroundStyle(.secondary)
            }
            if !needsGoAhead(job) { status(job) }
            notes(job)
        }
    }

    @ViewBuilder private func status(_ job: ImportJob) -> some View {
        let total = job.rows.count, done = total - job.count(.waiting)
        VStack(alignment: .leading, spacing: 8) {
            if done < total {
                HStack {
                    Text(isMatching ? "Finding songs on YouTube" : "Paused").font(.headline)
                    Spacer(minLength: 8)
                    Text("\(done) of \(total)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                ProgressView(value: Double(done), total: Double(max(1, total))).accessibilityHidden(true)
            }
            Text(counts(job)).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        if done < total {
            if isMatching {
                Button("Pause Matching", systemImage: "pause") { isPaused = true; MatchRunner.pause(jobID) }
            } else if app.matchProblem == nil {
                Button("Resume Matching", systemImage: "play") { resume() }
            }
        }
    }

    private func counts(_ job: ImportJob) -> String {
        let parts = [(job.count(.matched), "matched"), (job.count(.review), "to check"), (job.count(.missing), "not found"), (job.count(.skipped), "skipped")]
        let used = parts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return used.isEmpty ? "Nothing matched yet" : used.joined(separator: ", ")
    }

    @ViewBuilder private func notes(_ job: ImportJob) -> some View {
        if job.unavailable > 0 {
            note("\(job.unavailable == 1 ? "1 entry was" : "\(job.unavailable) entries were") left out because \(job.source) lists them as deleted, private or not songs.")
        }
        if job.source == "YouTube", job.rows.count + job.unavailable == 200 {
            note("YouTube listed 200 songs this time. If your playlist is longer, import the link again later.")
        }
        if mayBeCutShort(job) {
            note("\(job.source) listed \(job.rows.count + job.unavailable) songs this time. If your playlist is longer, import the link again.")
        }
        if let id = job.playlistID, let name = library.playlist(id)?.name {
            note("These join “\(name)”, which already has the others.")
        }
    }
    /// The full page couldn't be opened, or Apple Music stopped right after sending a hundred songs.
    private func mayBeCutShort(_ job: ImportJob) -> Bool {
        guard let limit = SharePages.visitorLimit[job.source] else { return false }
        let count = job.rows.count + job.unavailable
        return count == limit || (job.source == "Apple Music" && count > limit && count % 100 == 0)
    }
    private func note(_ text: String) -> some View {
        Label(text, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
    }

    private func goAhead(_ job: ImportJob) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ready to add").font(.headline)
                Text("Add the playlist now, and Mixdeck finds each song on YouTube when it plays. To see the matches before you add it, check them first.")
                Button { resume() } label: { Text("Check Matches First").controlTarget() }.buttonStyle(.borderless)
            }
            .padding(.vertical, 6)
        }
    }

    private func banner(_ problem: AppError) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label(problem.title, systemImage: "exclamationmark.circle").font(.headline)
                Text(problem.errorDescription ?? "").foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            Button("Resume Matching") { resume() }
        }
    }

    // MARK: Songs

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
            if filter != .all || job.count(.review) + job.count(.missing) > 0 { filterPicker(job) }
            if job.rows.isEmpty {
                ContentUnavailableView("No songs", systemImage: "music.note.list", description: Text("This import has nothing to add."))
            } else if job.isMatchingDone, job.ready.isEmpty, filter == .all {
                Label("None of these songs has a video yet. Open one to search with different words.", systemImage: "magnifyingglass").font(.subheadline)
            } else if shown.isEmpty {
                Label(filter == .check ? "Nothing needs checking." : "No songs are missing.", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            if filter == .check, !shown.isEmpty {
                Button("Keep All \(shown.count)", systemImage: "checkmark") { keepAll() }
            }
            ForEach(shown) { row in songRow(row) }
        }
    }

    @ViewBuilder private func filterPicker(_ job: ImportJob) -> some View {
        let picker = Picker("Show", selection: $filter) {
            ForEach(Filter.allCases) { f in Text(label(f, job)).tag(f) }
        }
        if typeSize.isAccessibilitySize { picker.pickerStyle(.menu) } else { picker.pickerStyle(.segmented).listRowSeparator(.hidden) }
    }
    private func label(_ f: Filter, _ job: ImportJob) -> String {
        let count = f == .all ? job.rows.count : job.count(f == .check ? .review : .missing)
        return "\(f.rawValue) \(count)"
    }

    private func songRow(_ row: ImportRow) -> some View {
        Button { app.open(.importRow(job: jobID, row: row.id)) } label: { MatchRow(row: row) }
            .buttonStyle(.plain)
            .swipeActions(edge: .leading) {
                if row.state == .review { Button("Keep", systemImage: "checkmark") { change(row.id) { $0.state = .matched } }.tint(.accent) }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if row.state == .skipped { Button("Bring Back", systemImage: "arrow.uturn.backward") { bringBack(row) }.tint(.accent) }
                else { Button("Skip", systemImage: "minus.circle") { app.skipRow(row.id, in: jobID) }.tint(.gray) }
            }
    }

    private func addButton(_ job: ImportJob) -> some View {
        let songs = countOfSongs(job.ready.count)
        return Button(job.playlistID == nil ? "Add Playlist (\(songs))" : "Add \(songs)") {
            if job.rows.contains(where: { $0.state == .missing }) { confirmsAdd = true } else { add(keepingRest: false) }
        }
        .buttonStyle(BigButtonStyle())
        .disabled(job.ready.isEmpty)
        .accessibilityIdentifier("addPlaylistButton")
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: Actions

    private func appeared() {
        guard let job = library.job(jobID), !job.isMatchingDone, !needsGoAhead(job), !isPaused, !isMatching else { return }
        resume()
    }

    private func resume() {
        hasStarted = true
        isPaused = false
        MatchRunner.start(jobID, in: app)
    }

    private func change(_ id: UUID, _ edit: (inout ImportRow) -> Void) {
        guard var job = library.job(jobID), let i = job.rows.firstIndex(where: { $0.id == id }) else { return }
        edit(&job.rows[i])
        library.update(job)
    }

    private func bringBack(_ row: ImportRow) {
        change(row.id) { $0.state = $0.chosen != nil ? .matched : $0.candidates.isEmpty ? .waiting : .missing }
        if row.chosen == nil, row.candidates.isEmpty, !isMatching, !isPaused, app.matchProblem == nil { resume() }
    }

    private func keepAll() {
        guard var job = library.job(jobID) else { return }
        for i in job.rows.indices where job.rows[i].state == .review { job.rows[i].state = .matched }
        library.update(job)
        filter = .all
    }

    private func rename(_ name: String) {
        guard var job = library.job(jobID) else { return }
        job.name = name
        library.update(job)
    }

    /// Makes the playlist, or adds to the one an earlier part of this import made.
    private func add(keepingRest: Bool) {
        guard let job = library.job(jobID) else { return }
        MatchRunner.pause(jobID)
        var ready = job
        ready.id = UUID()
        ready.rows = job.ready
        var playlist = library.finish(ready)
        if let first = job.playlistID, library.playlist(first) != nil {
            library.add(library.playlist(playlist)?.songIDs ?? [], to: first)
            library.deletePlaylist(playlist)
            playlist = first
        }
        if keepingRest {
            var rest = job
            rest.rows = job.rows.filter { $0.state == .missing }
            rest.unavailable = 0
            rest.playlistID = playlist
            library.update(rest)
        } else {
            library.deleteJob(jobID)
        }
        app.fillGenres()
        app.replace(.importJob(jobID), with: .playlist(playlist))
        app.say("Added “\(library.playlist(playlist)?.name ?? job.name)”")
    }

    private func delete() {
        MatchRunner.pause(jobID)
        dismiss()
        library.deleteJob(jobID)
    }
}

private func thumbnail(_ v: VideoCandidate) -> URL? { SoundCloud.isSong(v.id) ? nil : URL(string: "https://i.ytimg.com/vi/\(v.id)/mqdefault.jpg") }

private struct MatchRow: View {
    let row: ImportRow

    var body: some View {
        HStack(spacing: 12) {
            SquareArt(url: row.track.art ?? row.chosen.flatMap(thumbnail), size: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.track.title).lineLimit(2)
                if !row.track.artist.isEmpty { Text(row.track.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                Text(result).font(.footnote).foregroundStyle(row.state == .review ? AnyShapeStyle(.accent) : AnyShapeStyle(.secondary)).lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: symbol).foregroundStyle(row.state == .review ? AnyShapeStyle(.accent) : AnyShapeStyle(.secondary)).frame(minWidth: 24)
        }
        .opacity(row.state == .skipped ? 0.55 : 1)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.track.title), \(row.track.artist)")
        .accessibilityValue("\(status). \(result)")
        .accessibilityAddTraits(.isButton)
    }

    private var symbol: String {
        switch row.state {
        case .waiting: "music.note"
        case .matched: "checkmark.circle.fill"
        case .review: "questionmark.circle"
        case .missing: "exclamationmark.magnifyingglass"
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
        case .waiting: return row.track.duration.map(clock) ?? "Found when it plays"
        case .missing: return "Not found. Tap to search again."
        case .skipped: return "Won’t be added"
        case .matched, .review:
            guard let v = row.chosen else { return status }
            if v.id == row.track.videoID { return v.duration.map(clock) ?? "YouTube video" }
            return "\(row.state == .review ? "Check: " : "")\(videoDetail(v, withTitle: true))"
        }
    }
}

private func videoDetail(_ v: VideoCandidate, withTitle: Bool) -> String {
    [SoundCloud.isSong(v.id) ? "On SoundCloud" : nil, withTitle ? v.title : nil, v.channel, v.duration.map(clock)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
}

// MARK: - One song

struct ImportRowView: View {
    let jobID: UUID
    let rowID: UUID
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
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
                    Button("Skip This Song") { app.skipRow(rowID, in: jobID); dismiss() }.disabled(row.state == .skipped)
                } footer: { Text("Skipped songs aren’t added. Choose a video to bring one back.") }
            }
            .scrollDismissesKeyboard(.interactively)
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
                .onSubmit { retry() }
            Button(row.candidates.isEmpty ? "Search" : "Search Again") { retry() }
                .disabled(isSearching || words.trimmingCharacters(in: .whitespaces).isEmpty)
        } footer: {
            Text("You can also paste a YouTube video link.")
        }
    }

    @ViewBuilder private func results(_ row: ImportRow) -> some View {
        let videos = choices(row)
        Section("YouTube Videos") {
            if isSearching {
                HStack(spacing: 12) { ProgressView(); Text("Searching YouTube") }
            } else if let problem {
                ProblemView(error: problem, retry: { retry() })
            } else if videos.isEmpty {
                Text(row.state == .waiting ? "Not searched yet." : "No videos found. Try fewer words, or paste a video link.").foregroundStyle(.secondary)
            } else {
                ForEach(videos) { v in candidate(v, isChosen: row.chosen?.id == v.id && row.state != .skipped) }
            }
        }
    }

    /// The videos found, led by a pasted one that no search returned.
    private func choices(_ row: ImportRow) -> [VideoCandidate] {
        guard let v = row.chosen, !row.candidates.contains(where: { $0.id == v.id }) else { return row.candidates }
        return [v] + row.candidates
    }

    private func candidate(_ v: VideoCandidate, isChosen: Bool) -> some View {
        Button { app.choose(v, for: rowID, in: jobID); dismiss() } label: {
            HStack(spacing: 12) {
                Artwork(url: thumbnail(v), width: 96)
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
        .swipeActions(allowsFullSwipe: false) {
            if let url = SoundCloud.isSong(v.id) ? SoundCloud.page(of: v.id) : URL(string: "https://www.youtube.com/watch?v=\(v.id)") {
                Button("Watch in YouTube", systemImage: "arrow.up.right.square") { openURL(url) }
            }
        }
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
                problem = error as? AppError ?? AppError.message(error.localizedDescription)
            }
            isSearching = false
        }
    }
}
