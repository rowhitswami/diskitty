// Looks for mistakes in the built website: node website/check.mjs
import { existsSync } from 'node:fs';
import { readdir, readFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const dist = path.join(path.dirname(fileURLToPath(import.meta.url)), 'dist');
const site = JSON.parse(await readFile(path.join(dist, '../site.config.json'), 'utf8'));
const files = (await readdir(dist, { recursive: true })).filter((f) => f.endsWith('.html'));
const problems = [];
const seen = { title: new Map(), description: new Map() };
const has = (url) => existsSync(path.join(dist, url.endsWith('/') ? url + 'index.html' : url));
for (const file of files) {
  const html = await readFile(path.join(dist, file), 'utf8');
  const say = (what) => problems.push(`${file}: ${what}`);
  const one = (pattern) => html.match(pattern)?.[1]?.replace(/&amp;/g, '&').replace(/&quot;/g, '"') ?? '';
  const title = one(/<title>(.*?)<\/title>/), description = one(/<meta name="description" content="(.*?)"/);
  const wide = (text) => [...text].reduce((n, c) => n + (/[\u1100-\u11ff\u3000-\u9fff\uac00-\ud7af\uff00-\uffef]/.test(c) ? 1.9 : 1), 0);
  if (wide(title) < 10 || wide(title) > 66) say(`the title is ${Math.round(wide(title))} wide`);
  if (file !== '404.html' && (wide(description) < 70 || wide(description) > 168)) say(`the description is ${Math.round(wide(description))} wide`);
  for (const [kind, text] of Object.entries({ title, description })) { if (seen[kind].has(text)) say(`same ${kind} as ${seen[kind].get(text)}`); seen[kind].set(text, file); }
  if ((html.match(/<h1[ >]/g) ?? []).length !== 1) say('needs exactly one h1');
  let last = 1;
  for (const [, level] of html.matchAll(/<h([1-6])[ >]/g)) { if (Number(level) > last + 1) say(`jumps from h${last} to h${level}`); last = Number(level); }
  if (/ style="|<style|\son\w+="/.test(html)) say('has styles or scripts inside the page, which the server forbids');
  if (/\{\{\w+\}\}|\bTODO\b|[Ll]orem ipsum/.test(html)) say('has something left to fill in');
  if (/—|–/.test(html)) say('has a long dash');
  for (const [tag] of html.matchAll(/<img [^>]*>/g)) if (!/ alt="/.test(tag) || !/ width="/.test(tag) || !/ height="/.test(tag)) say(`a picture without its size or words: ${tag.slice(0, 80)}`);
  for (const [, link] of html.matchAll(/(?:href|src|srcset)="([^"]+)"/g)) {
    if (/^(https:|mailto:)/.test(link)) { if (link.startsWith(site.siteUrl) && !has(new URL(link).pathname)) say(`leads nowhere: ${link}`); continue; }
    const [url, part] = link.split('#');
    if (url && !has(url)) { say(`leads nowhere: ${link}`); continue; }
    if (part) { const target = url ? await readFile(path.join(dist, url, 'index.html'), 'utf8') : html; if (!target.includes(`id="${part}"`)) say(`no such part: ${link}`); }
  }
  for (const [, json] of html.matchAll(/<script type="application\/ld\+json">(.*?)<\/script>/g)) try { JSON.parse(json); } catch { say('facts for search engines can’t be read'); }
}
if (problems.length) { console.error(problems.join('\n')); process.exit(1); }
console.log(`${files.length} pages without mistakes`);
