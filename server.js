// Serves the app on this PC only. No dependencies.
const http = require('http'), fs = require('fs'), path = require('path');
const PORT = +process.env.PORT || 4600, PUB = path.join(__dirname, 'public');
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.png': 'image/png', '.ico': 'image/x-icon' };
http.createServer((req, res) => {
  let f = ''; try { const p = decodeURIComponent(new URL(req.url, 'http://x').pathname); f = path.join(PUB, p === '/' ? 'index.html' : path.normalize(p)); } catch {}
  if (!f.startsWith(PUB + path.sep) || !fs.existsSync(f) || !fs.statSync(f).isFile()) { res.writeHead(404); return res.end('Not found'); }
  res.writeHead(200, { 'content-type': MIME[path.extname(f)] || 'application/octet-stream', 'cache-control': 'no-cache', 'referrer-policy': 'strict-origin-when-cross-origin', 'x-app': 'mixdeck' });
  fs.createReadStream(f).pipe(res);
}).on('error', e => { console.error(e.message); process.exit(1); }).listen(PORT, '127.0.0.1', () => console.log(`Mixdeck: http://localhost:${PORT}`));
