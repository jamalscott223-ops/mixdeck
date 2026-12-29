import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        Form {
            AppearanceSettings()
            YouTubeSettings()
            SpotifySettings()
            RadioSettings()
            BackupSettings()
            TasteSettings()
            AboutSection()
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Appearance

/// Light, dark, or whatever the iPhone is set to.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    static let key = "appearance"
    var id: Self { self }
    var title: String {
        switch self {
        case .system: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    /// Nil follows the iPhone.
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

private struct AppearanceSettings: View {
    @AppStorage(Appearance.key) private var appearance = Appearance.system
    var body: some View {
        Section {
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: { Text("Appearance") } footer: {
            Text("Automatic follows your iPhone’s light or dark setting.")
        }
    }
}

// MARK: - Keys

/// Enter, replace or remove one key. A saved key is only ever shown by its last four characters.
private struct KeyField: View {
    let item: Keychain.Item
    let name: String
    /// What stops working without it.
    let use: String
    var changed: () -> Void = {}
    @State private var saved: String?
    @State private var entry = ""
    @State private var failed = false
    @State private var confirms = false

    private var clean: String { entry.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            if let saved {
                LabeledContent(name, value: "Saved, ends in \(saved.suffix(4))")
                Button("Remove \(name)", role: .destructive) { confirms = true }
                    .alert("Remove your \(name)?", isPresented: $confirms) {
                        Button("Cancel", role: .cancel) {}
                        Button("Remove", role: .destructive) { store(nil) }
                    } message: { Text("\(use) stops working until you add one again.") }
            } else {
                HStack(spacing: 8) {
                    SecureField("Paste your \(name)", text: $entry)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { store(clean) }
                    PasteButton(payloadType: String.self) { strings in
                        guard let text = strings.first else { return }
                        Task { @MainActor in entry = text }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                }
                .frame(minHeight: 44)
                Button("Save \(name)") { store(clean) }.disabled(clean.isEmpty)
            }
            if failed { Problem(text: "Your iPhone couldn’t save this. Try again.") }
        }
        .onAppear { saved = Keychain.get(item) }
    }

    /// Nil removes the key.
    private func store(_ value: String?) {
        if let value, value.isEmpty { return }
        failed = !Keychain.set(value, for: item)
        entry = ""
        saved = Keychain.get(item)
        changed()
    }
}

private struct Problem: View {
    let text: String
    var body: some View { Label(text, systemImage: "exclamationmark.triangle").font(.footnote) }
}

/// One thing to do, with the page to open or the text to copy for it.
private struct Step {
    let text: String
    var linkTitle = ""
    var link = ""
    var copies = ""
}

private struct Guide: View {
    let title: String
    let steps: [Step]
    var body: some View {
        DisclosureGroup(title) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in StepRow(number: i + 1, step: step) }
        }
    }
}

private struct StepRow: View {
    let number: Int
    let step: Step
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number).font(.headline).foregroundStyle(.accent).frame(minWidth: 20, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(step.text).padding(.vertical, 4)
                if !step.copies.isEmpty {
                    Button { copy() } label: { Label(step.copies, systemImage: "doc.on.doc").font(.footnote.monospaced()).frame(minHeight: 44) }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Copy \(step.copies)")
                }
                if let url = URL(string: step.link) {
                    Link(destination: url) { Label(step.linkTitle, systemImage: "arrow.up.right.square").frame(minHeight: 44) }
                        .buttonStyle(.borderless)
                }
            }
        }
        .font(.subheadline)
    }

    private func copy() {
        UIPasteboard.general.string = step.copies
        app.say("Copied")
    }
}

// MARK: - Services

private struct YouTubeSettings: View {
    enum Check: Equatable { case none, checking, works, failed(String) }
    @Environment(AppModel.self) private var app
    @State private var hasKey = false
    @State private var check = Check.none

    private static let steps = [
        Step(text: "Sign in to Google Cloud with any Google account and create a project. Any name works, and it’s free.", linkTitle: "Open Google Cloud", link: "https://console.cloud.google.com/projectcreate"),
        Step(text: "Open YouTube Data API v3 and tap Enable.", linkTitle: "Open YouTube Data API", link: "https://console.cloud.google.com/apis/library/youtube.googleapis.com"),
        Step(text: "Open Credentials, tap Create credentials, then API key.", linkTitle: "Open Credentials", link: "https://console.cloud.google.com/apis/credentials"),
        Step(text: "Under API restrictions, allow only YouTube Data API v3. Leave Application restrictions on None."),
        Step(text: "Copy the key, come back here and paste it."),
    ]

