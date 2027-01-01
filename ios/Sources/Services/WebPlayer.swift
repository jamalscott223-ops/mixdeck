import Foundation
import Observation
import UIKit
import WebKit

/// YouTube's official embedded player in one web view that lives as long as the app.
@MainActor @Observable
final class WebPlayer: NSObject {
    enum Status: Equatable { case idle, loading, playing, paused, ended, failed(String) }

    private(set) var status: Status = .idle { didSet { if status != oldValue { onStatus() } } }
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var videoID: String?
    /// True when iOS wants a tap on the video before it will start.
    private(set) var needsTap = false

    /// How fast songs play. Goes back to normal when the app is opened again.
    private(set) var rate = 1.0
    static let rates = [0.75, 1, 1.25, 1.5, 2]

    @ObservationIgnored var onEnded: () -> Void = {}
    @ObservationIgnored var onStatus: () -> Void = {}
    /// Called when YouTube refuses the video. `permanent` means it will never play here.
    @ObservationIgnored var onRefused: (_ videoID: String, _ permanent: Bool) -> Void = { _, _ in }
    @ObservationIgnored var onDuration: (_ videoID: String, _ seconds: Double) -> Void = { _, _ in }
    @ObservationIgnored var onTime: (Double) -> Void = { _ in }
    /// Next (true) or previous (false), pressed on the web page's own lock-screen controls.
    @ObservationIgnored var onRemote: (_ next: Bool) -> Void = { _ in }
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored private var ready = false
    @ObservationIgnored private var isFading = false
    /// YouTube's script could not be loaded, so the page has to be loaded again.
    @ObservationIgnored private var pageFailed = false
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    /// Where the user just jumped to. Reports from before the jump are ignored, so the scrubber doesn't snap back.
    @ObservationIgnored private var jump: (to: Double, until: Date)?

    var isPlaying: Bool { status == .playing || status == .loading }

