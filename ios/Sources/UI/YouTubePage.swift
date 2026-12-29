import SwiftUI
import WebKit

/// YouTube's own mobile site, for finding a video without a key. Nothing is read from the page:
/// Mixdeck only sees the address of the video the user opens, and plays that in the official player.
struct YouTubePage: View {
    let words: String
    /// The imported song this search is for. Nil when the video should simply play.
    var importing: (job: UUID, row: UUID)?
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @State private var browser = YouTubeBrowser()
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            Text(importing == nil ? "Tap a video to play it in Mixdeck" : "Tap the video to use for this song")
                .font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(.vertical, Space.s)
            PlayerSurface(webView: browser.webView)
                .overlay {
                    if browser.failed {
                        ProblemView(error: .offline) { browser.search(words) }.background(Color(uiColor: .systemBackground))
                    } else if browser.isLoading {
                        ProgressView().controlSize(.large).accessibilityLabel("Loading YouTube")
                    }
                }
        }
        .navigationTitle("YouTube")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Back to Results", systemImage: "arrow.uturn.backward") { browser.webView.goBack() }.disabled(!browser.canGoBack)
        }
        .onAppear {
            browser.onPick = { pick($0) }
            if browser.webView.url == nil { browser.search(words) }
        }
        .onDisappear { task?.cancel() }
    }

    private func pick(_ id: String) {
        task?.cancel()
        task = Task {
            do {
                let video = try await app.importer.youtube.title(of: id)
                try Task.checkCancellation()
                if let importing {
                    app.choose(video, for: importing.row, in: importing.job)
                    app.closeYouTubePick()
                } else {
                    library.remember(video)
                    app.play([video.id])
                }
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                app.say(error.localizedDescription)
            }
        }
    }
}

@MainActor @Observable
final class YouTubeBrowser: NSObject {
    private(set) var isLoading = true
    private(set) var failed = false
    private(set) var canGoBack = false
    @ObservationIgnored var onPick: (String) -> Void = { _ in }
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private var watches: [NSKeyValueObservation] = []
    /// The video address already dealt with, because one tap can be reported more than once.
    @ObservationIgnored private var handled: URL?

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false   // the edge swipe belongs to the app
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        // YouTube changes pages without loading a new one, so the address itself has to be watched.
        watches = [
            webView.observe(\.url) { [weak self] _, _ in DispatchQueue.main.async { self?.moved() } },
            webView.observe(\.canGoBack) { [weak self] _, _ in DispatchQueue.main.async { self?.moved() } },
        ]
    }

    func search(_ words: String) {
        failed = false
        isLoading = true
        webView.load(URLRequest(url: Net.url("https://m.youtube.com/results", ["search_query": words])))
        silence()
    }

    /// This page is only for choosing. Mixdeck's own player is the one that plays.
    private func silence() { webView.setAllMediaPlaybackSuspended(true, completionHandler: nil) }

    private func moved() {
        canGoBack = webView.canGoBack
        guard let url = webView.url, let id = ImportLink.openedVideo(url) else { handled = nil; return }
        guard handled != url else { return }
        handled = url
        silence()
        webView.goBack()   // the results stay where they were
        onPick(id)
    }

    private static func isYouTube(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        // Google's hosts are for its consent and sign-in pages.
        return ["youtube.com", "youtu.be", "google.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }
}

extension YouTubeBrowser: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, action.targetFrame?.isMainFrame ?? true else { return .allow }
        guard url.scheme == "https" || url.scheme == "http" || url.scheme == "about" else { return .cancel }   // "open the YouTube app"
        if let id = ImportLink.openedVideo(url) { onPick(id); return .cancel }
        if action.navigationType == .linkActivated, !Self.isYouTube(url) {
            _ = await UIApplication.shared.open(url)
            return .cancel
        }
        return .allow
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { isLoading = false; silence() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { ended(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { ended(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    /// Stopping a page on purpose, as a tap on a video does, also arrives here and is no problem.
    private func ended(_ error: Error) {
        isLoading = false
        let code = (error as NSError).code
        if (error as NSError).domain == NSURLErrorDomain, code != NSURLErrorCancelled { failed = true }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let url = action.request.url else { return nil }
        if let id = ImportLink.openedVideo(url) { onPick(id) }
        else if Self.isYouTube(url) { webView.load(action.request) }
        else if url.scheme == "https" { UIApplication.shared.open(url) }
        return nil
    }
}
