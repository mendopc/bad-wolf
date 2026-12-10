// Bad Wolf addon that searches your own Prowlarr and hands the results to the app as
// magnet / torrent sources. The app sends them to TorBox and downloads the finished
// EPUB/PDF to the phone, so nothing is stored on this server.
//
// Follows ADDONS.md: manifest.json, search/{type}.json?q=, sources/{type}/{id}.json.
// Every route sits under a secret token, because the app can't send headers to addons:
//   http://<this-pc>:7171/<ADDON_TOKEN>/manifest.json
//
// No dependencies. Needs Node 20 or newer.

import http from 'node:http';
import crypto from 'node:crypto';

const env = (k, d) => (process.env[k] ?? d ?? '').toString().trim();

const PORT = Number(env('PORT', '7171'));
const PROWLARR_URL = env('PROWLARR_URL', 'http://prowlarr:9696').replace(/\/+$/, '');
const PROWLARR_API_KEY = env('PROWLARR_API_KEY');
const ADDON_TOKEN = env('ADDON_TOKEN');
const INDEXER_IDS = env('INDEXER_IDS'); // optional, e.g. "3,7". Empty = every enabled indexer.
// 0 by default: a torrent with no seeders can still be instant if TorBox already has it cached.
// The app hides slow ones itself once it knows what TorBox has.
const MIN_SEEDERS = Number(env('MIN_SEEDERS', '0'));
const MAX_SOURCES = Number(env('MAX_SOURCES', '15'));
// Slow indexers don't hold the app up for long; whatever answered by then is returned.
const SEARCH_TIMEOUT_MS = Number(env('SEARCH_TIMEOUT_MS', '30000'));

// Newznab categories: 7000 Books (7020 EBook), 3030 Audio/Audiobook.
const CATEGORIES = { ebook: [7000, 7020], audiobook: [3030] };

if (!PROWLARR_API_KEY) fail('PROWLARR_API_KEY is not set. Copy it from Prowlarr, Settings, General.');
if (ADDON_TOKEN.length < 16) fail('ADDON_TOKEN must be at least 16 characters. Make one with: node -e "console.log(require(\'crypto\').randomBytes(18).toString(\'base64url\'))"');

function fail(msg) {
  console.error(msg);
  process.exit(1);
}

// ---------- Prowlarr ----------

async function prowlarrSearch(query, type) {
  const u = new URL(PROWLARR_URL + '/api/v1/search');
  u.searchParams.set('query', query);
  u.searchParams.set('type', 'search');
  u.searchParams.set('limit', '100');
  for (const c of CATEGORIES[type] ?? CATEGORIES.ebook) u.searchParams.append('categories', String(c));
  if (INDEXER_IDS) for (const id of INDEXER_IDS.split(',')) u.searchParams.append('indexerIds', id.trim());
  const r = await fetch(u, { headers: { 'X-Api-Key': PROWLARR_API_KEY }, signal: AbortSignal.timeout(SEARCH_TIMEOUT_MS) });
  if (r.status === 401) throw new Error('Prowlarr rejected the API key');
  if (!r.ok) throw new Error('Prowlarr HTTP ' + r.status);
  const list = await r.json();
  return (Array.isArray(list) ? list : [])
    .filter((x) => (x.protocol ?? 'torrent') === 'torrent')
    .filter((x) => x.magnetUrl || x.infoHash || x.downloadUrl)
    .filter((x) => (x.seeders ?? MIN_SEEDERS) >= MIN_SEEDERS);
}

