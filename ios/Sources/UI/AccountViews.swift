import SwiftUI
import WebKit

/// One service on a list: whether the user is signed in, and the way in.
struct AccountRow: View {
    let account: MusicAccount
    let open: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let isIn = app.accounts.signedIn.contains(account)
        let reason = account == .youtube ? "Sign in for private playlists and liked videos." : "Sign in for private and very long playlists."
        Button(action: open) {
            HStack(spacing: Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.name).foregroundStyle(Color.primary)
                    Text(isIn ? "Signed in. Tap to choose a playlist." : reason)
                        .font(.subheadline).foregroundStyle(Color.secondary)
                }
                Spacer(minLength: 0)
                if isIn { Image(systemName: "checkmark.circle.fill").foregroundStyle(.accent).accessibilityHidden(true) }
                else { Text("Sign In").fontWeight(.semibold).foregroundStyle(.accent).accessibilityHidden(true) }
            }
            .contentShape(.rect)
        }
        .accessibilityIdentifier("account-\(account.rawValue)")
    }
}

/// Where the user signs in to a service and picks a playlist. `onImport` gets its address.
struct AccountSheet: View {
    let account: MusicAccount
    let onImport: (String) -> Void
    var body: some View {
        if account == .youtube { YouTubeLists(onImport: onImport) } else { AccountBrowser(account: account, onImport: onImport) }
    }
}

/// The user's own YouTube playlists, once they are signed in with Google.
private struct YouTubeLists: View {
    enum Phase: Equatable { case signedOut, loading, ready([FoundList]), failed(AppError) }
    let onImport: (String) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var phase = YouTubeAccount.shared.isSignedIn ? Phase.loading : .signedOut
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            Group {
                switch phase {
                case .signedOut:
                    ContentUnavailableView {
                        Label("Your YouTube playlists", systemImage: "play.rectangle.on.rectangle")
                    } description: {
                        Text("Sign in on Google’s own page. Mixdeck can only look at your playlists, and never sees your password.")
                    } actions: {
                        Button("Sign In with Google", action: signIn).buttonStyle(.borderedProminent).accessibilityIdentifier("googleSignIn")
                    }
                case .loading: ProgressView().controlSize(.large)
                case .failed(let error): ProblemView(error: error) { attempt += 1 }
                case .ready(let lists):
                    List(lists) { list in FoundListRow(item: list, isArtist: false) { dismiss(); onImport(list.link) } }.listStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("YouTube")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        }
        .task(id: attempt) { if YouTubeAccount.shared.isSignedIn { await load() } }
    }

    private func signIn() {
        Task {
            do {
                try await YouTubeAccount.shared.signIn()
                await app.accounts.refresh()
                attempt += 1
            } catch { show(error) }
        }
    }

    private func load() async {
        phase = .loading
        do { phase = .ready(try await YouTubeAccount.shared.playlists()) } catch { show(error) }
        await app.accounts.refresh()
    }

    private func show(_ error: Error) {
        if error is CancellationError { return }   // the user closed Google's page
        let problem = error as? AppError ?? .message(error.localizedDescription)
        phase = problem == .needsSignIn(.youtube) ? .signedOut : .failed(problem)
    }
}

/// The service's own website: the user signs in, opens a playlist, and imports it with one tap.
struct AccountBrowser: View {
    let account: MusicAccount
    /// Gets the address of the playlist the user chose.
    let onImport: (String) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var page: AccountPage?

