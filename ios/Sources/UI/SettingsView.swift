import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        Form {
            AppearanceSettings()
            Section { NavigationLink("Equalizer and Crossfade", value: AppModel.Route.sound) } header: { Text("Sound") }
            VideoSettings()
            AccountSettings()
            BackupSettings()
            TasteSettings()
            CommentSettings()
            UpdateSettings()
            AboutSection()
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Appearance

/// Dark unless the user picks light, or whatever the iPhone is set to.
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
    @AppStorage(Appearance.key) private var appearance = Appearance.dark
    var body: some View {
        Section {
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            MainColorRows()
        } header: { Text("Appearance") } footer: {
            Text("Mixdeck starts out dark. Automatic follows your iPhone’s light or dark setting.")
        }
    }
}

// MARK: - Music videos

private struct VideoSettings: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        Section {
            Picker("Show Music Videos", selection: $app.videoChoice) {
                ForEach(MusicVideo.Choice.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Toggle("Moving Covers", isOn: $app.movingCovers)
        } header: { Text("Music Videos") } footer: {
            Text("Automatic shows the video when a song has one. Moving covers drift slowly while a song plays.")
        }
    }
}

private struct Problem: View {
    let text: String
    var body: some View { Label(text, systemImage: "exclamationmark.triangle").font(.footnote) }
}

// MARK: - Accounts

private struct AccountSettings: View {
    @Environment(AppModel.self) private var app
    @State private var browsing: MusicAccount?
    @State private var leaving: MusicAccount?

    var body: some View {
        Section {
            ForEach(MusicAccount.offered) { account in
                AccountRow(account: account) { browsing = account }
                if app.accounts.signedIn.contains(account) {
                    Button("Sign Out of \(account.name)", role: .destructive) { leaving = account }
                }
            }
        } header: { Text("Music Accounts") } footer: {
            Text("You only need this for private playlists. Searching and playing work without an account.")
        }
        .sheet(item: $browsing) { account in
            AccountSheet(account: account) { link in app.openImport(link, startNow: true) }
        }
        .alert("Sign out of \(leaving?.name ?? "")?", isPresented: isPresent($leaving), presenting: leaving) { account in
            Button("Cancel", role: .cancel) {}
            Button("Sign Out", role: .destructive) { Task { await app.accounts.signOut(of: account) } }
        } message: { _ in Text("Playlists you imported stay.") }
        .task { await app.accounts.refresh() }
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
            Text("Includes your songs, playlists, sections and history. Sign-ins are left out. Deleting the app deletes your library, so keep a copy in Files.")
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
            app.updateMixer()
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
        @Bindable var app = app
        Section {
            NavigationLink("Your Taste", value: AppModel.Route.taste)
            Toggle("Private Listening", isOn: $app.isPrivate)
            Button("Reset What Auto DJ Learned", role: .destructive) { confirms = true }
                .disabled(isEmpty)
                .alert("Reset what Auto DJ learned?", isPresented: $confirms) {
                    Button("Cancel", role: .cancel) {}
                    Button("Reset", role: .destructive) { reset() }
                } message: { Text("This can’t be undone. Your likes and history stay.") }
        } header: { Text("Auto DJ") } footer: {
            Text("Private Listening keeps what you play out of your history, your stats and what Auto DJ learns. " + (isEmpty ? "Auto DJ hasn’t learned anything yet. It learns from what you finish, skip and like." : "Forgets what it learned from your listening and from More and Less."))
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

// MARK: - Updates

/// AltStore offers new versions of apps from the sources it knows, and keeps the library when it installs one.
private struct UpdateSettings: View {
    @Environment(AppModel.self) private var app

    /// AltStore's own link for adding a source.
    static let link = Net.url("altstore://source", ["url": "https://github.com/jamalscott223-ops/mixdeck/releases/latest/download/altstore-source.json"])

    var body: some View {
        Section {
            Button("Get Updates in AltStore", systemImage: "arrow.down.app") {
                UIApplication.shared.open(Self.link) { opened in if !opened { app.say("AltStore isn’t on this iPhone") } }
            }
        } header: { Text("Updates") } footer: {
            Text("Adds Mixdeck to AltStore’s Sources, so new versions show up there. With a free Apple ID, also open AltStore every few days and tap Refresh All, or Mixdeck stops opening after 7 days.")
        }
    }
}

// MARK: - About

private struct AboutSection: View {
    @Environment(AppModel.self) private var app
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
            Text("Mixdeck uses YouTube API Services. It isn’t made or endorsed by YouTube, Spotify, Apple, SoundCloud, Deezer, TIDAL, Musi, MusicBrainz or LRCLIB.")
        }
    }

    @ViewBuilder private var limits: some View {
        Text("Music keeps playing when your iPhone locks or you leave Mixdeck. YouTube normally keeps that for Premium members, so it could stop working at any time.")
        Text("Now Playing can show the video or just the cover. The song plays from YouTube’s video either way.")
        Text("Auto DJ leaves songs early and skips intros if you like, but it can’t play two songs over each other, because YouTube plays one at a time.")
        Text("Some owners block their videos in other apps. Mixdeck skips those.")
        Text("YouTube may show ads, and songs can’t be downloaded.")
    }

    @ViewBuilder private var privacy: some View {
        Text("Mixdeck has no account, ads or tracking of its own. Your library, history and stats stay on this iPhone. It only sends what each service needs:").font(.subheadline)
        sent("YouTube", "What you type in Search, the moods you ask Auto DJ for, the titles and artists of imported songs it has to find, and the videos and playlists you open. YouTube’s player may also collect data and use cookies.")
        sent("Spotify, SoundCloud, Deezer, TIDAL and Musi", "The links you import. SoundCloud also gets your song and playlist searches, and plays the songs you pick there and ones YouTube doesn’t have. Deezer gets your artist searches, the artist Auto DJ or a radio starts from, and once a day the artists you follow or play most, for the suggestions on Home.")
        sent("Apple", "Your album searches, your country for the charts, and the Apple Music links you import.")
        sent("Your accounts", "If you sign in to Spotify or Apple Music, you do that on their own website, which keeps you signed in as it would in Safari. YouTube uses Google’s sign-in, and Mixdeck may only look at your playlists. Sign out here to remove it.")
        sent("MusicBrainz", "Artist names from your library, to find genres.")
        sent("LRCLIB", "The song’s title and artist when you open Lyrics.")
        if app.commentBook.isShared {
            sent("Supabase", "Keeps the comments everybody sees: your username, the comments, likes and reports you send, and which song’s comments you open. An anonymous account, without your name or email, marks which ones are yours.")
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
