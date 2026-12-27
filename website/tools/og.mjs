// Makes the picture that shows up when someone shares a link, one for each language: node website/tools/og.mjs
// It is the end of the story on top of the home page: everything cleared, and the cat has the shelf for itself.
import { readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { inside, root, withBrowser } from './browser.mjs';
import { phrases } from './phrases.mjs';

const site = JSON.parse(await readFile(path.join(root, 'site.config.json'), 'utf8'));
const art = (name) => readFile(path.join(root, `src/art/${name}.svg`), 'utf8');
const [own, rear, tail, paws, head] = await Promise.all(['own', 'cat-rear', 'cat-tail', 'cat-paws', 'cat-head'].map(art));
const icon = await inside('icon.png', 'image/png'), fur = await inside('img/fur.svg', 'image/svg+xml');
await withBrowser(async (photograph) => {
  for (const code of site.languages) {
    const t = JSON.parse(await readFile(path.join(root, `src/text/${code}.json`), 'utf8'));
    const size = (n) => new Intl.NumberFormat(code, { style: 'unit', unit: 'gigabyte' }).format(n);
    // The lengths on the shelf are those of home.css: 1400 make its whole width.
    const html = `<!doctype html><html lang="${code}"><meta charset="utf-8"><style>
      * { box-sizing: border-box; margin: 0; } svg { display: block; width: 100%; height: auto; }
      body { --u: calc(1200px / 1400); position: relative; width: 1200px; height: 630px; overflow: hidden; background: radial-gradient(circle at 940px 640px, #ffd65c 430px, #ffc926 431px); color: #2b1708; font-family: "Avenir Next", sans-serif; }
      .name { position: absolute; left: 64px; top: 46px; display: flex; align-items: center; gap: 14px; font-size: 30px; font-weight: 800; letter-spacing: -0.02em; } .name img { width: 50px; }
      h1 { position: absolute; left: 62px; top: 118px; width: 740px; font-size: ${code === 'de' || code === 'fr' ? 100 : 108}px; line-height: 0.95; font-weight: 800; letter-spacing: -0.04em; text-wrap: balance; word-break: keep-all; }
      .card { position: absolute; right: 64px; top: 52px; width: 316px; padding: 22px 24px; border-radius: 30px; background: #fff4ea; box-shadow: 0 24px 60px rgb(120 70 0 / 0.26); font: 600 19px/1.3 system-ui, sans-serif; color: #6b5f55; }
      .card b { font-size: 46px; letter-spacing: -0.03em; color: #15110d; margin-right: 8px; } .card p { display: flex; align-items: center; gap: 9px; color: #15110d; }
      .gauge { height: 24px; margin: 8px 0 16px; border-radius: 8px; background: linear-gradient(90deg, #b8a596 47%, #e8d9cb 47%); } .card svg { width: 24px; }
      .shelf { position: absolute; inset: 500px 0 auto; height: 54px; background: #fffaf0; box-shadow: 0 9px 0 #ecdfc8, 0 23px 0 #edb000; }
      .foot { position: absolute; left: 64px; top: 584px; font-size: 22px; font-weight: 700; }
      .on { position: absolute; bottom: 130px; } .on > * { position: absolute; bottom: 0; } .down > * { bottom: auto; top: 0; } .head .open { display: none; }</style>
      <p class="name"><img src="${icon}">${site.name}</p><h1>${phrases(t.h1, code)}</h1>
      <div class="card"><div><b>${size(60)}</b>${t.free}</div><div class="gauge"></div><p><svg viewBox="0 0 16 16"><rect width="16" height="16" rx="5" fill="#1c9a4b"/><path d="m4.300 8.300 2.500 2.600 4.900-5.500" fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>${t.cleared_n.replace('#', size(51))}</p></div>
      <div class="shelf"></div><p class="foot">${t.get_title} · ${new URL(site.siteUrl).host}</p>
      <div class="on" style="left: calc(var(--u) * 14); width: calc(var(--u) * 182)">${own}</div>
      <div class="on" style="left: calc(var(--u) * 360); width: calc(var(--u) * 930); height: calc(var(--u) * 128); background: linear-gradient(#ff9a3c 0 0) 100% 0 / calc(var(--u) * 100) 100% no-repeat, #ff9a3c url(${fur}) repeat-x 0 0 / auto 100%"></div>
      <div class="on" style="left: calc(var(--u) * 1186); width: calc(var(--u) * 200)">${rear}</div>
      <div class="on down" style="left: calc(var(--u) * 1300); width: calc(var(--u) * 86); bottom: auto; top: calc(500px - var(--u) * 22)">${tail}</div>
      <div class="on" style="left: calc(var(--u) * 262); width: calc(var(--u) * 190); height: calc(var(--u) * 181)">
        <i style="left: 20%; width: 78%; height: calc(var(--u) * 128); background: #ff9a3c; border-radius: calc(var(--u) * 64) calc(var(--u) * 64) calc(var(--u) * 22) calc(var(--u) * 26)"></i>
        <div style="left: 16%; width: 74%; translate: calc(var(--u) * -58) 0">${paws}</div><div style="left: 0; width: 100%; bottom: calc(var(--u) * 7)">${head}</div></div></html>`;
    await writeFile(path.join(root, 'public', code === 'en' ? 'og.jpg' : `og-${code}.jpg`), await photograph(html, 1200, 630));
  }
});
