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
      var bass = context.createBiquadFilter(), mid = context.createBiquadFilter(), low = context.createBiquadFilter(), high = context.createBiquadFilter();
      bass.type = 'lowshelf'; bass.frequency.value = 180;
      mid.type = 'peaking'; mid.frequency.value = 1200; mid.Q.value = 0.5;
      low.type = 'lowpass'; low.frequency.value = 22000;
      high.type = 'highpass'; high.frequency.value = 10;
      var send = context.createGain(), echo = context.createDelay(2), again = context.createGain();
      send.gain.value = 0; again.gain.value = 0.55;
      for (var i = 1; i < 10; i++) bands[i - 1].connect(bands[i]);
      bands[9].connect(room); room.connect(bass); bass.connect(mid); mid.connect(low); low.connect(high); high.connect(fader); fader.connect(context.destination);
      fader.connect(send); send.connect(echo); echo.connect(again); again.connect(echo); echo.connect(context.destination);
      var wired = new WeakSet(), samples = new Float32Array(meter.fftSize), silent = 0, told = '', hushed = 0, recent = 0;

      function wire(video) {
        if (wired.has(video)) return;
        // Anything else would go quiet instead of through the equalizer.
        if (!/^https:/.test(video.currentSrc) || video.crossOrigin !== 'anonymous') return report('plain');
        if (context.state !== 'running') return;
        var source = context.createMediaElementSource(video);
        wired.add(video);
        source.connect(bands[0]); source.connect(meter);
        heard = video;
        report('on');
      }
      // The ear: how strongly something starts at each moment, for the last 16 seconds. That is enough to find the beat.
      var hop = 512, keep = Math.round(16 * context.sampleRate / hop), starts = new Float32Array(keep), lows = new Float32Array(keep), mids = new Float32Array(keep), heard = null;
      var count = 0, offsets = [], firstSound = null, loud = 0, steer = null, lastPlace = -1, pace = 1;
      var ear = context.createScriptProcessor(1024, 2, 1), hush = context.createGain();
      // It listens to four ranges. Drums and claps in the middle carry the beat, because a long 808 hides it below.
      var ranges = [[20, 120, 0.3], [120, 500, 0.3], [500, 3000, 1], [3000, 12000, 0.5]].map(function(one) {
        return {cuts: [filter(one[0], true), filter(one[1], false)], weight: one[2], last: null, slow: null};
      });
      function filter(hertz, high) {
        var turn = 2 * Math.PI * hertz / context.sampleRate, c = Math.cos(turn), a = Math.sin(turn) / 1.78, all = 1 + a;
        var b = high ? (1 + c) / 2 : (1 - c) / 2;
        return {b0: b / all, b1: (high ? -2 : 2) * b / all, a1: -2 * c / all, a2: (1 - a) / all, x: 0, y: 0};
      }
      function strength(one, data, from) {
        var sum = 0, f = one.cuts[0], g = one.cuts[1];
        for (var i = from; i < from + hop; i++) {
          var v = data[i], w = f.b0 * v + f.x;
          f.x = f.b1 * v - f.a1 * w + f.y; f.y = f.b0 * v - f.a2 * w;
          v = g.b0 * w + g.x;
          g.x = g.b1 * w - g.a1 * v + g.y; g.y = g.b0 * w - g.a2 * v;
          sum += v * v;
        }
        return Math.log(1e-7 + sum / hop);
      }
      // The last seconds heard, for looping the end of a song while the next one comes in. Only ever in memory.
      var reel = Math.round(12 * context.sampleRate), left = new Float32Array(reel), right = new Float32Array(reel), rolled = 0, rolledAt = 0;
      room.connect(ear); hush.gain.value = 0; ear.connect(hush); hush.connect(context.destination);
      function forget() { rolled = 0; unlearn(); }
      function unlearn() { count = 0; loud = 0; offsets = []; firstSound = null; starts.fill(0); ranges.forEach(function(one) { one.last = one.slow = null; }); }
      ear.onaudioprocess = function(e) {
        if (!heard || heard.paused || heard.seeking || heard.readyState < 3) return;
        var data = e.inputBuffer.getChannelData(0), other = e.inputBuffer.getChannelData(1), place = heard.currentTime;
        if (Math.abs(place - lastPlace) > 1) forget();   // another song, or another part of it
        lastPlace = place;
        // At another speed the beats lie differently, so it counts anew.
        if (Math.abs(heard.playbackRate - pace) > 0.002) { pace = heard.playbackRate; unlearn(); }
        for (var k = 0; k < data.length; k++) { var spot = (rolled + k) % reel; left[spot] = data[k]; right[spot] = other[k]; }
        rolled += data.length; rolledAt = clock();
        for (var start = 0; start < data.length; start += hop) {
          var all = 0, rise = 0;
          for (var i = start; i < start + hop; i++) all += data[i] * data[i];
          loud += all / hop; all = Math.log(1e-7 + all / hop);
          ranges.forEach(function(one, n) {
            var now = strength(one, data, start), up = one.last === null ? 0 : Math.min(4, Math.max(0, now - Math.max(one.last, one.slow)));
            rise += one.weight * up;
            if (n === 0) lows[count % keep] = up; else if (n === 2) mids[count % keep] = up;
            one.slow = one.slow === null ? now : one.slow + (now - one.slow) * 0.25;
            one.last = now;
          });
          starts[count % keep] = rise; count++;
          recent += (Math.exp(all / 2) - recent) * 0.05;
          if (firstSound === null && all > -9) firstSound = place;
        }
        // Where the song is, set against the count of sounds heard. The middle of many readings is steady.
        offsets.push(place - count * hop / context.sampleRate * heard.playbackRate);
        if (offsets.length > 200) offsets.shift();
        if (steer) steer(data.length / context.sampleRate);
      };
      function clock() { return performance.timeOrigin + performance.now(); }
      function middle(list) { var sorted = list.slice().sort(function(a, b) { return a - b; }); return sorted[sorted.length >> 1]; }
      // Beats per minute, a place in the song where a bar begins, and how sure that is.
      function beat() {
        var n = Math.min(count, keep), second = context.sampleRate / hop;
        if (n < 5 * second) return null;
        var list = new Float32Array(n), mean = 0, i, j;
        for (i = 0; i < n; i++) { list[i] = starts[(count - n + i) % keep]; mean += list[i] / n; }
        for (i = 0; i < n; i++) list[i] -= mean;
        function alike(lag) {
          var whole = Math.floor(lag), part = lag - whole, sum = 0, top = n - whole - 1;
          for (var k = 0; k < top; k++) sum += list[k] * (list[k + whole] * (1 - part) + list[k + whole + 1] * part);
          return sum / top;
        }
        var marks = [];
        for (var b = 65; b < 185; b += 0.5) {
          var lag = 60 / b * second, score = alike(lag) + 0.7 * alike(lag * 2) + 0.5 * alike(lag * 4);
          marks.push({bpm: b, score: score * Math.exp(-0.5 * Math.pow(Math.log2(b / 110) / 0.65, 2))});
        }
        // The likeliest speeds, and what each is easily mistaken for: triplets and dotted notes.
        var tries = [];
        marks.filter(function(m, i) {
          return m.score > 0 && (!marks[i - 1] || m.score >= marks[i - 1].score) && (!marks[i + 1] || m.score > marks[i + 1].score);
        }).sort(function(a, b) { return b.score - a.score; }).slice(0, 4).forEach(function(m) {
          [1, 1.5, 2 / 3].forEach(function(k) {
            var b = m.bpm * k;
            if (b >= 65 && b < 185 && !tries.some(function(t) { return Math.abs(t / b - 1) < 0.01; })) tries.push(b);
          });
        });
        // The right one, and its exact speed, is where the beats line up best over the whole stretch.
        var found = null, total = 0;
        for (i = 0; i < n; i++) total += Math.abs(list[i]);
        if (!tries.length || !total) return null;
        function look(bpm) {
          var power = 0, angle = 0;
          for (j = 1; j <= 4; j *= 2) {
            var x = 0, y = 0, turn = 2 * Math.PI * j * bpm / 60 / second, c = Math.cos(turn), d = Math.sin(turn), p = 1, q = 0;
            for (i = 0; i < n; i++) { x += list[i] * p; y += list[i] * q; var next = p * c - q * d; q = p * d + q * c; p = next; }
            power += Math.hypot(x, y) / total / j;
            if (j === 1) angle = Math.atan2(y, x);
          }
          if (!found || power > found.sure) found = {sure: power, bpm: bpm, at: angle / (2 * Math.PI) * 60 / bpm * second};
        }
        tries.forEach(function(b) { for (var f = b * 0.985; f < b * 1.015; f += b * 0.001) look(f); });
        for (var near = found.bpm, f = near * 0.999; f < near * 1.001; f += near * 0.0002) look(f);
        // The first beat of a bar has the most bass, and the snare two beats later.
        var long = 60 / found.bpm * second, deep = [0, 0, 0, 0], snare = [0, 0, 0, 0], best = 0, most = -9;
        found.at = (found.at % long + long) % long;
        for (var k = 0; found.at + k * long < n - 4; k++) {
          var spot = Math.round(found.at + k * long), l = 0, m = 0;
          for (i = Math.max(0, spot - 4); i <= spot + 4 && i < n; i++) { l = Math.max(l, lows[(count - n + i) % keep]); m = Math.max(m, mids[(count - n + i) % keep]); }
          deep[k % 4] += l; snare[k % 4] += m;
        }
        function share(list) { var all = list.reduce(function(a, b) { return a + b; }, 0) || 1; return list.map(function(v) { return v / all; }); }
        deep = share(deep); snare = share(snare);
        for (i = 0; i < 4; i++) { var likely = deep[i] + 0.5 * snare[(i + 2) % 4] - 0.5 * snare[i]; if (likely > most) { most = likely; best = i; } }
        found.at += best * long;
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
      function settle(rate, over) {
        var from = heard.playbackRate, passed = 0, next = 0;
        steer = function(seconds) {
          passed += seconds;
          if (passed < next) return;
          next = passed + 0.25;
          var done = Math.min(1, passed / over);
          heard.playbackRate = from + (rate - from) * done;
          if (done === 1) steer = null;
        };
      }
      // The song of this player, and the looped end of the song before it. Each goes through the same kind of channel.
      var own = {bass: bass, mid: mid, low: low, high: high, fader: fader, send: send}, loop = null, looping = null;
      function channel() {
        var c = {bass: context.createBiquadFilter(), mid: context.createBiquadFilter(), low: context.createBiquadFilter(), high: context.createBiquadFilter(), fader: context.createGain(), send: context.createGain()};
        c.bass.type = 'lowshelf'; c.bass.frequency.value = 180; c.mid.type = 'peaking'; c.mid.frequency.value = 1200; c.mid.Q.value = 0.5; c.low.type = 'lowpass'; c.high.type = 'highpass';
        c.send.gain.value = 0; c.fader.gain.value = 0;
        c.bass.connect(c.mid); c.mid.connect(c.low); c.low.connect(c.high); c.high.connect(c.fader); c.fader.connect(context.destination); c.fader.connect(c.send); c.send.connect(echo);
        return c;
      }
      function knobs(c) { return [[c.bass.gain, 0], [c.mid.gain, 0], [c.low.frequency, 22000], [c.high.frequency, 10], [c.send.gain, 0]]; }
      function clear() {
        knobs(own).forEach(function(k) { k[0].cancelScheduledValues(context.currentTime); k[0].setTargetAtTime(k[1], context.currentTime, 0.05); });
        if (!looping) return;
        glide(loop.fader.gain, 0, 0.05);
        try { looping.stop(context.currentTime + 0.1); } catch (e) {}
        looping = null;
      }
      // Cuts a loop out of the end of a song and plays it on where that song is at this moment. A roll gets shorter and shorter,
      // and the next song drops in where it ends. Says how long the transition takes.
      function play(d) {
        var size = d.left.length, beat = d.beat || 0.5, into = d.beat ? (((d.place - d.at) / d.speed) % beat + beat) % beat : 0, bar = d.style === 'roll' ? 4 : 16;
        while (bar > 0.5 && (into + bar * beat) * d.rate > size) bar /= 2;
        var passed = Math.max(0, (clock() - d.clock) / 1000) + 0.03, parts = [], all = 0, i;
        if (d.style === 'roll') parts = (d.seconds >= 7 ? [4, 4, 2, 2, 1, 1, 1, 1] : [4, 2, 1, 0.5, 0.5]).map(function(p) { return Math.min(p, bar); });
        else for (i = 0; i * bar * beat < into + passed + (d.wait || 0) + d.seconds + 0.5; i++) parts.push(bar);
        var from = Math.max(0, Math.round(size - (into + bar * beat) * d.rate)), edge = Math.round(0.004 * d.rate);
        parts.forEach(function(p) { all += Math.round(p * beat * d.rate); });
        var tape = context.createBuffer(2, all, d.rate), at = 0;
        parts.forEach(function(p) {
          var n = Math.round(p * beat * d.rate);
          [d.left, d.right].forEach(function(side, c) {
            var to = tape.getChannelData(c);
            for (var k = 0; k < n; k++) to[at + k] = (side[from + k] || 0) * Math.min(1, k / edge, (n - k) / edge);
          });
          at += n;
        });
        var skip = into + passed, seconds = d.style === 'roll' ? Math.max(0.5, all / d.rate - skip) : d.seconds;
        if (!loop) loop = channel();
        if (looping) try { looping.stop(); } catch (e) {}
        looping = context.createBufferSource();
        looping.buffer = tape;
        looping.connect(loop.bass);
        mix({side: 'out', style: d.style, seconds: seconds, beat: beat, top: d.top, wait: d.wait}, loop);
        if (!d.only) mix({side: 'in', style: d.style, seconds: seconds, beat: beat, wait: d.wait}, own);
        looping.start(context.currentTime + 0.03, Math.min(skip, all / d.rate));
        // The next song comes in on one of its own beats.
        if (d.to && heard && !d.only) {
          var length = 60 / d.to.bpm, off = (heard.currentTime + seconds * (d.style === 'roll' ? 1 : 0.5) * heard.playbackRate - d.to.at) / length;
          align((Math.round(off) - off) * length, heard.playbackRate);
        }
        return seconds + (d.wait || 0);
      }
      // One side of a transition. Places run from 0 to 1 over its length, and levels are equal power.
      function mix(m, c) {
        var now = context.currentTime + 0.02 + (m.wait || 0), out = m.side === 'out', s = m.seconds, top = m.top || 1;
        var bass = c.bass, mid = c.mid, low = c.low, high = c.high, send = c.send;
        knobs(c).forEach(function(k) { k[0].cancelScheduledValues(now); k[0].setValueAtTime(k[1], now); });
        function level(from, to) {
          var g = c.fader.gain;
          g.cancelScheduledValues(now);
          g.setValueAtTime(out ? top : 0, now);
          g.setValueAtTime(out ? top : 0, now + from * s);
          for (var k = 1; k <= 24; k++) g.linearRampToValueAtTime(out ? top * Math.cos(k / 24 * Math.PI / 2) : Math.sin(k / 24 * Math.PI / 2), now + (from + (to - from) * k / 24) * s);
        }
        function turn(param, from, to, start, end) {
          param.setValueAtTime(from, now);
          param.setValueAtTime(from, now + start * s);
          if (from > 0 && to > 0) param.exponentialRampToValueAtTime(to, now + end * s); else param.linearRampToValueAtTime(to, now + end * s);
        }
        if (m.style === 'blend') {
          // As a DJ does it: the next song comes in under the first without bass or voices, halfway they swap, and the first one thins out.
          if (out) {
            level(0.62, 1);
            turn(bass.gain, 0, -30, 0.49, 0.51); turn(mid.gain, 0, -12, 0.42, 0.6); turn(high.frequency, 10, 600, 0.6, 1);
            echo.delayTime.value = m.beat ? m.beat * 0.75 : 0.375;
            turn(send.gain, 0, 0.35, 0.8, 1);
          } else {
            level(0, 0.3);
            turn(bass.gain, -30, 0, 0.49, 0.51); turn(mid.gain, -10, 0, 0.42, 0.6);
          }
        } else if (m.style === 'bass') {
          level(out ? 0.5 : 0, out ? 1 : 0.5);
          if (out) turn(bass.gain, 0, -30, 0.46, 0.54); else turn(bass.gain, -30, 0, 0.46, 0.54);
        } else if (m.style === 'filter') {
          level(out ? 0.35 : 0, out ? 1 : 0.6);
          if (out) turn(high.frequency, 10, 1800, 0, 0.95); else turn(low.frequency, 350, 22000, 0.1, 0.8);
        } else if (m.style === 'echo') {
          level(out ? 0.5 : 0.35, out ? 0.56 : 0.7);
          if (out) { echo.delayTime.value = m.beat ? m.beat * 0.75 : 0.375; turn(send.gain, 0, 0.8, 0.3, 0.45); }
        } else if (m.style === 'roll') {
          // The loop thins out while the next song hums below it. Then everything opens at once.
          if (out) {
            level(0.985, 1);
            turn(high.frequency, 10, 1400, 0.15, 1);
            echo.delayTime.value = m.beat ? m.beat * 0.75 : 0.375;
            turn(send.gain, 0, 0.7, 0.75, 1);
          } else {
            turn(low.frequency, 260, 22000, 0.97, 1);
            var g = c.fader.gain;
            g.cancelScheduledValues(now); g.setValueAtTime(0, now);
            g.linearRampToValueAtTime(0.55, now + 0.5 * s); g.setValueAtTime(0.55, now + 0.97 * s); g.linearRampToValueAtTime(1, now + s);
          }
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
        if (order.ask) e.source.postMessage({mixdeckHeard: {ask: order.ask, beat: beat(), level: recent * fader.gain.value, place: heard ? heard.currentTime : 0, rate: heard ? heard.playbackRate : 1, clock: clock()}}, app);
        if (order.tape) {
          var size = Math.min(rolled, reel), one = new Float32Array(size), two = new Float32Array(size);
          for (var n = 0; n < size; n++) { one[n] = left[(rolled - size + n) % reel]; two[n] = right[(rolled - size + n) % reel]; }
          var speed = heard ? heard.playbackRate : 1;
          e.source.postMessage({mixdeckHeard: {ask: order.tape, left: one, right: two, rate: context.sampleRate, speed: speed, clock: rolledAt,
            place: offsets.length ? middle(offsets) + count * hop / context.sampleRate * speed : lastPlace}}, app, [one.buffer, two.buffer]);
        }
        if (order.deck) {
          var takes = 0;
          try { takes = context.state === 'running' ? play(order.deck) : 0; } catch (x) {}
          e.source.postMessage({mixdeckHeard: {ask: order.deck.ask, seconds: takes}}, app);
        }
        if (order.forget) forget();
        if (order.rate && heard) heard.playbackRate = order.rate;
        if (order.align && heard) align(order.align.by, order.align.rate);
        if (order.settle && heard) settle(order.settle.rate, order.settle.over);
        if (order.mix) mix(order.mix, own);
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
