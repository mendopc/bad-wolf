// Bad Wolf addon that searches your own Prowlarr and any Torznab feeds (Jackett, bitmagnet,
// Zilean, a Prowlarr indexer's own feed...) and hands the results to the app as
// magnet / torrent sources. The app sends them to TorBox and downloads the finished
// EPUB/PDF to the phone, so nothing is stored on this server.
//
// Follows ADDONS.md: manifest.json, search/{type}.json?q=, sources/{type}/{id}.json.
// Every route sits under a secret token, because the app can't send headers to addons:
//   http://<this-pc>:7171/<ADDON_TOKEN>/manifest.json
//
// No dependencies. Needs Node 20 or newer.

import fs from 'node:fs';
import http from 'node:http';
import crypto from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const env = (k, d) => (process.env[k] ?? d ?? '').toString().trim();

// ---------- keeping itself running ----------
//
// What the black window runs only starts the real addon and starts it again when it stops: after a crash, and when this
// file was changed (an update). So an update never needs the window to be closed and opened.
const ME = fileURLToPath(import.meta.url), UPDATED = 75;
if (!process.env.BW_WORKER && !process.env.BW_ALONE) {
  let quick = 0, child = null;
  const run = () => {
    const at = Date.now();
    child = spawn(process.execPath, [ME], { stdio: 'inherit', env: { ...process.env, BW_WORKER: '1' } }); // in this same window, so closing it ends both
    child.on('error', (e) => { console.error(new Date().toISOString(), 'could not start:', e.message); setTimeout(run, 10000); });
    child.on('exit', (code) => {
      if (code === UPDATED) { console.log(new Date().toISOString(), 'updated, starting again'); quick = 0; return setTimeout(run, 500); }
      quick = Date.now() - at < 20000 ? quick + 1 : 0;
      console.error(new Date().toISOString(), 'stopped with code', code, '- starting again');
      setTimeout(run, Math.min(60000, 2000 * 2 ** quick));
    });
  };
  for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP', 'SIGBREAK']) try { process.on(sig, () => { child?.kill(); process.exit(0); }); } catch (_) {}
  run();
  await new Promise(() => {}); // the rest of this file is for the one that does the work
}
if (process.env.BW_WORKER) {
  // The window is gone: so is this.
  const parent = process.ppid;
  setInterval(() => { try { process.kill(parent, 0); } catch (e) { if (e.code === 'ESRCH') process.exit(0); } }, 3000).unref();
  const stamp = () => { try { const x = fs.statSync(ME); return x.mtimeMs + '|' + x.size; } catch (_) { return ''; } };
  let was = stamp(), seen = was, bad = '';
  setInterval(() => {
    const now = stamp();
    if (!now || now === was || now === bad) return;
    if (now !== seen) { seen = now; return; } // still being written, maybe
    const ok = spawnSync(process.execPath, ['--check', ME], { windowsHide: true }).status === 0;
    if (!ok) { bad = now; console.error(new Date().toISOString(), 'the new version has a mistake in it, going on with this one'); return; }
    saveLineNow?.();
    process.exit(UPDATED);
  }, Number(process.env.UPDATE_MS ?? 5000)).unref();
}

const PORT = Number(env('PORT', '7171'));
const PROWLARR_URL = env('PROWLARR_URL', 'http://prowlarr:9696').replace(/\/+$/, '');
const PROWLARR_API_KEY = env('PROWLARR_API_KEY');
const ADDON_TOKEN = env('ADDON_TOKEN');
// Torznab feeds, separated by spaces, commas or semicolons. Each is the feed link with its key, e.g.
//   http://localhost:9117/api/v2.0/indexers/all/results/torznab/?apikey=KEY   (Jackett, every indexer)
//   http://localhost:3333/torznab/                                            (bitmagnet)
// "/api" is added when the link doesn't end with it, like Sonarr and Radarr do.
const TORZNAB_URLS = env('TORZNAB_URLS');
const INDEXER_IDS = env('INDEXER_IDS'); // optional, e.g. "3,7". Empty = every enabled indexer.
// 0 by default: a torrent with no seeders can still be instant if TorBox already has it cached.
// The app hides slow ones itself once it knows what TorBox has.
const MIN_SEEDERS = Number(env('MIN_SEEDERS', '0'));
const MAX_SOURCES = Number(env('MAX_SOURCES', '15'));
// The app gives up on an addon after 30 seconds, so every search has to be done well before that.
// Each indexer is asked on its own; whichever ones answer within this time are used, slow ones are skipped.
const SEARCH_TIMEOUT_MS = Number(env('SEARCH_TIMEOUT_MS', '20000'));
// When the app reads results as they come (stream=1), slow indexers (AudioBookBay, EbookBay...) aren't cut off at
// SEARCH_TIMEOUT_MS: everything else moves on, and they get this long to answer. Their copies are added late.
const LATE_TIMEOUT_MS = Number(env('LATE_TIMEOUT_MS', '75000'));
// Nothing runs longer than this after the app asked (the app itself stops listening a little later).
const STREAM_MAX_MS = Number(env('STREAM_MAX_MS', '100000'));
// Indexers that took longer than this lately. Searches don't wait for them: the next step starts as soon as every other
// indexer has answered, and theirs are added when they come. Remembered in a small file, so a restart doesn't forget.
const SLOW_MS = Number(env('SLOW_MS', '7000'));
const SLOW_FILE = new URL('./slow-indexers.json', import.meta.url);
const knownSlow = new Set((() => { try { return JSON.parse(fs.readFileSync(SLOW_FILE, 'utf8')); } catch (_) { return []; } })());
function setSlow(name, slow) {
  if (knownSlow.has(name) === slow) return;
  slow ? knownSlow.add(name) : knownSlow.delete(name);
  fs.promises.writeFile(SLOW_FILE, JSON.stringify([...knownSlow])).catch(() => {});
}

// Newznab categories: 7000 Books (7020 EBook), 3030 Audio/Audiobook.
// 3000 Audio (3010 MP3, 3040 Lossless) for music.
const CATEGORIES = { ebook: [7000, 7020], audiobook: [3030], music: [3000, 3010, 3040] };

const FEEDS = TORZNAB_URLS.split(/[\s,;]+/).filter(Boolean).map(parseFeed);

if (!PROWLARR_API_KEY && !FEEDS.length) fail('Nothing to search. Set PROWLARR_API_KEY (Prowlarr, Settings, General) or TORZNAB_URLS (a Jackett or other Torznab feed link).');
if (ADDON_TOKEN.length < 16) fail('ADDON_TOKEN must be at least 16 characters. Make one with: node -e "console.log(require(\'crypto\').randomBytes(18).toString(\'base64url\'))"');

function fail(msg) {
  console.error(msg);
  process.exit(1);
}

// ---------- Prowlarr ----------

const left = (deadline) => AbortSignal.timeout(Math.max(1000, deadline - Date.now()));

// Prowlarr's own search waits for its slowest indexer, so ask each enabled indexer on its own.
let prowlarrIndexerCache = { at: 0, list: [] };
async function prowlarrIndexers() {
  if (INDEXER_IDS) return INDEXER_IDS.split(',').map((x) => x.trim()).filter(Boolean).map((id) => ({ id, name: 'Prowlarr #' + id }));
  if (prowlarrIndexerCache.list.length && Date.now() - prowlarrIndexerCache.at < 10 * 60e3) return prowlarrIndexerCache.list;
  try {
    const r = await fetch(PROWLARR_URL + '/api/v1/indexer', { headers: { 'X-Api-Key': PROWLARR_API_KEY }, signal: AbortSignal.timeout(5000) });
    if (r.status === 401) throw new Error('Prowlarr rejected the API key');
    const all = await r.json();
    // Torrent indexers, and Usenet ones (NZBgeek etc.): TorBox downloads both.
    const list = (Array.isArray(all) ? all : [])
      .filter((i) => i.enable && ['torrent', 'usenet'].includes(i.protocol ?? 'torrent'))
      .map((i) => ({ id: String(i.id), name: i.name || 'Prowlarr #' + i.id, usenet: i.protocol === 'usenet' }));
    prowlarrIndexerCache = { at: Date.now(), list };
    return list;
  } catch (e) {
    // Couldn't list them: one search across all of Prowlarr, as before.
    return [{ id: '', name: 'Prowlarr' }];
  }
}

// pages > 1: keep reading while each page comes back full. Usenet indexers like NZBgeek list newest first, so
// the book you want (Dune) can sit behind 100 newer spin-offs; they answer fast, so a few pages are cheap.
async function prowlarrSearch(query, type, indexerId, deadline, withCategories = true, pages = 1) {
  if (pages > 1) {
    const all = [];
    for (let p = 0; p < pages; p++) {
      const got = await prowlarrSearch(query, type, indexerId, deadline, withCategories, -p);
      all.push(...got);
      if (got.raw < 100 || Date.now() > deadline - 2000) break;
    }
    return all;
  }
  const u = new URL(PROWLARR_URL + '/api/v1/search');
  if (pages < 0) u.searchParams.set('offset', String(-pages * 100));
  u.searchParams.set('query', query);
  u.searchParams.set('type', 'search');
  u.searchParams.set('limit', '100');
  if (withCategories) for (const c of CATEGORIES[type] ?? CATEGORIES.ebook) u.searchParams.append('categories', String(c));
  if (indexerId) u.searchParams.append('indexerIds', indexerId);
  const r = await fetch(u, { headers: { 'X-Api-Key': PROWLARR_API_KEY }, signal: left(deadline) });
  if (r.status === 401) throw new Error('Prowlarr rejected the API key');
  // 400 usually means this indexer can't search the book categories: ask again without them (sameBook() still filters).
  if (r.status === 400 && withCategories) return prowlarrSearch(query, type, indexerId, deadline, false, pages);
  if (!r.ok) throw new Error('HTTP ' + r.status + ' ' + (await r.text().catch(() => '')).slice(0, 120).replace(/\s+/g, ' '));
  const list = await r.json();
  const out = (Array.isArray(list) ? list : [])
    .filter((x) => ['torrent', 'usenet'].includes(x.protocol ?? 'torrent'))
    .filter((x) => x.magnetUrl || x.infoHash || x.downloadUrl)
    .map((x) => ({ ...x, source: 'Prowlarr', viaProwlarr: true, usenet: x.protocol === 'usenet', loose: !withCategories }));
  out.raw = Array.isArray(list) ? list.length : 0; // how full the page was, before filtering
  return out;
}

// ---------- Torznab (Jackett, bitmagnet, Zilean, DMM, a Prowlarr indexer feed...) ----------

function parseFeed(raw) {
  let u;
  try { u = new URL(raw); } catch (_) { fail('TORZNAB_URLS: not a link: ' + raw.replace(/apikey=[^&]*/i, 'apikey=…')); }
  if (!/\/api\/?$/.test(u.pathname)) u.pathname = u.pathname.replace(/\/+$/, '') + '/api';
  return { url: u, name: feedName(u) };
}

// A short name for log lines and source buttons. Never includes the key.
function feedName(u) {
  const jackett = /\/indexers\/([^/]+)\/results\/torznab/i.exec(u.pathname);
  if (jackett) return jackett[1] === 'all' ? 'Jackett' : 'Jackett · ' + jackett[1];
  if (u.port === '9696') return 'Prowlarr feed';
  if (/bitmagnet/i.test(u.hostname) || u.port === '3333') return 'bitmagnet';
  if (/zilean/i.test(u.hostname) || u.port === '8181') return 'Zilean';
  return u.host;
}

function xmlText(s) {
  return decodeEntities((s ?? '').replace(/^\s*<!\[CDATA\[([\s\S]*?)\]\]>\s*$/, '$1').trim());
}