// Prowlarr's downloadUrl sometimes redirects to a magnet and sometimes serves a .torrent file.
// Turn every release into something the phone can use without ever seeing the Prowlarr key.
async function resolve(rel) {
  if (rel.magnetUrl?.startsWith('magnet:')) return { kind: 'magnet', url: rel.magnetUrl, hash: (rel.infoHash || hashFromMagnet(rel.magnetUrl)).toLowerCase() };
  if (rel.infoHash) return { kind: 'magnet', url: magnetFromHash(rel.infoHash, rel.title), hash: rel.infoHash.toLowerCase() };
  const link = rel.magnetUrl || rel.downloadUrl;
  try {
    const r = await fetch(link, { redirect: 'manual', headers: { 'X-Api-Key': PROWLARR_API_KEY }, signal: AbortSignal.timeout(15000) });
    const loc = r.headers.get('location') ?? '';
    if (loc.startsWith('magnet:')) return { kind: 'magnet', url: loc, hash: hashFromMagnet(loc) };
    if (r.ok) {
      const bytes = Buffer.from(await r.arrayBuffer());
      if (bytes.length > 0 && bytes[0] === 0x64 /* 'd', a bencoded .torrent */) {
        return { kind: 'torrent', bytes, hash: hashFromTorrent(bytes) };
      }
    }
  } catch (_) {}
  return null;
}

function magnetFromHash(hash, title) {
  return 'magnet:?xt=urn:btih:' + hash + '&dn=' + encodeURIComponent(title ?? hash);
}

// Info hash as 40 lowercase hex characters, from a magnet link (hex or base32 form).
function hashFromMagnet(m) {
  const x = /xt=urn:btih:([a-z0-9]+)/i.exec(m ?? '');
  if (!x) return '';
  const h = x[1];
  if (/^[a-f0-9]{40}$/i.test(h)) return h.toLowerCase();
  if (/^[a-z2-7]{32}$/i.test(h)) {
    const abc = 'abcdefghijklmnopqrstuvwxyz234567';
    let bits = '';
    for (const c of h.toLowerCase()) bits += abc.indexOf(c).toString(2).padStart(5, '0');
    let hex = '';
    for (let i = 0; i + 4 <= bits.length && hex.length < 40; i += 4) hex += parseInt(bits.slice(i, i + 4), 2).toString(16);
    return hex;
  }
  return '';
}

// Info hash of a .torrent file: SHA-1 of the bencoded "info" dictionary, exactly as stored.
function hashFromTorrent(buf) {
  let i = 0;
  let steps = 0;
  const skip = () => {
    if (++steps > 200000 || !(i < buf.length)) throw new Error('bad torrent');
    const c = buf[i];
    if (c === 0x69) { i = buf.indexOf(0x65, i) + 1; return; } // i...e
    if (c === 0x6c || c === 0x64) { i++; while (buf[i] !== 0x65) { if (c === 0x64) skip(); skip(); } i++; return; } // l...e, d...e
    const colon = buf.indexOf(0x3a, i); // <len>:<bytes>
    const len = Number(buf.subarray(i, colon).toString());
    if (colon < 0 || !Number.isInteger(len)) throw new Error('bad torrent');
    i = colon + 1 + len;
  };
  try {
    if (buf[0] !== 0x64) return '';
    i = 1;
    while (i < buf.length && buf[i] !== 0x65) {
      const colon = buf.indexOf(0x3a, i);
      const len = Number(buf.subarray(i, colon).toString());
      if (colon < 0 || !Number.isInteger(len)) return '';
      const key = buf.subarray(colon + 1, colon + 1 + len).toString();
      i = colon + 1 + len;
      const start = i;
      skip();
      if (key === 'info') return crypto.createHash('sha1').update(buf.subarray(start, i)).digest('hex');
    }
  } catch (_) {}
  return '';
}

// ---------- releases seen recently (so sources/{id} can find a search result) ----------

const seen = new Map(); // key -> { rel, type, at }
const torrents = new Map(); // key -> { bytes, at }
const TTL = 6 * 3600 * 1000;

function keyOf(rel) {
  return crypto.createHash('sha1').update(rel.infoHash || rel.guid || rel.downloadUrl || rel.title).digest('hex').slice(0, 20);
}

function remember(rel, type) {
  const k = keyOf(rel);
  seen.delete(k);
  seen.set(k, { rel, type, at: Date.now() });
  while (seen.size > 3000) seen.delete(seen.keys().next().value);
  return k;
}

function recall(k) {
  const x = seen.get(k);
  if (!x || Date.now() - x.at > TTL) return null;
  return x;
}

// ---------- matching and ranking ----------

