// Builds the website into website/dist. No packages needed: node website/build.mjs
//
// The home page is src/home.html, with its words in src/text/<language>.json. Guides are src/guides/<name>.html in
// English and src/guides/<language>/<name>.html in other languages. The name and the addresses are in site.config.json.
import { createHash } from 'node:crypto';
import { existsSync } from 'node:fs';
import { cp, mkdir, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { phrases } from './tools/phrases.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const src = path.join(here, 'src');
const dist = path.join(here, 'dist');
const site = JSON.parse(await readFile(path.join(here, 'site.config.json'), 'utf8'));
site.folder = path.basename(site.source);
const read = (...parts) => readFile(path.join(src, ...parts), 'utf8');
const pagesIn = async (...parts) => (existsSync(path.join(src, ...parts)) ? await readdir(path.join(src, ...parts)) : []).filter((f) => f.endsWith('.html'));
const escape = (text) => String(text).replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]);
const plain = (html) => html.replace(/<[^>]+>/g, ' ').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&nbsp;/g, ' ').replace(/&amp;/g, '&').replace(/\s+/g, ' ').trim();
/** Numbers the way each language writes them, as in the app: 12.9 GB, 12,9 Go. */
const number = (code, value, how) => new Intl.NumberFormat(code, { trailingZeroDisplay: 'stripIfInteger', ...how }).format(value);
const fill = (text, more = {}, code = 'en') =>
  text.replace(/\{\{gb ([\d.]+)\}\}/g, (_, n) => number(code, n, { style: 'unit', unit: 'gigabyte' })).replace(/\{\{percent (\d+)\}\}/g, (_, n) => number(code, n / 100, { style: 'percent' })).replace(/\{\{(\w+)\}\}/g, (_, key) => {
    const value = more[key] ?? site[key];
    if (value === undefined) throw new Error(`Nothing to fill in for ${key}`);
    return value;
  });

/** The facts on top of a page, as "key: value" lines, and the page itself. */
function parse(text, file) {
  const match = text.match(/^---\n([\s\S]*?)\n---\n([\s\S]*)$/);
  if (!match) throw new Error(`${file}: the facts on top are missing`);
  const facts = Object.fromEntries(match[1].split('\n').map((line) => [line.slice(0, line.indexOf(':')).trim(), fill(line.slice(line.indexOf(':') + 1).trim())]));
  return { ...facts, body: fill(match[2]) };
}

await rm(dist, { recursive: true, force: true });
await mkdir(path.join(dist, 'assets'), { recursive: true });
await cp(path.join(here, 'public'), dist, { recursive: true });

/** Files with a fingerprint in their name can be kept by browsers for good. */
async function asset(file) {
  const text = await read(file);
  const { name, ext } = path.parse(file);
  const served = `/assets/${name}.${createHash('sha256').update(text).digest('hex').slice(0, 10)}${ext}`;
  await writeFile(path.join(dist, served), text);
  return served;
}
const style = await asset('style.css');
const script = await asset('site.js');
/** Only the home page needs these. */
const homeStyle = await asset('home.css'), homeScript = await asset('home.js');
/** A drawing from src/art, written into the page so that its parts can move. */
const art = Object.fromEntries(await Promise.all((await readdir(path.join(src, 'art'))).map(async (f) => [f.slice(0, -4), (await read('art', f)).trim()])));

// Languages. Each has the same texts as English, and its own folder: /de/, /ja/ and so on.

const languages = [];
for (const code of site.languages) {
  const texts = JSON.parse(await read('text', `${code}.json`));
  const reference = languages[0]?.texts ?? texts;
  const missing = Object.keys(reference).filter((k) => !(k in texts)), extra = Object.keys(texts).filter((k) => !(k in reference));
  if (missing.length || extra.length) throw new Error(`${code}.json: missing ${missing}, unknown ${extra}`);
  const t = Object.fromEntries(Object.entries(texts).map(([key, text]) => [key, fill(text, {}, code)]));
  const guides = [];
  for (const file of await pagesIn('guides', code === 'en' ? '' : code)) guides.push({ slug: file.slice(0, -5), ...parse(await read('guides', code === 'en' ? '' : code, file), `${code}/${file}`) });
  guides.sort((a, b) => Number(a.order) - Number(b.order));
  languages.push({ code, texts, t, guides, root: code === 'en' ? '/' : `/${code.toLowerCase()}/` });
}
const english = languages[0];

