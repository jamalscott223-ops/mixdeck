// Opens Mixdeck in its own app window and shuts the server down when that window closes.
const { spawn } = require('child_process'), fs = require('fs'), path = require('path');
const PORT = +process.env.PORT || 4600, URL_ = `http://localhost:${PORT}`;
const up = async () => { try { return (await fetch(URL_, { signal: AbortSignal.timeout(1500) })).headers.get('x-app') === 'mixdeck'; } catch { return false; } };
(async () => {
  if (!await up()) { require('./server.js'); for (let i = 0; i < 40 && !await up(); i++) await new Promise(r => setTimeout(r, 100)); }
  const roots = [process.env['ProgramFiles(x86)'], process.env.ProgramFiles, process.env.LOCALAPPDATA].filter(Boolean);
  const exe = ['Microsoft/Edge/Application/msedge.exe', 'Google/Chrome/Application/chrome.exe'].flatMap(p => roots.map(r => path.join(r, p))).find(p => fs.existsSync(p));
  if (!exe) { spawn('cmd', ['/c', 'start', '', URL_]); return; }
  spawn(exe, ['--app=' + URL_, '--user-data-dir=' + path.join(__dirname, '.profile'), '--no-first-run', '--no-default-browser-check', '--window-size=1280,900'], { stdio: 'ignore' }).on('exit', () => process.exit(0));
})();
