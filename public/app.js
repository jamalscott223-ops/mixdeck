const $ = s => document.querySelector(s), { FADE, parseLink, titleBpm, outPoint, inPoint, tapTempo, djOrder } = Logic;
const el = (t, p = {}, ...k) => { const e = Object.assign(document.createElement(t), p); e.append(...k); return e; };
const fmt = s => s > 0 ? `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, '0')}` : '0:00';
// iPhones ignore volume changes from web players, so fades are impossible there: mixes are timed cuts.
const IOS = !!window.MIXDECK_IOS || /iPhone|iPad/.test(navigator.userAgent);
let tt; const toast = m => { $('#toast').textContent = m; $('#toast').classList.add('on'); clearTimeout(tt); tt = setTimeout(() => $('#toast').classList.remove('on'), 5000); };

// ---- saved state ----
const S = Object.assign({ songs: {}, library: [], playlists: {}, queue: [], vol: 80, dj: true, style: 'smooth', len: 0, loop: true, lag: 1 }, JSON.parse(localStorage.mixdeck || '{}'));
const save = () => { localStorage.mixdeck = JSON.stringify(S); };
const song = id => S.songs[id];
const put = v => { const o = S.songs[v.id] ||= {}; Object.assign(o, v); if (!o.bpm) o.bpm = titleBpm(o.title); return v.id; };
if (IOS) { S.style = 'cut'; document.documentElement.classList.add('ios'); }
let tab = 'library', results = [];

// ---- two decks. Only one ever plays: the other is cued and takes over. ----
const decks = ['A', 'B'].map(n => ({ n, el: $('#deck' + n), p: null, ready: false, id: null, lvl: 1, from: 0, state: -1 }));
let L = 0, hand = null, wanted = false, history = [], importing = null, sleepAt = 0;
const live = () => decks[L], idle = () => decks[1 - L];
const level = (d, v) => { d.lvl = v; if (d.ready) d.p.setVolume(Math.round(S.vol * v)); };
window.onYouTubeIframeAPIReady = () => decks.forEach(d => { d.p = new YT.Player('yt' + d.n, { width: '100%', height: '100%', playerVars: { playsinline: 1, rel: 0, origin: location.origin },
  events: { onReady: () => { d.ready = true; level(d, 1); if (decks.every(x => x.ready)) prepare(); }, onStateChange: e => changed(d, e.data), onError: e => failed(d, e.data) } }); });
document.head.append(el('script', { src: 'https://www.youtube.com/iframe_api', onerror: () => status('Could not load the YouTube player. Check your connection and reload.') }));

