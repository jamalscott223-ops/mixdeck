import Foundation

/// Runs inside YouTube's own player, only while the equalizer or crossfade is on. An iPhone can change the sound of a plain
/// video file but not of a managed stream, so the player is told that streams aren't available and picks the file itself.
/// Nothing else about the player changes.
enum SoundScript {
    static func source(for app: URL) -> String {
        frame.replacingOccurrences(of: "%APP%", with: "https://" + (app.host ?? ""))
    }

    private static let frame = #"""
    (function() {
      if (window === window.top || !/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname)) return;
      var app = '%APP%';
      ['ManagedMediaSource', 'MediaSource', 'WebKitMediaSource'].forEach(function(name) {
        try { delete window[name]; Object.defineProperty(window, name, {value: undefined, configurable: true}); } catch (e) {}
      });
      var media = HTMLMediaElement.prototype, can = media.canPlayType, src = Object.getOwnPropertyDescriptor(media, 'src');
      media.canPlayType = function(type) { return /mpegurl/i.test(type) ? '' : can.call(this, type); };
      Object.defineProperty(media, 'src', {configurable: true, enumerable: true, get: src.get, set: function(to) {
        if (/^https:/.test(to)) this.crossOrigin = 'anonymous';
        src.set.call(this, to);
      }});
      function tell(what) { try { webkit.messageHandlers.sound.postMessage(what); } catch (e) {} }

      // Without this, processed sound stops when the phone locks.
      try { navigator.audioSession.type = 'playback'; } catch (e) {}
      var context = new (window.AudioContext || window.webkitAudioContext)({latencyHint: 'playback'});
      var bands = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].map(function(hertz, i) {
        var band = context.createBiquadFilter();
        band.type = i === 0 ? 'lowshelf' : i === 9 ? 'highshelf' : 'peaking';
        band.frequency.value = hertz;
        band.Q.value = 1.41;
        return band;
      });
      var room = context.createGain(), fader = context.createGain(), meter = context.createAnalyser();
      for (var i = 1; i < 10; i++) bands[i - 1].connect(bands[i]);
      bands[9].connect(room); room.connect(fader); fader.connect(context.destination);
      var wired = new WeakSet(), samples = new Float32Array(meter.fftSize), silent = 0, told = '';

      function wire(video) {
        if (wired.has(video)) return;
        // Anything else would go quiet instead of through the equalizer.
        if (!/^https:/.test(video.currentSrc) || video.crossOrigin !== 'anonymous') return report('plain');
        if (context.state !== 'running') return;
        var source = context.createMediaElementSource(video);
        wired.add(video);
        source.connect(bands[0]); source.connect(meter);
        report('on');
      }
      function report(what) { if (told !== what) { told = what; tell(what); } }
      function playing(video) {
        if (context.state === 'running') return wire(video);
        context.resume().then(function() { if (!video.paused) wire(video); }, function() {});
      }
      document.addEventListener('playing', function(e) { silent = 0; if (e.target instanceof HTMLMediaElement) playing(e.target); }, true);
      setInterval(function() {
        var video = Array.prototype.find.call(document.querySelectorAll('video'), function(v) { return !v.paused && !v.muted && v.readyState > 2; });
        if (!video) { silent = 0; return; }
        if (context.state !== 'running' || !wired.has(video)) { silent = context.state === 'running' ? 0 : silent + 1; playing(video); }
        else {
          meter.getFloatTimeDomainData(samples);
          silent = samples.some(function(s) { return s !== 0; }) ? 0 : silent + 1;
        }
        if (silent === 12) tell('silent');
      }, 1000);

      function glide(param, to, seconds) {
        param.cancelScheduledValues(context.currentTime);
        param.setValueAtTime(param.value, context.currentTime);
        param.linearRampToValueAtTime(to, context.currentTime + seconds);
      }
      addEventListener('message', function(e) {
        var order = e.data && e.data.mixdeckSound;
        if (!order || e.origin !== app) return;
        if (order.bands) {
          order.bands.forEach(function(gain, i) { glide(bands[i].gain, gain, 0.05); });
          glide(room.gain, Math.pow(10, order.room / 20), 0.05);
        }
        if (order.fade) {
          // Equal power: the music stays as loud as it was while one song turns into the other.
          var from = order.fade[0], to = order.fade[1], seconds = order.fade[2], now = context.currentTime, level = fader.gain;
          if (from === null) from = Math.pow(level.value, 2);
          level.cancelScheduledValues(now);
          level.setValueAtTime(Math.sqrt(from), now);
          for (var k = 1; k <= 24; k++) level.linearRampToValueAtTime(Math.sqrt(from + (to - from) * k / 24), now + Math.max(0.03, seconds) * k / 24);
        }
      });
      tell('hello');
    })();
    """#
}