    var body: some View {
        NavigationStack {
            Group {
                if let page { site(page) } else { ProgressView().controlSize(.large) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(account.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if let page { ToolbarItem(placement: .primaryAction) { menu(page) } }
            }
        }
        .task { if page == nil { page = AccountPage(account) } }
        .task(id: page?.visits) { await app.accounts.refresh() }
    }

    private func site(_ page: AccountPage) -> some View {
        let shown = page.popup ?? page.webView
        return VStack(spacing: 0) {
            Label(page.host.isEmpty ? "Loading" : page.host, systemImage: page.host.isEmpty ? "hourglass" : "lock.fill")
                .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                .frame(maxWidth: .infinity).padding(.vertical, Space.s)
                .accessibilityLabel(page.host.isEmpty ? "Loading" : "You are on \(page.host)")
            PlayerSurface(webView: shown)
                .id(ObjectIdentifier(shown))
                .overlay {
                    if page.failed { ProblemView(error: .offline) { page.home() }.background(Color(uiColor: .systemBackground)) }
                }
            bottom(page)
        }
    }

    @ViewBuilder private func bottom(_ page: AccountPage) -> some View {
        Group {
            if let link = page.link {
                Button("Import This Playlist") { dismiss(); onImport(link) }
                    .buttonStyle(BigButtonStyle())
                    .accessibilityIdentifier("importThisButton")
            } else if page.refusedGoogle {
                Text("Google doesn’t allow signing in inside other apps. Use your email or phone number for \(account.name) instead.")
            } else if app.accounts.signedIn.contains(account) {
                Text("Open a playlist, and a button to import it appears here.")
            } else {
                Text("Sign in on \(account.name)’s own page above. Mixdeck never sees your password.")
            }
        }
        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, Space.margin).padding(.vertical, Space.m)
        .background(.bar)
    }

    private func menu(_ page: AccountPage) -> some View {
        @Bindable var page = page
        return Menu("Page Options", systemImage: "ellipsis.circle") {
            Button("Back", systemImage: "chevron.backward") { page.webView.goBack() }
            Button("Reload", systemImage: "arrow.clockwise") { page.webView.reload() }
            Button("Start Over", systemImage: "house") { page.home() }
            Toggle("Desktop Site", isOn: $page.wantsDesktop)
        }
    }
}

@MainActor @Observable
final class AccountPage: NSObject {
    let account: MusicAccount
    private(set) var host = ""
    /// The address of the playlist, album or song that is open.
    private(set) var link: String?
    private(set) var failed = false
    private(set) var refusedGoogle = false
    /// A sign-in window the site opened.
    private(set) var popup: WKWebView?
    /// Goes up with every page, because signing in or out ends with one.
    private(set) var visits = 0
    var wantsDesktop = false { didSet { webView.reload() } }
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private var watch: NSKeyValueObservation?

    init(_ account: MusicAccount) {
        self.account = account
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.preferences.javaScriptCanOpenWindowsAutomatically = true   // Apple signs in through a second window
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        // These sites change pages without loading a new one, so the address itself has to be watched.
        watch = webView.observe(\.url) { [weak self] _, _ in DispatchQueue.main.async { self?.moved() } }
        home()
    }

    func home() {
        failed = false
        closePopup()
        webView.load(URLRequest(url: account.start))
    }

    private func moved() {
        visits += 1
        guard let url = webView.url else { return }
        host = url.host ?? ""
        link = Self.importable(url)
        if link != nil { refusedGoogle = false }
    }

    static func importable(_ url: URL) -> String? {
        switch ImportLink.parse(url.absoluteString) {
        case .spotifyPlaylist, .page, .account: url.absoluteString
        default: nil
        }
    }

    private func closePopup() { popup?.stopLoading(); popup = nil }
}

extension AccountPage: WKNavigationDelegate, WKUIDelegate {
    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        preferences.preferredContentMode = wantsDesktop ? .desktop : .recommended
        guard let url = action.request.url, action.targetFrame?.isMainFrame ?? true else { return (.allow, preferences) }
        // Links that would open the service's app instead of the page.
        guard ["https", "http", "about"].contains(url.scheme?.lowercased() ?? "") else { return (.cancel, preferences) }
        if url.host?.lowercased() == "accounts.google.com" {
            refusedGoogle = true
            closePopup()
            return (.cancel, preferences)
        }
        return (.allow, preferences)
    }
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { failed = false; visits += 1 }
    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // A page that made way for another one, or a link that was not followed, is not a failure.
        let problem = error as NSError
        if view === webView, problem.domain == NSURLErrorDomain, problem.code != NSURLErrorCancelled { failed = true }
    }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) { view.reload() }

    func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let new = WKWebView(frame: view.bounds, configuration: configuration)
        new.navigationDelegate = self
        new.uiDelegate = self
        popup = new
        return new
    }
    func webViewDidClose(_ view: WKWebView) { if view === popup { popup = nil; visits += 1 } }
}
