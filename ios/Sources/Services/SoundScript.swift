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
      // For mixing: takes the bass out, closes in from above or below, and leaves an echo behind.
      var bass = context.createBiquadFilter(), low = context.createBiquadFilter(), high = context.createBiquadFilter();
      bass.type = 'lowshelf'; bass.frequency.value = 180;
      low.type = 'lowpass'; low.frequency.value = 22000;
      high.type = 'highpass'; high.frequency.value = 10;
      var send = context.createGain(), echo = context.createDelay(2), again = context.createGain();
      send.gain.value = 0; again.gain.value = 0.55;
      for (var i = 1; i < 10; i++) bands[i - 1].connect(bands[i]);
      bands[9].connect(room); room.connect(bass); bass.connect(low); low.connect(high); high.connect(fader); fader.connect(context.destination);
      fader.connect(send); send.connect(echo); echo.connect(again); again.connect(echo); echo.connect(context.destination);
      var wired = new WeakSet(), samples = new Float32Array(meter.fftSize), silent = 0, told = '', hushed = 0, recent = 0;

      function wire(video) {
        if (wired.has(video)) return;
        // Anything else would go quiet instead of through the equalizer.
        if (!/^https:/.test(video.currentSrc) || video.crossOrigin !== 'anonymous') return report('plain');
        if (context.state !== 'running') return;
        var source = context.createMediaElementSource(video);
        wired.add(video);
        source.connect(bands[0]); source.connect(meter); source.connect(ear);
        heard = video;
        report('on');
      }
      // The ear: how strongly something starts at each moment, for the last 16 seconds. That is enough to find the beat.
      var hop = 512, keep = Math.round(16 * context.sampleRate / hop), starts = new Float32Array(keep), heard = null;
      var count = 0, slow = 0, lastLow = 0, lastAll = 0, offsets = [], firstSound = null, loud = 0, steer = null, lastPlace = -1;
      var ear = context.createScriptProcessor(1024, 1, 1), hush = context.createGain();
      hush.gain.value = 0; ear.connect(hush); hush.connect(context.destination);
      function forget() { count = 0; loud = 0; offsets = []; firstSound = null; starts.fill(0); lastLow = lastAll = 0; }
      ear.onaudioprocess = function(e) {
        if (!heard || heard.paused || heard.seeking) return;
        var data = e.inputBuffer.getChannelData(0), place = heard.currentTime;
        if (Math.abs(place - lastPlace) > 1) forget();   // another song, or another part of it
        lastPlace = place;
        for (var start = 0; start < data.length; start += hop) {
          var deep = 0, all = 0;
          for (var i = start; i < start + hop; i++) { slow += (data[i] - slow) * 0.02; deep += slow * slow; all += data[i] * data[i]; }
          loud += all / hop; deep = Math.log(1e-7 + deep / hop); all = Math.log(1e-7 + all / hop);
          starts[count % keep] = count ? Math.max(0, deep - lastLow) + 0.6 * Math.max(0, all - lastAll) : 0;
          lastLow = deep; lastAll = all; count++;
          recent += (Math.exp(all / 2) - recent) * 0.05;
          if (firstSound === null && all > -9) firstSound = place;
        }
        // Where the song is, set against the count of sounds heard. The middle of many readings is steady.
        offsets.push(place - count * hop / context.sampleRate * heard.playbackRate);
        if (offsets.length > 200) offsets.shift();
        if (steer) steer(data.length / context.sampleRate);
      };
      function middle(list) { var sorted = list.slice().sort(function(a, b) { return a - b; }); return sorted[sorted.length >> 1]; }
      // Beats per minute, a place in the song where a beat falls, and how sure that is.
      function beat() {
        var n = Math.min(count, keep), second = context.sampleRate / hop;
        if (n < 5 * second) return null;
        var list = new Float32Array(n), mean = 0, i, j;
        for (i = 0; i < n; i++) { list[i] = Math.min(6, starts[(count - n + i) % keep]); mean += list[i] / n; }
        for (i = 0; i < n; i++) list[i] -= mean;
        function alike(lag) {
          var whole = Math.floor(lag), part = lag - whole, sum = 0, top = n - whole - 1;
          for (var k = 0; k < top; k++) sum += list[k] * (list[k + whole] * (1 - part) + list[k + whole + 1] * part);
          return sum / top;
        }
        var best = 0, bpm = 0;
        for (var b = 65; b < 185; b += 0.5) {
          var lag = 60 / b * second, score = alike(lag) + 0.7 * alike(lag * 2) + 0.5 * alike(lag * 4);
          score *= Math.exp(-0.5 * Math.pow(Math.log2(b / 110) / 0.65, 2));
          if (score > best) { best = score; bpm = b; }
        }
        if (!bpm) return null;
        // The exact speed is the one at which the beats line up best over the whole stretch.
        var found = null, total = 0;
        for (i = 0; i < n; i++) total += Math.abs(list[i]);
        for (var fine = bpm * 0.985; fine < bpm * 1.015; fine += bpm * 0.0005) {
          var power = 0, angle = 0;
          for (j = 1; j <= 4; j *= 2) {
            var x = 0, y = 0, turn = 2 * Math.PI * j * fine / 60 / second;
            for (i = 0; i < n; i++) { x += list[i] * Math.cos(turn * i); y += list[i] * Math.sin(turn * i); }
            power += Math.hypot(x, y) / total / j;
            if (j === 1) angle = Math.atan2(y, x);
          }
          if (!found || power > found.sure) found = {sure: power, bpm: fine, at: angle / (2 * Math.PI) * 60 / fine * second};
        }
        var speed = heard.playbackRate;
        return {bpm: found.bpm / speed, at: middle(offsets) + (count - n + found.at) / second * speed, sure: found.sure, first: firstSound, quiet: loud / count < 0.0004};
      }

      function report(what) { if (told !== what) { told = what; tell(what); } }
      function playing(video) {
        if (context.state === 'running') return wire(video);
        context.resume().then(function() { if (!video.paused) wire(video); }, function() {});
      }
      document.addEventListener('playing', function(e) { silent = 0; if (e.target instanceof HTMLMediaElement) playing(e.target); }, true);
      setInterval(function() {
        var video = Array.prototype.find.call(document.querySelectorAll('video'), function(v) { return !v.paused && !v.muted && v.readyState > 2; });
        if (!video) { silent = hushed = 0; return; }
        if (context.state !== 'running' || !wired.has(video)) { silent = context.state === 'running' ? 0 : silent + 1; playing(video); }
        else {
          meter.getFloatTimeDomainData(samples);
          silent = samples.some(function(s) { return s !== 0; }) ? 0 : silent + 1;
        }
        // The music is over, but the video isn't: three seconds without a sound.
        hushed = wired.has(video) && fader.gain.value > 0.5 && recent < 0.004 ? hushed + 1 : 0;
        if (hushed === 3) tell('quiet');
        // Faded out on purpose, for example while the next song warms up.
        if (fader.gain.value < 0.01) silent = 0;
        if (silent === 12) tell('silent');
      }, 1000);

      function glide(param, to, seconds) {
        param.cancelScheduledValues(context.currentTime);
        param.setValueAtTime(param.value, context.currentTime);
        param.linearRampToValueAtTime(to, context.currentTime + seconds);
      }
      // Moves the song by a part of a beat by running it faster or slower for a moment. Counted in sound heard, because
      // timers hardly run while the phone is locked.
      function align(by, rate) {
        var step = Math.abs(by) > 0.06 ? 0.5 : 0.03, left = Math.abs(by) / step;
        if (Math.abs(by) < 0.012) { heard.playbackRate = rate; steer = null; return; }
        heard.playbackRate = rate + (by > 0 ? step : -step);
        steer = function(seconds) { left -= seconds; if (left <= 0) { steer = null; heard.playbackRate = rate; } };
      }
      // Back to the normal speed, too slowly to notice.
      function settle(rate) {
        var from = heard.playbackRate, passed = 0, next = 0;
        steer = function(seconds) {
          passed += seconds;
          if (passed < next) return;
          next = passed + 0.5;
          var done = Math.min(1, passed / 10);
          heard.playbackRate = from + (rate - from) * done;
          if (done === 1) steer = null;
        };
      }
      var knobs = [[bass.gain, 0], [low.frequency, 22000], [high.frequency, 10], [send.gain, 0]];
      function clear() {
        knobs.forEach(function(k) { k[0].cancelScheduledValues(context.currentTime); k[0].setTargetAtTime(k[1], context.currentTime, 0.05); });
      }
      // One side of a transition. Places run from 0 to 1 over its length, and levels are equal power.
      function mix(m) {
        var now = context.currentTime + 0.02, out = m.side === 'out', s = m.seconds;
        knobs.forEach(function(k) { k[0].cancelScheduledValues(now); k[0].setValueAtTime(k[1], now); });
        function level(from, to) {
          var g = fader.gain;
          g.cancelScheduledValues(now);
          g.setValueAtTime(out ? 1 : 0, now);
          g.setValueAtTime(out ? 1 : 0, now + from * s);
          for (var k = 1; k <= 24; k++) g.linearRampToValueAtTime(out ? Math.cos(k / 24 * Math.PI / 2) : Math.sin(k / 24 * Math.PI / 2), now + (from + (to - from) * k / 24) * s);
        }
        function turn(param, from, to, start, end) {
          param.setValueAtTime(from, now);
          param.setValueAtTime(from, now + start * s);
          if (from > 0 && to > 0) param.exponentialRampToValueAtTime(to, now + end * s); else param.linearRampToValueAtTime(to, now + end * s);
        }
        if (m.style === 'bass') {
          level(out ? 0.5 : 0, out ? 1 : 0.5);
          if (out) turn(bass.gain, 0, -30, 0.46, 0.54); else turn(bass.gain, -30, 0, 0.46, 0.54);
        } else if (m.style === 'filter') {
          level(out ? 0.35 : 0, out ? 1 : 0.6);
          if (out) turn(high.frequency, 10, 1800, 0, 0.95); else turn(low.frequency, 350, 22000, 0.1, 0.8);
        } else if (m.style === 'echo') {
          level(out ? 0.5 : 0.35, out ? 0.56 : 0.7);
          if (out) { echo.delayTime.value = m.beat ? m.beat * 0.75 : 0.375; turn(send.gain, 0, 0.8, 0.3, 0.45); }
        } else if (m.style === 'cut') {
          level(out ? 0.97 : 0.94, 1);
        } else level(0, 1);
      }
      addEventListener('message', function(e) {
        var order = e.data && e.data.mixdeckSound;
        if (!order || e.origin !== app) return;
        if (order.bands) {
          order.bands.forEach(function(gain, i) { glide(bands[i].gain, gain, 0.05); });
          glide(room.gain, Math.pow(10, order.room / 20), 0.05);
        }
        if (order.ask) e.source.postMessage({mixdeckHeard: {ask: order.ask, beat: beat(), level: recent * fader.gain.value, place: heard ? heard.currentTime : 0, rate: heard ? heard.playbackRate : 1, clock: performance.timeOrigin + performance.now()}}, app);
        if (order.forget) forget();
        if (order.rate && heard) heard.playbackRate = order.rate;
        if (order.align && heard) align(order.align.by, order.align.rate);
        if (order.settle && heard) settle(order.settle);
        if (order.mix) mix(order.mix);
        if (order.clear) clear();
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
