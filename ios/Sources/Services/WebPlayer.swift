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

    /// Whether the upload that is playing is something to watch. Unknown until its title or its picture tells.
    private(set) var picture = MusicVideo.Kind.unknown
    /// The song as iOS should show it outside the app.
    @ObservationIgnored var card: PlayingCard? { didSet { if card != oldValue { sendCard() } } }

    /// How fast songs play. Goes back to normal when the app is opened again.
    private(set) var rate = 1.0
    static let rates = [0.75, 1, 1.25, 1.5, 2]

    /// The equalizer and crossfade the user chose.
    var sound = SoundSettings() {
        didSet {
            guard sound != oldValue else { return }
            forgetFailures()
            if mode != wantedMode { reload() } else { sendBands() }
        }
    }
    enum SoundState { case off, waiting, on, unavailable }
    /// Whether the equalizer and crossfade really work on the song that is on.
    private(set) var soundState = SoundState.off
    /// How the page was built: the plain player, one with the equalizer, or two of those that can overlap.
    private enum Mode: String { case plain, equalizer, overlap }
    @ObservationIgnored private var mode = Mode.plain
    /// Videos that only play without the equalizer and the DJ. Each song gets its own chance, so one of these never stops the rest.
    @ObservationIgnored private var plainVideos: Set<String> = []
    /// Songs in a row without controlled sound. Many mean that something else is wrong, so it rests for a few minutes.
    @ObservationIgnored private var soundFailures = 0
    @ObservationIgnored private var restsUntil = Date.distantPast
    @ObservationIgnored private var secondTry: String?
    private func forgetFailures() { soundFailures = 0; plainVideos = []; restsUntil = .distantPast; secondTry = nil }
    /// Auto DJ is on, or there are saved mixes, so two songs have to be able to play together.
    var mixes = false {
        didSet { if mixes != oldValue { forgetFailures(); if mode != wantedMode { reload() } } }
    }
    /// Players that show an advert at the moment.
    fileprivate(set) var adverts = 0
    /// YouTube's picture only takes taps when they are needed: to start it, and for adverts.
    var takesTaps: Bool { needsTap || adverts > 0 || status != .playing }
    /// How the last transition went, in a few words.
    private(set) var lastMix: String?
    /// One song is turning into the next.
    private(set) var isMixing = false
    /// The music stopped although the video goes on, as in the credits of a music video.
    @ObservationIgnored var onQuiet: () -> Void = {}
    /// What the mixing did lately, for finding out what is wrong on a phone. It names no songs and stays on the phone.
    private(set) var report: [String] = []
    private func note(_ text: String) {
        report.append(Date().formatted(date: .omitted, time: .standard) + " " + text)
        if report.count > 60 { report.removeFirst(report.count - 60) }
    }
    private var wantedMode: Mode {
        guard sound.isOn || mixes, restsUntil < Date(), videoID.map({ !plainVideos.contains($0) }) ?? true else { return .plain }
        return sound.crossfade > 0 || mixes ? .overlap : .equalizer
    }
    /// Two songs can play over each other right now.
    var canOverlap: Bool { ready && mode == .overlap && (soundState == .on || SoundCloud.isSong(videoID)) }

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
        config.userContentController.add(SoundRelay(self), name: "sound")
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
        adverts = 0
        mode = wantedMode
        note("Player: \(mode.rawValue), tries failed: \(soundFailures)")
        soundState = mode == .plain ? (sound.isOn || mixes ? .unavailable : .off) : .waiting
        let scripts = webView.configuration.userContentController
        scripts.removeAllUserScripts()
        for source in FrameScripts.sources(for: Self.base) + [Self.cloudSpeed] + (mode == .plain ? [] : [SoundScript.source(for: Self.base)]) {
            scripts.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        webView.loadHTMLString(Self.page.replacingOccurrences(of: "%MODE%", with: mode.rawValue), baseURL: Self.base)
    }
    /// Builds the page again and carries on at the same spot.
    private func reload() {
        if isPlaying { status = .loading; startWatchdog() }
        loadPage()
    }
    /// The equalizer can't work on this video, so it plays as it always did.
    private func playPlain() {
        guard mode != .plain, let id = videoID, !SoundCloud.isSong(id) else { return }
        note("This song only plays without the DJ")
        soundFailures += 1
        if soundFailures >= 6 { soundFailures = 0; restsUntil = Date().addingTimeInterval(300) }
        plainVideos.insert(id)
        reload()
    }
    private func sendBands() {
        guard mode != .plain else { return }
        script("equalize([\(sound.active.map { String($0) }.joined(separator: ","))],\(sound.headroom))")
    }

    private func sendCard() { if let json = card?.json { script("present(\(json))") } }

    fileprivate static func isSafe(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    // MARK: Controls

    func load(_ id: String, at start: Double = 0, autoplay: Bool = true, fadesIn: Bool = false, with mix: SongMix? = nil) {
        // The ID goes into a script, so nothing but YouTube's own characters may pass.
        guard Self.isSafe(id) else {
            videoID = nil
            status = .failed("This song’s YouTube link is damaged.")
            return
        }
        // There is one SoundCloud player, so two of its songs can't overlap.
        let overlap = autoplay && canOverlap && !(SoundCloud.isSong(id) && SoundCloud.isSong(videoID)) ? mix : nil
        if id != videoID { picture = SoundCloud.isSong(id) ? .picture : .unknown }   // the same video again is no news
        videoID = id
        prepared = nil
        // Going back to the equalizer after a song without it waits until the app is open: a locked phone may not load a page.
        let canRebuild = mode != .plain || UIApplication.shared.applicationState != .background
        if pageFailed || (mode != wantedMode && canRebuild) { loadPage() }
        position = start
        duration = 0
        needsTap = false
        jump = nil
        status = autoplay ? .loading : .paused
        script("named=unsure=''")
        isMixing = overlap != nil
        if let mix, overlap == nil { note("No mix (\(Int(mix.seconds)) s wanted): player \(mode.rawValue), sound \(soundState)") }
        if let overlap {
            note("Mix started, \(Int(overlap.seconds)) s")
            script("cross('\(id)',\(start),{style:'\(overlap.style.rawValue)',seconds:\(overlap.seconds),match:\(overlap.matchesBeat)})")
        } else {
            script("cut();choose('\(id)')")
            run("\(autoplay ? "loadVideoById" : "cueVideoById")({videoId:'\(id)',startSeconds:\(start)})")
            script(fadesIn ? "ramp(20,100,3000)" : "full()")
        }
        if autoplay { startWatchdog(); holdPageAwake() } else { watchdog?.cancel() }
    }
    /// Warms the next song up in the second player, unheard, to find its beat. `free` lets it skip a quiet opening.
    func getReady(_ id: String, at start: Double, free: Bool) {
        guard canOverlap, Self.isSafe(id), prepared != "\(id)@\(start)" else { return }
        prepared = "\(id)@\(start)"
        script("prepare('\(id)',\(start),\(free))")
    }
    @ObservationIgnored private var prepared: String?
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
    func pause() { watchdog?.cancel(); prepared = nil; script("cut()"); run("pauseVideo()"); needsTap = false; if isPlaying { status = .paused } }
    func seek(to seconds: Double) {
        position = seconds
        jump = (to: seconds, until: Date().addingTimeInterval(1.5))
        script("jump(\(seconds))")
    }
    func setRate(_ new: Double) {
        rate = new
        script("userRate=\(new)")
        run("setPlaybackRate(\(new))")
        onStatus()
    }
    func stop() { watchdog?.cancel(); script("cut()"); run("stopVideo()"); needsTap = false; isMixing = false; videoID = nil; picture = .unknown; status = .idle; position = 0; duration = 0 }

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
            if self.ready, self.mode != .plain, !SoundCloud.isSong(self.videoID) { return self.playPlain() }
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
        case "mixed":
            lastMix = SongMix.summary(style: body["style"] as? String ?? "", matched: body["matched"] as? Bool ?? false,
                                      from: body["from"] as? Double ?? 0, to: body["to"] as? Double ?? 0)
            note("Mixing: \(lastMix ?? "")\(body["looped"] as? Bool == true ? ", looped" : ", both playing")")
        case "levels":
            note("Halfway: first song \(Self.level(body["from"])), next song \(Self.level(body["to"]))")
        case "alone":
            note("The iPhone stopped the first song, so its loop takes over")
        case "nowarmup":
            UserDefaults.standard.set(UIDevice.current.systemVersion, forKey: Self.aloneKey)
            note("The iPhone plays one song at a time, so mixes use a loop")
        case "mixend": isMixing = false
        case "ready":
            ready = true
            script("userRate=\(rate);alone=noWarmup=\(UserDefaults.standard.string(forKey: Self.aloneKey) == UIDevice.current.systemVersion)")
            sendBands()
            sendCard()
            if let id = videoID {
                let before = status
                load(id, at: position, autoplay: isPlaying)
                if case .failed = before { status = before }   // the user still has to know, and the music resumes by it
            }
        case "offline":
            pageFailed = true
            watchdog?.cancel()
            if videoID != nil { status = .failed("Couldn’t reach YouTube.") }
        case "time":
            if let jump, Date() < jump.until, abs(value - jump.to) > 3 { return }
            position = value
            onTime(value)
            if let d = body["duration"] as? Double, d > 0, d != duration, let id = videoID { duration = d; onDuration(id, d) }
        case "about":
            let told = MusicVideo.kind(title: body["title"] as? String ?? "", channel: body["channel"] as? String ?? "")
            if told != .unknown { picture = told } else if let id = videoID { script("look('\(id)')") }
        case "moves": picture = value == 1 ? .video : .picture
        case "blocked":
            note("The iPhone wants a tap first")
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
            if SoundCloud.isSong(id) {
                // 900: SoundCloud only gives a preview. 901: it never started, which may be the connection.
                status = .failed(code == 901 ? "SoundCloud didn’t start this song. Check your connection." : code == 900 ? "SoundCloud only plays a preview of this song." : "This song isn’t on SoundCloud any more.")
                return onRefused(id, code != 901)
            }
            if mode != .plain, ![2, 100, 101, 150].contains(code) { return playPlain() }
            switch code {
            case 2, 100: status = .failed("This video was removed or is private.")
            case 101, 150: status = .failed("YouTube won’t play this video here.")
            default: status = .failed("YouTube couldn’t play this video (error \(code)).")
            }
            onRefused(id, [2, 100, 101, 150].contains(code))
        default: break
        }
    }

    /// The iOS version that let only one song sound at a time. After an update it is tried again.
    private static let aloneKey = "oneSongAtATime"
    private static func level(_ value: Any?) -> String {
        guard let level = value as? Double, level >= 0 else { return "unknown" }
        return level < 0.003 ? "silent" : "heard"
    }

    /// News from the equalizer inside YouTube's player.
    fileprivate func heard(_ news: String) {
        guard mode != .plain else { return }
        if news != "hello" { note("Sound: \(news)") }
        switch news {
        case "on": soundState = .on; soundFailures = 0
        case "plain": soundState = .unavailable
        case "quiet": if status == .playing, !isMixing { onQuiet() }
        case "silent":
            guard status == .playing, let id = videoID else { return }
            // A fresh page often helps. If not, better the plain song than none.
            if secondTry == id { playPlain() } else { secondTry = id; reload() }
        default: break
        }
    }

    /// SoundCloud's player has no speed setting of its own.
    private static let cloudSpeed = """
    if (window !== window.top && location.hostname === 'w.soundcloud.com') (function() {
      var heard = [], speed = 1, play = HTMLMediaElement.prototype.play;
      function set() { heard.forEach(function(one) { one.playbackRate = speed; }); }
      HTMLMediaElement.prototype.play = function() { if (heard.indexOf(this) < 0) heard.push(this); set(); return play.apply(this, arguments); };
      document.addEventListener('playing', set, true);
      addEventListener('message', function(e) { if (e.source === window.parent && e.data && e.data.mixdeckRate) { speed = Number(e.data.mixdeckRate) || 1; set(); } });
    })();
    """

    private static let page = #"""
    <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,user-scalable=no">
    <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}iframe{position:absolute;inset:0;width:100%;height:100%;border:0;display:block}</style></head>
    <body><script>
    // p is the player being heard. With crossfade there is a second one, and they take turns.
    var mode = '%MODE%', players = [], opened = 0, active = 0, p, going = null, warmup = null, noWarmup = false, userRate = 1;
    var say = function(event, value, duration) { webkit.messageHandlers.player.postMessage({event: event, value: value || 0, duration: duration || 0, video: current()}); };
    function current() { try { return (p.getVideoData() || {}).video_id || ''; } catch (e) { return ''; } }
    // Web pages that process sound go quiet when the phone locks, unless they say that music is what they are for.
    if (mode !== 'plain') try { navigator.audioSession.type = 'playback'; } catch (e) {}
    function onYouTubeIframeAPIReady() {
      for (var i = 0; i < (mode === 'overlap' ? 2 : 1); i++) add(i);
      p = players[0];
      front();
    }
    function add(i) {
      var spot = document.createElement('div');
      spot.id = 'p' + i;
      document.body.appendChild(spot);
      players[i] = new YT.Player(spot.id, {width: '100%', height: '100%', playerVars: {playsinline: 1, rel: 0, controls: 0, fs: 0, disablekb: 1, iv_load_policy: 3, origin: location.origin}, events: {
        onReady: function() { if (++opened === players.length) say('ready'); },
        onStateChange: function(e) {
          if (i !== active) {
            if (warmup && warmup.i === i && e.data === 1) return listen();
            // The iPhone doesn't let two songs sound together after all.
            if (going && going.mixing && going.was === i && e.data === 2 && !going.solo && !going.decked && going.old.getDuration() - going.old.getCurrentTime() > 1) rescue();
            return;
          }
          // The silent warm-up must never stop the music. If it does, there won't be another.
          if (e.data === 2 && warmup && !warmup.done && Date.now() - warmup.heard < 1500 && Date.now() - jumped > 3000) { noWarmup = alone = true; say('nowarmup'); stopWarmup(); p.playVideo(); return; }
          if (going && !going.began && e.data === 1) overlap();
          say('state', e.data); tick();
        },
        onError: function(e) { if (i === active) say('error', e.data); else stopWarmup(); },
        onAutoplayBlocked: function() { if (i === active) say('blocked'); }
      }});
      // iOS only lets the frame keep its sound on a locked phone if it has this. The app has no microphone access to give.
      if (mode !== 'plain') { var frame = document.getElementById(spot.id); if (frame) frame.allow = (frame.allow ? frame.allow + '; ' : '') + 'autoplay; microphone'; }
    }
    // SoundCloud's own player, for songs that are only there. It behaves like a YouTube player, so it can be p. On an iPhone its
    // sound can't be changed, so in a mix only the YouTube song fades. Made when first needed.
    var cloud = null;
    function isCloud(id) { return String(id).indexOf('soundcloud-') === 0; }
    function slotFor(id) { return isCloud(id) ? 2 : active === 2 ? 0 : 1 - active; }
    // Puts the right player in charge before a song loads.
    function choose(id) {
      var to = isCloud(id) ? 2 : active === 2 ? 0 : active;
      if (to === active) return;
      var old = p;
      active = to;
      p = to === 2 ? makeCloud() : players[to];
      p.unMute();
      front();
      old.stopVideo();
    }
    function makeCloud() {
      if (cloud) return cloud;
      var frame = document.createElement('iframe'), me = {}, w = null, E, turn = 0;
      var id = '', at = 0, length = 0, state = -1, startAt = 0, wants = false, open = false, last = 0, jumped = 0, jumps = 0, speed = 1;
      frame.id = 'cloud';
      frame.allow = 'autoplay; encrypted-media; microphone';
      document.body.appendChild(frame);
      function link() { return 'https://api.soundcloud.com/tracks/' + id.slice(11); }
      function set(to) {
        if (state === to) return;
        state = to;
        if (active !== 2) return;
        if (going && !going.began && to === 1) overlap();
        say('state', to); tick();
      }
      function fail(code) { if (active === 2 && id) say('error', code); }
      function pace() { if (frame.contentWindow) frame.contentWindow.postMessage({mixdeckRate: speed}, '*'); }
      function listen() {
        w.bind(E.PLAY, function() { if (open && !wants) w.pause(); });
        w.bind(E.PLAY_PROGRESS, function(e) {
          if (!open) return;
          var now = e.currentPosition / 1000, runs = now > last && now < last + 3;
          last = now;
          if (!wants || !runs) return;
          // A jump made before the song runs is forgotten, so it is made now and checked.
          if (startAt) {
            if (Math.abs(now - startAt) < 5 || jumps > 3) startAt = 0;
            else { if (Date.now() - jumped > 1500) { jumped = Date.now(); jumps++; w.seekTo(startAt * 1000); } return; }
          }
          at = now; set(1);
        });
        w.bind(E.PAUSE, function() { if (open && state === 1 && at < length - 1) set(2); });
        w.bind(E.FINISH, function() { if (open) { wants = false; set(0); } });
        w.bind(E.ERROR, function() { fail(100); });
      }
      function loaded(mine) {
        if (mine !== turn) return;
        w.getCurrentSound(function(s) {
          if (mine !== turn) return;
          if (!s) return fail(100);
          length = s.duration / 1000;
          if ((s.full_duration || s.duration) - s.duration > 5000) return fail(900);   // only a preview
          open = true; pace();
          if (!wants) return set(5);
          w.play();
          setTimeout(function() { if (mine === turn && wants && state === -1) fail(901); }, 12000);
        });
      }
      function load(what, autoplay) {
        var mine = ++turn;
        open = false; id = what.videoId; startAt = what.startSeconds || 0; at = startAt; length = 0; wants = autoplay; state = -1; last = jumped = jumps = 0;
        if (w) { w.pause(); return w.load(link(), {auto_play: false, single_active: false, show_comments: false, hide_related: true, visual: true, callback: function() { loaded(mine); }}); }
        function begin() {
          if (mine !== turn) return;
          frame.src = 'https://w.soundcloud.com/player/?url=' + encodeURIComponent(link()) + '&auto_play=false&single_active=false&show_comments=false&hide_related=true&visual=true';
          w = SC.Widget(frame); E = SC.Widget.Events;
          w.bind(E.READY, function ready() { w.unbind(E.READY); listen(); if (mine === turn) loaded(mine); else load({videoId: id, startSeconds: startAt}, wants); });
        }
        if (window.SC) return begin();
        var s = document.createElement('script');
        s.src = 'https://w.soundcloud.com/player/api.js'; s.onload = begin; s.onerror = function() { fail(901); };
        document.head.appendChild(s);
      }
      me.loadVideoById = function(what) { load(what, true); };
      me.cueVideoById = function(what) { load(what, false); };
      me.playVideo = function() { wants = true; if (open) w.play(); };
      me.pauseVideo = function() { wants = false; if (open) w.pause(); };
      me.stopVideo = function() { turn++; wants = false; if (open) w.pause(); open = false; at = 0; state = -1; };
      me.seekTo = function(s) { at = last = s; if (open && (state === 1 || state === 2)) w.seekTo(s * 1000); else startAt = s; };
      me.setPlaybackRate = function(r) { speed = r; pace(); };
      me.setVolume = me.mute = me.unMute = function() {};
      me.getCurrentTime = function() { return at; };
      me.getDuration = function() { return length; };
      me.getPlayerState = function() { return state; };
      me.getVideoData = function() { return {video_id: id}; };
      return cloud = me;
    }

    function front() {
      if (cloud) { var f = document.getElementById('cloud'); f.style.zIndex = active === 2 ? 2 : 0; f.style.pointerEvents = active === 2 ? 'auto' : 'none'; }
      players.forEach(function(one, i) { var frame = document.getElementById('p' + i); if (frame) { frame.style.zIndex = i === active ? 2 : 1; frame.style.pointerEvents = i === active ? 'auto' : 'none'; } });
    }

    // The song as the lock screen, a watch or a car should show it. Frames ask for it when they open and when they start to play.
    var song = null;
    function present(s) { song = s; document.querySelectorAll('iframe').forEach(function(frame) { if (frame.contentWindow) frame.contentWindow.postMessage({mixdeckSong: s}, '*'); }); }
    addEventListener('message', function(e) { if (song && e.data && e.data.mixdeckAsks === 'song') e.source.postMessage({mixdeckSong: song}, '*'); });

    // Says once for each video what it is called. When that doesn't tell whether there is something to watch, the app asks for
    // a look at the picture.
    var named = '', unsure = '', looked = 0, looks = 0;
    function look(id) { unsure = id; looked = looks = 0; }
    function describe() {
      if (active === 2 || p.getPlayerState() !== 1) return;
      var about = p.getVideoData() || {}, id = about.video_id;
      if (id && id !== named && about.title) { named = id; webkit.messageHandlers.player.postMessage({event: 'about', title: String(about.title), channel: String(about.author || ''), video: id}); }
      if (!id || id !== unsure || document.hidden || looks > 3 || Date.now() - looked < 20000) return;
      looked = Date.now(); looks++;
      var frame = document.getElementById('p' + active);
      if (frame && frame.contentWindow) frame.contentWindow.postMessage({mixdeckLook: id}, '*');
    }
    addEventListener('message', function(e) {
      var m = e.data && e.data.mixdeckMoves, frame = document.getElementById('p' + active);
      if (!m || !frame || e.source !== frame.contentWindow || m.id !== unsure || m.id !== current()) return;
      unsure = '';
      if (m.moves !== null) say('moves', m.moves ? 1 : 0);
    });

    function tell(i, order) { var frame = document.getElementById('p' + i); if (mode !== 'plain' && frame && frame.contentWindow) frame.contentWindow.postMessage({mixdeckSound: order}, '*'); }

    function equalize(bands, room) { players.forEach(function(one, i) { tell(i, {bands: bands, room: room}); }); }
    // Asks a player what beat it hears.
    var asked = 0, answers = {};
    addEventListener('message', function(e) { var h = e.data && e.data.mixdeckHeard; if (h && answers[h.ask]) { answers[h.ask](h); delete answers[h.ask]; } });
    function request(i, order, transfer) {
      if (i === 2) return Promise.resolve(null);   // SoundCloud's sound can't be heard here
      return new Promise(function(done) {
        var id = ++asked, frame = document.getElementById('p' + i);
        answers[id] = done;
        if (frame && frame.contentWindow) frame.contentWindow.postMessage({mixdeckSound: order(id)}, '*', transfer || []);
        setTimeout(function() { if (answers[id]) { delete answers[id]; done(null); } }, 1500);
      });
    }
    function ask(i) { return request(i, function(id) { return {ask: id}; }); }

    // The beat of songs heard before. It stays right after a jump, and lets a song be mixed without listening to it first.
    var known = {};
    try { known = JSON.parse(localStorage.getItem('beats') || '{}'); } catch (e) {}
    function learn(id, beat) {
      if (!id || !beat || beat.sure < 0.19) return;
      var k = known[id], fresh = {bpm: beat.bpm, at: beat.at, sure: beat.sure, first: beat.first, from: beat.at, off: 0.003, bars: [beat.sure, 0, 0, 0]};
      if (k && k.bars && Math.abs(beat.bpm / k.bpm - 1) < 0.015) {
        // The same beat, heard further on. The distance gives the speed far more exactly than one stretch can.
        var away = beat.at - k.from, beats = away * k.bpm / 60, n = Math.round(beats);
        if (Math.abs(beats) * k.off < 0.3) {
          if (n && 0.08 / Math.abs(n) < k.off) { k.bpm = n * 60 / away; k.off = 0.08 / Math.abs(n); }
          // Which beat begins the bar is decided by vote.
          var step = ((Math.round((beat.at - k.at) * k.bpm / 60) % 4) + 4) % 4, best = 0;
          k.bars[step] += beat.sure;
          for (var i = 1; i < 4; i++) if (k.bars[i] > k.bars[best]) best = i;
          k.at = beat.at + (best - step) * 60 / k.bpm;
          k.bars = k.bars.slice(best).concat(k.bars.slice(0, best));
          k.sure = Math.max(k.sure, beat.sure);
        } else if (beat.sure >= k.sure) known[id] = fresh;
      } else if (!k || beat.sure >= k.sure) known[id] = fresh;
      var all = Object.keys(known);
      if (all.length > 600) delete known[all[0]];
      try { localStorage.setItem('beats', JSON.stringify(known)); } catch (e) {}
    }
    if (mode === 'overlap') setInterval(async function() {
      if (going || !p || active === 2 || p.getPlayerState() !== 1) return;
      var id = current(), h = await ask(active);
      if (h && !going && id === current()) learn(id, h.beat);
    }, 7000);

    // The next song runs without being heard for a few seconds, to find its beat and where its sound begins. Then it waits.
    function prepare(id, at, free) {
      if (players.length < 2 || isCloud(id) || going || (warmup && warmup.key === id + '@' + at)) return;
      var i = slotFor(id);
      warmup = {i: i, key: id + '@' + at, at: at, heard: 0, beat: null, start: at, tries: free ? 2 : 0, looks: 2};
      tell(i, {fade: [0, 0, 0], clear: 1, forget: 1});
      players[i].mute();
      if (known[id]) {
        warmup.beat = known[id]; warmup.start = startOf(warmup); warmup.heard = 1; warmup.done = true;
        return players[i].cueVideoById({videoId: id, startSeconds: warmup.start});
      }
      if (noWarmup) players[i].cueVideoById({videoId: id, startSeconds: at}); else players[i].loadVideoById({videoId: id, startSeconds: at});
    }
    function listen() {
      var w = warmup, q = players[w.i];
      if (w.heard) return;
      w.heard = Date.now();
      q.unMute();
      setTimeout(async function check() {
        if (warmup !== w) return;
        var h = await ask(w.i);
        if (warmup !== w) return;
        var id = w.key.split('@')[0];
        learn(id, h && h.beat);
        if (!w.beat || (h && h.beat && h.beat.sure > w.beat.sure)) { var first = w.beat && w.beat.first; w.beat = h && h.beat; if (w.beat && first) w.beat.first = first; }
        // Music videos can open with a long quiet scene. Looks further on for the music.
        if (w.tries && w.beat && w.beat.quiet) { w.tries--; w.at += 15; q.seekTo(w.at, true); tell(w.i, {forget: 1}); return setTimeout(check, 11000); }
        // An opening without drums says little. The beat further on counts back to the start.
        if (!(w.beat && w.beat.sure > 0.25) && w.looks) { w.looks--; q.seekTo(w.at + 25 * (2 - w.looks), true); tell(w.i, {forget: 1}); return setTimeout(check, 11000); }
        if (known[id]) w.beat = {bpm: known[id].bpm, at: known[id].at, sure: known[id].sure, first: w.beat ? w.beat.first : null};
        w.start = startOf(w);
        w.done = true;
        q.mute(); q.pauseVideo(); q.seekTo(w.start, true);
      }, 11000);
    }
    // Skips silence at the start, and begins on a beat when there is a clear one.
    function startOf(w) {
      var b = w.beat, start = w.at;
      if (!b) return start;
      if (b.first !== null && b.first > start + 0.4 && b.first < start + 8) start = b.first - 0.05;
      if (b.sure > 0.19) { var beat = 60 / b.bpm; start = b.at + Math.ceil((start - b.at) / beat / 4 - 0.05) * beat * 4; }
      return Math.max(0, start);
    }
    function stopWarmup() { if (!warmup) return; var q = players[warmup.i]; warmup = null; if (q) { q.mute(); q.stopVideo(); } }

    // The user goes to another place. In the middle of a mix that is a place in the new song.
    var jumped = 0;
    function jump(s) { jumped = Date.now(); if (going) cut(); p.seekTo(s, true); }

    // Where two songs may not sound together, one fades out and then the next fades in.
    var alone = false;
    function solo(seconds) {
      var g = going;
      alone = g.solo = true;
      clearTimeout(g.timer);
      tell(active, {fade: [null, 1, seconds], clear: 1});
      say('alone');
      g.timer = setTimeout(cut, seconds * 1000 + 100);
    }

    // The next song starts in the other player without sound. Once it runs, both are heard while one turns into the other.
    function cross(id, at, plan) {
      var ready = warmup && warmup.key === id + '@' + at ? warmup : null;
      if (ready) warmup = null;
      cut();
      var leaving = current();
      going = {old: p, was: active, from: leaving, plan: plan, began: false, since: Date.now(), beat: ready && ready.beat};
      if (alone && (active === 2 || isCloud(id))) tell(active, {fade: [null, 0, 2]});
      active = slotFor(id);
      p = active === 2 ? makeCloud() : players[active];
      front();
      tell(active, {fade: [0, 0, 0]});
      p.mute();
      if (ready && (ready.done || noWarmup)) p.playVideo();
      else if (ready) { p.mute(); p.seekTo(at, true); p.playVideo(); if (ready.heard) overlap(); }
      else p.loadVideoById({videoId: id, startSeconds: at});
    }
    async function overlap() {
      var g = going, plan = g.plan;
      if (g.began) return;
      g.began = true;
      var plain = g.was === 2 || active === 2;
      if (plain && alone) return solo(0.8);
      // The new song still runs without sound here, because an iPhone may stop the old one as soon as another is heard.
      var pair = await Promise.all([ask(g.was), ask(active)]);
      if (going !== g || g.solo) return;
      if (pair[0]) learn(g.from, pair[0].beat);
      var a = pair[0], b = pair[1], found = known[g.from] || (a && a.beat), mine = known[current()] || g.beat || (b && b.beat), rate = userRate, matched = false, length = 0;
      if (found && !(found.sure > 0.19)) found = null;
      if (plan.match && a && found && mine && mine.sure > 0.19) {
        // Half and double speed count as the same beat.
        var ratio = found.bpm * a.rate / mine.bpm / userRate, pace = a.rate, slow = plan.seconds >= 8 && !plain;
        while (ratio > 1.42) ratio /= 2;
        while (ratio < 0.7) ratio *= 2;
        // Close tempos: only the next song bends. Further apart they meet in the middle, and the first one gets there gradually.
        if (Math.abs(ratio - 1) <= (slow ? 0.06 : 0.14)) matched = true;
        else if (slow && Math.abs(Math.log(ratio)) <= Math.log(1.3)) { matched = true; pace = a.rate / Math.sqrt(ratio); ratio = Math.sqrt(ratio); }
        if (matched) {
          rate = ratio * userRate;
          length = 60 / Math.max(found.bpm * pace, mine.bpm * rate);
          tell(active, {rate: rate});
          if (pace !== a.rate) {
            g.bent = true;
            tell(g.was, {settle: {rate: pace, over: 4}});
            await new Promise(function(r) { setTimeout(r, 4600); });
            if (going !== g || g.solo) return;
          }
        }
      }
      if (matched) {
        for (var turn = 0; turn < 2; turn++) {
          pair = await Promise.all([ask(g.was), ask(active)]);
          if (going !== g || g.solo) return;
          a = pair[0] || a; b = pair[1];
          if (!b) break;
          // Bars fall on bars: first by up to two beats, then the last bit.
          var then = b.clock, old = a.place + (then - a.clock) / 1000 * a.rate, step = turn === 0 ? 4 * length : length;
          var by = ((old - found.at) / a.rate - (b.place - mine.at) / rate) / step;
          by = (by - Math.round(by)) * step;
          g.off = by;
          tell(active, {align: {by: by, rate: rate}});
          if (turn === 0) await new Promise(function(r) { setTimeout(r, Math.abs(by) / 0.5 * 1000 + 350); });
          if (going !== g || g.solo) return;
        }
      }
      g.matched = matched;
      g.found = found; g.to = !matched && mine && mine.sure > 0.19 ? {bpm: mine.bpm, at: mine.at} : null; g.speed = a ? a.rate : 1;
      var ends = g.old.getDuration() - g.old.getCurrentTime(), left = ends > 0 ? ends / g.speed - 0.2 : 0;
      var style = plan.style !== 'auto' ? plan.style : plain ? 'smooth' : matched ? 'blend' : 'filter';
      g.style = style;
      var seconds = plan.seconds, wait = 0;
      if (matched) {
        // Whole bars, beginning with a bar.
        var bar = 4 * length, now = a.place + (performance.timeOrigin + performance.now() - a.clock) / 1000 * g.speed, into = ((now - found.at) / g.speed % bar + bar) % bar;
        if (plan.seconds >= 8 && style !== 'roll') wait = bar - into;
        if (left > 6 + wait) seconds = Math.min(seconds, left - wait);
        seconds = Math.max(1, Math.round(seconds / bar - 0.2)) * bar;
      } else if (plan.style === 'auto') seconds = Math.min(seconds, 8);
      g.wait = wait;
      // Both songs really play together when there is enough left of the first. Otherwise, or where beats would clash, its end is looped.
      if (!plain && (alone || style === 'roll' || (found && !matched) || left < Math.min(6, seconds)) && await deck(style, seconds, 1, false)) return;
      if (going !== g || g.solo) return;
      if (alone) { p.unMute(); return solo(0.8); }
      if (style === 'roll') style = 'filter';
      if (left < wait + 2) wait = 0;
      seconds = g.seconds = Math.max(0.5, left > 0 ? Math.min(seconds, left - wait) : seconds);
      g.mixing = Date.now() + wait * 1000;
      p.unMute();
      tell(g.was, {mix: {side: 'out', style: style, seconds: seconds, beat: length, wait: wait}});
      tell(active, {mix: {side: 'in', style: style, seconds: seconds, beat: length, wait: wait}});
      mixed(g, style, false);
      check(g, seconds + wait);
      // An echo rings on for a moment.
      g.timer = setTimeout(cut, (wait + seconds) * 1000 + (style === 'echo' || style === 'blend' ? 2200 : 300));
    }
    function mixed(g, style, looped) {
      var to = g.beat || known[current()];
      webkit.messageHandlers.player.postMessage({event: 'mixed', style: style, matched: !!g.matched, looped: looped, from: g.found ? g.found.bpm : 0, to: to ? to.bpm : 0});
    }
    // Halfway both should be heard. The DJ report says whether they were.
    function check(g, seconds) {
      setTimeout(async function() {
        if (going !== g || g.solo || g.decked) return;
        var both = await Promise.all([ask(g.was), ask(active)]);
        webkit.messageHandlers.player.postMessage({event: 'levels', from: both[0] ? both[0].level : -1, to: both[1] ? both[1].level : -1});
      }, seconds * 500);
    }
    // Loops the last bars of the old song in the new song's own player. That always sounds together with it, on any iPhone.
    async function deck(style, seconds, top, only) {
      var g = going;
      g.decked = true;
      var t = await request(g.was, function(id) { return {tape: id}; });
      if (going !== g) return true;
      if (!t || t.left.length < t.rate * 1.2) { g.decked = false; return false; }
      var beat = g.found ? 60 / (g.found.bpm * t.speed) : 0;
      var d = {left: t.left, right: t.right, rate: t.rate, clock: t.clock, place: t.place, speed: t.speed, beat: beat, at: g.found ? g.found.at : 0, style: style, seconds: seconds, top: top, only: only, to: g.to, wait: only ? Math.max(0, (g.mixing - Date.now()) / 1000) : g.wait};
      var playing = request(active, function(id) { d.ask = id; return {deck: d}; }, [t.left.buffer, t.right.buffer]);
      var answer = await playing;
      if (going !== g) return true;
      if (!answer || !answer.seconds) { g.decked = false; return false; }
      tell(g.was, {fade: [null, 0, 0.04]});
      setTimeout(function() { if (going === g) { g.old.pauseVideo(); p.unMute(); } }, 50);
      if (!only) mixed(g, style, true);
      clearTimeout(g.timer);
      g.timer = setTimeout(cut, answer.seconds * 1000 + (style === 'echo' || style === 'roll' || style === 'blend' ? 2200 : 300));
      return true;
    }
    // The iPhone stopped the old song in the middle of a mix. Its loop takes over from there.
    async function rescue() {
      var g = going, done = Math.max(0, Math.min(1, (Date.now() - g.mixing) / 1000 / g.seconds));
      alone = true;
      say('alone');
      var ok = await deck(g.style === 'roll' ? 'smooth' : done < 0.1 ? g.style : 'smooth', Math.max(1, g.seconds * (1 - done)), Math.cos(done * Math.PI / 2) || 0.01, true);
      if (!ok && going === g) solo(0.5);
    }
    // Ends an overlap, finished or not, with only the new song left.
    function cut() {
      stopWarmup();
      if (!going) return;
      var done = going;
      going = null;
      clearTimeout(done.timer);
      done.old.stopVideo();   // stays muted until it is used again
      p.unMute();
      say('mixend');
      tell(active, {fade: [null, 1, 0.1], clear: 1});
      if (done.matched) tell(active, {settle: {rate: userRate, over: 12}});
      setTimeout(function() { if (!going && !warmup) tell(done.was, {fade: [1, 1, 0], clear: 1, rate: 1}); }, 400);
    }

    var fade;
    function full() { clearInterval(fade); p.setVolume(100); tell(active, {fade: [1, 1, 0]}); }
    function ramp(from, to, ms) {
      clearInterval(fade);
      if (mode !== 'plain') return tell(active, {fade: [from / 100, to / 100, ms / 1000]});
      var start = Date.now();
      p.setVolume(from);
      fade = setInterval(function() {
        var done = Math.min(1, (Date.now() - start) / ms);
        p.setVolume(Math.round(from + (to - from) * done));
        if (done === 1) clearInterval(fade);
      }, 100);
    }
    function tick() { if (p && p.getCurrentTime) { say('time', p.getCurrentTime(), p.getDuration()); describe(); } }
    setInterval(function() { if (p && p.getPlayerState && p.getPlayerState() === 1) tick(); }, 500);
    var s = document.createElement('script'); s.src = 'https://www.youtube.com/iframe_api'; s.onerror = function() { say('offline'); }; document.head.appendChild(s);
    </script></body></html>
    """#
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
    /// Mixdeck never records.
    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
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
        case "advert": owner?.adverts += 1
        case "advertOver": owner?.adverts -= 1
        default: break
        }
    }
}

/// Hears whether the equalizer works, from the scripts inside YouTube's frames.
private final class SoundRelay: NSObject, WKScriptMessageHandler {
    weak var owner: WebPlayer?
    init(_ owner: WebPlayer) { self.owner = owner }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !message.frameInfo.isMainFrame, let news = message.body as? String else { return }
        owner?.heard(news)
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