function prepare() { // cue the next song on the idle deck
  const d = idle(), id = S.queue[0] || null; if (!d.ready || hand || importing || d.id === id) return;
  d.id = id; d.fail = false; if (id) { d.from = inPoint(song(id), S.len); d.p.cueVideoById({ videoId: id, startSeconds: d.from }); d.cued = performance.now(); } else d.p.stopVideo();
  drawDecks();
}
function startNow(id) { // direct pick: play on the live deck at once
  const d = live(); if (!decks.every(x => x.ready)) return toast('The YouTube players are still loading');
  if (hand) { idle().p.pauseVideo(); hand = null; } remember(d.id);
  d.id = id; d.from = inPoint(song(id), S.len); wanted = true; level(d, 1); d.p.loadVideoById({ videoId: id, startSeconds: d.from }); taps = []; prepare(); draw();
}
const remember = id => { if (id) { history = history.filter(x => x !== id); history.push(id); } };
function refill() { // "Never stop": go back to the songs heard longest ago
  if (!S.loop || S.queue.length) return; const c = live().id;
  const pool = S.library.filter(id => id !== c && !song(id).blocked).sort((a, b) => history.indexOf(a) - history.indexOf(b)).slice(0, 10);
  if (!pool.length) return; S.queue = djOrder(song(c), pool.map(song)).map(x => x.id); save(); prepare(); drawQueue();
}
function mix(manual) { // begin the hand-over
  refill(); if (hand || !S.queue.length) return manual && toast('Add another song to mix into'); prepare();
  if (!live().id) return next(); const f = FADE[S.style]; hand = { t: Math.max(performance.now(), (idle().cued || 0) + 6000), f: manual ? Math.min(f, 3) : f, asked: 0 }; draw();
}
function next() { refill(); if (!S.queue.length) return; const id = S.queue.shift(); save(); startNow(id); }
const FLOOR = .18;
// Seconds of warning a mix needs: the fade, or YouTube's own start-up delay (learned as you listen) if longer.
const lead = f => Math.max(f, S.lag);
function complete(b) { // the cued deck is now audible: stop the old one, fade up
  const a = live(), t = performance.now(), from = S.style === 'cut' ? 1 : Math.max(FLOOR, Math.min(1, a.lvl)); a.p.pauseVideo(); level(b, from);
  if (hand.asked > 1) S.lag = Math.min(1.5, Math.max(.3, S.lag * .5 + (t - hand.asked) / 1000 * .5));
  remember(a.id); L = 1 - L; const fast = S.style === 'cut';
  hand = { up: t, from, f: fast ? 0 : Math.max(.8, hand.f / 2) }; if (S.queue[0] === b.id) S.queue.shift(); taps = []; save(); draw();
}
function changed(d, st) {
  d.state = st; const P = YT.PlayerState;
  if (importing && d === idle() && st === P.CUED) return importing();
  if (st === P.PLAYING) {
    if (d === idle() && !importing) { if (!hand?.asked) hand = { t: performance.now(), f: 0, asked: 1 }; wanted = true; complete(d); }
    else { wanted = true; const s = song(d.id); if (s && !s.dur) { s.dur = d.p.getDuration(); save(); } }
  } else if (st === P.PAUSED && d === live() && !hand) wanted = false;
  else if (st === P.ENDED && d === live()) { if (hand?.t && !hand.up) { if (!hand.asked) ask(); } else if (S.queue.length || S.loop) { mix(); if (hand) ask(); } else wanted = false; }
  draw();
}
function ask() { // YouTube requires a player to be on screen when it starts by itself
  const r = idle().el.getBoundingClientRect(); if (r.top < 0 || r.bottom > innerHeight) idle().el.scrollIntoView({ block: 'nearest' });
  hand.asked = performance.now(); level(idle(), S.style === 'cut' ? 1 : FLOOR); idle().p.playVideo(); }
function failed(d, code) {
  if (importing && d === idle()) return importing(true);
  const s = song(d.id); if (s) { s.blocked = true; toast(`Skipped "${s.title}": ${code === 101 || code === 150 ? 'its owner does not allow it outside YouTube' : 'YouTube could not play it (error ' + code + ')'}`); }
  const bad = d.id; d.id = null; S.queue = S.queue.filter(x => x !== bad); save();
  if (d === live()) { hand = null; next(); } else { if (hand) { hand = null; level(live(), 1); } prepare(); } draw();
}
let sleeping = false;
function tick() {
  const now = performance.now(), a = live(); if (!a?.ready) return;
  if (sleepAt && Date.now() > sleepAt) { sleepAt = 0; $('#sleep').value = '0'; decks.forEach(d => d.ready && d.p.pauseVideo()); hand = null; wanted = false; status('Sleep timer: stopped.'); return; }
  if (hand?.up) { const k = hand.f ? Math.min(1, (now - hand.up) / 1000 / hand.f) : 1; level(a, hand.from + (1 - hand.from) * k); if (k === 1) { hand = null; prepare(); draw(); } }
  else if (hand) {
    const e = (now - hand.t) / 1000, w = lead(hand.f), k = hand.f ? Math.min(1, Math.max(0, e - (w - hand.f)) / hand.f) : 1; if (hand.f) level(a, 1 - (1 - FLOOR) * k);
    if (!hand.asked && e >= w - S.lag) ask();
    if (hand.asked && now - hand.asked > 12000 && idle().state !== YT.PlayerState.BUFFERING) { hand = null; level(a, 1); toast('The next song did not start. Press play on it, or skip it.'); draw(); }
  } else if (S.dj && a.state === YT.PlayerState.PLAYING && a.id) {
    const t = a.p.getCurrentTime(), d = a.p.getDuration(); if (d > 0) { const o = outPoint(song(a.id), d, a.from, S.len); a.out = o; if (t >= o - lead(FADE[S.style]) && t < d) { refill(); if (S.queue.length) mix(); } }
  }
  drawLive();
}
// A worker timer keeps ticking smoothly when this tab is in the background.
new Worker(URL.createObjectURL(new Blob(['setInterval(()=>postMessage(0),100)']))).onmessage = tick;