const STOP = new Set(['the', 'a', 'an', 'of', 'and', 'or', 'in', 'on', 'to', 'by', 'for', 'with', 'de', 'la', 'le']);

function words(s) {
  return (s ?? '')
    .toLowerCase()
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '')
    .replace(/[^a-z0-9]+/g, ' ')
    .split(' ')
    .filter((w) => w && !STOP.has(w));
}

// Strip subtitles and series notes: "Dune: Deluxe Edition (Dune #1)" -> "Dune".
function shortTitle(t) {
  return (t ?? '').split(/[:;([]/)[0].trim();
}

function lastName(author) {
  const a = (author ?? '').split(/[,&;]| and /)[0].trim();
  if (!a) return '';
  if (a.includes(',')) return a.split(',')[0].trim();
  const parts = a.split(/\s+/);
  return parts[parts.length - 1];
}

function titleMatches(title, releaseName) {
  const t = words(shortTitle(title));
  if (!t.length) return false;
  const n = new Set(words(releaseName));
  const hits = t.filter((w) => n.has(w)).length;
  return hits >= Math.max(1, Math.floor(t.length * 0.75));
}

// Is this release the same book? The title has to match, and so does the author, unless the release
// doesn't name one and its title is exactly the book's title. Stops "Twist" from matching "Oliver Twist".
function sameBook(title, author, releaseName) {
  if (!titleMatches(title, releaseName)) return false;
  const p = parseRelease(releaseName);
  const want = words(shortTitle(title));
  const authorWords = words(author);
  // Extra words in the release's title are fine only if they describe a pack or edition, or are the author's name.
  // "Red Rising Trilogy" stays; "Dune Messiah" (a different book) goes.
  const extras = words(p.title).filter((w) => !want.includes(w) && !authorWords.includes(w) && !PACK_WORDS.has(w) && !/^\d+$/.test(w));
  if (extras.length) return false;
  if (p.author) {
    // The release names an author: every word of it must belong to ours ("Brian Herbert" isn't "Frank Herbert").
    const theirs = words(p.author);
    return authorWords.length > 0 && theirs.every((w) => authorWords.includes(w));
  }
  return true; // no author named, and the title is this book's
}

const PACK_WORDS = new Set(['trilogy', 'series', 'saga', 'collection', 'complete', 'box', 'set', 'boxed', 'books', 'book', 'omnibus',
  'vol', 'volume', 'edition', 'novel', 'novels', 'unabridged', 'illustrated', 'anniversary', 'deluxe', 'special', 'original', 'retail', 'ebook']);

function format(name) {
  const n = name.toLowerCase();
  if (/\bepub\b/.test(n)) return 'EPUB';
  if (/\bpdf\b/.test(n)) return 'PDF';
  if (/\b(azw3?|mobi|kfx)\b/.test(n)) return 'Kindle';
  if (/\b(m4b|mp3|aac|flac)\b/.test(n)) return (n.match(/\b(m4b|mp3|aac|flac)\b/)[1]).toUpperCase();
  if (/\b(cbz|cbr)\b/.test(n)) return 'Comic';
  return '';
}

// Bad Wolf opens EPUB and PDF; Kindle files need converting first.
function formatRank(f, type) {
  if (type === 'audiobook') return f === 'M4B' ? 0 : f === 'MP3' ? 1 : 2;
  return { EPUB: 0, PDF: 1, '': 2, Comic: 3, Kindle: 4 }[f] ?? 2;
}

// Rough "how soon will this be on the phone": lots of seeders and a small, readable file win.
// The app re-ranks with what TorBox already has cached, which beats everything else.
function speedScore(rel, f, type) {
  // Past ~30 seeders a small book downloads about as fast as it can, so more doesn't help.
  const seeds = Math.min(rel.seeders ?? 0, 30);
  const sizeMB = (rel.size ?? 0) / 1e6;
  let s = Math.log2(seeds + 1) * 10; // 0 seeds = 0, 1 = 10, 7 = 30, 30+ = 50
  if (type === 'audiobook') s -= formatRank(f, type) * 3;
  else if (f === 'Kindle') s -= 40; // the app can't open these yet
  else s -= formatRank(f, type) * 6; // EPUB 0, PDF 6, unknown 12, comic 18
  if (type !== 'audiobook' && sizeMB > 150) s -= 20; // packs: slower, and you have to pick a book
  if (sizeMB > 2000) s -= 10;
  return s;
}

function rank(list, type) {
  return list
    .map((rel) => ({ rel, f: format(rel.title ?? '') }))
    .map((x) => ({ ...x, score: speedScore(x.rel, x.f, type) }))
    .sort((a, b) => b.score - a.score);
}

function size(bytes) {
  if (!bytes) return '';
  if (bytes >= 1e9) return (bytes / 1e9).toFixed(1) + ' GB';
  if (bytes >= 1e6) return (bytes / 1e6).toFixed(1) + ' MB';
  return Math.max(1, Math.round(bytes / 1e3)) + ' KB';
}

function detail(rel, f) {
  return [f || null, size(rel.size) || null, rel.seeders != null ? rel.seeders + ' seeders' : null, rel.indexer || null, decodeEntities(rel.title)]
    .filter(Boolean)
    .join('  ·  ');
}

// ---------- covers ----------
// Release names carry no pictures, so look the book up by title and author.
// Apple Books search first (free, no key, fast), then Google Books and Open Library as backups.
// Found covers are kept for a day; misses only for 10 minutes, so a service that was down gets another try.

function decodeEntities(t) {
  return (t ?? '')
    .replace(/&amp;/g, '&').replace(/&quot;/g, '"').replace(/&#0?39;|&apos;/g, "'")
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&#(\d+);/g, (_, n) => String.fromCharCode(Number(n)));
}

// "Red Rising (Red Rising, 1) by Pierce Brown EPUB" -> { title: 'Red Rising', author: 'Pierce Brown' }
function parseRelease(name) {
  let t = decodeEntities(name).replace(/[._]+/g, ' ');
  t = t.replace(/\[[^\]]*\]|\{[^}]*\}/g, ' ');
  t = t.replace(/\((?:[^()]*\b(?:epub|pdf|mobi|azw3?|kfx|m4b|mp3|retail|ebook)\b[^()]*)\)/gi, ' ');
  t = t.replace(/\b(epub|pdf|mobi|azw3?|kfx|cbz|cbr|m4b|mp3|retail|ebook|e-book|unabridged|audiobook)\b.*$/i, '');
  t = t.replace(/-[A-Za-z0-9]+$/, '').replace(/\s+/g, ' ').trim();
  let title = t, author = '';
  const by = /^(.*?)\s+by\s+(.+)$/i.exec(t);
  if (by) { title = by[1]; author = by[2]; }
  else {
    const dash = /^(.+?)\s+-\s+(.+)$/.exec(t); // "Author - Title" or "Title - Author"
    if (dash) { title = dash[2]; author = dash[1]; }
  }
  title = title.replace(/\([^)]*\)/g, '');
  if (author) title = title.replace(/[:;].*$/, ''); // subtitles; without an author keep it all for the search
  title = title.replace(/[:;]/g, ' ').replace(/\s+/g, ' ').trim();
  author = author.replace(/\([^)]*\)/g, '').trim();
  return { title, author };
}