    /// YouTube identifies embedding apps by a referrer built from the bundle ID.
    static let base = URL(string: "https://" + (Bundle.main.bundleIdentifier ?? "app.mixdeck.player").lowercased())!

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 356, height: 200), configuration: config)
        super.init()
        config.userContentController.add(MessageRelay(self), name: "player")
        config.userContentController.add(RemoteRelay(self), name: "remote")
        config.userContentController.addUserScript(WKUserScript(source: Self.remoteButtons, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.accessibilityLabel = "YouTube video"
        loadPage()
    }

    private func loadPage() {
        ready = false
        pageFailed = false
        webView.loadHTMLString(Self.page, baseURL: Self.base)
    }

    fileprivate static func isSafe(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    // MARK: Controls

    func load(_ id: String, at start: Double = 0, autoplay: Bool = true, fadesIn: Bool = false) {
        // The ID goes into a script, so nothing but YouTube's own characters may pass.
        guard Self.isSafe(id) else {
            videoID = nil
            status = .failed("This song’s YouTube link is damaged.")
            return
        }
        if pageFailed { loadPage() }
        videoID = id
        position = start
        duration = 0
        needsTap = false
        jump = nil
        status = autoplay ? .loading : .paused
        run("\(autoplay ? "loadVideoById" : "cueVideoById")({videoId:'\(id)',startSeconds:\(start)})")
        isFading = false
        script(fadesIn ? "ramp(20,100,3000)" : "full()")
        if autoplay { startWatchdog(); holdPageAwake() } else { watchdog?.cancel() }
    }
    /// Stops, with the reason nothing is playing.
    func fail(_ problem: String) { stop(); status = .failed(problem) }
    /// Shows a video without starting it, with the reason it isn't playing.
    func show(_ id: String, problem: String) { load(id, autoplay: false); status = .failed(problem) }
    func play() {
        guard let id = videoID else { return }
        if case .failed = status { return load(id, at: position) }
        run("playVideo()")
        status = .loading
        startWatchdog()
        holdPageAwake()
    }
    func pause() { watchdog?.cancel(); run("pauseVideo()"); needsTap = false; if isPlaying { status = .paused } }
    /// Turns the video down before the next one takes over. iOS may ignore a web page's volume, and then the song simply ends early.
    func fadeOut(over seconds: Double) {
        guard !isFading else { return }
        isFading = true
        script("ramp(100,15,\(Int(max(0.2, seconds) * 1000)))")
    }
    func stopFading() {
        guard isFading else { return }
        isFading = false
        script("full()")
    }
    func seek(to seconds: Double) {
        stopFading()
        position = seconds
        jump = (to: seconds, until: Date().addingTimeInterval(1.5))
        run("seekTo(\(seconds),true)")
    }
    func setRate(_ new: Double) {
        rate = new
        run("setPlaybackRate(\(new))")
        onStatus()
    }
    func stop() { watchdog?.cancel(); run("stopVideo()"); needsTap = false; videoID = nil; status = .idle; position = 0; duration = 0 }

    private func run(_ call: String) { script("p.\(call)") }
    private func script(_ text: String) {
        guard ready else { return }   // the page picks up the current state once it is ready
        webView.evaluateJavaScript(text) { _, _ in }
    }

    /// With the phone locked, iOS freezes a silent page within seconds, which is long enough to lose the next song while it
    /// loads. A script that is still being waited for keeps the page running until the music is back.
    private func holdPageAwake() {
        guard ready, UIApplication.shared.applicationState == .background else { return }
        Task { [webView] in
            _ = try? await webView.callAsyncJavaScript(
                "for (let i = 0; i < 60 && p.getPlayerState() !== 1; i++) await new Promise(r => setTimeout(r, 250));", contentWorld: .page)
        }
    }

    /// Never leave the user looking at an endless spinner.
    private func startWatchdog() {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, self.status == .loading, !self.needsTap else { return }
            if !self.ready { self.pageFailed = true }
            self.status = .failed("This is taking too long. Check your connection.")
            if let id = self.videoID { self.onRefused(id, false) }
        }
    }

    // MARK: Messages from the page

    fileprivate func receive(_ body: [String: Any]) {
        let value = body["value"] as? Double ?? 0
        // Late news about the previous video must not be mistaken for the new one.
        if body["event"] as? String != "error", let about = body["video"] as? String, !about.isEmpty, about != videoID { return }
        switch body["event"] as? String {
        case "ready":
            ready = true
            if let id = videoID { load(id, at: position, autoplay: isPlaying) }
        case "offline":
            pageFailed = true
            watchdog?.cancel()
            if videoID != nil { status = .failed("Couldn’t reach YouTube.") }
        case "time":
            if let jump, Date() < jump.until, abs(value - jump.to) > 3 { return }
            position = value
            onTime(value)
            if let d = body["duration"] as? Double, d > 0, d != duration, let id = videoID { duration = d; onDuration(id, d) }
        case "blocked":
            if isPlaying { needsTap = true }
        case "state":
            switch Int(value) {
            case 1:
                watchdog?.cancel(); needsTap = false; status = .playing
                if rate != 1 { run("setPlaybackRate(\(rate))") }   // YouTube forgets it with every video
            case 2: if status == .playing || status == .loading { status = .paused }
            case 3: if status == .playing || status == .ended { status = .loading }
            case 0: if status == .playing || status == .loading { status = .ended; onEnded() }
            default: break
            }
        case "error":
            guard let id = videoID else { return }
            watchdog?.cancel()
            // 2: bad ID. 100: removed or private. 101 and 150: the owner blocks other apps, but YouTube also sends 150
            // when it wants to check that this isn't a bot, so one refusal doesn't prove anything about the video.
            let code = Int(value)
            switch code {
            case 2, 100: status = .failed("This video was removed or is private.")
            case 101, 150: status = .failed("YouTube won’t play this video here.")
            default: status = .failed("YouTube couldn’t play this video (error \(code)).")
            }
            onRefused(id, [2, 100, 101, 150].contains(code))
        default: break
        }
    }

    /// iOS may show the video's own lock-screen controls instead of Mixdeck's. This gives those a next and a previous button.
    private static let remoteButtons = """
    if (window !== window.top) document.addEventListener('playing', function() {
      try {
        navigator.mediaSession.setActionHandler('nexttrack', function() { webkit.messageHandlers.remote.postMessage('next'); });
        navigator.mediaSession.setActionHandler('previoustrack', function() { webkit.messageHandlers.remote.postMessage('back'); });
      } catch (e) {}
    }, true);
    """

    private static let page = """
    <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,user-scalable=no">
    <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#p,iframe{width:100%;height:100%;border:0;display:block}</style></head>
    <body><div id="p"></div><script>
    var p, say = function(event, value, duration) { webkit.messageHandlers.player.postMessage({event: event, value: value || 0, duration: duration || 0, video: current()}); };
    function current() { try { return (p.getVideoData() || {}).video_id || ''; } catch (e) { return ''; } }
    function onYouTubeIframeAPIReady() {
      p = new YT.Player('p', {width: '100%', height: '100%', playerVars: {playsinline: 1, rel: 0, origin: location.origin}, events: {
        onReady: function() { say('ready'); },
        onStateChange: function(e) { say('state', e.data); tick(); },
        onError: function(e) { say('error', e.data); },
        onAutoplayBlocked: function() { say('blocked'); }
      }});
    }
    var fade;
    function full() { clearInterval(fade); p.setVolume(100); }
    function ramp(from, to, ms) {
      clearInterval(fade);
      var start = Date.now();
      p.setVolume(from);
      fade = setInterval(function() {
        var done = Math.min(1, (Date.now() - start) / ms);
        p.setVolume(Math.round(from + (to - from) * done));
        if (done === 1) clearInterval(fade);
      }, 100);
    }
    function tick() { if (p && p.getCurrentTime) say('time', p.getCurrentTime(), p.getDuration()); }
    setInterval(function() { if (p && p.getPlayerState && p.getPlayerState() === 1) tick(); }, 500);
    var s = document.createElement('script'); s.src = 'https://www.youtube.com/iframe_api'; s.onerror = function() { say('offline'); }; document.head.appendChild(s);
    </script></body></html>
    """
}

