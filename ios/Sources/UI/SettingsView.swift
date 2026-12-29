import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        Form {
            YouTubeSettings()
            SpotifySettings()
            ListenBrainzSettings()
            BackupSettings()
            TasteSettings()
            LimitsSection()
            PrivacySection()
            AboutSection()
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Enter, replace or remove one key. A saved key is only ever shown by its last four characters.
private struct KeyField: View {
    let item: Keychain.Item
    let name: String
    var changed: () -> Void = {}
    @State private var saved: String?
    @State private var entry = ""
    @State private var failed = false

    var body: some View {
        Group {
            if let saved {
                LabeledContent(name, value: "Saved, ends in \(saved.suffix(4))")
                Button("Remove \(name)", role: .destructive) { store(nil) }
            } else {
                SecureField("Paste your \(name)", text: $entry)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { store(entry) }
                Button("Save \(name)") { store(entry) }.disabled(entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if failed { Label("Your iPhone couldn’t save this. Try again.", systemImage: "exclamationmark.triangle").font(.footnote) }
        }
        .onAppear { saved = Keychain.get(item) }
    }

    private func store(_ value: String?) {
        let clean = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        if value != nil, clean?.isEmpty != false { return }
        failed = !Keychain.set(clean, for: item)
        entry = ""
        saved = Keychain.get(item)
        changed()
    }
}

private struct Steps: View {
    let steps: [String]
    let link: (title: String, url: String)
    var body: some View {
        DisclosureGroup("How to get one") {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(i + 1).").monospacedDigit().foregroundStyle(.secondary)
                    Text(step)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
            if let url = URL(string: link.url) { Link(link.title, destination: url) }
        }
    }
}

private struct YouTubeSettings: View {
    var body: some View {
        Section {
            KeyField(item: .youtubeKey, name: "YouTube key")
            Steps(steps: [
                "Open Google Cloud and create a project. The key is free.",
                "Turn on YouTube Data API v3.",
                "Under Credentials, choose Create credentials, then API key.",
                "Restrict the key to YouTube Data API v3. Leave application restrictions set to None.",
                "Copy the key and paste it here.",
            ], link: ("Open Google Cloud", "https://console.cloud.google.com/apis/library/youtube.googleapis.com"))
        } header: { Text("YouTube Search") } footer: {
            Text("Needed to search and to match songs from other services. YouTube allows 100 searches a day. Pasting YouTube links works without a key.")
        }
    }
}

private struct SpotifySettings: View {
    @Environment(AppModel.self) private var app
    @State private var hasID = false
    @State private var signedIn = false
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        Section {
            KeyField(item: .spotifyClientID, name: "Client ID") {
                // A sign-in belongs to the Client ID it was made with.
                app.spotify.signOut()
                problem = nil
                refresh()
            }
            if hasID { account }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.footnote) }
            Button { UIPasteboard.general.string = Spotify.redirect; app.say("Redirect URI copied") } label: {
                LabeledContent("Redirect URI") {
                    HStack { Text(Spotify.redirect).font(.footnote.monospaced()); Image(systemName: "doc.on.doc") }
                }
            }
            .foregroundStyle(.primary)
            .accessibilityHint("Copies it")
            Steps(steps: [
                "Sign in to the Spotify dashboard with a Premium account.",
                "Choose Create app, then enter any name and description.",
                "Paste the Redirect URI shown above, exactly as it is.",
                "Read and accept Spotify’s terms, then save. If it asks which API you’ll use, choose Web API.",
                "Copy the Client ID and paste it here. You don’t need the client secret.",
                "To import with a different Spotify account, add it under User Management. Up to five are allowed.",
            ], link: ("Open Spotify Dashboard", "https://developer.spotify.com/dashboard"))
        } header: { Text("Spotify Import") } footer: {
            Text("Only used to read playlists you import. Spotify asks you to sign in again after six months.")
        }
        .onAppear(perform: refresh)
    }

    @ViewBuilder private var account: some View {
        if signedIn {
            Button("Sign Out of Spotify", role: .destructive) { app.spotify.signOut(); refresh() }
        } else {
            Button { signIn() } label: { HStack { Text("Sign In to Spotify"); if isWorking { Spacer(); ProgressView() } } }.disabled(isWorking)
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
            do { try await app.spotify.signIn(); refresh() }
            catch is CancellationError {}
            catch { problem = error.localizedDescription }
        }
    }
}

private struct ListenBrainzSettings: View {
    var body: some View {
        Section {
            KeyField(item: .listenBrainzToken, name: "ListenBrainz token")
            Steps(steps: [
                "Create a free ListenBrainz account, or sign in.",
                "Open your settings page and find User token.",
                "Copy the token and paste it here.",
            ], link: ("Open ListenBrainz Settings", "https://listenbrainz.org/settings/"))
        } header: { Text("Song Radio") } footer: {
            Text("Lets Song Radio find new songs by similar artists. It also needs the YouTube key and uses up to 12 searches each time. Without both, radio picks from your library.")
        }
    }
}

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
            if let file { ShareLink(item: file) { Label("Save or Send Backup", systemImage: "square.and.arrow.up") } }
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
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.footnote) }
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
                }
        } header: { Text("Auto DJ") } footer: {
            Text(isEmpty ? "Auto DJ hasn’t learned anything yet. Tap More or Less while it plays." : "Forgets every More and Less. Your likes and history stay.")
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

private struct LimitsSection: View {
    var body: some View {
        Section("Playback Limits") {
            Text("YouTube only lets apps play while its video is on screen. Music stops when you lock your iPhone or leave Mixdeck.")
            Text("Songs change with a clean cut, because iPhone apps can’t fade YouTube’s player.")
            Text("Some owners block their videos in other apps. Mixdeck skips those.")
            Text("YouTube may show ads, and songs can’t be downloaded.")
        }
        .font(.subheadline)
    }
}

private struct PrivacySection: View {
    var body: some View {
        Section {
            sent("YouTube", "Your searches, the videos and playlists you open, and your YouTube key. YouTube’s player may also collect data and use cookies.")
            sent("Spotify", "Your sign-in and the playlist you import. Only if you set it up.")
            sent("MusicBrainz", "Artist names from your library, to find genres and similar songs.")
            sent("LRCLIB", "The song’s title and artist when you open Lyrics.")
            sent("ListenBrainz", "Your token and the artist you start a radio from. Only if you set it up.")
            link("YouTube Terms of Service", "https://www.youtube.com/t/terms")
            link("Google Privacy Policy", "https://policies.google.com/privacy")
        } header: { Text("Privacy") } footer: {
            Text("Mixdeck has no account, ads or tracking of its own. Your library, history and stats stay on this iPhone, and keys are kept in its Keychain.")
        }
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

private struct AboutSection: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
    }
    var body: some View {
        Section { LabeledContent("Version", value: version) } footer: {
            Text("Mixdeck uses YouTube API Services. It isn’t made or endorsed by YouTube, Spotify, MusicBrainz, ListenBrainz or LRCLIB.")
        }
    }
}