// ---- adding songs ----
const queueAdd = (ids, front) => { ids = ids.filter(i => !song(i).blocked); front ? S.queue.unshift(...ids) : S.queue.push(...ids); save(); if (!live().id && ids.length && decks.every(d => d.ready)) next(); else { prepare(); draw(); } };
const libAdd = ids => { for (const i of ids) if (!S.library.includes(i)) S.library.push(i); save(); };
function importList(list) { // the player itself resolves a playlist, so no API key is needed
  return new Promise((ok, no) => { const d = idle(); if (!d.ready || hand) return no(new Error('Try again in a moment'));
    const done = err => { clearTimeout(to); if (!importing) return; const ids = err ? [] : d.p.getPlaylist() || []; importing = null; d.id = null; ids.length ? ok(ids) : no(new Error('That playlist is private, empty or not available here')); };
    const to = setTimeout(() => done(true), 12000); importing = done; d.p.cuePlaylist({ list, listType: 'playlist' }); });
}
async function find(s) {
  const l = parseLink(s);
  if (!l) { if (!s.trim()) return; if (!S.key) { openSettings(); return toast('Typing a search needs a YouTube API key. Pasting links works without one.'); }
    status('Searching…'); results = (await YTAPI.search(s, S.key)).map(put); save(); tab = 'results'; return draw(); }
  if (l.v && !l.list) { put(await YTAPI.video(l.v)); libAdd([l.v]); tab = 'library'; queueAdd([l.v]); return toast('Added ' + song(l.v).title); }
  status('Reading playlist…'); let ids; try { ids = await importList(l.list); } finally { prepare(); }
  const good = []; for (let i = 0; i < ids.length; i += 8) { const r = await Promise.allSettled(ids.slice(i, i + 8).map(id => song(id)?.title ? id : YTAPI.video(id).then(put))); r.forEach(x => x.value && good.push(x.value)); status(`Reading playlist… ${good.length} of ${ids.length}`); }
  if (!good.length) throw new Error('None of those songs can be played here');
  let name = 'Playlist ' + (Object.keys(S.playlists).length + 1); S.playlists[name] = good; libAdd(good); tab = 'p:' + name; if (!S.queue.length) queueAdd(good); draw();
  toast(`Added ${good.length} songs${good.length < ids.length ? `, ${ids.length - good.length} unavailable` : ''}`);
}
$('#find').onsubmit = e => { e.preventDefault(); const q = $('#q'); find(q.value).then(() => { if (parseLink(q.value)) q.value = ''; }).catch(x => { toast(x.message); }).finally(draw); };