    var body: some View {
        Section {
            if !hasKey { Guide(title: "How to get a free key", steps: Self.steps) }
            KeyField(item: .youtubeKey, name: "YouTube key", use: "Finding imported songs automatically") {
                SearchBudget.reset()
                refresh()
                if hasKey { test() } else { check = .none }
            }
            result
            if hasKey { LabeledContent("Searches left today", value: "\(SearchBudget.left) of \(SearchBudget.daily)") }
        } header: { Text("YouTube Key (Optional)") } footer: {
            Text("Optional. You can search and import YouTube links without it. With a key, results show inside Mixdeck, and songs from Spotify playlists and pasted lists are found for you.")
        }
        .onAppear(perform: refresh)
    }

    @ViewBuilder private var result: some View {
        switch check {
        case .none: EmptyView()
        case .checking: HStack(spacing: 12) { ProgressView(); Text("Checking the key") }
        case .works: Label("The key works", systemImage: "checkmark.circle.fill")
        case .failed(let why): Problem(text: why)
        }
    }

    private func refresh() { hasKey = !(Keychain.get(.youtubeKey) ?? "").isEmpty }

    private func test() {
        check = .checking
        Task {
            do {
                try await app.importer.youtube.checkKey()
                check = .works
            } catch { check = .failed(error.localizedDescription) }
        }
    }
}

private struct SpotifySettings: View {
    @Environment(AppModel.self) private var app
    @State private var hasID = false
    @State private var signedIn = false
    @State private var isWorking = false
    @State private var confirms = false
    @State private var problem: String?

    private static let steps = [
        Step(text: "Sign in to the Spotify dashboard. It needs a Premium account.", linkTitle: "Open Spotify Dashboard", link: "https://developer.spotify.com/dashboard"),
        Step(text: "Tap Create app and enter any name and description."),
        Step(text: "Under Redirect URIs, paste this exactly as it is.", copies: Spotify.redirect),
        Step(text: "If it asks which API you’ll use, choose Web API. Read Spotify’s terms, then save."),
        Step(text: "Copy the Client ID, come back here and paste it. You don’t need the client secret."),
        Step(text: "Tap Sign In to Spotify below. To use a different account from the one that made the app, add it under User Management first."),
    ]

    var body: some View {
        Section {
            Guide(title: "How to set up Spotify", steps: Self.steps)
            KeyField(item: .spotifyClientID, name: "Client ID", use: "Importing from Spotify") {
                // A sign-in belongs to the Client ID it was made with.
                app.spotify.signOut()
                problem = nil
                refresh()
            }
            if hasID { account }
            if let problem { Problem(text: problem) }
        } header: { Text("Spotify Import") } footer: {
            Text("Only used to read playlists you import. You also need the YouTube key above, which finds the songs. Playlists made by Spotify itself can’t be imported.")
        }
        .onAppear(perform: refresh)
    }

    @ViewBuilder private var account: some View {
        if signedIn {
            Label("Signed in to Spotify", systemImage: "checkmark.circle.fill")
            Button("Sign Out of Spotify", role: .destructive) { confirms = true }
                .alert("Sign out of Spotify?", isPresented: $confirms) {
                    Button("Cancel", role: .cancel) {}
                    Button("Sign Out", role: .destructive) { app.spotify.signOut(); refresh() }
                } message: { Text("Playlists you imported stay.") }
        } else {
            Button { signIn() } label: {
                HStack {
                    Text("Sign In to Spotify")
                    if isWorking { Spacer(); ProgressView() }
                }
            }
            .disabled(isWorking)
        }
    }

    private func refresh() {
        hasID = !(app.spotify.clientID ?? "").isEmpty
        signedIn = app.spotify.isSignedIn
    }

    private func signIn() {
        app.player.pause()   // the sign-in page covers the video
        isWorking = true
        problem = nil
        Task {
            defer { isWorking = false }
            do {
                try await app.spotify.signIn()
                refresh()
            } catch {
                if !(error is CancellationError) { problem = error.localizedDescription }
            }
        }
    }
}

private struct RadioSettings: View {
    private static let steps = [
        Step(text: "Create a free ListenBrainz account, or sign in."),
        Step(text: "Open your settings page and find User token.", linkTitle: "Open ListenBrainz Settings", link: "https://listenbrainz.org/settings/"),
        Step(text: "Copy the token, come back here and paste it."),
    ]

    var body: some View {
        Section {
            Guide(title: "How to get a free token", steps: Self.steps)
            KeyField(item: .listenBrainzToken, name: "ListenBrainz token", use: "Finding new songs for Song Radio")
        } header: { Text("Song Radio (Optional)") } footer: {
            Text("Adds new songs by similar artists. It also needs the YouTube key and uses up to 12 searches each time. Without both, radio plays from your library.")
        }
    }
}

// MARK: - Your data