const covers = new Map(); // "title|author" -> { url, at }
const COVER_TTL = 24 * 3600 * 1000;

async function coverFor(title, author, type = 'ebook') {
  if (!title) return '';
  const k = (type + '|' + title + '|' + author).toLowerCase();
  const hit = covers.get(k);
  if (hit && Date.now() - hit.at < (hit.url ? COVER_TTL : 10 * 60 * 1000)) return hit.url;
  let url = '';
  try {
    const media = type === 'audiobook' ? 'audiobook' : 'ebook';
    const term = (title + ' ' + (author || '')).trim();
    const r = await fetch('https://itunes.apple.com/search?limit=5&media=' + media + '&entity=' + media + '&term=' + encodeURIComponent(term), { signal: AbortSignal.timeout(4000) });
    if (r.ok) {
      const j = await r.json();
      // Closest title wins: every word we want, and as few extra words as possible
      // ("Red Rising" beats "Pierce Brown's Red Rising: Sons of Ares").
      const want = words(title);
      let best = null, bestScore = -1;
      for (const x of j.results ?? []) {
        const have = words(x.trackName || x.collectionName);
        const hits = want.filter((w) => have.includes(w)).length;
        if (!want.length || hits < Math.ceil(want.length * 0.6)) continue;
        const score = hits / want.length - 0.04 * (have.length - hits);
        if (score > bestScore) { best = x; bestScore = score; }
      }
      if (!best && !author) best = (j.results ?? [])[0];
      const art = best?.artworkUrl100 || best?.artworkUrl60;
      if (art) url = art.replace(/\/\d+x\d+bb\./, '/400x600bb.');
    }
  } catch (_) {}
  if (!url) try {
    const q = author ? 'intitle:' + title + ' inauthor:' + lastName(author) : title;
    const r = await fetch('https://www.googleapis.com/books/v1/volumes?maxResults=5&printType=books&q=' + encodeURIComponent(q), { signal: AbortSignal.timeout(4000) });
    if (r.ok) {
      const j = await r.json();
      for (const it of j.items ?? []) {
        const img = it.volumeInfo?.imageLinks;
        const u = img?.thumbnail || img?.smallThumbnail;
        if (u) { url = u.replace(/^http:/, 'https:').replace('&edge=curl', ''); break; }
      }
    }
  } catch (_) {}
  if (!url) {
    try {
      const u = new URL('https://openlibrary.org/search.json');
      u.searchParams.set('title', title);
      if (author) u.searchParams.set('author', author);
      u.searchParams.set('limit', '3');
      u.searchParams.set('fields', 'cover_i');
      const r = await fetch(u, { signal: AbortSignal.timeout(4000), headers: { 'User-Agent': 'BadWolfAddon/1.1' } });
      if (r.ok) {
        const j = await r.json();
        const id = (j.docs ?? []).find((d) => d.cover_i)?.cover_i;
        if (id) url = 'https://covers.openlibrary.org/b/id/' + id + '-M.jpg';
      }
    } catch (_) {}
  }
  covers.set(k, { url, at: Date.now() });
  while (covers.size > 5000) covers.delete(covers.keys().next().value);
  return url;
}