// ---- drawing ----
let held = 0; function status(m) { $('#status').textContent = m; held = Date.now() + 2500; }
function drawLive() {
  decks.forEach((d, i) => { d.el.querySelector('.lvl i').style.width = (d.state === 1 ? d.lvl * 100 : 0) + '%'; const s = song(d.id);
    d.el.querySelector('.clock').textContent = !s ? '' : i === L ? '-' + fmt((d.p.getDuration?.() || 0) - (d.p.getCurrentTime?.() || 0)) : 'starts ' + fmt(d.from); });
  if (Date.now() < held) return; const a = live(), n = song(S.queue[0]);
  $('#status').textContent = hand?.up ? `Bringing up ${song(a.id)?.title}` : hand ? `Mixing into ${song(idle().id)?.title}${performance.now() < hand.t ? ' (loading it first)' : ''}` : !a.id ? (n ? 'Press Play to start.' : 'Add a song to start.') : a.state !== 1 ? 'Paused' :
    n ? S.dj && a.out ? `Mixing into ${n.title} in ${fmt(Math.max(1, a.out - lead(FADE[S.style]) - a.p.getCurrentTime()))}` : `Next: ${n.title}` : 'Nothing queued after this.';
}
function drawDecks() { for (const d of decks) { const s = song(d.id); d.el.querySelector('.t').textContent = s?.title || 'Empty'; d.el.querySelector('.s').textContent = s ? s.artist + (s.bpm ? `, ${s.bpm} BPM` : '') : ''; } }
const row = (id, ...btn) => { const s = song(id), info = el('button', { className: 'info', title: 'Play now', onclick: () => { S.queue = S.queue.filter(x => x !== id); save(); startNow(id); } }, el('span', { textContent: s.title }), el('span', { className: 's', textContent: [s.artist, s.dur && fmt(s.dur), s.bpm && s.bpm + ' BPM', s.blocked && 'cannot play here'].filter(Boolean).join(' · ') }));
  return el('li', {}, el('img', { src: `https://i.ytimg.com/vi/${id}/mqdefault.jpg`, alt: '', loading: 'lazy' }), info, ...btn); };
const btn = (t, label, f, off) => el('button', { textContent: t, title: label, ariaLabel: label, onclick: f, disabled: !!off });
function drawQueue() { const q = $('#queue'); q.replaceChildren(...S.queue.map((id, i) => row(id, btn('↑', 'Move up', () => { [S.queue[i - 1], S.queue[i]] = [S.queue[i], S.queue[i - 1]]; save(); prepare(); draw(); }, !i || hand), btn('✕', 'Remove from queue', () => { S.queue.splice(i, 1); save(); prepare(); draw(); }, hand && !i))));
  if (!S.queue.length) q.append(el('li', { className: 'empty', textContent: S.loop ? 'Empty. Songs from your library will be used.' : 'Empty.' })); }
function drawList() {
  const names = Object.keys(S.playlists), T = (k, t) => { const b = btn(t, t, () => { tab = k; drawList(); }); b.setAttribute('aria-current', tab === k); return b; };
  $('#tabs').replaceChildren(...(results.length ? [T('results', 'Results')] : []), T('library', 'Library'), ...names.map(n => T('p:' + n, n)), btn('+ Playlist', 'New playlist', () => { const n = prompt('Playlist name')?.trim(); if (n && !S.playlists[n]) { S.playlists[n] = []; tab = 'p:' + n; save(); drawList(); } }));
  const pl = tab.startsWith('p:') && tab.slice(2), ids = tab === 'results' ? results : pl ? S.playlists[pl] || [] : S.library, h = $('#listhead'); h.replaceChildren();
  if (ids.length && tab !== 'results') h.append(btn('Play all', 'Play all', () => { S.queue = ids.filter(i => !song(i).blocked); next(); }), btn('DJ mix it', 'Play all in DJ order', () => { const r = ids.filter(i => !song(i).blocked).sort(() => Math.random() - .5); S.queue = djOrder(null, r.map(song)).map(x => x.id); S.dj = true; $('#dj').checked = true; next(); }));
  if (pl) h.append(btn('Rename', 'Rename playlist', () => { const n = prompt('New name', pl)?.trim(); if (n && !S.playlists[n]) { S.playlists[n] = S.playlists[pl]; delete S.playlists[pl]; tab = 'p:' + n; save(); drawList(); } }), btn('Delete', 'Delete playlist', () => { if (confirm(`Delete "${pl}"? The songs stay in your library.`)) { delete S.playlists[pl]; tab = 'library'; save(); drawList(); } }));
  $('#list').replaceChildren(...ids.map((id, i) => { const pick = el('select', { ariaLabel: 'Add to playlist', onchange: e => { const p = S.playlists[e.target.value]; if (p && !p.includes(id)) p.push(id); libAdd([id]); toast('Added to ' + e.target.value); e.target.value = ''; } }, el('option', { value: '', textContent: 'Add to…' }), ...names.map(n => el('option', { textContent: n })));
    return row(id, btn('Queue', 'Add to queue', () => { libAdd([id]); queueAdd([id]); toast('Queued'); }), ...(names.length ? [pick] : []), ...(tab === 'results' ? [] : [btn('✕', 'Remove', () => { ids.splice(i, 1); save(); drawList(); })])); }));
  if (!ids.length) $('#list').append(el('li', { className: 'empty', textContent: 'Paste a YouTube song or playlist link above to fill this.' }));
}
function draw() { drawDecks(); drawQueue(); drawList(); const a = live(), s = song(a.id); $('#play').textContent = a.state === 1 || a.state === 3 ? 'Pause' : 'Play';
  for (const b of ['#cin', '#cout', '#tap', '#cclr']) $(b).disabled = !s; $('#cueinfo').textContent = s ? [s.in != null && 'starts ' + fmt(s.in), s.out && 'mixes out ' + fmt(s.out), s.bpm && s.bpm + ' BPM'].filter(Boolean).join(', ') : ''; }