private struct BackupSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var file: URL?
    @State private var picks = false
    @State private var chosen: URL?
    @State private var confirms = false
    @State private var problem: String?

    var body: some View {
        Section {
            if let file { Button("Save or Send Backup", systemImage: "square.and.arrow.up") { openShareSheet(file, in: app) } }
            else { Button("Create Backup", systemImage: "doc.badge.plus", action: create) }
            Button("Restore from Backup", systemImage: "arrow.counterclockwise") {
                app.player.pause()   // the file picker covers the video
                picks = true
            }
            .fileImporter(isPresented: $picks, allowedContentTypes: [.json]) { result in
                problem = nil
                switch result {
                case .success(let url): chosen = url; confirms = true
                case .failure(let error): problem = error.localizedDescription
                }
            }
            .alert("Replace your library?", isPresented: $confirms) {
                Button("Cancel", role: .cancel) { chosen = nil }
                Button("Replace", role: .destructive, action: restore)
            } message: { Text("Everything in Mixdeck now will be replaced by the backup, and playback will stop.") }
            if let problem { Problem(text: problem) }
        } header: { Text("Backup") } footer: {
            Text("Includes your songs, playlists, sections and history. Keys and sign-ins are left out. Deleting the app deletes your library, so keep a copy in Files.")
        }
    }

    private func create() {
        problem = nil
        do { file = try library.exportBackup() } catch { problem = "The backup couldn’t be made. Your iPhone may be out of space." }
    }

    private func restore() {
        guard let url = chosen else { return }
        chosen = nil
        do {
            try library.restore(from: url)
            app.setDJ(false)
            app.player.stop()
            file = nil
            app.say("Library restored")
        } catch { problem = error.localizedDescription }
    }
}

private struct TasteSettings: View {
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var confirms = false

    private var isEmpty: Bool { library.data.taste.isEmpty && !library.data.songs.values.contains { $0.taste != 0 } }

    var body: some View {
        Section {
            Button("Reset What Auto DJ Learned", role: .destructive) { confirms = true }
                .disabled(isEmpty)
                .alert("Reset what Auto DJ learned?", isPresented: $confirms) {
                    Button("Cancel", role: .cancel) {}
                    Button("Reset", role: .destructive) { reset() }
                } message: { Text("This can’t be undone. Your likes and history stay.") }
        } header: { Text("Auto DJ") } footer: {
            Text(isEmpty ? "Auto DJ hasn’t learned anything yet. Tap More or Less while it plays." : "Forgets every time you tapped More or Less.")
        }
    }

    private func reset() {
        var data = library.data
        data.taste = Taste()
        for id in data.songs.keys { data.songs[id]?.taste = 0 }
        library.data = data
        app.say("Auto DJ will start fresh")
    }
}

// MARK: - About

private struct AboutSection: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    var body: some View {
        Section {
            DisclosureGroup("What to Expect from Playback") { limits.font(.subheadline) }
            DisclosureGroup("Privacy") { privacy }
            link("YouTube Terms of Service", "https://www.youtube.com/t/terms")
            link("Google Privacy Policy", "https://policies.google.com/privacy")
            LabeledContent("Version", value: version)
        } header: { Text("About") } footer: {
            Text("Mixdeck uses YouTube API Services. It isn’t made or endorsed by YouTube, Spotify, MusicBrainz, ListenBrainz or LRCLIB.")
        }
    }

    @ViewBuilder private var limits: some View {
        Text("YouTube only lets apps play while its video is on screen. Music stops when you lock your iPhone or leave Mixdeck.")
        Text("Songs change with a clean cut, because iPhone apps can’t fade YouTube’s player.")
        Text("Some owners block their videos in other apps. Mixdeck skips those.")
        Text("YouTube may show ads, and songs can’t be downloaded.")
    }

    @ViewBuilder private var privacy: some View {
        Text("Mixdeck has no account, ads or tracking of its own. Your library, history and stats stay on this iPhone, and keys are kept in its Keychain. It only sends what each service needs:").font(.subheadline)
        sent("YouTube", "Your searches, the videos and playlists you open, and your YouTube key. YouTube’s player may also collect data and use cookies.")
        sent("Spotify", "Your sign-in and the playlist you import. Only if you set it up.")
        sent("MusicBrainz", "Artist names from your library, to find genres and similar songs.")
        sent("LRCLIB", "The song’s title and artist when you open Lyrics.")
        sent("ListenBrainz", "Your token and the artist you start a radio from. Only if you set it up.")
    }

    private func sent(_ service: String, _ what: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(service)
            Text(what).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
    @ViewBuilder private func link(_ title: String, _ address: String) -> some View {
        if let url = URL(string: address) { Link(title, destination: url) }
    }
}