const pages = [];
/** Who made it, with a link to their page. */
const madeBy = (t) => `<span class="whole">${escape(t.made_by).replace(site.maker, `<a href="${site.makerUrl}" rel="author">${site.maker.replace(' ', '&nbsp;')}</a>`)}</span>`;
const maker = { '@type': 'Person', name: site.maker, url: site.makerUrl };
/** `address` is the same for a page in all its languages, such as "guides/". `others` are the languages it exists in. */
function layout({ language = english, address, title, description, body, data = [], noindex = false, others = [english], isHome = false }) {
  const { t, root, code } = language;
  const at = (l) => site.siteUrl + l.root + address;
  pages.push({ url: root + address, language, address, title, description, noindex, others });
  const alternate = others.length > 1 ? [...others.map((l) => `<link rel="alternate" hreflang="${l.code}" href="${at(l)}">`), `<link rel="alternate" hreflang="x-default" href="${at(english)}">`].join('\n') : '';
  const link = (where, text) => `<a href="${/^(\/|https:)/.test(where) ? where : root + where}"${where.startsWith('/') && code !== 'en' ? ' hreflang="en"' : ''}>${escape(text)}</a>`;
  const image = `${site.siteUrl}/og${code !== 'en' && existsSync(path.join(dist, `og-${code}.jpg`)) ? `-${code}` : ''}.jpg`;
  return `<!doctype html>
<html lang="${code}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self'; style-src 'self'; script-src 'self'; base-uri 'none'; form-action 'none'">
<meta name="referrer" content="no-referrer">
<title>${escape(title)}</title>
<meta name="description" content="${escape(description)}">
<meta name="author" content="${site.maker}">
${noindex ? '<meta name="robots" content="noindex">' : `<link rel="canonical" href="${at(language)}">`}
${alternate}
<meta name="theme-color" content="#ffc926" media="(prefers-color-scheme: light)">
<meta name="theme-color" content="#263a6b" media="(prefers-color-scheme: dark)">
<meta property="og:type" content="website">
<meta property="og:site_name" content="${site.name}">
<meta property="og:title" content="${escape(title)}">
<meta property="og:description" content="${escape(description)}">
<meta property="og:url" content="${at(language)}">
<meta property="og:image" content="${image}">
<meta name="twitter:card" content="summary_large_image">
<link rel="icon" href="/icon.png" type="image/png">
<link rel="apple-touch-icon" href="/apple-touch-icon.png">
<link rel="stylesheet" href="${style}">
<script src="${script}" defer></script>${isHome ? `\n<link rel="stylesheet" href="${homeStyle}">\n<script src="${homeScript}" defer></script>` : ''}
${data.map((d) => `<script type="application/ld+json">${JSON.stringify({ '@context': 'https://schema.org', ...d }).replace(/</g, '\\u003c')}</script>`).join('\n')}
</head>
<body>
<a class="skip" href="#content">${escape(t.skip)}</a>
<header class="top"><div class="wrap">
<a class="brand" href="${root}"><img src="/icon.png" width="32" height="32" alt="">${site.name}</a>
<nav aria-label="${site.name}">${link('guides/', t.guides)}${link('/support/', t.support)}${link(site.source, 'GitHub')}</nav>
</div></header>
<main id="content">
${body}
</main>
<footer><div class="wrap">
<img class="sleeper" src="/img/cat.svg" width="620" height="270" alt="" loading="lazy">
<p class="maker">${madeBy(t)}</p>
<nav aria-label="${escape(t.support)}">${link('guides/', t.guides)}${link('/privacy/', t.privacy)}${link('/support/', t.support)}${link(`${site.source}/blob/main/LICENSE`, t.licence)}</nav>
${languages.length > 1 ? `<nav aria-label="${escape(t.languages)}">${languages.map((l) => `<a href="${l.root}${others.includes(l) ? address : ''}" lang="${l.code}" hreflang="${l.code}"${l === language ? ' aria-current="true"' : ''}>${escape(l.t.language)}</a>`).join('')}</nav>` : ''}
<p>${t.independent}</p>
</div></footer>
</body>
</html>
`;
}
/** Where a command may break on a phone: not inside "--staged", and in a long path only after a slash. Copying still gives the command as it is. */
const breakable = (html) => html.replace(/<code>([^<]*)<\/code>/g, (_, text) => `<code>${text.replace(/\S+/g, (word) => (word.length > 20 && word.includes('/') ? word.replaceAll('/', '/<wbr>') : word.includes('-') ? `<span>${word}</span>` : word))}</code>`);
async function write(url, html) {
  const code = html.match(/<html lang="([^"]+)/)[1];
  if (['ja', 'zh-Hans'].includes(code)) html = html.replace(/<(h[123])([^>]*)>([^<]+)<\/\1>/g, (_, tag, more, text) => `<${tag}${more}>${phrases(text, code)}</${tag}>`);
  const file = path.join(dist, url.endsWith('/') ? url + 'index.html' : url);
  await mkdir(path.dirname(file), { recursive: true });
  await writeFile(file, html);
}