// ---- controls ----
$('#play').onclick = () => { const a = live(); if (!a.id) return next(); a.state === 1 || a.state === 3 ? (hand && (idle().p.pauseVideo(), hand = null, level(a, 1)), a.p.pauseVideo()) : a.p.playVideo(); };
$('#mix').onclick = () => mix(true);
$('#vol').value = S.vol; $('#vol').oninput = e => { S.vol = +e.target.value; decks.forEach(d => level(d, d.lvl)); save(); };
for (const [k, prop] of [['dj', 'checked'], ['loop', 'checked'], ['style', 'value'], ['len', 'value']]) { const e = $('#' + k); e[prop] = S[k]; e.onchange = () => { S[k] = k === 'len' ? +e.value : e[prop]; save(); if (k === 'len' && !hand) { idle().id = null; prepare(); } draw(); }; }
$('#sleep').onchange = e => { sleepAt = +e.target.value ? Date.now() + e.target.value * 60000 : 0; };
$('#flow').onclick = () => { S.queue = djOrder(song(live().id), S.queue.map(song)).map(x => x.id); save(); prepare(); draw(); };
$('#qclr').onclick = () => { if (hand) return; S.queue = []; save(); prepare(); draw(); };
const cue = f => () => { const s = song(live().id); if (s) { f(s, live().p.getCurrentTime()); save(); draw(); } };
$('#cin').onclick = cue((s, t) => { s.in = Math.floor(t * 10) / 10; if (s.out && s.out < s.in + 10) delete s.out; });
$('#cout').onclick = cue((s, t) => { if (t < (s.in || 0) + 10) return toast('Pick a point at least 10 seconds after the start'); s.out = t + lead(FADE[S.style]) + .5; });
$('#cclr').onclick = cue(s => { delete s.in; delete s.out; delete s.beatAt; s.bpm = titleBpm(s.title); });
let taps = [], lastTap = 0; $('#tap').onclick = cue((s, t) => { if (performance.now() - lastTap > 2500) taps = []; lastTap = performance.now(); taps.push(t); const r = tapTempo(taps); if (r) { s.bpm = r.bpm; s.beatAt = r.beatAt; } else status(`Tap on the beat, starting on the 1. ${Math.max(0, 6 - taps.length)} more.`); });
function openSettings() { $('#keystate').textContent = S.key ? 'A key is saved. Search is on.' : 'No key saved. Search is off.'; $('#key').value = ''; $('#set').showModal(); }
$('#openSet').onclick = openSettings;
$('#set').onclose = () => { if ($('#set').returnValue !== 'save' || !$('#key').value.trim()) return; S.key = $('#key').value.trim(); save(); toast('Key saved'); };
S.queue = S.queue.filter(song); draw();