extension WebPlayer: WKNavigationDelegate, WKUIDelegate {
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // iOS closed the page to save memory. Rebuild it at the same spot.
        loadPage()
        if let id = videoID { load(id, at: position, autoplay: isPlaying) }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, url.scheme == "https" { UIApplication.shared.open(url) }
        return nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.navigationType == .linkActivated, action.targetFrame?.isMainFrame == true, let url = action.request.url else { return .allow }
        _ = await UIApplication.shared.open(url)
        return .cancel
    }
}

/// Breaks the retain cycle between a web view and its message handler.
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    weak var owner: WebPlayer?
    init(_ owner: WebPlayer) { self.owner = owner }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
        owner?.receive(body)
    }
}

/// Hears only the two lock-screen buttons, which come from the video's own frame.
private final class RemoteRelay: NSObject, WKScriptMessageHandler {
    weak var owner: WebPlayer?
    init(_ owner: WebPlayer) { self.owner = owner }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.body as? String {
        case "next": owner?.onRemote(true)
        case "back": owner?.onRemote(false)
        default: break
        }
    }
}

/// Lists a public YouTube playlist without a key, by asking the official player which videos it holds. Never plays anything.
@MainActor
final class PlaylistReader: NSObject, WKScriptMessageHandler {
    private var web: WKWebView?
    private var done: ((Result<[String], Error>) -> Void)?

    static func videoIDs(in list: String) async throws -> [String] { try await PlaylistReader().read(list) }

    private func read(_ list: String) async throws -> [String] {
        guard WebPlayer.isSafe(list) else { throw AppError.invalidLink }   // it goes into a script
        let html = """
        <!DOCTYPE html><html><body><div id="p"></div><script>
        var sent = false, send = function(v) { if (!sent) { sent = true; webkit.messageHandlers.list.postMessage(v); } };
        function onYouTubeIframeAPIReady() { var p = new YT.Player('p', {width: 356, height: 200, playerVars: {playsinline: 1, origin: location.origin}, events: {
          onReady: function() { p.cuePlaylist({listType: 'playlist', list: '\(list)'}); },
          onStateChange: function(e) { if (e.data === 5) send(p.getPlaylist() || []); },
          onError: function() { send([]); } }}); }
        var s = document.createElement('script'); s.src = 'https://www.youtube.com/iframe_api'; s.onerror = function() { send('offline'); }; document.head.appendChild(s);
        </script></body></html>
        """
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.finish(.failure(AppError.message("YouTube took too long to answer. Try again."))) }
        }
        defer { timeout.cancel() }
        let ids = try await withCheckedThrowingContinuation { (c: CheckedContinuation<[String], Error>) in
            done = { c.resume(with: $0) }
            let config = WKWebViewConfiguration()
            config.userContentController.add(self, name: "list")
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 356, height: 200), configuration: config)
            web = view
            // iOS can suspend a page that is in no window. Behind the app's own views it keeps running.
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.insertSubview(view, at: 0)
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            view.loadHTMLString(html, baseURL: WebPlayer.base)
        }
        guard !ids.isEmpty else { throw AppError.message("YouTube wouldn’t open this playlist. It may be private, empty or deleted. Ask its owner to make it Public or Unlisted.") }
        return ids
    }

    private func finish(_ result: Result<[String], Error>) {
        guard let done else { return }
        self.done = nil
        web?.configuration.userContentController.removeScriptMessageHandler(forName: "list")
        web?.removeFromSuperview()
        web = nil
        done(result)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.body as? String == "offline" { finish(.failure(AppError.offline)) }
        else { finish(.success((message.body as? [String]) ?? [])) }
    }
}
