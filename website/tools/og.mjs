// Makes the picture that shows up when someone shares a link, one for each language: node website/tools/og.mjs
import { existsSync } from 'node:fs';
import { readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { inside, root, withBrowser } from './browser.mjs';

const site = JSON.parse(await readFile(path.join(root, 'site.config.json'), 'utf8'));
await withBrowser(async (photograph) => {
  for (const code of site.languages) {
    const t = JSON.parse(await readFile(path.join(root, `src/text/${code}.json`), 'utf8'));
    const panel = existsSync(path.join(root, `public/img/${code}/agents.webp`)) ? `img/${code}/agents.webp` : 'img/agents.webp';
    const html = `<!doctype html><html lang="${code}"><meta charset="utf-8"><style>
      body { margin: 0; width: 1200px; height: 630px; display: grid; grid-template-columns: 620px 580px; background: #fff; color: #0d0e11; font-family: -apple-system, sans-serif; overflow: hidden; }
      div { padding: 0 40px 0 64px; align-self: center; display: grid; gap: 28px; }
      p { margin: 0; display: flex; align-items: center; gap: 16px; font-size: 32px; font-weight: 650; } p img { width: 56px; }
      h1 { margin: 0; font-size: ${[...t.h1].length > 42 ? 56 : 66}px; line-height: 1.1; letter-spacing: -0.02em; text-wrap: balance; word-break: auto-phrase; }
      :lang(ko) { word-break: keep-all; }
      section { background: url(${await inside('img/art.svg', 'image/svg+xml')}) center / cover; display: grid; justify-items: center; padding-top: 56px; }
      section img { width: 452px; border-radius: 34px; box-shadow: 0 24px 60px rgb(60 20 0 / .34); }</style>
      <div><p><img src="${await inside('icon.png', 'image/png')}">${site.name}</p><h1>${t.h1}</h1></div>
      <section><img src="${await inside(panel, 'image/webp')}"></section></html>`;
    await writeFile(path.join(root, 'public', code === 'en' ? 'og.jpg' : `og-${code}.jpg`), await photograph(html, 1200, 630));
  }
});