const banner = (title, teaser) => `<header class="banner"><div class="wrap"><h1>${escape(title)}</h1><p>${escape(teaser)}</p></div></header>`;
const guideList = (l, list, h = 'h3') => `<ul class="guides">${list.map((g) => `<li><a href="${l.root}guides/${g.slug}/"><${h}>${escape(g.title)}</${h}><p class="muted small">${escape(g.teaser)}</p></a></li>`).join('')}</ul>`;

for (const l of languages) {
  const { t, root, code, guides } = l;
  const guideLanguages = languages.filter((o) => o.guides.length);
  const shown = guides.length ? l : english;

  // Home page
  const pictures = (name) => (existsSync(path.join(dist, 'img', code, `${name}.webp`)) ? `/img/${code}/${name}` : `/img/${name}`);
  const home = (await read('home.html')).replace(/\{\{art ([\w-]+)\}\}/g, (_, name) => art[name]).replace(/\{\{picture (\w+) (\w+)( first)?\}\}/g, (_, name, alt, first) =>
    `<picture><source srcset="${pictures(name)}-dark.webp" media="(prefers-color-scheme: dark)"><img src="${pictures(name)}.webp" width="680" height="880" alt="${escape(t[alt])}" ${first ? 'fetchpriority="high"' : 'loading="lazy"'}></picture>`);
  const faq = Array.from({ length: 20 }, (_, i) => [t[`faq_${i + 1}q`], t[`faq_${i + 1}a`]]).filter(([q]) => q);
  await write(root, layout({
    language: l, address: '', others: languages, isHome: true, title: t.title, description: t.description,
    data: [
      { '@type': 'SoftwareApplication', name: site.name, operatingSystem: site.system, applicationCategory: 'DeveloperApplication', url: site.siteUrl + root, image: `${site.siteUrl}/og.jpg`, description: t.description, inLanguage: languages.map((o) => o.code), isAccessibleForFree: true, offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' }, license: 'https://www.gnu.org/licenses/gpl-3.0.html', author: maker, sameAs: site.source },
      { '@type': 'FAQPage', inLanguage: code, mainEntity: faq.map(([q, a]) => ({ '@type': 'Question', name: q, acceptedAnswer: { '@type': 'Answer', text: a } })) },
    ],
    body: fill(home, {
      ...Object.fromEntries(Object.entries(t).map(([key, text]) => [key, escape(text)])),
      made_by: madeBy(t),
      clear_all: escape(t.clear_n.replace('#', number(code, 51, { style: 'unit', unit: 'gigabyte' }))),
      cleared_all: escape(t.cleared_n.replace('#', number(code, 51, { style: 'unit', unit: 'gigabyte' }))),
      faq: faq.map(([q, a]) => `<details><summary>${escape(q)}</summary><p>${escape(a)}</p></details>`).join('\n'),
      guide_list: guideList(shown, shown.guides),
    }, code),
  }));

  // Guides
  if (!guides.length) continue;
  await write(`${root}guides/`, layout({
    language: l, address: 'guides/', others: guideLanguages, title: t.guides_page_title, description: t.guides_page_description,
    body: `${banner(t.guides_h1, t.guides_teaser)}<div class="wrap page">${guideList(l, guides, 'h2')}</div>`,
  }));
  for (const g of guides) {
    const address = `guides/${g.slug}/`;
    // Every part can be linked to, and the list beside the text is made from the headings.
    const parts = [];
    const body = breakable(g.body.replace(/<h2>(.*?)<\/h2>/g, (_, text) => {
      const id = `part-${parts.length + 1}`;
      parts.push(`<li><a href="#${id}">${text}</a></li>`);
      return `<h2 id="${id}">${text}</h2>`;
    }).replaceAll('href="/guides/', `href="${root}guides/`));
    const others = guides.filter((o) => o.slug !== g.slug), next = guides.indexOf(g);
    const more = [0, 1, 2].map((i) => others[(next + i) % others.length]);
    await write(root + address, layout({
      language: l, address, others: guideLanguages.filter((o) => o.guides.some((x) => x.slug === g.slug)), title: g.heading, description: g.description,
      data: [
        { '@type': 'TechArticle', headline: g.title, description: g.description, datePublished: g.date, dateModified: g.date, inLanguage: code, author: maker, publisher: { '@type': 'Organization', name: site.name, url: site.siteUrl }, image: `${site.siteUrl}/og.jpg`, mainEntityOfPage: site.siteUrl + root + address },
        { '@type': 'BreadcrumbList', itemListElement: [[t.guides, `${root}guides/`], [g.title, root + address]].map(([name, item], i) => ({ '@type': 'ListItem', position: i + 1, name, item: site.siteUrl + item })) },
      ],
      body: `${banner(g.title, g.teaser)}<div class="wrap page">
<article data-copy="${escape(t.copy)}" data-copied="${escape(t.copied)}" data-failed="${escape(t.copy_failed)}">${body}
<aside class="promo"><h2>${escape(g.promo)}</h2><p>${g.promotext}</p><a class="button" href="${root}">${escape(t.see_app)}</a></aside>
</article>
<nav class="contents" aria-label="${escape(t.on_this_page)}"><strong>${escape(t.on_this_page)}</strong><ul>${parts.join('')}</ul></nav></div>
<section class="band more"><div class="wrap"><h2>${escape(t.more_guides)}</h2>${guideList(l, more)}</div></section>`,
    }));
  }
}

// Support and privacy are in English only: a promise needs one version that counts.
for (const file of await pagesIn('pages')) {
  const page = parse(await read('pages', file), file);
  const address = file === '404.html' ? '404.html' : `${file.slice(0, -5)}/`;
  await write(`/${address}`, layout({ address, title: page.title, description: page.description, noindex: file === '404.html', body: `${banner(page.heading, page.teaser)}<div class="wrap page"><article data-copy="${english.t.copy}" data-copied="${english.t.copied}" data-failed="${english.t.copy_failed}">${page.body}</article></div>` }));
}

// What search engines, AI assistants and the server read

const open = pages.filter((p) => !p.noindex);
const dateOf = (p) => p.language.guides.find((g) => `guides/${g.slug}/` === p.address)?.date ?? site.effectiveDate;
await writeFile(path.join(dist, 'sitemap.xml'), `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">
${open.map((p) => `<url><loc>${site.siteUrl}${p.url}</loc><lastmod>${dateOf(p)}</lastmod>${p.others.length > 1 ? p.others.map((o) => `<xhtml:link rel="alternate" hreflang="${o.code}" href="${site.siteUrl}${o.root}${p.address}"/>`).join('') : ''}</url>`).join('\n')}
</urlset>
`);
// Proves to the search engines that tools/ping.mjs speaks for this site. It isn't a secret.
await writeFile(path.join(dist, `${site.indexKey}.txt`), site.indexKey);
await writeFile(path.join(dist, 'robots.txt'), `User-agent: *\nAllow: /\n\nSitemap: ${site.siteUrl}/sitemap.xml\n`);
await writeFile(path.join(dist, 'llms.txt'), `# ${site.name}

> A Mac menu bar app that gets back the storage that AI coding agents and developer tools fill up: copies of projects that agents such as Claude Code and Codex leave behind, Xcode build files, simulators, and the caches of npm, pip, Gradle, Homebrew, Chrome and others. It lists what can go with its size, and deletes only after a yes. It also shows what each agent is working on, which one waits for an answer and what they take from the Mac, and keeps versions and locked backups of git projects. Free and open source under the GPL-3.0, ${site.system}, Intel and Apple silicon. Made by ${site.maker}.

${site.name} stays on the Mac: no account, no analytics, and nothing about the user's work is sent anywhere.

## Guides

${english.guides.map((g) => `- [${g.title}](${site.siteUrl}/guides/${g.slug}/): ${g.description}`).join('\n')}

## About

- [Source code](${site.source}): how to build it, how it works, and how to report a problem
- [Privacy](${site.siteUrl}/privacy/)
- [Support](${site.siteUrl}/support/)
${languages.length > 1 ? `\n## Other languages\n\n${languages.slice(1).map((l) => `- [${l.t.language}](${site.siteUrl}${l.root})`).join('\n')}\n` : ''}`);
console.log(`${pages.length} pages in website/dist`);
