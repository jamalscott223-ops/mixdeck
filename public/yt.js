// Talks to YouTube's public endpoints straight from the page, so the phone app needs no server.
const YTAPI = (() => {
  const get = async u => { let r; try { r = await fetch(u, { signal: AbortSignal.timeout(15000), credentials: 'omit' }); } catch { throw new Error('Could not reach YouTube. Check your connection.'); } return r; };
  const text = s => new DOMParser().parseFromString(s, 'text/html').documentElement.textContent;
  const secs = d => { const m = /P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?/.exec(d) || []; return (+m[1] || 0) * 86400 + (+m[2] || 0) * 3600 + (+m[3] || 0) * 60 + (+m[4] || 0); };
  const data = async (p, key) => { const r = await get('https://www.googleapis.com/youtube/v3/' + p + '&key=' + encodeURIComponent(key)), d = await r.json(); if (!r.ok) throw new Error('YouTube: ' + text(String(d.error?.message || r.status))); return d; };
  return {
    async video(id) { const r = await get('https://www.youtube.com/oembed?format=json&url=' + encodeURIComponent('https://www.youtube.com/watch?v=' + id)); if (!r.ok) throw new Error('That video is private, deleted or cannot be embedded'); const d = await r.json(); return { id, title: d.title, artist: d.author_name }; },
    async search(q, key) {
      const s = await data('search?part=snippet&type=video&videoEmbeddable=true&videoCategoryId=10&maxResults=25&q=' + encodeURIComponent(q), key), ids = s.items.map(i => i.id.videoId); if (!ids.length) return [];
      const v = await data('videos?part=contentDetails&id=' + ids.join(','), key), dur = Object.fromEntries(v.items.map(i => [i.id, secs(i.contentDetails.duration)]));
      return s.items.map(i => ({ id: i.id.videoId, title: text(i.snippet.title), artist: text(i.snippet.channelTitle), dur: dur[i.id.videoId] || 0 })).filter(i => i.dur >= 60);
    } };
})();
