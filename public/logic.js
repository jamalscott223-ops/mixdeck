// Pure decisions, kept apart from the page so they can be tested with node.
(function (root) {
  const FADE = { smooth: 6, quick: 2, cut: 0 };
  function parseLink(s) {
    s = s.trim(); if (/^[\w-]{11}$/.test(s) && /[\d_A-Z-]/.test(s.slice(1))) return { v: s };
    let u; try { u = new URL(/^https?:/.test(s) ? s : 'https://' + s); } catch { return null; }
    const h = u.hostname.replace(/^(www|m|music)\./, ''); let v = null; const list = u.searchParams.get('list');
    if (h === 'youtu.be') v = u.pathname.slice(1, 12);
    else if (h === 'youtube.com') v = u.searchParams.get('v') || (/^\/(?:shorts|embed|live)\/([\w-]{11})/.exec(u.pathname) || [])[1];
    else return null;
    v = /^[\w-]{11}$/.test(v || '') ? v : null; return v || list ? { v, list } : null;
  }
  const titleBpm = t => { const m = /\b(\d{2,3})\s*bpm\b/i.exec(t || ''); return m && +m[1] >= 60 && +m[1] <= 200 ? +m[1] : 0; };
  // Where song `it` hands over. Snaps back to a bar line when the user has tapped its beat.
  function outPoint(it, dur, startedAt, maxPlay) {
    let o = it.out || dur - 4; if (maxPlay) o = Math.min(o, startedAt + maxPlay); o = Math.min(o, dur - .8);
    if (it.bpm && it.beatAt != null) { const bar = 240 / it.bpm, s = it.beatAt + Math.floor((o - it.beatAt) / bar) * bar; if (s > startedAt + 5) o = s; }
    return o;
  }
  // Where a song starts: the saved point, or past the intro when only a slice is played.
  const inPoint = (it, maxPlay) => it.in ?? (maxPlay && it.dur > maxPlay * 1.6 ? Math.floor(it.dur * .18) : 0);
  function tapTempo(taps) { // [{song seconds}] -> least-squares beat length and phase
    const n = taps.length; if (n < 6) return null; const mx = (n - 1) / 2, my = taps.reduce((a, b) => a + b) / n; let a = 0, b = 0;
    taps.forEach((t, i) => { a += (i - mx) * (t - my); b += (i - mx) ** 2; }); const beat = a / b, bpm = 60 / beat;
    return bpm > 50 && bpm < 220 ? { bpm: Math.round(bpm * 10) / 10, beatAt: my - mx * beat } : null;
  }
  const gap = (a, b) => (!a || !b) ? .12 : Math.min(...[1, 2, .5].map(m => Math.abs(Math.log2(a * m / b))));
  // Greedy running order: nearest tempo next (half/double time counts), avoiding the same channel twice in a row.
  function djOrder(cur, items) {
    const left = [...items], out = []; let c = cur;
    while (left.length) { let bi = 0, bs = 1e9; left.forEach((x, i) => { const s = c ? gap(c.bpm, x.bpm) + (c.artist === x.artist ? .3 : 0) + i * 1e-4 : i; if (s < bs) { bs = s; bi = i; } }); c = left.splice(bi, 1)[0]; out.push(c); }
    return out;
  }
  root.Logic = { FADE, parseLink, titleBpm, outPoint, inPoint, tapTempo, djOrder };
  if (typeof module !== 'undefined') module.exports = root.Logic;
})(typeof self !== 'undefined' ? self : globalThis);