// Look covers up a few at a time, and never hold a search back for more than a few seconds.
async function withCovers(items, budgetMs = 3000) {
  const deadline = Date.now() + budgetMs;
  let next = 0;
  const worker = async () => {
    while (next < items.length && Date.now() < deadline) {
      const it = items[next++];
      it.cover = await coverFor(it._t, it._a, it.type);
    }
  };
  await Promise.race([Promise.all(Array.from({ length: 6 }, worker)), new Promise((r) => setTimeout(r, budgetMs))]);
  for (const it of items) { delete it._t; delete it._a; }
  return items;
}

// ---------- building responses ----------

async function toSource(rel, type, base) {
  const k = remember(rel, type);
  const f = format(rel.title ?? '');
  const got = await resolve(rel);
  if (!got) return null;
  const out = {
    name: 'Prowlarr' + (rel.indexer ? ' · ' + rel.indexer : ''),
    kind: got.kind,
    detail: detail(rel, f),
    infoHash: got.hash || '',
    seeders: rel.seeders ?? null,
    size: rel.size ?? null,
    format: f,
    score: Math.round(speedScore(rel, f, type)),
  };
  if (got.kind === 'magnet') out.url = got.url;
  else {
    torrents.set(k, { bytes: got.bytes, at: Date.now() });
    while (torrents.size > 200) torrents.delete(torrents.keys().next().value);
    out.url = base + 'torrent/' + k + '.torrent';
  }
  return out;
}

