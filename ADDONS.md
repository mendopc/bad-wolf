# Bad Wolf addons

An addon is a small website (static files on GitHub Pages are enough) that gives Bad Wolf extra catalogs, search results and sources. Install one in **Settings → Addons** by pasting the link to its manifest.json.

All responses are JSON. Every address below is relative to the folder that holds manifest.json.

## manifest.json

    {
      "id": "com.example.myaddon",
      "name": "My Addon",
      "version": "1.0.0",
      "description": "What it offers",
      "catalogs": [
        { "id": "top", "name": "Top picks", "type": "ebook" },
        { "id": "new", "name": "New audiobooks", "type": "audiobook" }
      ],
      "search": true,
      "sources": true
    }

- type is ebook or audiobook.
- search and sources are optional (default false).

## Catalogs: catalog/{type}/{catalogId}.json

Each catalog becomes a row on the Home screen.

    { "items": [
      { "id": "book-1", "type": "ebook", "title": "A Book", "author": "Someone", "cover": "https://.../cover.jpg" }
    ] }

## Search: search/{type}.json?q=words

Same shape as a catalog. Needs a server that reads the q parameter (static hosting can't).

## Sources: sources/{type}/{id}.json?title=...&author=...

Called for your own items, and for every built-in book too, so an addon can work as a scraper. Built-in ids look like pg:1342 (Project Gutenberg), ia:identifier (Internet Archive scans) and lv:identifier (LibriVox audiobooks); use title and author to match.

    { "sources": [
      { "name": "EPUB", "kind": "epub", "url": "https://.../book.epub" },
      { "name": "Web edition", "kind": "html", "url": "https://.../book.html" },
      { "name": "MP3", "kind": "audio", "chapters": [ { "title": "Chapter 1", "url": "https://.../01.mp3" } ] },
      { "name": "Torrent", "kind": "magnet", "url": "magnet:?xt=..." }
    ] }

Each source can also carry an optional "detail" line (format, size, seeders…) that is shown under its name.

Kinds: epub (downloaded to the device), html (read online), audio (streamed chapters), magnet or torrent (sent to TorBox).

Return { "sources": [] } when you have nothing. Bad Wolf shows every source as a button, and nothing runs until you tap one.

### Optional: send sources as you find them

Bad Wolf adds `stream=1` to every sources request. An addon that searches several places can answer with `Content-Type: application/x-ndjson` and write one `{ "sources": [...] }` per line as each place answers; Bad Wolf shows each line's sources right away. Addons that ignore `stream=1` and answer with one JSON object work exactly as before (static files on GitHub Pages included).

A streaming addon can also say how its places are doing: `{ "sources": [], "status": { "answered": ["A"], "waiting": ["B"], "failed": [], "slow": [] } }` (names, sent whenever that changes; the last one counts). Bad Wolf shows it as "Sources (4) · 1 unavailable". Each source may carry `title` (the full release name) and `indexer` (where it was found). Bad Wolf listens for up to 110 seconds.
