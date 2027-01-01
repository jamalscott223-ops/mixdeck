// Runs in SoundCloud's widget frame. Listens to what the widget itself plays; takes nothing out of it.
(function(){
  if (!/(^|\.)soundcloud\.com$/.test(location.hostname)) return;
  var MODE = '%MODE%', media = [], ctx, an, g, tape = '', log = [];
  var had = [typeof ManagedMediaSource, typeof MediaSource];
  if (MODE === 'hls') ['ManagedMediaSource', 'MediaSource'].forEach(function(n) { try { delete window[n]; Object.defineProperty(window, n, {value: undefined}); } catch (e) { log.push(String(e)); } });
  // The widget sends its sound through Web Audio itself. Whatever it sends to the speakers goes through here first.
  var join = AudioNode.prototype.connect, source = AudioContext.prototype.createMediaElementSource, joins = 0, sources = 0;
  function chain(c) {
    if (c.__in) return c.__in;
    ctx = c; an = c.createAnalyser(); an.fftSize = 4096; g = c.createGain();
    join.call(an, g); join.call(g, c.destination);
    return c.__in = an;
  }
  if (MODE !== 'plain') AudioNode.prototype.connect = function(to) {
    if (to instanceof AudioDestinationNode && this.context instanceof AudioContext) { joins++; join.call(this, chain(this.context)); return to; }
    return join.apply(this, arguments);
  };
  AudioContext.prototype.createMediaElementSource = function(el) { sources++; el.__wired = true; return source.call(this, el); };
  function wire(el) {
    if (MODE === 'plain') return;
    // On browsers where the widget doesn't do that, it is done here.
    setTimeout(function() {
      if (el.__wired) return;
      el.__wired = true;
      try { var c = ctx || new AudioContext(); c.resume(); join.call(source.call(c, el), chain(c)); log.push('wired here'); } catch (e) { log.push('wire ' + e); }
    }, MODE === 'early' ? 0 : 1500);
  }
  var play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function() {
    if (media.indexOf(this) < 0) { media.push(this); var me = this; this.addEventListener('error', function() { log.push('error ' + (me.error && me.error.code)); }); }
    wire(this);
    var done = play.apply(this, arguments);
    if (done) done.catch(function(e) { log.push('play ' + e); });
    return done;
  };
  // One letter for each tenth of a second: # sound, . silence, p paused, x context not running
  setInterval(function() {
    var el = media[media.length - 1];
    if (!el) return;
    var d = an && new Float32Array(an.fftSize); if (an) an.getFloatTimeDomainData(d);
    tape += el.paused ? 'p' : !an ? '-' : ctx.state !== 'running' ? 'x' : d.some(function(x) { return Math.abs(x) > 0.0005; }) ? '#' : '.';
  }, 100);
  addEventListener('message', function(e) {
    if (!e.data || !e.data.scProbe) return;
    var q = e.data.scProbe, el = media[media.length - 1], t = tape; tape = '';
    if (q.volume !== undefined && el) el.volume = q.volume;
    if (q.muted !== undefined && el) el.muted = q.muted;
    if (q.gain !== undefined && g) g.gain.value = q.gain;
    if (q.rate !== undefined && el) el.playbackRate = q.rate;
    e.source.postMessage({scSaid: {id: q.id, had: had, n: media.length, joins: joins, sources: sources, log: log.splice(0), tape: t, ctx: ctx && ctx.state, hidden: document.hidden, el: el && {src: (el.currentSrc || el.src || 'none').slice(0, 40), obj: !!el.srcObject, t: +el.currentTime.toFixed(1), d: +(el.duration || 0).toFixed(1), paused: el.paused, vol: el.volume, muted: el.muted, rate: el.playbackRate, ready: el.readyState, drm: !!el.mediaKeys}}}, '*');
  });
})();
