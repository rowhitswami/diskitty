// Looks after the texts of the app, which are in Texts/Localizable.xcstrings.
//
//   node scripts/texts.mjs               collects all texts from the code, and says what is missing or wrong
//   node scripts/texts.mjs add de.json   puts translations into the catalog: { "Stop": "Stoppen", "%lld files": { "one": "…", "other": "…" } }
//   node scripts/texts.mjs list de       shows what German still needs
//
// Texts/InfoPlist.xcstrings has the few words macOS shows when it asks for a permission. Those are kept by hand, "add" takes them too.
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const root = path.join(path.dirname(fileURLToPath(import.meta.url)), '..');
const file = path.join(root, 'Texts/Localizable.xcstrings');
const languages = JSON.parse(readFileSync(path.join(root, 'Texts/languages.json'), 'utf8'));
let catalog = { sourceLanguage: 'en', strings: {}, version: '1.0' };
try { catalog = JSON.parse(readFileSync(file, 'utf8')); } catch {}

const { name } = JSON.parse(readFileSync(path.join(root, 'website/site.config.json'), 'utf8'));
const asks = path.join(root, 'Texts/InfoPlist.xcstrings'), questions = JSON.parse(readFileSync(asks, 'utf8'));

const unit = (value) => ({ stringUnit: { state: 'translated', value } });
const entry = (text) => (typeof text === 'string' ? unit(text) : { variations: { plural: Object.fromEntries(Object.entries(text).map(([n, t]) => [n, unit(t)])) } });
const read = (e) => (e?.stringUnit ? e.stringUnit.value : e?.variations ? Object.fromEntries(Object.entries(e.variations.plural).map(([n, u]) => [n, u.stringUnit.value])) : undefined);
const save = () => {
  const sorted = Object.fromEntries(Object.keys(catalog.strings).sort((a, b) => a.localeCompare(b, 'en') || (a < b ? -1 : 1)).map((k) => [k, catalog.strings[k]]));
  writeFileSync(file, JSON.stringify({ ...catalog, strings: sorted }, null, 2) + '\n');
};

/** The places for names and numbers, such as %@ and %2$lld, in the order of the arguments. */
function places(text) {
  let next = 0;
  return [...text.matchAll(/%(?:(\d+)\$)?(@|lld)|%%/g)].filter((m) => m[2]).map((m) => [m[1] ? Number(m[1]) : ++next, m[2]]).sort((a, b) => a[0] - b[0]).map(([n, kind]) => `${n}${kind}`).join(' ');
}

function problems() {
  const found = [];
  for (const [key, { localizations = {} }] of Object.entries(catalog.strings)) {
    for (const code of ['en', ...languages]) {
      const text = read(localizations[code]);
      if (text === undefined) { if (code !== 'en') found.push(`${code}: missing: ${key}`); continue; }
      for (const [form, t] of Object.entries(typeof text === 'string' ? { other: text } : text)) {
        // "1 file" may write out the one.
        const fits = places(t) === places(key) || (form === 'one' && places(key).replace(/\d+lld ?/g, '').trim() === places(t).replace(/\d+lld ?/g, '').trim());
        if (!fits) found.push(`${code}: other places for names and numbers: ${key} → ${t}`);
        if (/—/.test(t)) found.push(`${code}: a long dash: ${t}`);
        if (key.endsWith('…') !== t.endsWith('…')) found.push(`${code}: ends differently: ${key} → ${t}`);
      }
      if (typeof text !== 'string' && !text.other) found.push(`${code}: no form for many: ${key}`);
    }
  }
  for (const [key, { localizations }] of Object.entries(questions.strings)) for (const code of languages) {
    const text = read(localizations[code]);
    if (!text) found.push(`${code}: missing: ${key}`); else if (text.includes(name)) found.push(`${code}: write {{name}} for the name of the app: ${text}`);
  }
  return found;
}

const [command = 'collect', what] = process.argv.slice(2);
if (command === 'collect') {
  // The compiler knows best what is looked up and what is not.
  const out = path.join(root, '.build/texts');
  rmSync(out, { recursive: true, force: true });
  mkdirSync(path.join(out, 'found'), { recursive: true });
  execFileSync('swift', ['build', '--scratch-path', out, '--product', 'MenuApp', '-Xswiftc', '-emit-localized-strings', '-Xswiftc', '-emit-localized-strings-path', '-Xswiftc', path.join(out, 'found')], { cwd: root, stdio: ['ignore', 'ignore', 'inherit'] });
  const keys = new Set();
  for (const f of readdirSync(path.join(out, 'found'))) for (const t of Object.values(JSON.parse(readFileSync(path.join(out, 'found', f), 'utf8')).tables)) for (const { key } of t) if ((/\p{L}/u.test(key.replace(/%(\d+\$)?(@|lld)/g, '')) && !/^X+(-X+)+$/.test(key)) || [', ', '%@: %@', '%@, %@', '%@…'].includes(key)) keys.add(key);
  const gone = Object.keys(catalog.strings).filter((k) => !keys.has(k)), added = [...keys].filter((k) => !(k in catalog.strings));
  for (const k of gone) delete catalog.strings[k];
  for (const k of added) catalog.strings[k] = {};
  save();
  console.log(`${keys.size} texts, ${added.length} new, ${gone.length} no longer used`);
} else if (command === 'add') {
  const code = path.basename(what, '.json');
  for (const [key, text] of Object.entries(JSON.parse(readFileSync(what, 'utf8')))) {
    if (key in questions.strings) { questions.strings[key].localizations[code] = unit(text); continue; }
    if (!(key in catalog.strings)) { console.error(`Not in the code: ${key}`); process.exitCode = 1; continue; }
    (catalog.strings[key].localizations ??= {})[code] = entry(text);
  }
  save();
  writeFileSync(asks, JSON.stringify(questions, null, 2) + '\n');
} else if (command === 'list') {
  const open = Object.fromEntries(Object.entries(catalog.strings).filter(([, s]) => !s.localizations?.[what]).map(([k, s]) => [k, read(s.localizations?.en) ?? k]));
  console.log(JSON.stringify(open, null, 1));
  process.exit(0);
}
const wrong = problems();
if (wrong.length) { console.error(wrong.slice(0, 40).join('\n') + (wrong.length > 40 ? `\nand ${wrong.length - 40} more` : '')); process.exitCode = 1; } else console.log('Every text is there in every language');
