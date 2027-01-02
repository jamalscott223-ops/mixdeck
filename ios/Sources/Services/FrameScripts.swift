import Foundation

/// What the lock screen, Control Center, an Apple Watch and a car show for a song.
struct PlayingCard: Encodable, Equatable {
    var title: String
    var artist: String
    /// The same cover, largest first.
    var art: [String]

    init(_ song: Song) {
        title = song.title
        artist = song.artist
        var covers: [String] = []
        for url in [song.largeThumbnail, song.thumbnail].compactMap({ $0?.absoluteString }) where !covers.contains(url) { covers.append(url) }
        art = covers
    }

    /// Safe inside a script whatever the title holds: quotes, backslashes and "</script>" are all escaped.
    var json: String? { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } }
}

/// Small scripts that run inside YouTube's and SoundCloud's frames. They only listen to Mixdeck's own page.
enum FrameScripts {
    static func sources(for app: URL) -> [String] {
        [nowPlaying, motion, adverts, bare].map { $0.replacingOccurrences(of: "%APP%", with: "https://" + (app.host ?? "")) }
    }

    /// Mixdeck has its own title and buttons, so YouTube's stay off the picture. During an advert everything shows as YouTube made it.
    private static let bare = #"""
    (function() {
      if (window === window.top || window.parent !== window.top || !/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) return;
      var parts = ['.ytmWatchPlayerControlsHost', '.player-controls-background-container', '.fullscreen-controls', '.ytp-chrome-top', '.ytp-chrome-bottom',
        '.ytp-gradient-top', '.ytp-gradient-bottom', '.ytp-watermark', '.ytp-pause-overlay', '.ytp-impression-link', '.ytp-ce-element', '.ytp-bezel', '.ytp-bezel-text-wrapper'];
      var style = document.createElement('style');
      style.textContent = parts.map(function(part) { return 'html:not(:has(.ad-showing)) ' + part; }).join(',') + '{opacity:0!important;pointer-events:none!important}';
      (function add() { if (document.documentElement) document.documentElement.appendChild(style); else setTimeout(add, 10); })();
    })();
    """#

    /// Tells when YouTube shows an advert, which has to stay open to taps. Otherwise Mixdeck's own buttons do everything.
    private static let adverts = #"""
    (function() {
      if (window === window.top || window.parent !== window.top || !/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) return;
      var shown = false;
      setInterval(function() {
        var now = !!document.querySelector('.ad-showing');
        if (now !== shown) { shown = now; webkit.messageHandlers.remote.postMessage(now ? 'advert' : 'advertOver'); }
      }, 500);
    })();
    """#

    /// iOS may show the web page's song and buttons instead of Mixdeck's, and a watch or a car shows whatever iOS does. So the
    /// page gets the song's real name and cover, and its next and previous buttons go to Mixdeck. Skipping 10 seconds would
    /// take the place of those two, so the site doesn't get to offer that.
    private static let nowPlaying = #"""
    (function() {
      if (window === window.top || window.parent !== window.top || !navigator.mediaSession) return;
      if (!/(^|\.)(youtube(-nocookie)?|soundcloud)\.com$/.test(location.hostname)) return;
      var app = '%APP%', session = navigator.mediaSession, song = null, theirs = null;
      var slot = Object.getOwnPropertyDescriptor(MediaSession.prototype, 'metadata'), handle = session.setActionHandler;
      var ours = ['nexttrack', 'previoustrack', 'seekforward', 'seekbackward'];
      function show() {
        if (!song) return;
        try { slot.set.call(session, song); } catch (e) {}
      }
      function press(name) { return function() { webkit.messageHandlers.remote.postMessage(name); }; }
      function buttons() {
        try { handle.call(session, 'nexttrack', press('next')); handle.call(session, 'previoustrack', press('back')); } catch (e) {}
      }
      try {
        Object.defineProperty(session, 'metadata', {configurable: true, enumerable: true, get: function() { return theirs; }, set: function(to) {
          theirs = to;
          if (!song) slot.set.call(session, to);
        }});
        session.setActionHandler = function(name, action) { if (ours.indexOf(name) < 0) handle.call(session, name, action); };
      } catch (e) {}
      addEventListener('message', function(e) {
        var s = e.data && e.data.mixdeckSong;
        if (!s || e.origin !== app || e.source !== window.parent) return;
        var words = {title: String(s.title), artist: String(s.artist)};
        try {
          song = new MediaMetadata({title: words.title, artist: words.artist, artwork: s.art.map(function(url, i) { return {src: url, sizes: i ? '256x256' : '512x512'}; })});
        } catch (x) { try { song = new MediaMetadata(words); } catch (y) { return; } }
        show(); buttons();
      });
      function ask() { try { window.parent.postMessage({mixdeckAsks: 'song'}, app); } catch (e) {} }
      document.addEventListener('playing', function() { show(); buttons(); ask(); }, true);
      buttons(); ask();
    })();
    """#

    /// Looks whether the picture of a video moves, by comparing tiny copies of it over a few seconds. Gives no answer when it
    /// can't tell, for example while the screen is off or the picture is black.
    private static let motion = #"""
    (function() {
      if (window === window.top || window.parent !== window.top || !/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) return;
      var app = '%APP%', turn = 0, wide = 64, high = 36, pad = null;
      function copy(video) {
        if (!pad) { var canvas = document.createElement('canvas'); canvas.width = wide; canvas.height = high; pad = canvas.getContext('2d', {willReadFrequently: true}); }
        pad.drawImage(video, 0, 0, wide, high);
        var data = pad.getImageData(0, 0, wide, high).data, out = new Uint8Array(wide * high), low = 255, top = 0;
        for (var i = 0; i < out.length; i++) {
          var light = out[i] = (data[i * 4] * 3 + data[i * 4 + 1] * 6 + data[i * 4 + 2]) / 10;
          if (light < low) low = light;
          if (light > top) top = light;
        }
        return top - low < 16 ? null : out;   // one flat colour says nothing
      }
      // The part of the picture that looks different.
      function change(a, b) { var n = 0; for (var i = 0; i < a.length; i++) if (Math.abs(a[i] - b[i]) > 12) n++; return n / a.length; }
      addEventListener('message', function(e) {
        var id = e.data && e.data.mixdeckLook;
        if (!id || e.origin !== app || e.source !== window.parent) return;
        var mine = ++turn, tries = 0, last = null, place = -1, seen = 0, moved = 0;
        function answer(moves) { window.parent.postMessage({mixdeckMoves: {id: id, moves: moves}}, app); }
        (function next() {
          if (mine !== turn || ++tries > 25 || document.hidden) return;
          var video = Array.prototype.find.call(document.querySelectorAll('video'), function(v) { return !v.paused && v.readyState > 1 && v.videoWidth; });
          if (video && !document.querySelector('.ad-showing') && Math.abs(video.currentTime - place) > 0.3) {
            place = video.currentTime;
            try { var now = copy(video); } catch (x) { return answer(null); }
            if (now && last) { seen++; if (change(now, last) > 0.01) moved++; }
            last = now;
            // Words that change now and then over a still picture are neither, so that gets no answer and another look later.
            if (seen === 8) { if (!moved || moved > 3) answer(moved > 3); return; }
          }
          setTimeout(next, 700);
        })();
      });
    })();
    """#
}
