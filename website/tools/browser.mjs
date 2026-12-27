// Turns HTML into pictures. It needs Google Chrome, which runs in the background with an empty profile of its own.
import { spawn } from 'node:child_process';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
/** A file of the website, written into the page itself. */
export const inside = async (file, type) => `data:${type};base64,${(await readFile(path.join(root, 'public', file))).toString('base64')}`;

/** Calls `work` with a function that makes a JPEG from HTML: photograph(html, width, height, scale). */
export async function withBrowser(work) {
  const profile = await mkdtemp(path.join(tmpdir(), 'pictures-'));
  const chrome = spawn('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`, '--no-first-run', '--hide-scrollbars', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] });
  try {
    const address = await new Promise((done) => chrome.stderr.on('data', (t) => { const m = String(t).match(/ws:\/\/\S+/); if (m) done(m[0]); }));
    const socket = new WebSocket(address), waiting = new Map();
    await new Promise((done) => (socket.onopen = done));
    socket.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id) { waiting.get(d.id)(d.result ?? d); waiting.delete(d.id); } };
    let n = 0;
    const send = (method, params = {}, sessionId) => new Promise((done) => { waiting.set(++n, done); socket.send(JSON.stringify({ id: n, method, params, sessionId })); });
    await work(async (html, width, height, scale = 1) => {
      const { targetId } = await send('Target.createTarget', { url: 'about:blank' }), { sessionId } = await send('Target.attachToTarget', { targetId, flatten: true });
      await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: scale, mobile: false }, sessionId);
      const { frameTree } = await send('Page.getFrameTree', {}, sessionId);
      await send('Page.setDocumentContent', { frameId: frameTree.frame.id, html }, sessionId);
      await new Promise((done) => setTimeout(done, 400));
      const shot = await send('Page.captureScreenshot', { format: 'jpeg', quality: 86 }, sessionId);
      await send('Target.closeTarget', { targetId });
      return Buffer.from(shot.data, 'base64');
    });
    socket.close();
  } finally {
    chrome.kill();
    await new Promise((done) => chrome.once('exit', done));
    await rm(profile, { recursive: true, force: true });
  }
}
