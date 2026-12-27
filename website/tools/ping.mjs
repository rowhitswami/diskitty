// Tells search engines which pages there are: Bing, Yandex, Naver, Seznam and others share this through IndexNow. Google doesn't, it reads the sitemap.
// Only after the website has been published: node website/tools/ping.mjs --send. Without --send it only shows what it would say.
import { readFile } from 'node:fs/promises';
import path from 'node:path';
import { root } from './browser.mjs';

const site = JSON.parse(await readFile(path.join(root, 'site.config.json'), 'utf8')), map = await readFile(path.join(root, 'dist/sitemap.xml'), 'utf8');
const urlList = [...map.matchAll(/<loc>([^<]+)<\/loc>/g)].map((m) => m[1]), keyLocation = `${site.siteUrl}/${site.indexKey}.txt`;
console.log(`${urlList.length} pages, from ${urlList[0]} to ${urlList.at(-1)}`);
if (process.argv.includes('--send')) {
  const key = await fetch(keyLocation).then((r) => (r.ok ? r.text() : ''));
  if (key.trim() !== site.indexKey) throw new Error(`${keyLocation} isn’t there yet. Publish the website first.`);
  const answer = await fetch('https://api.indexnow.org/indexnow', { method: 'POST', headers: { 'content-type': 'application/json; charset=utf-8' }, body: JSON.stringify({ host: new URL(site.siteUrl).host, key: site.indexKey, keyLocation, urlList }) });
  console.log(answer.ok ? 'They know.' : `They answered ${answer.status}: ${await answer.text()}`);
}