async function sourcesFor(type, id, title, author, base) {
  if (id.startsWith('r_')) {
    const x = recall(id.slice(2));
    if (!x) return [];
    const s = await toSource(x.rel, x.type, base);
    return s ? [s] : [];
  }
  if (!title) return [];
  const short = shortTitle(title);
  const ln = lastName(author);
  let found = await prowlarrSearch((short + ' ' + ln).trim(), type);
  if (!found.length && ln) found = await prowlarrSearch(short, type);
  const ok = rank(found.filter((r) => sameBook(title, author, r.title)), type).slice(0, MAX_SOURCES);
  const out = await Promise.all(ok.map((x) => toSource(x.rel, type, base)));
  return out.filter(Boolean);
}

async function searchItems(type, q) {
  if (!q.trim()) return [];
  const found = rank(await prowlarrSearch(q.trim(), type), type).slice(0, 60);
  const items = found.map(({ rel, f }) => {
    const p = parseRelease(rel.title);
    return {
      id: 'r_' + remember(rel, type),
      type,
      title: decodeEntities(rel.title),
      author: [f, size(rel.size), rel.seeders != null ? rel.seeders + ' seeders' : ''].filter(Boolean).join(' · '),
      cover: '',
      _t: p.title,
      _a: p.author,
    };
  });
  return withCovers(items);
}

const manifest = {
  id: 'local.badwolf.prowlarr',
  name: 'Prowlarr',
  version: '1.2.0',
  description: 'Searches your Prowlarr indexers. Results go to TorBox, then to this phone.',
  catalogs: [],
  search: true,
  sources: true,
};

// ---------- HTTP ----------

function send(res, code, body, type = 'application/json') {
  const data = typeof body === 'string' || Buffer.isBuffer(body) ? body : JSON.stringify(body);
  res.writeHead(code, { 'Content-Type': type, 'Cache-Control': 'no-store' });
  res.end(data);
}

function tokenOk(given) {
  const a = Buffer.from(given);
  const b = Buffer.from(ADDON_TOKEN);
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

const server = http.createServer(async (req, res) => {
  const u = new URL(req.url, 'http://x');
  const parts = u.pathname.split('/').filter(Boolean).map(decodeURIComponent);
  if (req.method !== 'GET') return send(res, 405, { error: 'GET only' });
  if (parts.length === 1 && parts[0] === 'health') return send(res, 200, { ok: true });
  if (!parts.length || !tokenOk(parts[0])) return send(res, 404, { error: 'not found' });

  // Links the app builds are relative to the manifest, so keep the same host the phone used.
  const base = 'http://' + (req.headers.host ?? 'localhost:' + PORT) + '/' + parts[0] + '/';
  const [, a, b, c] = parts;
  try {
    if (a === 'manifest.json') return send(res, 200, manifest);

    if (a === 'search' && b?.endsWith('.json')) {
      const type = b.slice(0, -5) === 'audiobook' ? 'audiobook' : 'ebook';
      return send(res, 200, { items: await searchItems(type, u.searchParams.get('q') ?? '') });
    }

    if (a === 'sources' && b && c?.endsWith('.json')) {
      const type = b === 'audiobook' ? 'audiobook' : 'ebook';
      const id = c.slice(0, -5);
      const sources = await sourcesFor(type, id, u.searchParams.get('title') ?? '', u.searchParams.get('author') ?? '', base);
      return send(res, 200, { sources });
    }

    if (a === 'torrent' && b?.endsWith('.torrent')) {
      const t = torrents.get(b.slice(0, -8));
      if (!t || Date.now() - t.at > TTL) return send(res, 404, { error: 'expired, open the book again' });
      return send(res, 200, t.bytes, 'application/x-bittorrent');
    }

    return send(res, 404, { error: 'not found' });
  } catch (e) {
    console.error(new Date().toISOString(), u.pathname, e.message);
    // The app treats a failed addon as "nothing found", so say why in the log and keep the shape.
    if (a === 'search') return send(res, 200, { items: [] });
    if (a === 'sources') return send(res, 200, { sources: [] });
    return send(res, 500, { error: e.message });
  }
});

server.listen(PORT, () => {
  console.log('Bad Wolf Prowlarr addon on port ' + PORT);
  console.log('Install link: http://<this-computer>:' + PORT + '/<ADDON_TOKEN>/manifest.json');
});