function xmlAttrs(s) {
  const out = {};
  for (const m of (s ?? '').matchAll(/([\w:-]+)\s*=\s*("([^"]*)"|'([^']*)')/g)) out[m[1].toLowerCase()] = decodeEntities(m[3] ?? m[4] ?? '');
  return out;
}

function xmlTag(block, tag) {
  const m = new RegExp('<' + tag + '\\b[^>]*>([\\s\\S]*?)</' + tag + '>', 'i').exec(block);
  return m ? xmlText(m[1]) : '';
}

// One <item> of a Torznab feed, in the same shape Prowlarr's API uses, so the rest of the file doesn't care.
function torznabItem(block, feed) {
  const attr = {};
  for (const m of block.matchAll(/<(?:torznab|newznab):attr\b([^>]*?)\/?>/gi)) {
    const a = xmlAttrs(m[1]);
    if (a.name) attr[a.name.toLowerCase()] = a.value ?? '';
  }
  const enc = xmlAttrs(/<enclosure\b([^>]*?)\/?>/i.exec(block)?.[1]);
  if (/nzb/i.test(enc.type ?? '')) return null; // Usenet, not a torrent
  const link = xmlTag(block, 'link');
  const guid = xmlTag(block, 'guid');
  const candidates = [attr.magneturl, enc.url, link, guid];
  const magnetUrl = candidates.find((x) => x?.startsWith('magnet:')) ?? '';
  const downloadUrl = candidates.slice(1).find((x) => /^https?:/i.test(x ?? '')) ?? '';
  const num = (x) => (x === undefined || x === '' || isNaN(Number(x)) ? null : Number(x));
  let infoHash = (attr.infohash ?? '').toLowerCase();
  if (!/^[a-f0-9]{40}$/.test(infoHash)) infoHash = hashFromMagnet(magnetUrl);
  const indexer = xmlTag(block, 'jackettindexer') || xmlTag(block, 'prowlarrindexer') || xmlTag(block, 'indexer');
  return {
    title: xmlTag(block, 'title'),
    guid: guid || infoHash || downloadUrl,
    magnetUrl,
    downloadUrl,
    infoHash,
    seeders: num(attr.seeders),
    size: num(attr.size) ?? num(xmlTag(block, 'size')) ?? num(enc.length),
    indexer: indexer && indexer !== feed.name ? indexer : '',
    source: feed.name,
    language: attr.language || xmlTag(block, 'language'),
  };
}

const TORZNAB_ERRORS = { 100: 'wrong API key', 101: 'account suspended', 102: 'no permission', 900: 'server error' };

// Jackett's "all indexers" feed waits for its slowest indexer too: turn it into one feed per indexer.
const feedCache = new Map();
async function feedsOf(feed) {
  if (!/\/indexers\/all\/results\/torznab/i.test(feed.url.pathname)) return [feed];
  const hit = feedCache.get(feed.url.href);
  if (hit && Date.now() - hit.at < 10 * 60e3) return hit.feeds;
  try {
    const u = new URL(feed.url);
    u.searchParams.set('t', 'indexers');
    u.searchParams.set('configured', 'true');
    const xml = await (await fetch(u, { signal: AbortSignal.timeout(5000) })).text();
    const ids = [...xml.matchAll(/<indexer\b([^>]*)>/gi)].map((m) => xmlAttrs(m[1])).filter((a) => a.id && a.configured !== 'false').map((a) => a.id);
    if (!ids.length) return [feed];
    const feeds = ids.map((id) => {
      const v = new URL(feed.url);
      v.pathname = v.pathname.replace(/\/indexers\/all\//i, '/indexers/' + encodeURIComponent(id) + '/');
      return { url: v, name: feed.name, part: id };
    });
    feedCache.set(feed.url.href, { at: Date.now(), feeds });
    return feeds;
  } catch (_) {
    return [feed];
  }
}

// These file books under "Other", so asking them for book categories finds nothing. They're asked for everything, and
// what comes back has to say (or its size has to show) that it's an ebook or an audiobook: see rightKind().
const ANY_CATEGORY = new RegExp(env('ANY_CATEGORY', 'torrentscsv|torrents-csv|limetorrents'), 'i');

async function torznabSearch(feed, query, type, deadline, withCategories = true) {
  if (ANY_CATEGORY.test(feed.part || feed.name)) withCategories = false;
  const u = new URL(feed.url);
  u.searchParams.set('t', 'search');
  u.searchParams.set('q', query);
  u.searchParams.set('limit', '100');
  u.searchParams.set('extended', '1');
  if (withCategories) u.searchParams.set('cat', (CATEGORIES[type] ?? CATEGORIES.ebook).join(','));
  const r = await fetch(u, { headers: { 'User-Agent': 'BadWolfAddon/1.4', Accept: 'application/rss+xml, application/xml, text/xml' }, signal: left(deadline) });
  if (r.status === 401 || r.status === 403) throw new Error(feed.name + ' rejected the API key');
  if (!r.ok) throw new Error(feed.name + ' HTTP ' + r.status);
  const xml = await r.text();
  const err = /<error\b([^>]*)\/?>/i.exec(xml);
  if (err) {
    const a = xmlAttrs(err[1]);
    const code = Number(a.code);
    // Some feeds don't know the book categories (error 201/203): ask again without them, sameBook() still filters.
    if (withCategories && !TORZNAB_ERRORS[code]) return torznabSearch(feed, query, type, deadline, false);
    throw new Error(feed.name + ': ' + (TORZNAB_ERRORS[code] ?? a.description ?? 'error ' + a.code));
  }
  if (!/<rss\b|<channel\b/i.test(xml)) throw new Error(feed.name + " didn't answer with a Torznab feed");
  return [...xml.matchAll(/<item\b[^>]*>([\s\S]*?)<\/item>/gi)]
    .map((m) => torznabItem(m[1], feed))
    .filter((x) => x && x.title && (x.magnetUrl || x.infoHash || x.downloadUrl))
    .map((x) => (withCategories ? x : { ...x, loose: true }));
}

// ---------- every backend at once ----------

const backends = () => [...(PROWLARR_API_KEY ? ['Prowlarr'] : []), ...FEEDS.map((f) => f.name)];

// Asks every indexer (each Prowlarr indexer, each Jackett indexer, every other Torznab feed) at once.
// Whatever has answered by the deadline is used; slow or broken ones are skipped and named in the log.
// Only when every one of them fails does the error reach the app (as "nothing found").
// onBatch (optional) gets each indexer's new releases the moment that indexer answers, so they can be sent on right away.
// anyCategory: ask without the book categories too, for indexers that file books under "Other" (LimeTorrents does).
// opts.late (an array, streaming only): return at the deadline, but let slow indexers finish; what's still running is
// pushed there so the caller can wait for it. opts.lateBy: when those have to be done. opts.skip(name): leave one out.
// opts.got(name, releases): everything an indexer sent, also what another one sent first.
// opts.note(name, state): told as each indexer is 'waiting', 'answered', 'failed' or 'slow' (never answered).
async function searchAll(query, type, deadline = Date.now() + SEARCH_TIMEOUT_MS, onBatch = null, anyCategory = false, opts = {}) {
  const hard = opts.late ? Math.max(deadline, Math.min(Date.now() + LATE_TIMEOUT_MS, opts.lateBy ?? Infinity)) : deadline;
  const note = opts.note ?? (() => {});
  // Work out every indexer to ask first, then start them all together, so each error is caught.
  const [prowlarrList, feedLists] = await Promise.all([
    PROWLARR_API_KEY ? prowlarrIndexers() : Promise.resolve([]),
    Promise.all(FEEDS.map(feedsOf)),
  ]);
  let jobs = []; // { name, run }
  for (const ix of prowlarrList) {
    jobs.push({ name: ix.id ? 'Prowlarr ' + ix.name : 'Prowlarr', run: (dl = hard) => prowlarrSearch(query, type, ix.id, dl, !anyCategory, ix.usenet ? 3 : 1) });
  }
  FEEDS.forEach((f, i) => {
    for (const part of feedLists[i]) jobs.push({ name: part.part ? f.name + ' ' + part.part : f.name, run: (dl = hard) => torznabSearch(part, query, type, dl, !anyCategory) });
  });
  if (opts.skip) jobs = jobs.filter((j) => !opts.skip(j.name));
  if (!jobs.length) return [];
  for (const j of jobs) note(j.name, 'waiting');
  const sent = new Set();
  // An indexer that errors (not one that is merely slow) gets one more try: they flake, and a copy that shows up
  // on one search but not the next is the most confusing thing to look at.
  const tryOnce = (j) => j.run().catch(async (e) => {
    if (/abort|timeout/i.test(e?.message ?? String(e))) throw e;
    await new Promise((r) => setTimeout(r, 1500));
    return j.run(Date.now() + 12000);
  });
  const began = Date.now();
  const settled = new Array(jobs.length).fill(null); // filled in as each one finishes
  let quickDone;
  const quick = new Promise((ok) => { quickDone = ok; });
  // Everyone still working is known to be slow: no point in the next step waiting for them.
  const settle = (i, v) => {
    settled[i] = v;
    if (jobs.every((j, k) => settled[k] || knownSlow.has(j.name + '|' + type))) quickDone();
  };
  const run = Promise.all(jobs.map((j, i) => tryOnce(j).then((rels) => {
    if (onBatch) {
      const fresh = [];
      for (const rel of rels ?? []) {
        if ((rel.seeders ?? MIN_SEEDERS) < MIN_SEEDERS) continue;
        const k = rel.infoHash?.toLowerCase() || (rel.title ?? '').toLowerCase() + '|' + (rel.size ?? '');
        if (sent.has(k)) continue; // already sent from another indexer
        sent.add(k);
        fresh.push(rel);
      }
      try {
        if (fresh.length) onBatch(fresh);
      } catch (e) {
        console.error(new Date().toISOString(), 'batch', e.message);
      }
    }
    opts.got?.(j.name, rels ?? []);
    note(j.name, 'answered');
    const took = Date.now() - began;
    if (took > SEARCH_TIMEOUT_MS) {
      console.error(new Date().toISOString(), 'late', JSON.stringify(query), j.name, 'answered after', Math.round(took / 1000) + 's with', rels?.length ?? 0);
    }
    setSlow(j.name + '|' + type, took > SLOW_MS); // AudioBookBay answers an ebook search at once and an audiobook search slowly
    settle(i, { status: 'fulfilled', value: rels });
  }).catch((reason) => {
    note(j.name, /abort|timeout/i.test(reason?.message ?? String(reason)) ? 'slow' : 'failed');
    settle(i, { status: 'rejected', reason });
  })));
  if (opts.late) {
    let timer;
    await Promise.race([run, quick, new Promise((ok) => { timer = setTimeout(ok, Math.max(0, deadline - Date.now())); })]);
    clearTimeout(timer);
    if (settled.includes(null)) opts.late.push(run);
  } else await run;
  const done = settled.map((d) => d ?? { status: 'rejected', reason: new Error('timeout') });
  const failed = [], slow = [];
  done.forEach((d, i) => {
    if (d.status !== 'rejected') return;
    const why = d.reason?.message ?? String(d.reason);
    if (/abort|timeout/i.test(why)) { slow.push(jobs[i].name); setSlow(jobs[i].name + '|' + type, true); }
    else failed.push(why.startsWith(jobs[i].name) ? why : jobs[i].name + ': ' + why);
  });
  const answered = done.length - failed.length - slow.length;
  if (slow.length || failed.length) {
    console.error(new Date().toISOString(), 'search', JSON.stringify(query), answered + '/' + done.length + ' answered' +
      (slow.length ? (opts.late ? '; still waiting for: ' : '; too slow: ') + slow.join(', ') : '') + (failed.length ? '; failed: ' + failed.join('; ') : ''));
  }
  if (!answered) throw done.find((d) => d.status === 'rejected').reason;
  // The same release from two backends (Jackett and Prowlarr often share indexers): keep the one with more seeders.
  const best = new Map();
  for (const rel of done.flatMap((d) => (d.status === 'fulfilled' ? d.value : []))) {
    if ((rel.seeders ?? MIN_SEEDERS) < MIN_SEEDERS) continue;
    const k = rel.infoHash?.toLowerCase() || (rel.title ?? '').toLowerCase() + '|' + (rel.size ?? '');
    const had = best.get(k);
    if (!had || (rel.seeders ?? -1) > (had.seeders ?? -1)) best.set(k, rel);
  }
  return [...best.values()];
}

// A download link (Prowlarr's or a Torznab feed's) sometimes redirects to a magnet and sometimes serves
// a .torrent file. Turn every release into something the phone can use without ever seeing a key.
async function resolve(rel) {
  // Usenet: nothing to fetch yet. The NZB is downloaded from the indexer only when the reader taps it (see /nzb/),
  // so browsing doesn't use up the indexer's daily download limit.
  if (rel.usenet) return rel.downloadUrl ? { kind: 'nzb' } : null;
  if (rel.magnetUrl?.startsWith('magnet:')) return { kind: 'magnet', url: rel.magnetUrl, hash: (rel.infoHash || hashFromMagnet(rel.magnetUrl)).toLowerCase() };
  if (rel.infoHash) return { kind: 'magnet', url: magnetFromHash(rel.infoHash, rel.title), hash: rel.infoHash.toLowerCase() };
  let link = rel.magnetUrl || rel.downloadUrl;
  try {
    for (let hop = 0; hop < 4 && /^https?:/i.test(link ?? ''); hop++) {
      // The Prowlarr key only ever goes to Prowlarr. Torznab feeds put their key in the link itself.
      const toProwlarr = rel.viaProwlarr && new URL(link).origin === new URL(PROWLARR_URL).origin;
      const r = await fetch(link, { redirect: 'manual', headers: toProwlarr ? { 'X-Api-Key': PROWLARR_API_KEY } : {}, signal: AbortSignal.timeout(5000) });
      const loc = r.headers.get('location') ?? '';
      if (loc.startsWith('magnet:')) return { kind: 'magnet', url: loc, hash: hashFromMagnet(loc) };
      if (r.status >= 300 && r.status < 400 && loc) { link = new URL(loc, link).href; continue; }
      if (r.ok) {
        const bytes = Buffer.from(await r.arrayBuffer());
        if (bytes.length > 0 && bytes[0] === 0x64 /* 'd', a bencoded .torrent */) {
          return { kind: 'torrent', bytes, hash: hashFromTorrent(bytes), files: filesInTorrent(bytes) };
        }
      }
      break;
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

// The names of the files a .torrent holds (they say EPUB or PDF when the release name doesn't).
function filesInTorrent(buf) {
  let i = 0, steps = 0;
  const read = () => {
    if (++steps > 200000 || !(i < buf.length)) throw new Error('bad torrent');
    const c = buf[i];
    if (c === 0x69) { const e = buf.indexOf(0x65, i); const n = Number(buf.subarray(i + 1, e).toString()); i = e + 1; return n; }
    if (c === 0x6c) { i++; const l = []; while (buf[i] !== 0x65) l.push(read()); i++; return l; }
    if (c === 0x64) { i++; const d = new Map(); while (buf[i] !== 0x65) { const k = read().toString(); d.set(k, read()); } i++; return d; }
    const colon = buf.indexOf(0x3a, i), len = Number(buf.subarray(i, colon).toString());
    if (colon < 0 || !Number.isInteger(len) || len < 0) throw new Error('bad torrent');
    i = colon + 1 + len;
    return buf.subarray(colon + 1, i);
  };
  try {
    const info = read().get('info');
    const files = info.get('files');
    if (!files) return [info.get('name').toString()];
    return files.slice(0, 500).map((f) => (f.get('path.utf-8') ?? f.get('path')).map((x) => x.toString()).join('/'));
  } catch (_) {
    return [];
  }
}

// The file names an NZB lists. Many are packed or scrambled; then nothing useful is in here.
function filesInNzb(bytes) {
  const out = new Set();
  for (const m of bytes.toString('utf8').matchAll(/<file\b[^>]*\bsubject="([^"]*)"/gi)) {
    const subject = decodeEntities(m[1]);
    const name = /"([^"]+)"/.exec(subject)?.[1] ?? /([^\s\[\]()]+\.[a-z0-9]{2,5})\b/i.exec(subject)?.[1];
    if (name) out.add(name);
    if (out.size >= 300) break;
  }
  return [...out];
}

const KINDS = { epub: 'EPUB', pdf: 'PDF', azw: 'Kindle', azw3: 'Kindle', mobi: 'Kindle', kfx: 'Kindle', prc: 'Kindle', cbz: 'Comic', cbr: 'Comic',
  m4b: 'M4B', mp3: 'MP3', m4a: 'M4A', aac: 'AAC', flac: 'FLAC', ogg: 'OGG', opus: 'OPUS' };

// Every format among these files, best first.
function formatsIn(files) {
  const order = ['EPUB', 'PDF', 'Kindle', 'M4B', 'MP3', 'M4A', 'AAC', 'FLAC', 'OGG', 'OPUS', 'Comic'];
  const got = new Set(files.map((f) => KINDS[/\.([a-z0-9]+)$/i.exec(f.trim())?.[1]?.toLowerCase()]).filter(Boolean));
  return order.filter((f) => got.has(f));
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
    .replace(/['’]/g, '')
    .replace(/([a-z])[_.]s\b/g, '$1s') // "Carl_s" and "Carl.s" are how release names spell "Carl's"
    .replace(/[^a-z0-9]+/g, ' ')
    .split(' ')
    .filter((w) => w && !STOP.has(w));
}

// Strip subtitles and series notes: "Dune: Deluxe Edition (Dune #1)" -> "Dune".
// The part of a title that names the book. "Dune: Messiah" -> "Dune", but "Percy Jackson and the Olympians, Book One:
// The Lightning Thief" starts with the series, so the book is what comes after the colon.
const SERIES_PREFIX = /(\bbook|\bvol(ume)?\.?|\bpart|#)\s*(\d+|one|two|three|four|five|six|seven|eight|nine|ten)\s*$/i;
function shortTitle(t) {
  const s = t ?? '';
  const i = s.indexOf(':');
  if (i > 0 && SERIES_PREFIX.test(s.slice(0, i).trim())) {
    const rest = s.slice(i + 1).split(/[:;([]/)[0].trim();
    if (rest) return rest;
  }
  return s.split(/[:;([]/)[0].trim();
}

function lastName(author) {
  const a = (author ?? '').split(/[,&;]| and /)[0].trim();
  if (!a) return '';
  if (a.includes(',')) return a.split(',')[0].trim();
  const parts = a.split(/\s+/);
  return parts[parts.length - 1];
}

// The main author of a book credited to several people: release names rarely carry the others.
// "Max Brallier & Douglas Holgate" -> "Max Brallier". "Herbert, Frank" is one person and stays as it is.
function mainAuthor(author) {
  const a = (author ?? '').split(/\s*[&;]\s*|\s+(?:and|with)\s+/i)[0].trim();
  const parts = a.split(/\s*,\s*/);
  return parts.length > 1 && /\s/.test(parts[0]) ? parts[0] : a;
}

// Writers known under more than one name. A copy of a book may carry either name, or both.
const PEN_NAMES = [
  ['Stephen King', 'Richard Bachman'], ['J.K. Rowling', 'Robert Galbraith'], ['Nora Roberts', 'J.D. Robb'], ['Agatha Christie', 'Mary Westmacott'],
  ['Dean Koontz', 'Leigh Nichols', 'Brian Coffey', 'Owen West', 'K.R. Dwyer', 'David Axton'], ['Michael Crichton', 'John Lange', 'Jeffery Hudson'],
  ['Anne Rice', 'A.N. Roquelaure', 'Anne Rampling'], ['Ruth Rendell', 'Barbara Vine'], ['Evan Hunter', 'Ed McBain'], ['Donald E. Westlake', 'Donald Westlake', 'Richard Stark'],
  ['Iain Banks', 'Iain M. Banks'], ['Robin Hobb', 'Megan Lindholm'], ['Seanan McGuire', 'Mira Grant'], ['James S.A. Corey', 'Daniel Abraham', 'Ty Franck'],
  ['T. Kingfisher', 'Ursula Vernon'], ['Jayne Ann Krentz', 'Amanda Quick', 'Jayne Castle'], ['Sherrilyn Kenyon', 'Kinley MacGregor'], ["Louis L'Amour", 'Tex Burns'],
  ['Isaac Asimov', 'Paul French'], ['Joyce Carol Oates', 'Rosamond Smith', 'Lauren Kelly'], ['John Banville', 'Benjamin Black'], ['Patricia Highsmith', 'Claire Morgan'],
  ['Victoria Holt', 'Jean Plaidy', 'Philippa Carr'], ['Sophie Kinsella', 'Madeleine Wickham'], ['Meg Cabot', 'Patricia Cabot', 'Jenny Carroll'],
  ['Elizabeth Peters', 'Barbara Michaels'], ['Dr. Seuss', 'Theo LeSieg'], ['Lemony Snicket', 'Daniel Handler'], ['Kim Harrison', 'Dawn Cook'],
];
// The books that came out under the other name, where that's a short list. The rest are looked for only when little turns up.
const PEN_BOOKS = { 'richard bachman': ['rage', 'the long walk', 'roadwork', 'the running man', 'thinner', 'the regulators', 'blaze'] };
const nameKey = (n) => String(n ?? '').toLowerCase().normalize('NFKD').replace(/[^a-z]/g, '');

// The writer's other names, or [].
function otherNames(author) {
  const k = nameKey(mainAuthor(author));
  const l = k && PEN_NAMES.find((x) => x.some((n) => nameKey(n) === k));
  return l ? l.filter((n) => nameKey(n) !== k) : [];
}

// A release name as if it carried the name the book is looked up by: "Richard Bachman - Thinner" is "Stephen King - Thinner".
// The app compares names the same way, so it gets this one too.
const penRe = new Map();
function nameRe(n) {
  if (!penRe.has(n)) {
    const p = n.replace(/['’]/g, '').split(/[\s.]+/).filter(Boolean), last = p.pop();
    const first = p.join('[\\s._]*');
    penRe.set(n, new RegExp('(?<![a-z])(?:' + first + '[\\s._]+' + last + '|' + last + '\\s*,\\s*' + first + '\\.?)(?![a-z])', 'gi'));
  }
  return penRe.get(n);
}
function underOneName(author, name) {
  const real = mainAuthor(author);
  let out = String(name ?? '');
  for (const n of otherNames(author)) {
    out = out.replace(nameRe(n), (m, at, all) => {
      const rest = all.slice(0, at) + ' ' + all.slice(at + m.length);
      return nameRe(real).test(rest) ? ((nameRe(real).lastIndex = 0), '\u0001') : real;
    });
  }
  if (!out.includes('\u0001')) return out;
  // Both names were there: the other one goes, with what tied it to the first ("Stephen King, Richard Bachman", "King (as ...)").
  return out.replace(/\s*(?:[([]\s*)?(?:[,&;/]|\b(?:and|as|writing as|aka)\b)?\s*(?:(?:writing )?as )?\u0001\s*[)\]]?/gi, ' ').replace(/\s{2,}/g, ' ').trim();
}

function titleMatches(title, releaseName) {
  const t = words(shortTitle(title));
  if (!t.length) return false;
  const n = new Set(words(releaseName));
  const hits = t.filter((w) => n.has(w)).length;
  return hits >= Math.max(1, Math.floor(t.length * 0.75));
}

// Is this release the same book? Word order doesn't matter, because release names come in every shape:
// "Frank Herbert - Dune", "The Lesser Dead - Christopher Buehlman", "Rowling, J.K. - Harry Potter 01 - ...",
// "Harry.Potter.and.the.Sorcerers.Stone.JK.Rowling.EPUB". Every word of the book's title has to be there, and
// every other word has to be the author, a format, a year, a series tag or an edition word. Anything else
// means a different book: "Dune Messiah", "Brian Herbert", "Oliver Twist", "Dune.2021.1080p.BluRay".
// series: the book's series when it's known. Its name may be anywhere in the release ("A Court of Mist and Fury: A Court
// of Thorns and Roses, Book 2"); the book's own title still has to be there in full.
function sameBook(title, author, releaseName, series = '') {
  const want = words(shortTitle(title));
  if (!want.length) return false;
  releaseName = underOneName(author, releaseName);
  // "Henry IV, Part 1": there the part is the book's own name.
  const partRe = /\b(part|pt)s?[\s._]*\d{1,2}([\s._]*(-|&|of)[\s._]*\d{1,2})?\b/gi;
  const ownPart = title.search(partRe) >= 0;
  const cleaned = (releaseName ?? '')
    // full-cast recordings and halves of a long audiobook: "(Graphic Audio)", "Part 1", "Part.1-2", "Part 2 of 2"
    .replace(/\bgraphic[\s._-]*audio\b/gi, ' ')
    .replace(partRe, ownPart ? '$&' : ' ')
    // narrators: "(Read by Rebecca Soler)", "narrated by X - ..."
    .replace(/[([][^)\]]*\b(read|narrated|performed)\s+by\b[^)\]]*[)\]]/gi, ' ')
    .replace(/\b(read|narrated|performed)\s+by\s+[^-[\]()]+/gi, ' ')
    // series tags and years in brackets: "[Dune 01]", "(The Empyrean Book 1)", "(ACOTAR 1)", "(2024)"
    .replace(/[([][^)\]]*\d[^)\]]*[)\]]/g, ' ')
    // a name cut off in the middle of its brackets: "A Court of Mist and Fury (A Court of Thorns and"
    .replace(/(\S.*?)[([][^)\]]*$/, '$1 ');
  const got = words(cleaned);
  const has = new Set(got);
  const near = (set, w) => set.has(w) || set.has(w + 's') || (w.endsWith('s') && set.has(w.slice(0, -1)));
  if (!want.every((w) => near(has, w))) return false;
  const titleWords = new Set(words(title)); // subtitle words are fine too ("... A Novel")
  const a = words(author);
  const initials = a.filter((w) => w.length === 1).join('');
  // First letters too: "M. Brallier" for Max Brallier.
  const authorWords = new Set([...a, initials, ...a.map((w) => w[0])].filter(Boolean));
  const seriesWords = new Set(words(series));
  const isExtra = (w) => !near(titleWords, w) && !near(seriesWords, w) && !near(authorWords, w) && !BOOK_NOISE.has(w) && !PACK_WORDS.has(w) &&
    !/^\d+(st|nd|rd|th|kbps|kbs|k|khz|bit)?$/.test(w);
  if (!got.some(isExtra)) return true;
  // Releases often put the series in front: "Dungeon Crawler Carl 02 - Carl's Doomsday Scenario". That is fine when the
  // title comes right after a book number and nothing else follows it ("... Study Guide" is not the book).
  for (let at = 1; at + want.length <= got.length; at++) {
    if (!want.every((w, k) => near(new Set([got[at + k]]), w) || got[at + k] === w)) continue;
    const before = got.slice(0, at).filter((w) => !near(authorWords, w) && !BOOK_NOISE.has(w));
    const after = got.slice(at + want.length);
    if (/^\d{1,2}$/.test(before[before.length - 1] ?? '') && !after.some(isExtra)) return true;
  }
  return false;
}
// Words in release names that say nothing about which book it is.
const BOOK_NOISE = new Set(['epub', 'pdf', 'mobi', 'azw', 'azw3', 'kfx', 'prc', 'fb2', 'djvu', 'cbz', 'cbr', 'm4b', 'mp3', 'm4a', 'aac',
  'flac', 'ogg', 'opus', 'kbps', 'kbs', 'vbr', 'retail', 'ebook', 'ebooks', 'audiobook', 'audiobooks', 'audio', 'en', 'eng', 'english',
  'us', 'uk', 'abridged', 'unabridged', 'web', 'scan', 'ocr', 'hq', 'repack', 'proper', 'revised', 'expanded', 'updated', 'reissue',
  'paperback', 'hardcover', 'kindle', 'mp', 'read', 'narrated', 'by', 'pack', 'multi', 'format', 'formats', 'fiction', 'nonfiction', 'vo', 'adaptation', 'dramatised', 'chapterised', 'chapterized']);

const PACK_WORDS = new Set(['trilogy', 'series', 'saga', 'collection', 'complete', 'box', 'set', 'boxed', 'books', 'book', 'omnibus',
  'vol', 'volume', 'edition', 'novel', 'novels', 'unabridged', 'audiobook', 'full', 'cast', 'dramatization', 'dramatized', 'illustrated', 'anniversary', 'deluxe', 'special', 'original', 'retail', 'ebook']);

// Is a release from an indexer that doesn't sort its books the right kind? Its name decides; without a clue the author
// has to be named and the size has to fit, because films and albums share titles with books.
function rightKind(rel, type, author) {
  const n = underOneName(author, rel.title).replace(/[_.]+/g, ' ');
  if (/\b(2160p|1080p|720p|480p|x26[45]|h ?26[45]|hevc|blu-?ray|bdrip|brrip|dvdrip|web-?dl|webrip|hdtv|s\d{2}(e\d{2})?|soundtrack|ost)\b/i.test(n)) return false;
  const audio = /\b(m4b|mp3|m4a|aac|flac|ogg|opus|audio ?books?|unabridged|narrated|read by|graphic ?audio|dramati[sz](ed|ation))\b/i.test(n);
  const text = /\b(epub|pdf|mobi|azw3?|kfx|cbz|cbr|djvu|e-?books?)\b/i.test(n);
  if (audio !== text) return type === 'audiobook' ? audio : text;
  const ln = words(lastName(author)), got = new Set(words(n));
  if (!ln.length || !ln.every((w) => got.has(w)) || !rel.size) return false;
  return type === 'audiobook' ? rel.size > 60e6 && rel.size < 6e9 : rel.size < 60e6;
}

function format(name) {
  const n = name.toLowerCase();
  if (/\bepub\b/.test(n)) return 'EPUB';
  if (/\bpdf\b/.test(n)) return 'PDF';
  if (/\b(azw3?|mobi|kfx)\b/.test(n)) return 'Kindle';
  if (/\b(m4b|mp3|aac|flac)\b/.test(n)) return (n.match(/\b(m4b|mp3|aac|flac)\b/)[1]).toUpperCase();
  if (/\b(cbz|cbr)\b/.test(n)) return 'Comic';
  return '';
}

// Bad Wolf opens EPUB, PDF and Kindle (MOBI/AZW3, converted on the phone). EPUB is the best fit.
function formatRank(f, type) {
  if (type === 'audiobook') return f === 'M4B' ? 0 : f === 'MP3' ? 1 : 2;
  return { EPUB: 0, PDF: 1, Kindle: 1.5, '': 2, Comic: 3 }[f] ?? 2;
}

// Rough "how soon will this be on the phone": lots of seeders and a small, readable file win.
// The app re-ranks with what TorBox already has cached, which beats everything else.
function speedScore(rel, f, type) {
  // Past ~30 seeders a small book downloads about as fast as it can, so more doesn't help.
  // Usenet doesn't have seeders and is usually quick: count it as plenty, plus a little so it comes first.
  const seeds = rel.usenet ? 30 : Math.min(rel.seeders ?? 0, 30);
  const sizeMB = (rel.size ?? 0) / 1e6;
  let s = Math.log2(seeds + 1) * 10 + (rel.usenet ? 10 : 0); // 0 seeds = 0, 1 = 10, 7 = 30, 30+ = 50, Usenet 60
  if (type === 'audiobook') s -= formatRank(f, type) * 3;
  else s -= formatRank(f, type) * 6; // EPUB 0, PDF 6, Kindle 9, unknown 12, comic 18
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
  const pack = rel.packOf ? 'Series pack (' + rel.packOf + ')' : null;
  const health = rel.usenet ? 'Usenet' + (rel.grabs ? ' · ' + rel.grabs + ' grabs' : '') : rel.seeders != null ? rel.seeders + ' seeders' : null;
  return [pack, f || null, size(rel.size) || null, health, rel.indexer || null, decodeEntities(rel.title)]
    .filter(Boolean)
    .join('  ·  ');
}

// ---------- covers ----------
// Release names carry no pictures, so look the book up by title and author.
// Apple Books search first (free, no key, fast), then Google Books and Open Library as backups.
// Found covers are kept for a day; misses only for 10 minutes, so a service that was down gets another try.

function decodeEntities(t) {
  return (t ?? '')
    .replace(/&quot;/g, '"').replace(/&#0?39;|&apos;/g, "'")
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&#x([0-9a-f]+);/gi, (_, n) => String.fromCodePoint(parseInt(n, 16)))
    .replace(/&#(\d+);/g, (_, n) => String.fromCodePoint(Number(n)))
    .replace(/&amp;/g, '&'); // last, so "&amp;lt;" stays "&lt;"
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

// ---------- Usenet: the NZB file, fetched from the indexer when the reader taps the copy ----------

const nzbs = new Map(); // key -> { bytes, at }

async function fetchNzb(k) {
  const had = nzbs.get(k);
  if (had && Date.now() - had.at < TTL) return had.bytes;
  const x = recall(k);
  if (!x?.rel?.usenet || !x.rel.downloadUrl) return null;
  let link = x.rel.downloadUrl;
  for (let hop = 0; hop < 5; hop++) {
    // The Prowlarr key only ever goes to Prowlarr. The indexer's own key stays inside Prowlarr's download link.
    const toProwlarr = x.rel.viaProwlarr && new URL(link).origin === new URL(PROWLARR_URL).origin;
    const r = await fetch(link, { redirect: 'manual', headers: toProwlarr ? { 'X-Api-Key': PROWLARR_API_KEY } : {}, signal: AbortSignal.timeout(20000) });
    const loc = r.headers.get('location');
    if (r.status >= 300 && r.status < 400 && loc) { link = new URL(loc, link).href; continue; }
    if (!r.ok) throw new Error('NZB download failed: HTTP ' + r.status + ' ' + (await r.text().catch(() => '')).slice(0, 120).replace(/\s+/g, ' '));
    const bytes = Buffer.from(await r.arrayBuffer());
    if (!/<nzb\b/i.test(bytes.subarray(0, 4000).toString())) throw new Error("The indexer didn't send an NZB (daily limit reached, or the key is wrong?)");
    nzbs.set(k, { bytes, at: Date.now() });
    while (nzbs.size > 100) nzbs.delete(nzbs.keys().next().value);
    return bytes;
  }
  return null;
}

// ---------- building responses ----------

async function toSource(rel, type, base) {
  const k = remember(rel, type);
  const got = await resolve(rel);
  if (!got) return null;
  const inside = formatsIn(got.files ?? []);
  const f = format(rel.title ?? '') || inside[0] || '';
  const out = {
    name: (rel.source || 'Prowlarr') + (rel.indexer ? ' · ' + rel.indexer : ''),
    kind: got.kind,
    detail: detail(rel, f),
    infoHash: got.hash || '',
    seeders: rel.seeders ?? null,
    size: rel.size ?? null,
    format: f,
    formats: inside.length ? inside : undefined,
    pack: rel.packOf ? true : undefined,
    // What's inside, so the app can tell whether a pack holds the book you picked.
    files: (got.files ?? []).length > 1 ? got.files.slice(0, 300) : undefined,
    language: typeof rel.language === 'string' && rel.language.trim() ? rel.language.trim().slice(0, 40) : undefined,
    title: decodeEntities(rel.title ?? ''),
    indexer: rel.indexer || (rel.usenet ? 'Usenet' : rel.source || 'Prowlarr'),
    score: Math.round(speedScore(rel, f, type)),
  };
  if (got.kind === 'magnet') out.url = got.url;
  else if (got.kind === 'nzb') {
    out.name = 'Usenet' + (rel.indexer ? ' · ' + rel.indexer : '');
    out.url = base + 'nzb/' + k + '.nzb';
    out.check = base + 'nzb/' + k + '.json'; // the file names inside, on request (it uses one of the indexer's downloads)
  } else {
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
  // One deadline for the whole request; a second, wider search only if there's time left for it.
  const deadline = Date.now() + SEARCH_TIMEOUT_MS;
  let found = await searchAll((short + ' ' + ln).trim(), type, deadline);
  if (!found.length && ln && deadline - Date.now() > 6000) found = await searchAll(short, type, deadline);
  const ok = rank(found.filter((r) => sameBook(title, author, r.title)), type).slice(0, MAX_SOURCES);
  const out = await Promise.all(ok.map((x) => toSource({ ...x.rel, title: underOneName(author, x.rel.title) }, type, base)));
  return out.filter(Boolean);
}

// Like sourcesFor, but hands each indexer's copies to write() as soon as that indexer answers,
// instead of waiting for the slowest one. Used when the app asks with ?stream=1.
// writeStatus gets { answered, waiting, failed, slow } (indexer names) as that changes; alive() is false once the app hung up.
// only: indexer names to ask, when the app is trying the ones that failed once more.
async function streamSources(type, id, title, author, base, write, writeStatus = () => {}, alive = () => true, only = null) {
  if (id.startsWith('r_') || !title) {
    const s = await sourcesFor(type, id, title, author, base);
    if (s.length) write(s);
    return;
  }
  const short = shortTitle(title);
  const ln = lastName(author);
  const deadline = Date.now() + SEARCH_TIMEOUT_MS;
  const late = []; // searches still waiting for a slow indexer
  const states = new Map();
  let statusTimer = null;
  let series = '';
  const kindOk = (r) => !r.loose || rightKind(r, type, author);
  const isBook = (r) => kindOk(r) && sameBook(title, author, r.title, series);
  const isPack = (r) => kindOk(r) && series !== '' && samePack(series, author, r.title);
  // How many copies of this book each indexer had, whoever sent them first. Counted again only when something changed.
  const sentBy = new Map(); // name -> { rels: Map(key -> rel), at, n }
  const got = (name, rels) => {
    const x = sentBy.get(name) ?? { rels: new Map(), at: '', n: 0 };
    for (const r of rels) if (x.rels.size < 600) x.rels.set(keyOf(r), r);
    sentBy.set(name, x);
  };
  const counts = () => {
    const out = {};
    for (const [name, x] of sentBy) {
      const at = x.rels.size + '|' + series;
      if (x.at !== at) {
        x.at = at;
        x.n = [...x.rels.values()].filter((r) => isBook(r) || isPack(r)).length;
      }
      out[name] = x.n;
    }
    return out;
  };
  const sendStatus = () => {
    clearTimeout(statusTimer);
    statusTimer = null;
    const by = (x) => [...states].filter(([, v]) => v === x).map(([k]) => k);
    writeStatus({ answered: by('answered'), waiting: by('waiting'), failed: by('failed'), slow: by('slow'), found: counts() });
  };
  // One indexer is asked several times (title, series, author): an answer to any of them counts as answered.
  const note = (name, state) => {
    const had = states.get(name);
    if (had === state || had === 'answered') return;
    states.set(name, state);
    statusTimer ??= setTimeout(sendStatus, 250);
  };
  const mainBusy = new Set(); // indexers still working on the main search
  const opts = { late, lateBy: Date.now() + STREAM_MAX_MS, note, got, skip: only ? (n) => !only.has(n) : null };
  const mainOpts = { ...opts, note: (n, st) => { st === 'waiting' ? mainBusy.add(n) : mainBusy.delete(n); note(n, st); } };
  // Extra searches leave out an indexer that is known to be slow and still busy: asking it more only slows it down.
  const extraOpts = { ...opts, skip: (n) => (only !== null && !only.has(n)) || (knownSlow.has(n + '|' + type) && mainBusy.has(n)) };
  let count = 0;
  const sentKeys = new Set(); // across every round, so a copy is never sent twice
  const writes = [];
  const send = (ok) => {
    ok = ok.filter((x) => !sentKeys.has(keyOf(x.rel)) && sentKeys.add(keyOf(x.rel))).slice(0, MAX_SOURCES);
    if (!ok.length) return;
    count += ok.length;
    writes.push(Promise.all(ok.map((x) => toSource({ ...x.rel, title: underOneName(author, x.rel.title) }, type, base).catch(() => null))).then((l) => {
      const s = l.filter(Boolean);
      if (s.length) write(s);
    }));
  };
  // Each indexer gets its own MAX_SOURCES: a cap shared by all would be used up by whichever indexers answer first.
  const refused = []; // turned down before the series was known
  const seriesKnown = (s) => {
    if (series || !s) return;
    series = s;
    const back = refused.filter(isBook);
    if (back.length) console.error(new Date().toISOString(), 'stream', JSON.stringify(title), type, 'now fit, being in', JSON.stringify(series) + ':', JSON.stringify(back.slice(0, 6).map((r) => String(r.title).slice(0, 90))));
    send(rank(back, type));
  };
  const onBatch = (rels) => {
    const keep = rels.filter(isBook);
    if (!series) refused.push(...rels.filter((r) => !keep.includes(r)).slice(0, 300));
    // So a search that finds nothing can be diagnosed from addon.log: how many came back, and what was turned down.
    const dropped = rels.filter((r) => !keep.includes(r)).slice(0, 6).map((r) => String(r.title).slice(0, 90));
    if (rels.length) console.error(new Date().toISOString(), 'stream', JSON.stringify(title), type, 'got', rels.length, 'kept', keep.length, dropped.length ? 'turned down: ' + JSON.stringify(dropped) : '');
    if (!packRun) {
      const derived = seriesFromNames(title, author, rels);
      if (derived) {
        console.error(new Date().toISOString(), 'stream', JSON.stringify(title), 'series from release names:', JSON.stringify(derived));
        startPacks(derived);
      }
    }
    send(rank(keep, type));
  };
  const quiet = (e) => console.error(new Date().toISOString(), 'stream', JSON.stringify(title), e.message);
  const q = (short + ' ' + ln).trim();

  // Alongside: the book's series, to find packs that hold it but don't name it, like
  // "Rebecca Yarros - Renegades T1-2-3 - Epub" for Wilder (The Renegades #1), and copies filed under the series
  // name first ("Dungeon Crawler Carl 02 - Carl's Doomsday Scenario"). The name comes from Open Library, or when it
  // has none, from the release names the first search finds.
  let packRun = null;
  const startPacks = (series) => {
    seriesKnown(series);
    if (packRun || !series || !ln) return;
    packRun = (async () => {
      const onPack = (rels) => {
        // The series search also turns up this very book when it is filed under the series name first:
        // those are plain copies of it, not packs.
        const same = rels.filter(isBook);
        const ok = rels.filter((r) => isPack(r) && !same.includes(r));
        for (const r of ok) r.packOf = series;
        if (rels.length) {
          console.error(new Date().toISOString(), 'stream', JSON.stringify(title), type, 'series', JSON.stringify(series), 'got', rels.length, 'this book', same.length, 'packs', ok.length);
          // What came back, so a missing copy can be told apart from one that was turned down.
          if (!same.length) console.error('   names:', JSON.stringify(rels.slice(0, 30).map((r) => String(r.title).slice(0, 80))));
        }
        send(rank([...same, ...ok], type));
      };
      const pq = (shortTitle(series).replace(/^the\s+/i, '') + ' ' + ln).trim();
      // A second, narrower search: the series name with the book's own title ("Dungeon Crawler Carl Carls Doomsday
      // Scenario"), so one book's copies aren't crowded out by the newest books of a long series.
      const pq2 = (shortTitle(series).replace(/^the\s+/i, '') + ' ' + short).trim();
      await Promise.all([
        searchAll(pq, type, Date.now() + SEARCH_TIMEOUT_MS, onPack, false, extraOpts).catch(quiet),
        pq2.toLowerCase() === pq.toLowerCase() ? null : searchAll(pq2, type, Date.now() + SEARCH_TIMEOUT_MS, onPack, false, extraOpts).catch(quiet),
      ]);
    })();
  };
  const olSeries = seriesOf(short, mainAuthor(author)).then((s) => startPacks(s)).catch(quiet);

  // The writer's other names. A book known to have come out under one is asked for by it right away.
  const others = otherNames(author);
  const penBook = (n) => PEN_BOOKS[n.toLowerCase()]?.includes(short.toLowerCase());
  const byPen = (l) => Promise.all(l.slice(0, 3).map((n) => {
    console.error(new Date().toISOString(), 'stream', JSON.stringify(title), type, 'also asking by', JSON.stringify(n));
    return searchAll(short + ' ' + lastName(n), type, Date.now() + SEARCH_TIMEOUT_MS, onBatch, false, extraOpts).catch(quiet);
  }));
  const known = others.filter((n) => penBook(n) || penBook(mainAuthor(author)));
  const penRun = byPen(known);

  await searchAll(q, type, deadline, onBatch, false, mainOpts).catch(quiet);
  await penRun;
  if (count < 3 && alive()) await byPen(others.filter((n) => !known.includes(n) && !PEN_BOOKS[n.toLowerCase()] && lastName(n) !== ln));
  // Nothing matched: ask again in any category (some indexers file books under "Other"), then the title alone.
  if (!count && deadline - Date.now() > 4000) await searchAll(q, type, deadline, onBatch, true, extraOpts).catch(quiet);
  if (!count && ln && deadline - Date.now() > 6000) await searchAll(short, type, deadline, onBatch, false, extraOpts).catch(quiet);
  // A long title with one word written differently ("The Last Kids on Earth .. the Zombie Parade") finds nothing:
  // ask for its last two words, which is usually the part that names this book.
  const tail = words(short).slice(-2);
  if (!count && ln && words(short).length >= 4 && alive()) {
    await searchAll(tail.join(' ') + ' ' + ln, type, Date.now() + SEARCH_TIMEOUT_MS, onBatch, false, extraOpts).catch(quiet);
  }
  await olSeries;
  if (packRun) await packRun;
  // Still nothing: indexers often only match a series name ("Dungeon Crawler Carl"), not the book's own title.
  // Search the author's name alone and keep only releases that are this book (sameBook), whatever series they sit in.
  if ((!count || type === 'audiobook') && author && alive()) {
    console.error(new Date().toISOString(), 'stream', JSON.stringify(title), type, (count ? 'also trying' : 'nothing yet, trying') + ' the author alone:', JSON.stringify(mainAuthor(author)));
    await searchAll(mainAuthor(author), type, Date.now() + SEARCH_TIMEOUT_MS, onBatch, false, extraOpts).catch(quiet);
  }
  // Slow indexers: their copies are written the moment they answer; keep the line open until they're done.
  for (let n = -1; n !== late.length + writes.length;) {
    n = late.length + writes.length;
    await Promise.all(late);
    if (packRun) await packRun; // a late answer can name the series
    await Promise.all(writes);
  }
  sendStatus();
}

// ---------- series packs ----------

const seriesCache = new Map(); // "title|author" -> series name or ''

// The book's series name from Open Library ("The Renegades" for Wilder), or '' if it isn't in one.
async function seriesOf(title, author) {
  const k = (title + '|' + author).toLowerCase();
  if (seriesCache.has(k)) return seriesCache.get(k);
  let name = '';
  try {
    const u = 'https://openlibrary.org/search.json?fields=title,series_name&limit=5&title=' + encodeURIComponent(title) + '&author=' + encodeURIComponent(author);
    const r = await fetch(u, { headers: { 'User-Agent': 'BadWolfAddon/1.7' }, signal: AbortSignal.timeout(6000) });
    if (!r.ok) return '';
    const j = await r.json();
    for (const d of j.docs ?? []) {
      // Open Library's field is series_name; some records only have it in the title: "Wilder - The Renegades #1".
      const s = (Array.isArray(d.series_name) ? d.series_name[0] : d.series_name) || / - (.+?)\s*#\s*\d+\s*$/.exec(d.title ?? '')?.[1];
      if (s && words(s).length) { name = String(s).replace(/\s*[#(].*$/, '').trim(); break; }
    }
  } catch (_) {
    return ''; // didn't answer: try again next time
  }
  seriesCache.set(k, name);
  while (seriesCache.size > 2000) seriesCache.delete(seriesCache.keys().next().value);
  return name;
}

// Open Library doesn't know every book's series ("Carl's Doomsday Scenario" has none), but release names usually
// say it: "Carls Doomsday Scenario (Dungeon Crawler Carl 02)", "Dungeon Crawler Carl, Book 2: Carl's Doomsday Scenario",
// "Matt Dinniman - Dungeon Crawler Carl 02 - Carls Doomsday Scenario". Read the series from the names that hold this
// book's title with a book number next to it, and take the one most names agree on.
function seriesFromNames(title, author, rels) {
  const tw = words(title);
  if (tw.length < 2) return '';
  const aw = new Set(words(author));
  const norm = (n) => String(n ?? '').replace(/[’‘]/g, "'").replace(/([a-z])[_.]s\b/gi, '$1s').replace(/[_.]+/g, ' ')
    .replace(/[\[\]()]/g, ' ').replace(/\s+/g, ' ').trim();
  const flat = (n) => ' ' + n.toLowerCase().normalize('NFKD').replace(/[̀-ͯ]/g, '').replace(/'/g, '').replace(/[^a-z0-9]+/g, ' ') + ' ';
  const num = '(?:(?:book|bk|vol(?:ume)?|part|no)\\.?\\s*)?#?0?(\\d{1,2})';
  const clean = (c) => {
    let w = c.replace(/[-–:,]+/g, ' ').split(/\s+/).filter(Boolean);
    while (w.length && aw.has(words(w[0])[0] ?? '')) w.shift(); // "Matt Dinniman - Dungeon Crawler Carl"
    while (w.length && aw.has(words(w[w.length - 1])[0] ?? '')) w.pop();
    while (w.length && /^(by|from|the)$/i.test(w[0])) w.shift();
    if (!w.length || w.length > 6) return '';
    const ws = words(w.join(' '));
    if (!ws.length || ws.some((x) => BOOK_NOISE.has(x) || PACK_WORDS.has(x) || aw.has(x) || /^\d/.test(x))) return '';
    if (ws.some((x) => /^(season|seasons|episode|episodes|chapterised|chapterized|chapter|chapters|part|parts|disc|disk)$/.test(x))) return '';
    if (ws.every((x) => tw.includes(x))) return '';
    return w.join(' ');
  };
  const votes = new Map();
  for (const r of rels) {
    const name = norm(r.title);
    const f = flat(name);
    const at = f.indexOf(' ' + tw.join(' ') + ' ');
    if (at < 0) continue;
    // Cut the original name where the title starts: words are in the same order, so count words.
    const orig = name.split(' ');
    let cut = -1;
    for (let i = 0; i < orig.length; i++) {
      if (words(orig[i])[0] === tw[0] && words(orig.slice(i, i + tw.length + 2).join(' ')).slice(0, tw.length).join(' ') === tw.join(' ')) { cut = i; break; }
    }
    if (cut < 0) continue;
    const before = orig.slice(0, cut).join(' ').replace(/[\s:,-]*\b(the|a|an)$/i, '');
    const after = orig.slice(cut + tw.length).join(' ');
    let m = new RegExp('^(.*?)[\\s,:-]*' + num + '[\\s:,-]*$', 'i').exec(before);
    let series = m ? clean(m[1]) : '';
    if (!series) {
      m = new RegExp('^[\\s,:-]*(?:by\\s+[A-Za-z. ]+?\\s+)?([A-Za-z][A-Za-z\' ]*?)[\\s,]*' + num + '\\b', 'i').exec(after);
      series = m ? clean(m[1]) : '';
    }
    if (series) votes.set(series, (votes.get(series) ?? 0) + 1);
  }
  let best = '', n = 0;
  for (const [k, v] of votes) if (v > n) { best = k; n = v; }
  return best;
}

// A pack of this series by this author: the series name and the author's last name are both in it, and it
// says it's more than one book ("T1-2-3", "1-3", "Books 1-6", "Collection", "Box Set", "Series").
// Other book titles in its name are fine ("Renegades: Wilder, Nova, Rebel").
function samePack(series, author, releaseName) {
  releaseName = underOneName(author, releaseName);
  const got = new Set(words(releaseName));
  const want = words(series);
  if (!want.length || !want.every((w) => got.has(w) || got.has(w + 's') || (w.endsWith('s') && got.has(w.slice(0, -1))))) return false;
  const ln = words(lastName(author));
  if (!ln.length || !ln.every((w) => got.has(w))) return false;
  const name = releaseName ?? '';
  return /\b(t|books?|vol(ume)?s?|tomes?|#)?\s*\d+\s*(-|to|&|,)\s*(t)?\d+/i.test(name) ||
    /\b(collection|box(ed)?\s*set|complete|series|saga|trilogy|omnibus|bundle|pack)\b/i.test(name);
}

// ---------- music ----------
//
// GET music.json?artist=&title=&album=&fast=1&wide=1 answers with one line of JSON per batch, best copies first:
//   {"sources":[{kind,url,infoHash,seeders,size,format,fit,title,indexer}]}   fit: song, album or disco (everything by the artist)
// The first line has "speeds": megabytes a second to expect, by how many people share a copy (t1 to t5) or from Usenet (u).
// The app picks the copy itself: one TorBox already has cached beats everything else.

// Names censor words in different ways ("F*CK LOVE", "Fck Love", "Fuck Love"): bring them to one spelling.
const uncensor = (s) => (s ?? '')
  .replace(/\bf[*#@.\-_]*(?:[u*#@][*#@]*)?c?[*#@]*k(?=(?:in|ing|ed|er|s|boy|girl)?\b|[^a-z]|w)/gi, (m) => (/[*#@]/.test(m) || /^fck$/i.test(m) ? 'fuck' : m))
  .replace(/\bs[h*#@][i*#@]?[*#@]*t\b/gi, 'shit')
  .replace(/\bb[i*#@][*#@]?t?[*#@]*ch(es)?\b/gi, 'bitch$1')
  .replace(/\bn[i*#@][*#@]+[a-z]*\b/gi, 'nigga')
  .replace(/\bp[u*#@][*#@]+y\b/gi, 'pussy')
  .replace(/([a-z])\$([a-z])/gi, '$1s$2').replace(/\$([a-z])/gi, 's$1').replace(/([a-z])\$/gi, '$1s');

const MUSIC_STOP = new Set(['the', 'a', 'an', 'and']);
function musicWords(s) {
  return decodeEntities(uncensor(s)).replace(/(?<=[a-z])!(?=[a-z])/gi, 'i').toLowerCase().normalize('NFKD').replace(/[̀-ͯ]/g, '')
    .replace(/['’`´]/g, '').replace(/&/g, ' ').replace(/[^\p{L}\p{N}]+/gu, ' ').trim()
    .replace(/(?<=^| )(?:\p{L} ){2,}\p{L}(?= |$)/gu, (m) => m.replace(/ /g, '')) // D.R.A.M. is DRAM, U.S.A. is USA
    .split(' ').filter((w) => w && !MUSIC_STOP.has(w));
}
const inOrder = (hay, needle) => {
  if (!needle.length) return -1;
  for (let i = 0; i + needle.length <= hay.length; i++) if (needle.every((w, k) => hay[i + k] === w)) return i;
  return -1;
};

// "Goodbye & Good Riddance (5 Year Anniversary Edition)" -> "Goodbye & Good Riddance"; "Sunshine (feat. X)" -> "Sunshine"
function plainName(t) {
  const s = (t ?? '').replace(/\s*[([](?=[^)\]]*\b(feat|ft|featuring|with|edition|deluxe|version|remaster(ed)?|anniversary|expanded|explicit|clean|bonus|reissue|re-issue|single|ep|original|motion picture|soundtrack)\b)[^)\]]*[)\]]/gi, '')
    .replace(/\s+-\s+(single|ep)$/i, '').replace(/\s+(feat|ft)\.?\s.*$/i, '').trim();
  return s || (t ?? '');
}

const NOT_MUSIC = /\b(2160p|1080p|1080i|720p|480p|x26[45]|h ?26[45]|hevc|blu-?ray|bdrip|dvdrip|dvd9|web-?dl|webrip|hdtv|music video|videoclip|audiobook|unabridged|m4b|karaoke|tribute|ringtones?|sheet music|songbook|guitar pro)\b/i;

// "Damien Rice - O" isn't by Damien: another name goes on right behind the artist's. Not when that's the album or the song
// ("Drake Her Loss"), somebody they made it with ("Future & Juice WRLD"), or only says what it is ("Drake Discography").
const SAYS_WHAT = /^(\d+|\d+(cd|kbps|bit|khz)|discogra\w*|collection|complete|anthology|all|studio|essentials?|greatest|best|hits|full|albums?|mp3|flac|m4a|aac|alac|web|cds?|lossless|deluxe|very|ultimate|definitive|singles?|eps?|lps?|music|rap|hip|hop|pop|rock|of|by|v0|vbr|cbr|kbps|remaster(ed)?|official|new|ost|soundtrack|live|unreleased|leaks?|mixtapes?|expanded|edition|explicit|retail|vinyl|torrent|feat|ft|featuring|with|x|vs|presents?|s)$/;
function otherArtist(raw, who, title, album) {
  const spaced = /\s/.test(raw.trim()), parts = nameParts(raw.replace(/\./g, spaced ? '.' : '_')), w = parts.map((x) => x[0]);
  const bits = raw.split(/[\s_.]+/), a = musicWords(plainName(album));
  for (let i = 0; i < bits.length; i++) {
    if (musicWords(bits[i]).join('') !== who) continue;
    if (/[,&+/]$/.test(bits[i]) || /^([&+x,/]|and|y|feat|ft|featuring|with|vs|presents)$/i.test(bits[i + 1] ?? '')) return false;
  }
  let seen = false;
  for (let i = 0; i < w.length; i++) {
    if (w[i] !== who) continue;
    seen = true;
    const next = w[i + 1];
    if (next === undefined || parts[i + 1][1] !== parts[i][1] || SAYS_WHAT.test(next) || next === who || next === a[0] || titleWays(title).some((t) => t[0] === next)) return false;
  }
  return seen;
}

// "The Higher" isn't what Michael Buble's "Higher" is by: a band called The and one word needs its The, unless the release
// starts with the name ("Cure - Disintegration").
function lacksThe(raw, artist) {
  const m = /^\s*the\s+([^\s]+)\s*$/i.exec(plainName(artist)), w = m && musicWords(m[1]).join('');
  if (!w) return false;
  const l = decodeEntities(raw).toLowerCase().normalize('NFKD').replace(/[\u0300-\u036f'’`´]/g, '').replace(/^\s*(?:[[(][^\])]*[\])]\s*)+/, '').split(/[^\p{L}\p{N}]+/u).filter(Boolean);
  return !l.some((x, i) => x === w && l[i - 1] === 'the') && l[0] !== w;
}

// What a release is for this song: 'song', 'album', 'disco' (a collection by the artist) or '' for something else.
function musicFit(rel, artist, title, album) {
  // "discography" is only what was searched for, not the name of an album: a collection stays a collection.
  if (/^discograph\w*$/i.test((album ?? '').trim())) album = '';
  // Some sites lose the dash: "glaive  i care so much" was "glaive - i care so much".
  const raw = decodeEntities(rel.title ?? '').trim().replace(/(?<=[\p{L}\p{N})\]]) {2,}(?=[\p{L}\p{N}(])/gu, ' - ');
  const n = raw.replace(/[_.]+/g, ' ');
  const video = NOT_MUSIC.exec(n);
  if (video && !musicWords(title + ' ' + album).includes(video[0].toLowerCase())) return '';
  const have = musicWords(n), who = musicWords(artist);
  // A soundtrack or a compilation goes by its own name, without the artist.
  if (who.length && lacksThe(raw, artist)) return '';
  if (!who.length) {
    const c = musicWords(plainName(album));
    // A DJ's mix has the song cut up between others.
    if (/\b(dj|dmc|mixed|megamix|mega ?mix|monsterjam|mixtape|mash ?up|warm ?up|continuous|remixes|workout|bpm|karaoke|tribute|made famous)\b/i.test(n) && !/\b(dj|mix|remix)\b/i.test(album)) return '';
    // And its name has to be all of a part of the title: "Essential 90s" isn't "Essential 90s Warm Up Party".
    const extra = /^(\d+|va|various|artists?|mp3|flac|web|cd|cds|320|v0|kbps|vbr|cbr|ost|soundtrack|original|motion|picture|music|from|deluxe|edition|album|retail|\d+cd|remastered|lossless|m4a|aac|24bit|16bit)$/;
    const parts = nameParts(raw.replace(/\./g, /\s/.test(raw.trim()) ? '.' : '_')), by = new Map();
    for (const [w, k] of parts) if (!extra.test(w)) by.set(k, [...(by.get(k) ?? []), w]);
    const name = c.filter((w) => !extra.test(w)).join(' ');
    return c.length > 1 && name.length > 9 && [...by.values()].some((l) => l.join(' ') === name) ? 'va' : '';
  }
  const at = inOrder(have, who);
  // "N Sync" for NSYNC, "Blink182" for Blink 182.
  let first = 0;
  if (at < 0) {
    const j = who.join('');
    let w = '';
    while (w.length < j.length && first < have.length) w += have[first++];
    if (w !== j || j.length < 4) return '';
  }
  // An album with the artist's name in it: "Big Baby DRAM".
  const named = musicWords(plainName(album));
  if (at > 0 && named.length > who.length && inOrder(named, who) >= 0 && inOrder(have, named) >= 0) return 'album';
  // "Black Atmosphere" isn't Atmosphere: the band's name starts a part of the title, it isn't the end of another name.
  if (at > 0) {
    const parts = nameParts(raw.replace(/\./g, /\s/.test(raw.trim()) ? '.' : '_')), w = parts.map((x) => x[0]);
    const fine = (i) => { if (/^(feat|ft|featuring|with)$/.test(w[i - 1] ?? '')) return true; let k = i - 1; while (k >= 0 && parts[k][1] === parts[i][1] && /^\d+$|^(va|best|of|very|complete|new|by|from|feat|ft|featuring|with|x|vs|presents|mp3|flac|discography|collection|soundtrack|ost)$/.test(w[k])) k--; return k < 0 || parts[k][1] !== parts[i][1]; };
    let ok = false;
    for (let i = 0; i + who.length <= w.length && !ok; i++) ok = who.every((x, k) => w[i + k] === x) && (fine(i) || who.length > 2);
    if (!ok) return '';
  }
  if (who.length === 1 && at >= 0 && otherArtist(raw, who[0], title, album)) return '';
  const rest = at < 0 ? have.slice(first) : [...have.slice(0, at), '|', ...have.slice(at + who.length)];
  const ways = titleWays(title), a = musicWords(plainName(album));
  const mb = (rel.size ?? 0) / 1e6;
  if (a.length && inOrder(rest, a) >= 0) return 'album';
  // Named after the band: "blink-182 - blink-182", or just the band with a year and a format.
  if (a.length && a.join(' ') === who.join(' ') && !/discogr|collection|albums/i.test(n) && mb > 30 && mb < 900 &&
    ((l) => !l.length || (l.length === 1 && !/\s/.test(raw.trim()) && rest.at(-1) === l[0]))(rest.filter((w) => w !== '|' && !/^\d+$|^(mp3|flac|320|v0|kbps|cbr|vbr|web|cd|24bit|16bit|44|1khz|lossless|remastered|deluxe|edition|album|full|pop|rock|punk|hip|hop|rap|kitlope|pmedia|eac|log|cue|m4a|aac)$/.test(w)))) return 'album';
  // A short title has to stand on its own: "Stay" isn't "Stay With Me".
  const has = ways.some((t) => {
    const i = inOrder(rest, t);
    return i >= 0 && (t.length > 2 || rest.slice(i + t.length, i + t.length + 2).every((w) => w === '|' || /\d/.test(w) || NOISE.has(w) || VERSIONS.has(w)) ||
      rest.slice(i + t.length).length === 1); // a group's name at the end
  });
  if (has) {
    // Someone else's version isn't this song.
    const other = /\b(remix|live|acoustic|instrumental|cover|demo|nightcore|slowed|sped up|mashup|bootleg)\b/i.exec(n);
    if (other && !new RegExp('\\b' + other[1] + '\\b', 'i').test(title)) return '';
    return 'song';
  }
  if (/^\W*(va|various( artists)?)\b/i.test(n) && at > 0) return '';
  if (/\b(discograph\w*|discografia|collection|complete|anthology|all albums|studio albums|essentials?|greatest hits|best of|albums)\b/i.test(n)) {
    // "The Paradox Twin - Discography" isn't by The Paradox: the name has to stop where the band's does.
    const parts = nameParts(raw.replace(/\./g, /\s/.test(raw.trim()) ? '.' : '_')), w = parts.map((x) => x[0]);
    const after = /^(\d+|discogra\w*|collection|complete|anthology|all|studio|essentials?|greatest|best|hits|full|albums?|mp3|flac|320|the|of|and|feat|ft|web|cd|cds|lossless|deluxe|very|ultimate|definitive|singles|eps?|lps?|music)$/;
    const wj = w.join('');
    for (let i = 0; i + who.length <= w.length; i++) if (who.every((x, k) => w[i + k] === x)) { const e = i + who.length; if (e >= w.length || parts[e][1] !== parts[e - 1][1] || after.test(w[e])) return 'disco'; }
    return at < 0 || !who.every((x) => w.includes(x)) ? (wj.startsWith(who.join('')) ? 'disco' : '') : '';
  }
  return '';
}

function musicFormat(name) {
  const n = name.toLowerCase();
  if (/\b(flac|lossless|alac|24 ?bit|16 ?bit)\b/.test(n)) return 'FLAC';
  if (/\b(m4a|aac|itunes)\b/.test(n)) return 'M4A';
  if (/\b(mp3|320|v0|256|192|kbps|cbr|vbr|web)\b/.test(n)) return 'MP3';
  return '';
}

// ---- how long a copy takes ----
//
// What finishes first wins, however many people share it: 100 MB from two people is in long before 5 GB from two hundred.
// Megabytes a second by how many share it ('u' is Usenet). These are guesses to begin with; real downloads correct them.
const SPEED = { t1: 0.7, t2: 1.5, t3: 3, t4: 5, t5: 7, u: 8 };
const learned = { speeds: {}, sites: {}, rest: {}, odds: {}, went: {}, names: {} }; // names: YouTube channel -> band
// How often such a copy comes in at all: [did, didn't] to begin with. One person sharing it mostly turns out to be nobody.
const ODDS = { t1: [1, 3], t2: [3, 2], t3: [4, 1], t4: [5, 0.5], t5: [5, 0.5], u: [5, 1] };
function oddsOf(k) {
  const [a, b] = ODDS[k], [x, y] = learned.odds[k] ?? [0, 0];
  return (a + x) / (a + b + x + y);
} // speed -> [downloads, average], site -> [came in, didn't]
const speedKey = (nzb, seeds) => (nzb ? 'u' : seeds < 2 ? 't1' : seeds < 5 ? 't2' : seeds < 15 ? 't3' : seeds < 50 ? 't4' : 't5');
function speedOf(k) {
  const [n, avg] = learned.speeds[k] ?? [0, 0];
  return (SPEED[k] * 3 + avg * n) / (3 + n);
}
const speeds = () => Object.fromEntries(Object.keys(SPEED).map((k) => [k, Math.round(speedOf(k) * 100) / 100]));
// A download came in, or it didn't.
function learn(d, ok) {
  const kind = speedKey(d.kind === 'usenet', d.seeds ?? 1);
  (learned.odds[kind] ??= [0, 0])[ok ? 0 : 1]++;
  if (d.site) (learned.sites[d.site] ??= [0, 0])[ok ? 0 : 1]++;
  const secs = (Date.now() - d.at) / 1000, mb = (d.size ?? 0) / 1e6;
  // Small ones say little about speed, and in within seconds means TorBox had it after all.
  if (!ok || mb < 20 || secs < 20) return;
  const k = speedKey(d.kind === 'usenet', d.seeds ?? 1), had = learned.speeds[k] ?? [0, 0], n = Math.min(had[0], 19);
  learned.speeds[k] = [n + 1, (had[1] * n + Math.min(60, mb / Math.max(5, secs - (d.kind === 'usenet' ? 60 : 25)))) / (n + 1)];
}
// Seconds until it would be in. sure: TorBox itself just said how many people share it.
function takes({ nzb, seeds, size, fit, format, site }, sure) {
  const mb = size > 0 ? size / 1e6 : { song: 12, album: 150, va: 250 }[fit] ?? 3000;
  let t = (nzb ? 60 : 25) + mb / speedOf(speedKey(nzb, seeds));
  if (format === 'FLAC') t *= 1.4; // an MP3 when there's a choice
  if (fit === 'disco') t *= 1.3;
  if (fit === 'va') t = t * 4 + 120; // the band's own album before something by all sorts of artists
  if (mb > 300) t *= 1 + (mb - 300) / 250; // a big album only when there's nothing smaller, however fast Usenet is
  // A site's number is often old, and one or two on it usually means nobody is left.
  if (!nzb && !sure) t = t * (seeds < 3 ? 5 : 2) + 60;
  // How often this site's copies really came in. One that TorBox itself sees plenty of people on is judged by that instead.
  const [ok, bad] = learned.sites[site] ?? [0, 0], well = !nzb && sure && seeds > 4;
  return (t + 60) / Math.max(0.12, oddsOf(speedKey(nzb, seeds))) / (well ? 1 : Math.max(0.12, (ok + 3) / (ok + bad + 3)));
}
const HUGE = 2e9, TOO_BIG = 3e9;
// Everything by an artist, or anything that size: only when there's nothing smaller.
// A band with two albums has a small one: that's as good as an album.
const isHuge = (c) => c.size > HUGE || (c.fit === 'disco' && !(c.size > 0 && c.size < 800e6));

function musicScore(rel, fit) {
  const t = takes({ nzb: rel.usenet, seeds: rel.seeders ?? 0, size: rel.size, fit, format: musicFormat(rel.title ?? ''), site: rel.indexer }, false);
  return 120 - 10 * Math.log2(t) - (!rel.usenet && !(rel.seeders > 0) ? 60 : 0) - (isHuge({ fit, size: rel.size }) ? 60 : 0);
}

// The other places a song is on (a single, an EP, a soundtrack, a best-of), from Apple's catalog: [{ album, artist }].
// The artist is '' for something by several artists.
const APPLE = env('APPLE_BASE', 'https://itunes.apple.com').replace(/\/+$/, '');
const DEEZER = env('DEEZER_BASE', 'https://api.deezer.com').replace(/\/+$/, '');
const APPLE_GAP = Number(env('APPLE_GAP', '2500'));
// Apple stops answering somebody who asks too much at once: one question after the other, and again when it says no.
let appleTurn = Promise.resolve(), appleSaid = 0;
const askApple = (params, hurry = false) => {
  const get = async () => {
    const r = await fetch(APPLE + '/search?media=music&' + params, { signal: AbortSignal.timeout(7000) });
    if (!r.ok) throw new Error('Apple HTTP ' + r.status);
    return (await r.json()).results ?? [];
  };
  if (hurry) return get();
  const run = appleTurn.then(async () => {
    for (let i = 0; ; i++) {
      try { return await get(); } catch (e) {
        if (i >= 2) {
          if (Date.now() - appleSaid > 600000) { appleSaid = Date.now(); console.error(new Date().toISOString(), 'music: Apple does not answer:', e.message); }
          throw e;
        }
        await new Promise((ok) => setTimeout(ok, APPLE_GAP * 4 * (i + 1)));
      }
    }
  });
  appleTurn = run.catch(() => {}).then(() => new Promise((ok) => setTimeout(ok, APPLE_GAP)));
  return run;
};
async function askDeezer(q) {
  const r = await fetch(DEEZER + '/search?limit=50&q=' + encodeURIComponent(q), { signal: AbortSignal.timeout(7000) });
  const j = await r.json();
  if (!Array.isArray(j.data)) throw new Error('Deezer: ' + (j.error?.message ?? 'HTTP ' + r.status));
  return j.data.map((x) => ({ trackName: x.title, artistName: x.artist?.name ?? '', collectionName: x.album?.title ?? '', trackTimeMillis: (x.duration ?? 0) * 1000 }));
}

// ---- the band behind a YouTube channel ----
//
// "takingbacksunday", "ReelBigFishVIDEOS" and "fftlvideos" are channels, not names. The song says who it is: of everybody who
// has a song with that title, the one whose name is the same without the spaces. Found once, it goes for all their songs.
const EXTRAS = /(videos?|vids?|music|band|official|tv|vevo|records|channel|topic|hq|njhc|nj|online|inc|usa|uk)$/;
const joinedUp = (name) => { const t = String(name ?? '').trim(); return t.length > 3 && !/\s/.test(t) && /^[\p{L}\p{N}_.-]+$/u.test(t); };
const nameTries = new Map();
function sameBand(channel, artist, sure) {
  const all = musicWords(artist).join(''), cores = [];
  for (let c = musicWords(channel).join(''); c.length > 2; ) { cores.push(c); const d = c.replace(EXTRAS, ''); if (d === c) break; c = d; }
  if (!all) return false;
  if (cores.includes(all) || cores.includes('the' + all)) return true;
  const first = String(artist).toLowerCase().normalize('NFKD').split(/[^\p{L}\p{N}]+/u).filter(Boolean).map((w) => w[0]).join('');
  return sure && first.length > 2 && cores.slice(1).includes(first); // From First to Last
}
async function realArtist(artist, title, ms = 0, hurry = false) {
  if (!joinedUp(artist)) return artist;
  const k = artist.toLowerCase(), had = learned.names[k];
  if (had) return had;
  const t = titleWays(title), tries = nameTries.get(k) ?? new Set(), tk = t[0]?.join(' ') ?? '';
  if (!tk || tries.has(tk) || tries.size > 7) return artist;
  const fits = (x) => titleWays(x.trackName ?? '').some((w) => t.some((y) => y.join('') === w.join('')));
  const look = (l) => {
    for (const x of l) {
      const lead = String(x.artistName ?? '').split(/\s*(?:,|&| x | feat\.? | ft\.? | with )\s*/i)[0], off = ms > 0 && x.trackTimeMillis > 0 ? Math.abs(ms - x.trackTimeMillis) : -1;
      const sure = off >= 0 ? off < 9000 : t[0].length > 1;
      for (const n of [x.artistName, lead]) if (fits(x) && n && sameBand(artist, n, sure)) return n;
    }
    return null;
  };
  let answered = false;
  const seen = [];
  const plain = plainName(title), ways = [() => askApple('entity=song&limit=50&term=' + encodeURIComponent(artist + ' ' + plain), hurry), () => askApple('entity=song&limit=200&term=' + encodeURIComponent(plain), hurry), () => askDeezer('track:"' + plain.replace(/"/g, '') + '"'), () => askDeezer(artist + ' ' + plain)];
  for (const way of ways) {
    try {
      const hits = await way(), n = look(hits);
      for (const x of hits) if (fits(x)) seen.push(x.artistName);
      answered = true;
      if (n) {
        learned.names[k] = n;
        saveLine();
        if (n !== artist) console.error(new Date().toISOString(), 'music:', JSON.stringify(artist), 'is', JSON.stringify(n));
        return n;
      }
    } catch (_) {}
  }
  if (answered) nameTries.set(k, tries.add(tk));
  console.error(new Date().toISOString(), 'music: nobody fits', JSON.stringify(artist), 'by', JSON.stringify(title), 'of', JSON.stringify([...new Set(seen)].slice(0, 12)));
  return artist;
}

const placesKept = new Map();
async function otherPlaces(artist, title, album, hurry = false) {
  const who = musicWords(artist), t = musicWords(plainName(title)).join(' '), k = who.join(' ') + '|' + t;
  if (!who.length || !t) return [];
  let l = placesKept.get(k);
  if (!l) {
    try {
      const dz = () => askDeezer('artist:"' + artist.replace(/"/g, '') + '" track:"' + plainName(title).replace(/"/g, '') + '"');
      const pick = (found) => {
        for (const x of found) {
          if (!titleWays(x.trackName ?? '').some((w) => w.join('') === t.replace(/ /g, '')) || inOrder(musicWords(x.artistName), who) < 0 || !x.collectionName) continue;
          const by = x.collectionArtistName, name = plainName(x.collectionName), w = musicWords(name).join(' ');
          if (w && !l.some((y) => y.w === w)) l.push({ album: name, w, artist: by && inOrder(musicWords(by), who) < 0 ? '' : artist });
        }
      };
      l = [];
      let n = 0, apple = true;
      try { const f = await askApple('entity=song&limit=50&term=' + encodeURIComponent(artist + ' ' + plainName(title)), hurry); n = f.length; pick(f); } catch (_) { apple = false; }
      if (!l.length) try { const f = await dz(); n += f.length; pick(f); } catch (e) { if (!apple) throw e; }
      if (!l.length) console.error(new Date().toISOString(), 'music', JSON.stringify(artist + ' - ' + title), 'is on no album that Apple or Deezer knows, of', n);
      placesKept.set(k, l);
      while (placesKept.size > 2000) placesKept.delete(placesKept.keys().next().value);
    } catch (_) { return []; }
  }
  const own = musicWords(plainName(album)).join(' ');
  return l.filter((x) => x.w !== own).slice(0, 4);
}

// Answers are kept for a few hours: ten songs from one album ask the same question ten times.
const MUSIC_FILE = new URL('./music-found.json', import.meta.url);
const musicKept = new Map((() => { try { return JSON.parse(fs.readFileSync(MUSIC_FILE, 'utf8')); } catch (_) { return []; } })()); // query -> { at, rels }
let musicSave = null;
// Written a little later, all at once. It holds the indexers' links, like settings.cmd does, and never leaves this PC.
function keepMusic() {
  musicSave ??= setTimeout(() => {
    musicSave = null;
    fs.promises.writeFile(MUSIC_FILE, JSON.stringify([...musicKept].filter(([, v]) => v.rels.length).slice(-2500))).catch(() => {});
  }, 5000);
}
const musicRunning = new Map(); // query -> { rels, waiting: Set(callback), done: Promise }
const MUSIC_TTL = 14 * 86400e3; // a search that found copies
const MUSIC_NONE_TTL = 4 * 3600e3; // one that found nothing: something may turn up

// Music has its own list of sites. Book sites have no songs, and one that leaves six searches in a row unanswered (while
// others do answer) rests for a few hours. Book searches keep asking everyone.
const BOOK_SITES = /audiobook|ebook|myanonamouse|libgen|audnex/i;
const musicMiss = new Map(); // site -> { n, until, times }
const notForMusic = (name) => BOOK_SITES.test(name) || (musicMiss.get(name)?.until ?? 0) > Date.now();
function musicSites(said) {
  if (![...said.values()].some(Boolean)) return; // nobody answered: that's the connection, not the sites
  for (const [name, ok] of said) {
    const m = musicMiss.get(name) ?? { n: 0, until: 0, times: 0 };
    if (m.until > Date.now()) continue; // resting already
    if (ok) { musicMiss.delete(name); continue; }
    if (++m.n >= 6) {
      // The first time three hours: it may just be down. If it's no better after that, a day.
      const hours = m.times++ ? 24 : 3;
      m.until = Date.now() + hours * 3600e3;
      m.n = 4;
      console.error(new Date().toISOString(), 'music: leaving out', name, 'for', hours, 'hours, it never answers in time');
    }
    musicMiss.set(name, m);
  }
  learned.rest = Object.fromEntries([...musicMiss].filter(([, m]) => m.times));
  saveLine();
}

// Runs one search (or joins one that is already running) and calls onBatch with what each indexer finds.
function musicSearch(q, onBatch, alive = () => true, fast = false) {
  const k = q.toLowerCase();
  const had = musicKept.get(k);
  if (had && Date.now() - had.at < (had.rels.length ? MUSIC_TTL : MUSIC_NONE_TTL)) {
    if (had.rels.length) onBatch(had.rels);
    return Promise.resolve();
  }
  let run = musicRunning.get(k);
  if (!run) {
    run = { rels: [], waiting: new Set([{ onBatch, alive }]) };
    musicRunning.set(k, run);
    let failed = false;
    const got = (rels) => {
      run.rels.push(...rels);
      for (const w of run.waiting) w.onBatch(rels);
    };
    const late = [];
    run.done = musicTurn(() => {
      // Everyone who asked has gone by now (the app was closed, say): not worth an indexer's time.
      if (![...run.waiting].some((w) => w.alive())) { failed = true; musicRunning.delete(k); return []; }
      const said = new Map(), began = Date.now();
      // An answer that comes after everyone has moved on is no answer.
      const note = (n, state) => { if (state !== 'waiting') said.set(n, state === 'answered' && Date.now() - began < 8800); };
      const all = searchAll(q, 'music', began + (fast ? 6000 : 9000), got, false, { late, lateBy: began + 14000, note, skip: notForMusic });
      all.then(() => Promise.all(late)).then(() => musicSites(said), () => {});
      return all;
    }, fast)
      .catch((e) => { failed = true; console.error(new Date().toISOString(), 'music', JSON.stringify(q), e.message); })
      .finally(() => {
        if (musicRunning.get(k) === run) musicRunning.delete(k);
        const keep = () => { if (!failed) { musicKept.delete(k); musicKept.set(k, { at: Date.now(), rels: run.rels.slice(0, 80) }); if (run.rels.length) keepMusic(); } };
        keep();
        Promise.all(late).then(keep, () => {});
        while (musicKept.size > 3000) musicKept.delete(musicKept.keys().next().value);
      });
  } else {
    if (run.rels.length) onBatch([...run.rels]);
    run.waiting.add({ onBatch, alive });
  }
  return run.done;
}

// At most three searches at once, however many songs a playlist asks about: indexers stop answering when they're flooded.
let musicBusy = 0;
const musicLine = [];
async function musicTurn(job, first = false) {
  // A song somebody just tapped goes before the ones that are only being looked up.
  if (musicBusy >= (first ? 5 : 3)) await new Promise((ok) => (first ? musicLine.unshift(ok) : musicLine.push(ok)));
  else musicBusy++;
  try {
    return await job();
  } finally {
    const next = musicLine.shift();
    if (next) next(); else musicBusy--;
  }
}

// wide: the copies found so far were no use, so look everywhere.
async function streamMusic(artist, title, album, base, fast, write, alive, wide = false) {
  artist = await realArtist(artist, title, 0, fast);
  const sent = new Set(), seen = new Map();
  const writes = [];
  let good = 0, small = 0; // copies with someone sharing them, or on Usenet; and the ones of those that aren't huge
  const take = (rels, by, album) => {
    if (!alive()) return;
    for (const rel of rels) seen.set(keyOf(rel), rel);
    const l = rels.map((rel) => ({ rel, fit: musicFit(rel, by, title, album) })).filter((x) => x.fit && !sent.has(keyOf(x.rel)))
      .map((x) => ({ ...x, score: musicScore(x.rel, x.fit) })).sort((a, b) => b.score - a.score).slice(0, 14);
    for (const x of l) {
      sent.add(keyOf(x.rel));
      if (!(x.rel.usenet || x.rel.seeders > 0) || isDead(x.rel.infoHash?.toLowerCase())) continue;
      good++;
      if (!isHuge({ fit: x.fit, size: x.rel.size })) small++;
    }
    if (!l.length) return;
    const one = (x) => toSource(x.rel, 'audiobook', base).then((s) => s && {
      kind: s.kind, url: s.url, infoHash: s.infoHash, seeders: s.seeders, size: s.size, title: s.title, indexer: s.indexer,
      files: s.files, fit: x.fit, format: musicFormat(x.rel.title ?? ''), score: Math.round(x.score),
    }).catch(() => null);
    // Copies whose link is already known go out at once; the others need a visit to their site first.
    const ready = l.filter((x) => x.rel.usenet || x.rel.infoHash || x.rel.magnetUrl?.startsWith('magnet:'));
    const later = l.filter((x) => !ready.includes(x)).slice(0, 6);
    const out = (xs) => writes.push(Promise.all(xs.map(one)).then((r) => { r = r.filter(Boolean); if (r.length && alive()) write(r); }));
    if (ready.length) out(ready);
    for (const x of later) out([x]);
  };
  const onBatch = (rels) => take(rels, artist, album);
  const who = plainName(artist).split(/\s*(?:,|&| x | feat\.? | ft\.? | with )\s*/i)[0].trim() || artist;
  const ask = (q, got = onBatch) => musicSearch(uncensor(q).replace(/[’'`]/g, '').replace(/[^\p{L}\p{N}$]+/gu, ' ').trim(), got, alive, fast);
  const t = plainName(title), al = plainName(album);
  const self = al.toLowerCase() === who.toLowerCase();
  const single = !al || al.toLowerCase() === t.toLowerCase();
  const first = single ? ask(who + ' ' + t) : ask(self ? who + ' ' + who : who + ' ' + al);
  // In a hurry (you tapped the song): ask for the song and the album at the same time.
  if (fast) await Promise.all([first, single ? null : ask(who + ' ' + t), ask(who + ' discography')]);
  else await first;
  if ((small < 1 || wide) && alive() && !single && !fast) await ask(who + ' ' + t);
  // Nothing small yet: the same song is often on a single, an EP or a soundtrack too.
  if ((small < 1 || wide) && alive() && t) {
    for (const x of await otherPlaces(who, title, album, fast)) {
      if (!alive() || (small > 1 && !wide)) break;
      await ask((x.artist ? who + ' ' : '') + x.album, (rels) => take(rels, x.artist && artist, x.album));
    }
  }
  if (good < 2 && alive()) await ask(who + ' discography');
  if ((good < 1 || (small < 1 && wide)) && alive()) await ask(who);
  // Still nothing small: maybe it's on another album of theirs. TorBox knows what's in a download before it's fetched.
  let inside = 0;
  if ((small < 1 || wide) && alive() && torboxKey()) {
    for (const x of await lookInside(who, title, album, [...seen.values()].filter((rel) => !sent.has(keyOf(rel)) || wide), base, fast).catch((e) => { console.error(new Date().toISOString(), 'music: could not look inside:', e.message); return []; })) {
      inside++;
      good++;
      small++;
      if (alive()) write([x]);
    }
  }
  await Promise.all(writes);
  console.error(new Date().toISOString(), 'music', JSON.stringify(artist + ' - ' + title), 'copies', sent.size, 'good', good, 'small', small, ...(inside ? ['found inside', inside] : []));
}

// Is a release by this artist, whatever it's called?
function byThem(rel, artist) {
  const raw = decodeEntities(rel.title ?? '').trim().replace(/ {2,}/g, ' - ');
  if (NOT_MUSIC.test(raw.replace(/[_.]+/g, ' ')) || /^\W*(va|various)\b/i.test(raw) || lacksThe(raw, artist)) return false;
  const parts = nameParts(raw.replace(/\./g, /\s/.test(raw) ? '.' : '_')), w = parts.map((x) => x[0]), who = musicWords(artist);
  for (let i = 0; i + who.length <= w.length; i++) {
    if (!who.every((x, k) => w[i + k] === x)) continue;
    const e = i + who.length, starts = i === 0 || parts[i - 1][1] !== parts[i][1] || /^\d+$/.test(w[i - 1]);
    if (starts && (e >= w.length || parts[e][1] !== parts[e - 1][1] || SAYS_WHAT.test(w[e]) || (who.length > 1 && i === 0))) return true;
  }
  return false;
}

// Albums by the artist that don't say the song is on them: their list of files does.
const insideKept = new Map(); // hash -> files
const lookedIn = new Map(); // song -> { at, out, full }: the same albums aren't gone through again and again
const quietUntil = new Map(); // hash -> until when TorBox isn't asked about it again: it couldn't tell
// The list is kept for whoever asks next, and they may have reached this computer another way: at home, away, or the line itself.
const reachedBy = (l, base) => l.map((x) => {
  const at = x.url?.indexOf('/' + ADDON_TOKEN + '/') ?? -1;
  return at < 0 ? x : { ...x, url: base + x.url.slice(at + ADDON_TOKEN.length + 2) };
});
async function lookInside(artist, title, album, rels, base, fast) {
  const k = musicWords(artist).join(' ') + '|' + musicWords(plainName(title)).join(' '), had = lookedIn.get(k);
  if (had && (had.full || fast) && Date.now() - had.at < 3 * 3600e3) {
    const out = await had.out;
    if (out.every((x) => !isDead(x.infoHash))) return reachedBy(out, base);
  }
  const out = lookInsideNow(artist, title, album, rels, base, fast);
  lookedIn.set(k, { at: Date.now(), out, full: !fast });
  out.catch(() => lookedIn.delete(k));
  while (lookedIn.size > 1000) lookedIn.delete(lookedIn.keys().next().value);
  return out;
}
async function lookInsideNow(artist, title, album, rels, base, fast) {
  const until = Date.now() + (fast ? 10000 : 90000); // somebody waiting for the song doesn't wait for this
  const s = { artist, title, album: album ?? '', ms: 0 }, out = [];
  const l = rels.filter((r) => !r.usenet && r.seeders > 0 && r.size > 5e6 && r.size < 1.5e9 && musicFit(r, artist, title, album) === '' && byThem(r, artist))
    .sort((a, b) => (b.seeders > 2) - (a.seeders > 2) || a.size - b.size).slice(0, 16);
  const src = (await Promise.all(l.map((r) => toSource(r, 'audiobook', base).then((x) => x?.infoHash?.length === 40 && { x, r }).catch(() => null)))).filter(Boolean)
    .filter(({ x }, i, all) => !isDead(x.infoHash) && all.findIndex((y) => y.x.infoHash === x.infoHash) === i);
  const need = src.filter(({ x }) => !insideKept.has(x.infoHash));
  if (need.length) {
    const got = await torbox('/torrents/checkcached?format=list&list_files=true&hash=' + need.map(({ x }) => x.infoHash).join(',')).catch(() => []);
    for (const g of Array.isArray(got) ? got : Object.values(got ?? {})) if (g?.files?.length) insideKept.set(String(g.hash ?? '').toLowerCase(), g.files);
  }
  const why = { silent: 0, nofiles: 0 };
  for (let i = 0; i < src.length && out.length < 4 && Date.now() < until; i += 4) {
    await Promise.all(src.slice(i, i + 4).map(async ({ x, r }) => {
      if (!insideKept.has(x.infoHash)) {
        if ((quietUntil.get(x.infoHash) ?? 0) > Date.now()) { why.silent++; return; }
        const live = await sharedBy(x.infoHash, x.kind === 'magnet' ? x.url : '');
        if (live?.seeds === 0) { why.dead = (why.dead ?? 0) + 1; line.dead.set(x.infoHash, Date.now()); return; }
        if (!live) { why.silent++; quietUntil.set(x.infoHash, Date.now() + 6 * 3600e3); return; }
        if (!live.files.length) why.nofiles++;
        insideKept.set(x.infoHash, live.files);
      }
      if (hasSong(s, insideKept.get(x.infoHash), r.title ?? '')) out.push({ kind: x.kind, url: x.url, infoHash: x.infoHash, seeders: x.seeders, size: x.size, title: x.title, indexer: x.indexer, files: x.files, fit: 'album', format: musicFormat(r.title ?? ''), score: Math.round(musicScore(r, 'album')) });
    }));
  }
  while (quietUntil.size > 3000) quietUntil.delete(quietUntil.keys().next().value);
  while (insideKept.size > 1500) insideKept.delete(insideKept.keys().next().value);
  if (l.length) console.error(new Date().toISOString(), 'music', JSON.stringify(artist + ' - ' + title), out.length ? 'is inside ' + JSON.stringify(out.map((x) => x.title.slice(0, 80))) : 'is not inside', l.length, 'albums,', src.length, 'readable', JSON.stringify(why), askedWhy.slice(0, 120), JSON.stringify(src.slice(0, 6).map(({ x }) => [x.title.slice(0, 50), (insideKept.get(x.infoHash) ?? []).length])));
  return out;
}

// ---------- why wasn't it found? ----------
//
// Put [{ "artist", "title", "album", "ask": [] }] in check-songs.json: every site is asked, and song-check.json then says what
// they have and what each release was taken for ('' is "not this song"). Names only, no links.
const CHECK_FILE = new URL('./check-songs.json', import.meta.url), CHECKED_FILE = new URL('./song-check.json', import.meta.url);
async function checkSongs() {
  let l;
  try { l = JSON.parse(fs.readFileSync(CHECK_FILE, 'utf8')); fs.unlinkSync(CHECK_FILE); } catch (_) { return; }
  const out = [];
  const one = async (s) => {
    const who = plainName(s.artist).split(/\s*(?:,|&| x | feat\.? | ft\.? | with )\s*/i)[0].trim() || s.artist;
    const asked = {}, seen = new Map();
    for (const q of [who + ' ' + plainName(s.title), who + ' ' + (s.album ? plainName(s.album) : 'discography'), who, ...(s.ask ?? [])]) {
      const rels = [];
      await musicSearch(uncensor(q).replace(/[’'`]/g, '').replace(/[^\p{L}\p{N}$]+/gu, ' ').trim(), (r) => rels.push(...r)).catch(() => {});
      asked[q] = rels.length;
      for (const r of rels) seen.set(keyOf(r), r);
    }
    const rows = [...seen.values()].map((r) => [String(r.title ?? '').slice(0, 110), musicFit(r, who, s.title, s.album ?? ''), r.usenet ? 'usenet' : (r.seeders ?? 0) + ' sharing', Math.round((r.size ?? 0) / 1e6) + ' MB', String(r.indexer ?? '').slice(0, 24)]);
    const got = [];
    await streamMusic(s.artist, s.title, s.album ?? '', 'http://127.0.0.1:' + PORT + '/' + ADDON_TOKEN + '/', false, (l) => got.push(...l.map((x) => [x.title.slice(0, 100), x.fit, x.kind === 'nzb' ? 'usenet' : (x.seeders ?? 0) + ' sharing'])), () => true).catch(() => {});
    out.push({ song: s.artist + ' - ' + s.title, real: await realArtist(s.artist, s.title), album: s.album, got, asked, taken: rows.filter((r) => r[1]), not: rows.filter((r) => !r[1]).slice(0, 60) });
    fs.writeFileSync(CHECKED_FILE, JSON.stringify({ done: out.length, of: l.length, songs: out }));
  };
  const next = [...l];
  await Promise.all([0, 1, 2].map(async () => { for (let s; (s = next.shift()); ) await one(s).catch((e) => console.error('check:', e.message)); }));
}
setInterval(() => checkSongs().catch(() => {}), 15000);

// ---------- fetching music while the phone sleeps ----------
//
// The phone hands over songs TorBox doesn't have ready (POST music-line.json) and this PC works through them: find a copy,
// have TorBox fetch it, try another when it's stuck. The phone only reads how far along it is (GET music-line.json).
// Off until a TorBox key is put in torbox-key.txt ("Add TorBox key.cmd"); the key goes nowhere but TorBox.

const TORBOX = env('TORBOX_BASE', 'https://api.torbox.app/v1/api').replace(/\/+$/, '');
const TORBOX_MS = Number(env('TORBOX_MS', '30000'));
const NOBODY_MS = Number(env('NOBODY_MS', '90000'));
const LINE_MS = Number(env('LINE_MS', '10000'));
const KEY_FILE = new URL('./torbox-key.txt', import.meta.url);
const PHONE_FILE = new URL('./phone-status.json', import.meta.url); // what the app is waiting for and what went wrong there
const LINE_FILE = env('LINE_FILE') || new URL('./music-line.json', import.meta.url);
function torboxKey() {
  if (env('TORBOX_API_KEY')) return env('TORBOX_API_KEY');
  try { return fs.readFileSync(KEY_FILE, 'utf8').replace(/[^\x21-\x7e]/g, ''); } catch (_) { return ''; }
}

// song id -> { id, title, artist, album, ms, state: wait|get|ready|none, at, dls: [{kind,id,key,at,last,moved,mine}], bad: [], tries, until, kind, dl }
// a download also has: size, seeds, site, fit, more (how many other small copies there are)
const line = { songs: new Map(), adds: [], paused: false, fullUntil: 0, dead: new Map() }; // dead: copy -> when nobody turned out to share it
const DEAD_MS = 7 * 86400e3;
const START_MS = Number(env('START_MS', '90000'));
// One that really came in for a part has people behind it, also when nobody happens to be there right now.
const wentOnce = (k) => !!k && (Date.now() - (learned.went[k] ?? 0) < DEAD_MS || [...line.songs.values()].some((s) => (s.slow ?? []).includes(k)));
const isDead = (k) => Date.now() - (line.dead.get(k) ?? 0) < DEAD_MS && !wentOnce(k);
try {
  const j = JSON.parse(fs.readFileSync(LINE_FILE, 'utf8'));
  for (const s of j.songs) line.songs.set(s.id, s);
  for (const s of j.songs) for (const d of s.dls ?? []) { d.at = Math.min(d.at, Date.now()); d.moved = Math.min(d.moved, Date.now()); }
  // Before this version "(Radio Edit)" or "This / That" in a title made good copies look wrong: those get another chance.
  if (!(j.v >= 2)) for (const s of j.songs) {
    s.bad = [];
    s.slow = [];
    s.tries = 0;
    if (s.state === 'none') s.state = 'wait';
  }
  // Given up on while a good copy was left.
  if (!(j.v >= 3)) for (const s of j.songs) if (s.state === 'none' && (s.slow ?? []).length) { s.state = 'wait'; s.tries = 0; s.until = 0; s.at = 0; s.rankAt = Date.now(); s.bad = s.bad.filter((k) => !s.slow.includes(k)); }
  line.adds = j.adds ?? [];
  line.paused = j.paused === true;
  Object.assign(learned.speeds, j.speeds);
  Object.assign(learned.sites, j.sites);
  for (const [k, m] of Object.entries(j.rest ?? {})) musicMiss.set(k, m);
  learned.rest = j.rest ?? {};
  Object.assign(learned.odds, j.odds);
  Object.assign(learned.names, j.names);
  learned.went = Object.fromEntries(Object.entries(j.went ?? {}).filter(([, t]) => Date.now() - t < DEAD_MS).slice(-400));
  line.dead = new Map((j.dead ?? []).filter(([, t]) => Date.now() - t < DEAD_MS));
} catch (_) {}
let lineSave = null;
const lineText = () => JSON.stringify({ v: 3, songs: [...line.songs.values()], adds: line.adds, paused: line.paused, dead: [...line.dead].slice(-1500), ...learned });
function saveLine() {
  lineSave ??= setTimeout(() => {
    lineSave = null;
    fs.promises.writeFile(LINE_FILE, lineText()).catch(() => {});
  }, 1500);
}
var saveLineNow = () => { try { fs.writeFileSync(LINE_FILE, lineText()); } catch (_) {} };

function readJson(req) {
  return new Promise((ok, no) => {
    const parts = [];
    let n = 0;
    req.on('data', (d) => { n += d.length; if (n > 3e6) { no(new Error('too much')); req.destroy(); } else parts.push(d); });
    req.on('end', () => { try { ok(JSON.parse(Buffer.concat(parts).toString('utf8') || '{}')); } catch (e) { no(e); } });
    req.on('error', no);
  });
}

function changeLine(j) {
  const text = (v) => (typeof v === 'string' ? v.slice(0, 300) : '');
  for (const x of Array.isArray(j.add) ? j.add.slice(0, 3000) : []) {
    const id = text(x?.id), had = line.songs.get(id);
    if (!id || !text(x.title) || !text(x.artist) || (had && had.state !== 'none' && had.state !== 'ready')) continue;
    line.songs.set(id, { id, title: text(x.title), artist: text(x.artist), album: text(x.album), ms: Number(x.ms) || 0, state: 'wait', at: Date.now(), dls: [], bad: [], tries: 0, until: 0 });
  }
  // rank 1: what's playing now and what comes after it; 2: a band you're looking at. Those go before a long playlist.
  if (j.rank === 1 || j.rank === 2) for (const id of [...(j.add ?? []).map((x) => x?.id), ...(j.first ?? [])]) {
    const s = line.songs.get(id);
    if (s && s.state === 'wait') { s.rank = Math.min(j.rank, s.rank ?? 9); s.rankAt = Date.now(); }
  }
  // Copies the phone found to be wrong, or that don't play.
  for (const [id, l] of Object.entries(j.bad ?? {})) {
    const s = line.songs.get(id);
    if (s && Array.isArray(l)) s.bad = [...new Set([...s.bad, ...l.map(text).filter(Boolean)])].slice(-60);
  }
  if (j.rank === 0) for (const x of j.add ?? []) if (line.songs.has(x?.id)) { const s = line.songs.get(x.id); s.at = 0; s.rankAt = Date.now(); s.until = 0; }
  if (j.phone && typeof j.phone === 'object') fs.promises.writeFile(PHONE_FILE, JSON.stringify({ at: new Date().toISOString(), ...j.phone }, null, 1).slice(0, 300000)).catch(() => {});
  if ((j.rank ?? 9) < 2) usedAt = Date.now();
  if ((j.rank ?? 9) < 2) setTimeout(() => workLine().catch(() => {}), 50); // somebody is waiting for it
  for (const id of Array.isArray(j.remove) ? j.remove : []) line.songs.delete(id); // what TorBox is already fetching still comes in
  // Taken out by you: what's still on its way for it stops too, unless another song waits for the same download.
  for (const id of Array.isArray(j.drop) ? j.drop : []) {
    const s = line.songs.get(id);
    line.songs.delete(id);
    for (const d of s?.dls ?? []) dropDownload(d).catch(() => {});
  }
  if (typeof j.top === 'string' && line.songs.has(j.top)) line.songs.get(j.top).at = 0;
  if (typeof j.paused === 'boolean') line.paused = j.paused;
  saveLine();
}

const lineStatus = () => ({
  key: !!torboxKey(), paused: line.paused, full: line.fullUntil > Date.now(),
  songs: Object.fromEntries([...line.songs.values()].map((s) => [s.id, [s.state, Math.max(0, ...s.dls.map((d) => d.last)), s.kind ?? '', s.dl ?? 0, s.got ?? '', s.file ?? null, s.state === 'none' ? s.why ?? '' : '']])),
});

// Which file inside a download is the song (the same rules as the app's): 0 is not it, 1 is exactly it.
const VERSIONS = new Set('live acoustic remix instrumental karaoke demo cover commentary acapella sped slowed nightcore rehearsal unplugged mashup tribute reverb 8d bootleg medley remake stripped orchestral lullaby ringtone'.split(' '));
const NOISE = new Set('maxi cdm cds track cd disc explicit album version remaster remastered original mix web mp3 flac m4a official audio kbps 320 by single bonus deluxe edition hq prod radio edit main dirty clean lp ep rip vbr v0 feat ft featuring with cbr lyrics lame promo ost soundtrack cdrip 24bit 16bit itunes'.split(' '));

// The ways a title may be written: without "(Radio Edit)" and the like, and, only when it's written exactly so, without
// what's in brackets or as one side of "This / That". The first is the title itself.
const EDIT = '(?:radio|single|album|main|explicit|clean|original|dirty)[ -](?:edit|version|mix)';
function titleWays(title) {
  const core = plainName(title).replace(new RegExp('\\s*[([][^)\\]]*\\b' + EDIT + '\\b[^)\\]]*[)\\]]', 'gi'), '').replace(new RegExp('\\s+-\\s+' + EDIT + '\\b.*$', 'i'), '').trim();
  const words = (x) => musicWords(x).filter((w) => !VERSIONS.has(w) && w !== 'version');
  const out = [words(core || title)];
  const add = (x) => { const w = words(x); if (w.length && !out.some((y) => y.join(' ') === w.join(' '))) out.push(w); };
  add(core.replace(/[([][^)\]]*[)\]]/g, ' '));
  const sides = core.split(/\s+\/\s+/);
  if (sides.length > 1) sides.forEach(add);
  return out[0].length ? out : [musicWords(title), ...out.slice(1)].filter((w) => w.length);
}

// A file name in its parts: "07 - Band Six - Sixer (Live)" is 07, Band Six, Sixer and Live. Words with the part they're in.
function nameParts(base) {
  const spaced = /\s/.test(base.trim());
  const parts = spaced
    ? base.replace(/^\s*(?:cd|disc)?\s*\d{1,3}(?:[-.]\d{1,3})?\s*[.)\-_]+\s*/i, '').split(/\s+[-–—~|]+\s+|_-_|[()[\]{}]/)
    : base.split(/[-–—()[\]{}]+/);
  return parts.flatMap((p, k) => musicWords(p.replace(/_/g, ' ')).map((w) => [w, k]));
}

// release: the download's own name, when it's known.
function fileFit(s, path, release = '') {
  const dirs = path.replace(/\\/g, '/').split('/'), base = dirs.pop().replace(/\.[^.]{2,4}$/, '');
  const all = nameParts(base), name = all.map((x) => x[0]), folder = musicWords(dirs.join(' ').replace(/_/g, ' '));
  const full = new Set(musicWords(s.title)), ways = titleWays(s.title);
  const who = musicWords(plainName(s.artist).split(/\s*(?:,|;| x | feat\.? | ft\.? )\s*/i)[0]);
  const mine = new Set([...musicWords(s.artist), musicWords(s.artist).join(''), who.join(''), ...musicWords(s.album), ...full]);
  const other = (w) => !/^\d+$/.test(w) && !mine.has(w) && !NOISE.has(w);
  let best = 0;
  for (const [n, want] of ways.entries()) {
    let at = inOrder(name, want), len = want.length, cut = false;
    if (at < 0) {
      const joined = want.join('');
      for (let i = 0; joined.length > 4 && i < name.length && at < 0; i++) {
        let w = '';
        for (let k = i; k < name.length && w.length < joined.length; k++) {
          w += name[k];
          if (w === joined) { at = i; len = k - i + 1; }
        }
      }
    }
    // A very long title is often cut off in a file name.
    if (at < 0 && !n && want.length >= 7) {
      const i = inOrder(name, want.slice(0, 5));
      let k = 5;
      while (i >= 0 && k < want.length && name[i + k] === want[k]) k++;
      if (i >= 0 && (i + k === name.length || want[k]?.startsWith(name[i + k]) || all[i + k][1] !== all[i + k - 1][1])) { at = i; len = Math.min(k, name.length - i); cut = true; }
    }
    if (at < 0) continue;
    const inside = new Set(all.slice(at, at + len).map((x) => x[1]));
    const left = all.filter((_, i) => i < at || i >= at + len);
    if (left.some(([w]) => VERSIONS.has(w) && !full.has(w))) continue; // someone else's version, or another take of it
    const feat = left.findIndex(([w]) => w === 'feat' || w === 'ft' || w === 'featuring');
    const rest = (feat < 0 ? left : left.slice(0, feat)).filter(([w]) => other(w));
    // More words right around the title make it another song: "Stay" isn't "Stay With Me".
    const near = cut ? [] : rest.filter(([, k]) => inside.has(k)), far = rest.length - near.length;
    if (near.length && (n || want.length <= 2 || near.length >= want.length || near.length > 2)) continue;
    if (far > 4 || (want.join('').length <= 4 && far > 1)) continue;
    let v = 1 - 0.13 * rest.length - (n ? 0.04 : 0) - (cut ? 0.1 : 0);
    // On something by several artists, a name that isn't this artist's is somebody else's song with the same title.
    const known = [...name, '|', ...folder, '|', ...musicWords(release)];
    if (release && who.length && inOrder(known, who) < 0 && !known.join('').includes(who.join(''))) {
      if (far) continue;
      v -= 0.15;
    }
    best = Math.max(best, v);
  }
  if (!best) return 0;
  const asked = [...full].filter((w) => VERSIONS.has(w));
  if (asked.length && !asked.every((w) => name.includes(w) || folder.includes(w) || musicWords(release).includes(w))) return 0;
  if (folder.some((w) => ['live', 'karaoke', 'tribute', 'instrumentals'].includes(w) && !full.has(w) && !mine.has(w))) best *= 0.55;
  if (inOrder(folder, musicWords(plainName(s.album))) >= 0) best += 0.06;
  return best;
}
function hasSong(s, files, release = '') {
  return files.some((f) => {
    const n = f.name ?? f.short_name ?? '';
    if (!/\.(mp3|m4a|flac|aac|wav)$/i.test(n) || /(^|\/)(sample|\._)/i.test(n)) return false;
    const kbps = s.ms > 0 && f.size > 0 ? f.size * 8 / s.ms : 200;
    return kbps > 40 && kbps < 12000 && fileFit(s, n, release) >= 0.45;
  });
}

class Full extends Error {}
async function torbox(path, opts = {}) {
  const r = await fetch(TORBOX + path, { ...opts, headers: { Authorization: 'Bearer ' + torboxKey(), ...(opts.headers ?? {}) }, signal: AbortSignal.timeout(TORBOX_MS) });
  const j = await r.json().catch(() => ({}));
  if (r.status === 429 || /download limit|cooldown|too many|rate limit/i.test(j.detail ?? '')) throw new Full(j.detail || 'TorBox is busy');
  if (r.status >= 400 || j.success === false) throw new Error(j.detail || 'TorBox HTTP ' + r.status);
  return j.data;
}

const isDone = (d) => d.download_finished === true || d.download_present === true;
let boxAt = 0;
let box = new Map(); // 'kind:id' -> what TorBox says about it
async function readBox() {
  const now = new Map();
  for (const kind of ['torrents', 'usenet']) {
    for (const d of (await torbox('/' + kind + '/mylist?bypass_cache=true')) ?? []) now.set(kind + ':' + d.id, { ...d, kind });
  }
  box = now;
  boxAt = Date.now();
}
const busyBox = () => [...box.values()].filter((d) => !isDone(d) && d.active !== false).length;

// Only for a download this addon started itself and that never finished.
async function dropDownload(d) {
  const x = box.get(d.kind + ':' + d.id);
  if (!d.mine || !x || isDone(x)) return;
  if ([...line.songs.values()].some((s) => s.dls.some((y) => y !== d && y.kind === d.kind && y.id === d.id))) return; // another song waits for it
  try {
    const usenet = d.kind === 'usenet';
    await torbox('/' + d.kind + (usenet ? '/controlusenetdownload' : '/controltorrent'), {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ [usenet ? 'usenet_id' : 'torrent_id']: d.id, operation: 'delete' }),
    });
    box.delete(d.kind + ':' + d.id);
  } catch (e) {
    console.error(new Date().toISOString(), 'line: could not cancel a stuck download:', e.message);
  }
}

const copyKey = (c) => c.infoHash || (c.kind + '|' + c.title + '|' + c.size).toLowerCase();
const leadOf = (s) => musicWords(s.artist.split(/\s*(?:,|;| x | feat\.? | ft\.? )\s*/i)[0]).join(' ');

// How many people share a copy and how big it is, asked of TorBox before it's added. Null when it can't tell.
async function sharedBy(hash, magnet = '') {
  const read = (d) => (typeof d?.seeds === 'number' ? { seeds: d.seeds, size: d.size > 0 ? d.size : 0, files: Array.isArray(d.files) ? d.files : [] } : null);
  // With the whole link TorBox knows where to ask, not just what for.
  if (magnet) {
    const form = new FormData();
    form.set('magnet', magnet);
    form.set('timeout', '15');
    try { const x = read(await torbox('/torrents/torrentinfo', { method: 'POST', body: form })); if (x) return x; } catch (e) { if (e instanceof Full) throw e; askedWhy = e.message; }
  }
  try {
    const d = await torbox('/torrents/torrentinfo?timeout=10&hash=' + hash);
    return typeof d?.seeds === 'number' ? { seeds: d.seeds, size: d.size > 0 ? d.size : 0, files: Array.isArray(d.files) ? d.files : [] } : null;
  } catch (e) {
    if (e instanceof Full) throw e;
    return null;
  }
}

const about = (c, live) => ({ nzb: c.kind === 'nzb', seeds: live?.seeds ?? c.seeders ?? 0, size: live?.size || c.size, fit: c.fit, format: c.format, site: c.indexer });
const secsOf = (c, live) => takes(about(c, live), !!live);

// The copy that would be in first, of the ones that are really being shared. { c, secs, seeds, size }, or null.
// One TorBox can't tell about only wins when nothing better is certain.
// Its files are known and none of them can be the song: a zip, a video, another album.
let askedWhy = '';
const wontHave = (s, live, c) => live?.files?.length > 0 && !hasSong(s, live.files, c.title) && !live.files.some((f) => isSong(f) && sayNothing(f.name ?? f.short_name ?? ''));
async function firstIn(s, l, max) {
  // Copies nobody turned out to share: from here on only ones with more people behind them, as long as there are any.
  const least = (s.nobody ?? 0) > 1 ? 4 : (s.nobody ?? 0) > 0 ? 2 : 1;
  l = l.filter((c) => !(c.size > max)).sort((a, b) => secsOf(a) - secsOf(b));
  let maybe = null;
  for (let i = 0; i < Math.min(l.length, 18); i += 6) {
    const got = await Promise.all(l.slice(i, i + 6).map(async (c) => {
      if (c.kind === 'nzb') return { c, sure: true };
      const live = c.infoHash?.length === 40 ? await sharedBy(c.infoHash) : null;
      if (live?.seeds === 0 && wentOnce(copyKey(c))) return { c, live: { seeds: 1, size: live.size }, sure: true };
      if (live?.seeds === 0) { line.dead.set(copyKey(c), Date.now()); return null; }
      if (wontHave(s, live, c)) { s.bad.push(copyKey(c)); return null; }
      return live?.size > max ? null : { c, live, sure: !!live };
    }));
    const all = got.filter(Boolean).map((x) => ({ ...x, ...about(x.c, x.live), secs: secsOf(x.c, x.live) })).sort((a, b) => a.secs - b.secs);
    const sure = all.find((x) => x.sure && (x.nzb || x.seeds >= least));
    if (sure) return sure;
    maybe ??= all.find((x) => x.sure) ?? all[0] ?? null;
  }
  return maybe;
}

// TorBox took too long to say so, but it may have started the download all the same: then that's the one.
async function startedAnyway(c, before) {
  const name = musicWords(c.title).join(' ');
  for (let i = 0; i < 3; i++) {
    await new Promise((ok) => setTimeout(ok, SOON_MS));
    try {
      await readBox();
      for (const [k, x] of box) {
        if (before.has(k)) continue;
        if (c.kind === 'nzb' ? x.kind === 'usenet' && musicWords(x.name).join(' ') === name : x.kind === 'torrents' && String(x.hash ?? '').toLowerCase() === c.infoHash) return { kind: x.kind, id: x.id };
      }
    } catch (_) {}
  }
  return null;
}
const SOON_MS = Number(env('SOON_MS', '4000'));
// The connection, or TorBox being slow: says nothing about the copy.
const lostTouch = (e) => /abort|timeout|fetch failed|ECONN|ENOTFOUND|EAI_AGAIN|network|socket|TorBox HTTP 5/i.test((e?.name ?? '') + ' ' + (e?.message ?? e) + ' ' + (e?.cause?.code ?? ''));

async function sendCopy(c, onlyCached, before = null) {
  const usenet = c.kind === 'nzb', form = new FormData();
  if (c.kind === 'magnet') form.set('magnet', c.url);
  else {
    const r = await fetch(c.url, { signal: AbortSignal.timeout(30000) });
    if (!r.ok) throw Object.assign(new Error('the copy could not be read: HTTP ' + r.status), { bad: r.status < 500 });
    const name = c.title.replace(/[^\w .()-]+/g, ' ').trim() || 'music';
    form.set('name', name);
    form.set('file', new Blob([Buffer.from(await r.arrayBuffer())]), name + (usenet ? '.nzb' : '.torrent'));
  }
  if (!usenet) form.set('seed', '3');
  form.set('allow_zip', 'false');
  if (onlyCached) form.set('add_only_if_cached', 'true');
  let d;
  try {
    d = await torbox(usenet ? '/usenet/createusenetdownload' : '/torrents/createtorrent', { method: 'POST', body: form });
  } catch (e) {
    const got = before && lostTouch(e) ? await startedAnyway(c, before) : null;
    if (got) return got;
    throw e;
  }
  if (d?.queued_id && !d.torrent_id && !d.usenetdownload_id) {
    // Every spot is taken: TorBox put it in a queue that it never starts by itself. Out again, and later once more.
    await torbox('/queued/controlqueued', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ queued_id: d.queued_id, operation: 'delete' }) }).catch(() => {});
    throw new Full('no free spot in TorBox');
  }
  const id = Number(d?.torrent_id ?? d?.usenetdownload_id ?? d?.id);
  if (!id) throw new Error('TorBox gave no number');
  return { kind: usenet ? 'usenet' : 'torrents', id };
}

// The song, but another cut of it: a radio edit of 2:45 for the 3:41 you picked. Kept aside while a closer one is looked for.
const farOff = (s, f) => s.ms > 0 && f?.ms > 0 && Math.abs(f.ms - s.ms) > Math.max(20000, s.ms * 0.1);
const NEAR_MS = Number(env('NEAR_MS', '900000'));
function keepNear(s, x, f, facts) {
  const off = Math.abs(facts.ms - s.ms);
  if (s.near && s.near.off <= off) return;
  s.near = { kind: x.kind, id: x.id, file: { id: f.id, name: f.name ?? f.short_name ?? '', size: f.size ?? 0 }, off, at: s.near?.at ?? Date.now() };
  console.error(new Date().toISOString(), 'line', JSON.stringify(s.artist + ' - ' + s.title), 'has another cut of', Math.round(facts.ms / 1000) + ' s instead of', Math.round(s.ms / 1000) + ' s, looking for a closer one');
}
// Nothing closer turned up: then that one it is.
function takeNear(s) {
  const n = s.near, x = n && box.get(n.kind + ':' + n.id);
  if (!x || !isDone(x)) return false;
  finish(s, n.kind, n.id, undefined, n.file);
  return true;
}

function finish(s, kind, id, key, file) {
  delete s.near;
  s.state = 'ready';
  s.kind = kind;
  s.dl = id;
  s.got = key ?? s.dls.find((d) => d.kind === kind && d.id === id)?.key ?? box.get(kind + ':' + id)?.hash?.toLowerCase?.() ?? '';
  s.file = file ? [file.id, String(file.name ?? file.short_name ?? ''), file.size ?? 0] : null;
  s.dls = [];
  s.at = Date.now();
  console.error(new Date().toISOString(), 'line', JSON.stringify(s.artist + ' - ' + s.title), 'is ready:', JSON.stringify((s.file?.[1] ?? '').slice(-90)));
}

// ---- which file is it, really ----
//
// The name of a file is a good hint, but some albums only have "01.mp3", and some files are named after a song they aren't.
// So the file itself is asked: what's written in it (title, artist, how long) settles it, before the phone ever hears of it.

const be = (b, at, n) => { let v = 0; for (let i = 0; i < n; i++) v = v * 256 + (b[at + i] ?? 0); return v; };
const str = (b, at, n) => b.subarray(at, at + n).toString('latin1');
function tagText(b) {
  if (!b.length) return '';
  const e = b[0], t = b.subarray(1);
  const two = (x, little) => { const c = Buffer.from(x.subarray(0, x.length & ~1)); if (!little) c.swap16(); return c.toString('utf16le'); };
  const s = e === 1 ? (t[0] === 0xfe && t[1] === 0xff ? two(t.subarray(2), false) : two(t[0] === 0xff ? t.subarray(2) : t, true)) : e === 2 ? two(t, false) : t.toString(e === 3 ? 'utf8' : 'latin1');
  return (s.split('\0').find((x) => x.trim()) ?? '').trim();
}
function readFacts(b, size) {
  const f = { title: '', artist: '', album: '', ms: 0 };
  if (b.length < 200) return null;
  if (str(b, 0, 4) === 'fLaC') {
    for (let i = 4; i + 4 <= b.length;) {
      const kind = b[i] & 127, last = b[i] & 128, n = be(b, i + 1, 3), at = i + 4;
      if (kind === 0) { const rate = be(b, at + 10, 3) >> 4; if (rate) f.ms = Math.round(((b[at + 13] & 15) * 4294967296 + be(b, at + 14, 4)) * 1000 / rate); }
      if (kind === 4 && at + n <= b.length) {
        let p = at + 4 + b.readUInt32LE(at);
        const c = p + 4 <= at + n ? b.readUInt32LE(p) : 0;
        p += 4;
        for (let k = 0; k < c && p + 4 <= at + n; k++) {
          const len = b.readUInt32LE(p), x = b.subarray(p + 4, p + 4 + len).toString('utf8'), eq = x.indexOf('=');
          const name = x.slice(0, eq).toUpperCase(), v = x.slice(eq + 1).trim();
          if (name === 'TITLE') f.title ||= v; else if (name === 'ARTIST' || name === 'ALBUMARTIST') f.artist = (f.artist + ' ' + v).trim(); else if (name === 'ALBUM') f.album ||= v;
          p += 4 + len;
        }
      }
      if (last) break;
      i = at + n;
    }
    return f;
  }
  if (str(b, 4, 4) === 'ftyp') {
    const tag = (id) => { const i = b.indexOf(Buffer.concat([Buffer.from([0xa9]), Buffer.from(id)])); if (i < 0 || str(b, i + 8, 4) !== 'data') return ''; const n = be(b, i + 4, 4) - 16; return n > 0 && n < 2000 ? b.subarray(i + 20, i + 20 + n).toString('utf8').trim() : ''; };
    const i = b.indexOf('mvhd');
    if (i > 0) { const long = b[i + 4] === 1, scale = be(b, i + (long ? 24 : 16), 4), n = be(b, i + (long ? 28 : 20), long ? 8 : 4); if (scale) f.ms = Math.round(n * 1000 / scale); }
    return { ...f, title: tag('nam'), artist: tag('ART'), album: tag('alb'), ms: f.ms > 20000 ? f.ms : 0 };
  }
  let at = 0;
  if (str(b, 0, 3) === 'ID3') {
    at = 10 + ((b[6] & 127) << 21 | (b[7] & 127) << 14 | (b[8] & 127) << 7 | (b[9] & 127));
    const old = b[3] < 3, end = Math.min(at, b.length);
    for (let i = 10; i + (old ? 6 : 10) < end;) {
      const id = str(b, i, old ? 3 : 4);
      if (!/^[A-Z0-9]+$/.test(id)) break;
      const n = old ? be(b, i + 3, 3) : b[3] >= 4 ? ((b[i + 4] & 127) << 21 | (b[i + 5] & 127) << 14 | (b[i + 6] & 127) << 7 | (b[i + 7] & 127)) : be(b, i + 4, 4);
      const from = i + (old ? 6 : 10);
      if (n <= 0 || n > 16e6) break;
      if (from + n <= end && n < 4000) {
        const t = () => tagText(b.subarray(from, from + n));
        if (id === 'TIT2' || id === 'TT2') f.title = t();
        else if (['TPE1', 'TP1', 'TPE2', 'TP2'].includes(id)) f.artist = (f.artist + ' ' + t()).trim();
        else if (id === 'TALB' || id === 'TAL') f.album = t();
        else if (id === 'TLEN' || id === 'TLE') { const v = Number(t()); if (v > 20000) f.ms = v; }
      }
      i = from + n;
    }
  }
  f.soundAt = at;
  if (!f.ms) f.ms = mp3Ms(b.subarray(Math.min(at, b.length)), size - at);
  return f;
}
function mp3Ms(b, size) {
  const rates = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 0];
  for (let i = 0; i + 200 < b.length && i < 4000; i++) {
    if (b[i] !== 0xff || (b[i + 1] & 0xfe) !== 0xfa) continue;
    const kbps = rates[b[i + 2] >> 4], hz = [44100, 48000, 32000][b[i + 2] >> 2 & 3];
    if (!kbps || !hz) continue;
    for (let k = i + 4; k < i + 60; k++) if (['Xing', 'Info'].includes(str(b, k, 4)) && b[k + 7] & 1) return Math.round(be(b, k + 8, 4) * 1152000 / hz);
    const next = i + Math.floor(144000 * kbps / hz) + (b[i + 2] >> 1 & 1);
    return next + 2 < b.length && b[next] === 0xff && b[next + 2] >> 4 === b[i + 2] >> 4 && kbps >= 128 && size > 0 ? Math.round(size * 8 / kbps) : 0;
  }
  return 0;
}

let factsWhy = '';
const factsKept = new Map(); // download file -> what's written in it
async function factsOf(kind, dl, f) {
  const k = kind + ':' + dl + ':' + f.id;
  if (factsKept.has(k)) return factsKept.get(k);
  const u = TORBOX + '/' + kind + '/requestdl?token=' + encodeURIComponent(torboxKey()) + '&' + (kind === 'usenet' ? 'usenet_id' : 'torrent_id') + '=' + dl + '&file_id=' + f.id + '&redirect=true';
  const part = async (from, n) => {
    const r = await fetch(u, { headers: { Range: 'bytes=' + from + '-' + (from + n - 1) }, signal: AbortSignal.timeout(20000) });
    if (!r.ok) { await r.body?.cancel(); throw new Error('HTTP ' + r.status); }
    const out = [];
    let got = 0;
    for await (const x of r.body) { out.push(x); got += x.length; if (got >= n) break; }
    return Buffer.concat(out).subarray(0, n);
  };
  let facts = null;
  try {
    facts = readFacts(await part(0, 65536), f.size ?? 0);
    // A big cover picture sits before the sound: the length is behind it.
    if (facts && !facts.ms && facts.soundAt > 60000) facts.ms = mp3Ms(await part(facts.soundAt, 8192), (f.size ?? 0) - facts.soundAt);
  } catch (e) { factsWhy = e.message; return null; } // not kept: it may work next time
  // "Track 14" is no name.
  if (facts && /^\W*((audio)?track|titel|piste|pista|audio|unknown|untitled|no title)?[\s_#.-]*\d*\W*$/i.test(facts.title)) facts.title = '';
  factsKept.set(k, facts);
  while (factsKept.size > 4000) factsKept.delete(factsKept.keys().next().value);
  return facts;
}

// Does what's written in a file fit the song? -1 it's another song, 0 can't tell, 1 it is. The same rules as SongCheck in the app.
function judge(s, f, name) {
  if (!f) return 0;
  const full = new Set(musicWords(s.title)), title = musicWords(f.title), by = musicWords(f.artist);
  const known = new Set([...full, ...musicWords(s.artist), ...musicWords(s.album)]);
  if ([...by, ...musicWords(f.album)].some((w) => ['karaoke', 'tribute', 'lullaby'].includes(w) && !known.has(w))) return -1;
  if (title.some((w) => VERSIONS.has(w) && !known.has(w))) return -1;
  const off = s.ms > 0 && f.ms > 0 ? Math.abs(f.ms - s.ms) : -1;
  if (off > Math.max(60000, s.ms * 0.35)) return -1;
  const same = titleWays(s.title).some((w) => titleWays(f.title).some((x) => x.join('') === w.join('')));
  const who = musicWords(plainName(s.artist).split(/\s*(?:,|;| x | feat\.? | ft\.? )\s*/i)[0]).join(''), named = by.filter((w) => !['various', 'artists', 'unknown', 'artist', 'va'].includes(w)).join('');
  const theirs = !named || !who || named.includes(who) || who.includes(named) || musicWords(name).join('').includes(who) || musicWords(s.artist).some((w) => w.length > 2 && by.includes(w));
  if (!theirs && !(same && off >= 0 && off <= 3000)) return -1;
  if (f.title && fileFit(s, s.artist + ' - ' + f.title.replace(/[/\\]/g, ' ') + '.mp3') >= 0.45) return 1;
  const words = titleWays(s.title).flat().filter((w) => w.length > 2);
  if (f.title && title.some((w) => w.length > 2 && !/^\d+$|www|http|track/.test(w)) && off > 6000 && words.length && !words.some((w) => title.join('').includes(w))) return -1;
  return 0;
}

const isSong = (f) => { const n = f.name ?? f.short_name ?? ''; return /\.(mp3|m4a|flac|aac|wav)$/i.test(n) && !/(^|\/)(sample|\._)/i.test(n); };
// "01.mp3", "track 7.mp3" or a row of random letters: a name that says nothing.
const sayNothing = (n) => { const b = n.split(/[\\/]/).pop().replace(/\.[^.]+$/, ''); return !/\p{L}{3}/iu.test(b.replace(/track|audio|disc|side/gi, '')) || /^[a-z0-9]{16,}$/i.test(b); };

// The song's number on its album, from Apple.
const numbers = new Map();
async function trackNumber(s) {
  const k = s.artist + '|' + s.title + '|' + s.album;
  if (numbers.has(k)) return numbers.get(k);
  try {
    const found = await askApple('entity=song&limit=50&term=' + encodeURIComponent(s.artist + ' ' + plainName(s.title)));
    const t = musicWords(plainName(s.title)).join(' '), al = musicWords(plainName(s.album)).join(' ');
    const l = found.filter((x) => musicWords(plainName(x.trackName)).join(' ') === t);
    const x = l.find((x) => musicWords(plainName(x.collectionName)).join(' ') === al);
    const n = x?.trackNumber ? [x.discNumber ?? 1, x.trackNumber] : null;
    numbers.set(k, n);
    return n;
  } catch (_) { return null; }
}

// The song's file in a finished download, or null when it isn't in there.
async function identify(s, x) {
  const files = (x.files ?? []).filter(isSong), nameOf = (f) => f.name ?? f.short_name ?? '';
  const kbpsOk = (f) => { const k = s.ms > 0 && f.size > 0 ? f.size * 8 / s.ms : 200; return k > 40 && k < 12000; };
  const named = files.filter(kbpsOk).map((f) => ({ f, v: fileFit(s, nameOf(f), x.name ?? '') })).filter((c) => c.v >= 0.45)
    .sort((a, b) => (Math.abs(a.v - b.v) > 0.05 ? b.v - a.v : (a.f.size ?? 0) - (b.f.size ?? 0)));
  let maybe = null;
  for (const { f } of named.slice(0, 4)) {
    const facts = await factsOf(x.kind, x.id, f), v = judge(s, facts, nameOf(f) + ' ' + (x.name ?? ''));
    if (v >= 0 && farOff(s, facts)) keepNear(s, x, f, facts);
    else if (v > 0) return f;
    else if (v === 0) maybe ??= f;
    else console.error(new Date().toISOString(), 'line', JSON.stringify(s.title), 'is not', JSON.stringify(nameOf(f).slice(-70)), 'which says', JSON.stringify([facts.artist, facts.title, Math.round(facts.ms / 1000) + ' s']));
  }
  if (maybe) return maybe;
  // Names that say nothing: look inside each, the likely ones first.
  const blank = files.filter((f) => kbpsOk(f) && sayNothing(nameOf(f)));
  if (!blank.length) return null;
  const no = await trackNumber(s), numOf = (f) => Number(/(\d{1,2})\D*$/.exec(nameOf(f).replace(/\.[^.]+$/, ''))?.[1] ?? 0);
  blank.sort((a, b) => (no && numOf(b) === no[1] ? 1 : 0) - (no && numOf(a) === no[1] ? 1 : 0));
  let byNumber = null;
  for (let i = 0; i < Math.min(blank.length, 60); i += 5) {
    const got = await Promise.all(blank.slice(i, i + 5).map(async (f) => ({ f, facts: await factsOf(x.kind, x.id, f) })));
    for (const { f, facts } of got) {
      if (judge(s, facts, x.name ?? '') > 0) {
        if (!farOff(s, facts)) return f;
        keepNear(s, x, f, facts);
      }
      // Nothing written in it: the right number and the right length together are enough.
      if (facts && !facts.title && no && numOf(f) === no[1] && s.ms > 0 && facts.ms > 0 && Math.abs(facts.ms - s.ms) < 5000) byNumber = f;
    }
  }
  if (!byNumber) console.error(new Date().toISOString(), 'line', JSON.stringify(s.title), Math.round(s.ms / 1000) + ' s, number', JSON.stringify(no), 'not in', JSON.stringify(x.name), 'where the files say', JSON.stringify(blank.slice(0, 24).map((f) => { const k = factsKept.get(x.kind + ':' + x.id + ':' + f.id); return k ? [nameOf(f).slice(-10), k.artist.slice(0, 30), k.title.slice(0, 60), Math.round(k.ms / 1000)].join(' | ') : 'could not be read'; })), factsWhy);
  return byNumber;
}

// In TorBox already, maybe with an album fetched for another song.
async function inBox(s) {
  const who = musicWords(plainName(s.artist).split(/\s*(?:,|;| x )\s*/i)[0]);
  for (const d of box.values()) {
    if (isDone(d) && !s.bad.includes(String(d.hash ?? '').toLowerCase()) && !s.bad.includes(d.kind + ':' + d.id) && inOrder(musicWords((d.name ?? '').replace(/[_.]/g, ' ')), who) >= 0 && (hasSong(s, d.files ?? [], d.name ?? '') || (d.files ?? []).some((f) => isSong(f) && sayNothing(f.name ?? '')))) {
      const f = await identify(s, d);
      if (f) { const l = s.dls; finish(s, d.kind, d.id, undefined, f); for (const y of l) if (y.id !== d.id) await dropDownload(y); return true; }
    }
  }
  return false;
}

// One song: an instant copy if there is one, else the best one to fetch.
async function startSong(s) {
  const real = await realArtist(s.artist, s.title, s.ms);
  if (real !== s.artist) s.artist = real;
  if (await inBox(s)) return;
  const all = new Map();
  const self = 'http://127.0.0.1:' + PORT + '/' + ADDON_TOKEN + '/';
  const lead = s.artist.split(/\s*(?:,|;| x | feat\.? | ft\.? )\s*/i)[0];
  const checked = new Set();
  const refused = (c) => ((s.refused ?? {})[copyKey(c)] ?? 0) > Date.now();
  const usable = () => [...all.values()].filter((c) => !refused(c) && !s.bad.includes(copyKey(c)) && !isDead(copyKey(c)) && (c.kind === 'nzb' || c.seeders > 0) &&
    !(c.size > 0 && s.ms > 0 && c.size < s.ms * 9)); // too small for even a poor copy of the song: a ringtone
  const slow = (c) => (s.slow ?? []).includes(copyKey(c));
  const small = () => usable().filter((c) => !isHuge(c));
  let best = null, wide = false;
  for (const album of [s.album, '', 'discography', null]) {
    if (album === null) {
      // Nothing ready to use. The quickest small copy; if none of them is any good, look everywhere once more.
      best = await firstIn(s, small().filter((c) => !slow(c)), HUGE);
      if (best) break;
      wide = true;
    }
    await streamMusic(lead, s.title, album ?? s.album, self, false, (l) => { for (const c of l) if (!all.has(copyKey(c))) all.set(copyKey(c), c); }, () => true, wide);
    const ask = [...all.values()].filter((c) => c.infoHash?.length === 40 && !checked.has(c.infoHash) && !s.bad.includes(copyKey(c)));
    for (let i = 0; i < ask.length; i += 40) {
      const part = ask.slice(i, i + 40);
      part.forEach((c) => checked.add(c.infoHash));
      const ready = new Set(box.keys());
      const got = await torbox('/torrents/checkcached?format=list&list_files=true&hash=' + part.map((c) => c.infoHash).join(','));
      // The one with the best match for the song, and of equals the smallest.
      const fits = [];
      for (const g of Array.isArray(got) ? got : Object.values(got ?? {})) {
        const c = part.find((x) => x.infoHash === String(g?.hash ?? '').toLowerCase());
        const files = (g?.files ?? []).map((f) => ({ name: f.name ?? f.short_name ?? '', size: f.size }));
        if (c && hasSong(s, files, c.title)) fits.push({ c, fit: Math.max(...files.map((f) => fileFit(s, f.name, c.title))) });
      }
      fits.sort((a, b) => (Math.abs(a.fit - b.fit) > 0.08 ? b.fit - a.fit : (a.c.size ?? 0) - (b.c.size ?? 0)));
      for (const { c } of fits) {
        let d;
        try { d = await sendCopy(c, true, ready); } catch (e) {
          if (e instanceof Full || lostTouch(e)) throw e;
          continue; // refused: the next one
        }
        line.adds.push(Date.now());
        let x = null;
        for (let k = 0; k < 6 && !(x?.files ?? []).length; k++) {
          if (k) await new Promise((ok) => setTimeout(ok, 1000));
          await readBox();
          x = box.get(d.kind + ':' + d.id);
        }
        const f = (x?.files ?? []).length ? await identify(s, x) : null;
        if (f) return finish(s, d.kind, d.id, c.infoHash, f);
        s.bad.push(c.infoHash); // it had the name, but it isn't the song
      }
    }
  }
  // Another cut of it is there already: that one, unless the right one can be had soon.
  if (s.near && (!best || best.secs > (pressing(s) ? 300 : 1800) || Date.now() - s.near.at > NEAR_MS) && takeNear(s)) return;
  // A copy TorBox won't take isn't waited for: on to the next one, and that one again in half an hour.
  for (let turn = 0; turn < 4; turn++) {
    if (!best) best = await firstIn(s, small().filter((c) => !slow(c)), HUGE);
    // The slow ones from before, with more patience.
    let more = best ? small().filter((c) => !slow(c)).length - 1 : 0;
    if (!best) best = await firstIn(s, small(), HUGE);
    if (!best) {
      const huge = usable().filter(isHuge);
      // Only something big has it: after the songs that go quickly.
      if (huge.some((c) => !(c.size > TOO_BIG)) && !s.hard && !pressing(s)) {
        s.hard = true;
        if (ready().some((x) => x !== s && !x.hard)) return;
      }
      more = 0;
      best = await firstIn(s, huge, TOO_BIG);
    }
    // Nothing new that would come soon: rather one that did move before, however slowly.
    if (best && best.secs > 3600 && small().some(slow)) {
      const b = await firstIn(s, small().filter(slow), HUGE);
      if (b && b.secs < best.secs) { best = b; more = 0; }
    }
    if (!best) break;
    const c = best.c;
    const alt = Math.min(1e9, ...small().filter((y) => y !== c && !slow(y) && y.fit !== 'va').map((y) => secsOf(y)));
    try {
      const before = new Set(box.keys());
      const d = await sendCopy(c, false, before);
      line.adds.push(Date.now());
      s.dls.push({ ...d, key: copyKey(c), fit: isHuge({ fit: c.fit, size: best.size }) ? 'disco' : c.fit, at: Date.now(), last: 0, moved: Date.now(), mine: !before.has(d.kind + ':' + d.id), more, alt: Math.round(alt), secs: Math.round(best.secs), size: best.size, seeds: best.seeds, site: c.indexer });
      s.state = 'get';
      saveLineNow(); // written down at once: a crash now mustn't start it a second time
      console.error(new Date().toISOString(), 'line', JSON.stringify(s.artist + ' - ' + s.title), 'gets', c.kind === 'nzb' ? 'usenet' : best.seeds + ' sharing', c.fit, Math.round((best.size ?? 0) / 1e6) + ' MB', 'about ' + Math.round(best.secs) + ' s:', JSON.stringify(c.title.slice(0, 90)), 'of', JSON.stringify([...all.values()].filter((y) => y !== c).sort((a, b) => secsOf(a) - secsOf(b)).slice(0, 9).map((y) => [y.title.slice(0, 80), y.fit, Math.round((y.size ?? 0) / 1e6) + ' MB', y.kind === 'nzb' ? 'usenet' : (y.seeders ?? 0) + ' sharing', s.bad.includes(copyKey(y)) ? 'bad' : isDead(copyKey(y)) ? 'dead' : slow(y) ? 'slow' : refused(y) ? 'refused' : 'ok'].join(' | '))));
      return;
    } catch (e) {
      if (e instanceof Full || (lostTouch(e) && !e.bad)) throw e;
      if (e.bad) s.bad.push(copyKey(c)); else (s.refused ??= {})[copyKey(c)] = Date.now() + REFUSED_MS;
      console.error(new Date().toISOString(), 'line', JSON.stringify(s.artist + ' - ' + s.title), 'refused, on to the next:', e.message);
      best = null;
    }
  }
  // Only refused copies left: they get another chance later.
  if (Object.values(s.refused ?? {}).some((t) => t > Date.now()) && (s.rounds = (s.rounds ?? 0) + 1) < 4) { s.until = Date.now() + REFUSED_MS; return; }
  // Why there's nothing: n no site has it, d nobody shares the copies there are, w what came in was something else.
  const l = [...all.values()], gone = (c) => isDead(copyKey(c)) || (c.kind !== 'nzb' && !(c.seeders > 0));
  s.why = !l.length ? (s.nobody ? 'd' : 'n') : s.nobody || l.some(gone) ? 'd' : 'w';
  giveUp(s);
}
const REFUSED_MS = Number(env('REFUSED_MS', '1800000'));

// Not found: unless a copy that did come in for a part is still there to go on with.
function giveUp(s) {
  if (takeNear(s)) return;
  if ((s.slow ?? []).some((k) => !s.bad.includes(k)) && (s.again = (s.again ?? 0) + 1) <= 6) {
    s.tries = 0;
    s.state = 'wait';
    s.until = Date.now() + (s.again - 1) * 5 * 60000;
    return;
  }
  s.state = 'none';
  s.at = Date.now();
}

let shelfAt = 0, looking = false, workedAt = Date.now();
// How far everything is: what's in, what's stuck.
async function lookLine() {
  const get = [...line.songs.values()].filter((s) => s.state === 'get');
  if (looking) return;
  if (!get.length) { workedAt = Date.now(); return; } // nothing was waited for: no time was lost
  looking = true;
  try {
    const gap = Date.now() - workedAt; // the PC slept: that time says nothing about a download being stuck
    await readBox();
    if (gap > LINE_MS + 60000) for (const s of get) for (const d of s.dls) if (d.at < workedAt) { d.moved = Math.min(Date.now(), d.moved + gap); d.at = Math.min(Date.now(), d.at + gap); }
    workedAt = Date.now();
    // Now and then: did something else bring it in meanwhile?
    if (Date.now() - shelfAt > 5 * 60000) { shelfAt = Date.now(); for (const s of get) await inBox(s); }
    for (const s of get) {
      // Long enough: the other cut of it that's in will do.
      if (s.near && Date.now() - s.near.at > NEAR_MS && s.dls.every((d) => d.last < 0.5)) {
        const l = s.dls;
        if (takeNear(s)) { for (const d of l) await dropDownload(d); continue; }
      }
      for (const d of [...s.dls]) {
        const x = box.get(d.kind + ':' + d.id);
        const p = x ? (x.progress > 1 ? x.progress / 100 : x.progress ?? 0) : 0;
        if (p > d.last + 0.002) { d.last = p; d.moved = Date.now(); if (p > 0.02 && d.kind === 'torrents') learned.went[d.key] = Date.now(); }
        // Usenet starts at 0% for a while: as long as TorBox is really pulling it in, it's fine.
        const busy = x && !isDone(x) && x.download_speed > 200000 && Date.now() - d.at < 20 * 60000;
        if (busy) d.moved = Math.max(d.moved, Date.now() - 45000);
        if (x && isDone(x) && (x.files ?? []).length) {
          const f = await identify(s, x);
          if (f) { learn(d, true); finish(s, d.kind, d.id, undefined, f); break; }
          // While TorBox is still unpacking and moving it, not every file is there yet.
          d.doneAt ??= Date.now();
          if ((x.download_present === true && !/^(completed|upload|process|unpack|extract|repair)/i.test(x.download_state ?? '')) || Date.now() - d.doneAt > 240000) {
            d.moved = 0; // it's in, without the song
            d.more = 0;
            console.error(new Date().toISOString(), 'line', JSON.stringify(s.title), 'is not among', x.files.length, 'files:', JSON.stringify(x.files.slice(0, 6).map((f) => String(f.name ?? f.short_name ?? '').slice(-90))));
          }
        }
        // TorBox may call it 100% done and failed at the same time.
        const failed = x && !(x.download_present === true && (x.files ?? []).length) && /fail|abort|error|cannot be completed/i.test(x.download_state ?? '') && Date.now() - d.at > 20000;
        // Nobody shares it, whatever the site said.
        const nobody = x && d.kind === 'torrents' && !isDone(x) && p < 0.99 && !(x.seeds > 0) && !(p > 0.02 && Date.now() - d.moved < 480000) && (!(x.peers > 0) || /^stalled/i.test(x.download_state ?? '')) && Date.now() - d.moved > (learned.went[d.key] ? 4 : 1) * NOBODY_MS;
        if (nobody) { line.dead.set(d.key, Date.now()); s.nobody = (s.nobody ?? 0) + 1; }
        // With other small copies around there's no waiting for a slow one. (A big one from before this rule always has them.)
        const more = d.more ?? (d.fit === 'disco' ? 1 : 0), age = Date.now() - d.at, left = p > 0 ? age / p * (1 - p) : 0;
        // One that moves is only left for a copy that should be in three times as soon as the rest of this one.
        const crawls = more > 0 && !failed && !nobody && p > 0 && p < 0.7 && age > 2 * START_MS && left > 10 * START_MS && left > 3000 * (d.alt ?? 1e9);
        // At 100% it's being checked and unpacked: that takes longer.
        const wait = d.last >= 0.99 ? 12 * 60000 : d.kind === 'usenet' ? 360000 : d.last > 0 ? 480000 : more ? START_MS : 180000;
        // And whatever happens, no song waits for one copy longer than three quarters of an hour.
        const stuck = Date.now() - d.moved > wait || (age > 45 * 60000 && !(p > 0.8 && p < 0.99));
        if (failed || nobody || crawls || stuck) {
          console.error(new Date().toISOString(), 'line', JSON.stringify(s.artist + ' - ' + s.title), 'drops', d.kind, !d.moved ? 'without the song' : failed ? 'failed' : nobody ? 'nobody shares it' : crawls ? 'too slow' : 'not moving', Math.round(p * 100) + '%', 'after ' + Math.round(age / 1000) + ' s,', 'TorBox says', JSON.stringify(String(x?.download_state ?? 'gone').slice(0, 60)));
          if (!d.moved || failed || nobody || !more) { s.bad.push(d.key); learn(d, false); } else (s.slow ??= []).push(d.key);
          if (d.moved && !failed && !nobody && more) (learned.odds[speedKey(d.kind === 'usenet', d.seeds ?? 1)] ??= [0, 0])[1]++;
          s.dls = s.dls.filter((y) => y !== d);
          await dropDownload(d);
          s.state = 'wait';
          if (++s.tries > 8) giveUp(s);
        }
      }
    }
    // Forget what the phone never came back for.
    for (const s of [...line.songs.values()]) if ((s.state === 'ready' || s.state === 'none') && Date.now() - s.at > 7 * 86400e3) line.songs.delete(s.id);
  } finally {
    looking = false;
    saveLine();
  }
}

const group = (s) => leadOf(s) + '|' + musicWords(plainName(s.album || s.title)).join(' ');
const busyWith = new Set(); // songs being started right now

// 0: moved to the top, 1: what's playing now, 2: a band being looked at, 3: the rest. Only for two hours: then it's a song like any other.
const rankOf = (s) => (s.at === 0 ? 0 : s.rank && Date.now() - s.rankAt < 2 * 3600e3 ? s.rank : 3);
const pressing = (s) => rankOf(s) < 2;

// The songs that can be started now, in order.
function ready() {
  const now = Date.now(), all = [...line.songs.values()];
  // An album on its way for one song brings its other songs too: those wait for it. A discography only holds up the songs
  // that have nothing smaller.
  const albums = new Set([...busyWith].map(group)), artists = new Set();
  for (const s of all) for (const d of s.dls) if (d.fit === 'disco') artists.add(leadOf(s)); else if (d.fit !== 'song') albums.add(group(s));
  const next = all.filter((s) => s.state === 'wait' && s.until < now && !busyWith.has(s) && !(s.hard && artists.has(leadOf(s))) && !albums.has(group(s)));
  const size = new Map();
  for (const s of next) size.set(group(s), (size.get(group(s)) ?? 0) + 1);
  // A song moved to the top first, songs with nothing small last, then albums that cover the most waiting songs.
  return next.sort((a, b) => rankOf(a) - rankOf(b) || (rankOf(a) < 3 ? a.rankAt - b.rankAt : 0) || (a.hard ? 1 : 0) - (b.hard ? 1 : 0) || size.get(group(b)) - size.get(group(a)) || a.at - b.at);
}

// The next song to start, or null when there's no room or nothing to do.
function nextSong() {
  const now = Date.now();
  line.adds = line.adds.filter((t) => now - t < 3600e3);
  const mine = new Set([...line.songs.values()].flatMap((x) => x.dls.map((d) => d.kind + d.id))).size + busyWith.size;
  // Six for music, and never TorBox's last spots: books and a song you tap need room too. The same goes for the 60 new
  // downloads an hour TorBox allows the whole account: a third of them stay free while the app is being used.
  if (mine >= 6 || busyBox() + busyWith.size >= 8 || line.fullUntil > now || line.paused) return null;
  // What you're listening to may use some of that room; songs of a band you only look at never use the last of it.
  const n = line.adds.length + busyWith.size;
  // Nobody tapping or playing for a while: the long line may use most of it. A tapped song always has a few left.
  const rest = now - usedAt > IDLE_MS ? 55 : 40;
  return ready().find((s) => n < [59, 57, 30, rest][rankOf(s)]) ?? null;
}

async function startNext() {
  for (let s; (s = nextSong()); ) {
    busyWith.add(s);
    try {
      await startSong(s);
      if (s.state === 'get' || boxAt === 0) await readBox();
      if (!line.songs.has(s.id)) for (const d of s.dls) await dropDownload(d); // taken out of the line meanwhile
    } catch (e) {
      if (e instanceof Full) line.fullUntil = Date.now() + 90000;
      else {
        // TorBox or a site had a hiccup: the same copy again in a bit.
        s.until = Date.now() + (lostTouch(e) ? 30000 : 60000 * Math.min(10, 1 + (s.slips = (s.slips ?? 0) + 1)));
        if (!lostTouch(e) && s.slips % 4 === 0) s.tries++;
        if (s.tries > 5 && !takeNear(s)) { s.state = 'none'; s.at = Date.now(); }
        console.error(new Date().toISOString(), 'line', JSON.stringify(s.artist + ' - ' + s.title), e.message);
      }
    } finally {
      busyWith.delete(s);
      saveLine();
    }
  }
}

let usedAt = 0; // when the app last asked for something you tapped or are playing
const IDLE_MS = Number(env('IDLE_MS', '1200000'));
let starters = 0;
async function workLine() {
  if (!torboxKey() || line.paused || ![...line.songs.values()].some((s) => s.state === 'wait' || s.state === 'get')) return;
  const checked = lookLine().catch((e) => console.error(new Date().toISOString(), 'line: TorBox can\'t be reached,', e.message));
  if (Date.now() - boxAt > 60000 && !looking) await readBox();
  // Three songs are worked out side by side, so one slow search doesn't hold up the rest.
  while (starters < 3 && nextSong()) {
    starters++;
    startNext().catch((e) => console.error(new Date().toISOString(), 'line', e.message)).finally(() => starters--);
    await new Promise((ok) => setTimeout(ok, 50));
  }
  await checked;
}

async function searchItems(type, q) {
  if (!q.trim()) return [];
  const found = rank(await searchAll(q.trim(), type), type).slice(0, 60);
  const items = found.map(({ rel, f }) => {
    const p = parseRelease(rel.title);
    return {
      id: 'r_' + remember(rel, type),
      type,
      title: decodeEntities(rel.title),
      author: [f, size(rel.size), rel.usenet ? 'Usenet' : rel.seeders != null ? rel.seeders + ' seeders' : ''].filter(Boolean).join(' · '),
      cover: '',
      _t: p.title,
      _a: p.author,
    };
  });
  return withCovers(items);
}

const manifest = {
  id: 'local.badwolf.prowlarr',
  // Same id as before, so phones that installed the Prowlarr-only version keep working.
  name: FEEDS.length ? (PROWLARR_API_KEY ? 'Prowlarr + Torznab' : 'Torznab') : 'Prowlarr',
  version: '2.8.1',
  description: 'Searches ' + backends().join(', ') + '. Results go to TorBox, then to this phone.',
  catalogs: [],
  search: true,
  sources: true,
  music: true,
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

// ---- Requests from the internet, through Tailscale Funnel ----
// Tailscale runs on this computer, passes them on from 127.0.0.1 and says who really asked. Only believed from there.
const fromHere = (req) => /^(::ffff:)?127\.|^::1$/.test(req.socket.remoteAddress ?? '');
const outsider = (req) => (fromHere(req) && req.headers['x-forwarded-for'] ? String(req.headers['x-forwarded-for']).split(',').pop().trim() : null);

const TRIES = 10, TRIES_MS = 10 * 60e3, SHUT_MS = 60 * 60e3;
const guesses = new Map(); // address -> { n, at, shut }

function shutOut(who) {
  const g = guesses.get(who);
  return !!g && g.shut > Date.now();
}

function wrongGuess(who) {
  const now = Date.now();
  if (guesses.size > 5000) for (const [k, g] of guesses) if (g.shut < now && now - g.at > TRIES_MS) guesses.delete(k);
  if (guesses.size > 20000) guesses.clear();
  let g = guesses.get(who);
  if (!g || now - g.at > TRIES_MS) guesses.set(who, g = { n: 0, at: now, shut: 0 });
  if (++g.n < TRIES) return;
  g.shut = now + SHUT_MS;
  console.log(new Date().toISOString(), 'blocked an address for an hour after ' + g.n + ' wrong links');
}

const server = http.createServer(async (req, res) => {
  let u, parts;
  try {
    u = new URL(req.url, 'http://x');
    parts = u.pathname.split('/').filter(Boolean).map(decodeURIComponent);
  } catch {
    return send(res, 400, { error: 'bad address' });
  }
  const who = outsider(req);
  if (who && shutOut(who)) return send(res, 429, { error: 'too many tries' });
  if (!who && parts.length === 1 && parts[0] === 'health') return send(res, 200, { ok: true });
  if (!parts.length || !tokenOk(parts[0])) {
    if (who) wrongGuess(who);
    return send(res, 404, { error: 'not found' });
  }

  // Links the app builds are relative to the manifest, so keep the same host the phone used.
  const secure = fromHere(req) && req.headers['x-forwarded-proto'] === 'https';
  const base = (secure ? 'https://' : 'http://') + (req.headers.host ?? 'localhost:' + PORT) + '/' + parts[0] + '/';
  const [, a, b, c] = parts;
  try {
    if (a === 'music-line.json' && ['GET', 'POST'].includes(req.method)) {
      if (req.method === 'POST') changeLine(await readJson(req));
      return send(res, 200, lineStatus());
    }
    if (req.method !== 'GET') return send(res, 405, { error: 'GET only' });
    if (a === 'manifest.json') return send(res, 200, { ...manifest, fetch: !!torboxKey() });

    if (a === 'music.json') {
      res.writeHead(200, { 'Content-Type': 'application/x-ndjson', 'Cache-Control': 'no-store' });
      res.flushHeaders();
      const g = (k) => (u.searchParams.get(k) ?? '').slice(0, 300);
      const alive = () => !res.destroyed && !res.writableEnded;
      // A sign of life while this song waits in line: the app takes a long silence for "nothing there".
      const beat = setInterval(() => { if (alive()) res.write('{"sources":[]}\n'); }, 8000);
      try {
        res.write(JSON.stringify({ sources: [], speeds: speeds() }) + '\n');
        if (g('artist') && g('title')) await streamMusic(g('artist'), g('title'), g('album'), base, g('fast') === '1', (s) => res.write(JSON.stringify({ sources: s }) + '\n'), alive, g('wide') === '1');
        if (alive()) res.write(JSON.stringify({ sources: [], done: true }) + '\n');
      } catch (e) {
        console.error(new Date().toISOString(), 'music', e.message);
      } finally {
        clearInterval(beat);
      }
      return res.end();
    }

    if (a === 'search' && b?.endsWith('.json')) {
      const type = b.slice(0, -5) === 'audiobook' ? 'audiobook' : 'ebook';
      return send(res, 200, { items: await searchItems(type, u.searchParams.get('q') ?? '') });
    }

    if (a === 'sources' && b && c?.endsWith('.json')) {
      const type = b === 'audiobook' ? 'audiobook' : 'ebook';
      const id = c.slice(0, -5);
      if (u.searchParams.get('stream') === '1') {
        // One line of JSON per indexer as it answers ({"sources":[...]}), so the app can show them right away.
        res.writeHead(200, { 'Content-Type': 'application/x-ndjson', 'Cache-Control': 'no-store' });
        res.flushHeaders(); // the app gives up if it hears nothing for 30 seconds
        const write = (s) => {
          if (!res.destroyed && !res.writableEnded) res.write(JSON.stringify({ sources: s }) + '\n');
        };
        try {
          await streamSources(type, id, u.searchParams.get('title') ?? '', u.searchParams.get('author') ?? '', base, write,
            (status) => { if (!res.destroyed && !res.writableEnded) res.write(JSON.stringify({ sources: [], status }) + '\n'); },
            () => !res.destroyed, u.searchParams.get('only') ? new Set(u.searchParams.get('only').split('|')) : null);
        } catch (e) {
          console.error(new Date().toISOString(), u.pathname, e.message);
        }
        return res.end();
      }
      const sources = await sourcesFor(type, id, u.searchParams.get('title') ?? '', u.searchParams.get('author') ?? '', base);
      return send(res, 200, { sources });
    }

    if (a === 'nzb' && b?.endsWith('.json')) {
      // The same NZB is kept, so getting the book afterwards doesn't use another download.
      const nzb = await fetchNzb(b.slice(0, -5));
      if (!nzb) return send(res, 404, { error: 'expired or not found, open the book again' });
      const files = filesInNzb(nzb);
      return send(res, 200, { formats: formatsIn(files), files: files.slice(0, 50) });
    }

    if (a === 'nzb' && b?.endsWith('.nzb')) {
      const k = b.slice(0, -4);
      const nzb = await fetchNzb(k);
      if (!nzb) return send(res, 404, { error: 'expired or not found, open the book again' });
      return send(res, 200, nzb, 'application/x-nzb');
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

// Never let one stray error stop the addon: log it and keep serving.
process.on('unhandledRejection', (e) => console.error(new Date().toISOString(), 'unhandled', e?.message ?? e));
process.on('uncaughtException', (e) => console.error(new Date().toISOString(), 'uncaught', e?.message ?? e));

setInterval(() => workLine().catch((e) => console.error(new Date().toISOString(), 'line', e.message)), LINE_MS);

server.on('error', (e) => { console.error(new Date().toISOString(), 'cannot listen:', e.message); process.exit(1); });
server.listen(PORT, () => {
  console.log('Bad Wolf addon on port ' + PORT + ', searching: ' + backends().join(', '));
  console.log(torboxKey() ? 'Fetching music for the phone: on, ' + line.songs.size + ' songs in line' : 'Fetching music for the phone: off (double-click "Add TorBox key.cmd" to turn it on)');
  console.log('Install link: http://<this-computer>:' + PORT + '/<ADDON_TOKEN>/manifest.json');
});
