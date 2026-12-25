# Prowlarr + Torznab addon for Bad Wolf

Lets Bad Wolf search your own indexers: Prowlarr, and any **Torznab** feed, such as Jackett, bitmagnet, Zilean, Debrid Media Manager, or one Prowlarr indexer's own feed. Use one or several; they're searched together. Results show up in two places:

- **On every book's page**, under "From your addons": open any book (Open Library, Gutenberg, another addon) and the addon looks it up by title and author.
- **In Search**, as raw results straight from your indexers.

Tapping a result sends it to your TorBox, waits until TorBox has it (usually seconds for cached books), then downloads the EPUB or PDF to the phone and opens it. If there are several books in one torrent, you choose one. If it takes longer, it keeps going in TorBox and shows under "Downloading now" on Home.

Nothing is stored on your computer. This server only answers searches.

```
Phone (Bad Wolf) ──search──▶ this addon ──▶ Prowlarr / Jackett / any Torznab feed ──▶ your indexers
       │
       └──magnet──▶ TorBox ──EPUB/PDF──▶ Phone
```

## Set up on Windows

1. Right-click `Setup.ps1` and choose **Run with PowerShell**. Say Yes when Windows asks for admin. It:
   - installs Prowlarr and Node.js (with winget),
   - writes `settings.cmd` with your Prowlarr key and a new secret token,
   - **finds Jackett if it's installed** and adds all of its indexers as a Torznab feed,
   - opens port 7171 for your home network and starts the addon with Windows,
   - copies the install link to the clipboard and saves it in `install-link.txt`.

   It's safe to run again: it keeps your token and your Torznab feeds.

2. Open http://localhost:9696, set a Prowlarr login, and add indexers (Indexers, Add Indexer). Pick ones with the **Books** or **Audio/Audiobook** categories. Test a search in Prowlarr's Search page.

3. In Bad Wolf: **Settings, Addons**, paste the link, Install. It looks like
   `http://192.168.1.50:7171/YOUR_ADDON_TOKEN/manifest.json`. Keep the `http://`; without it the app assumes https.

   You also need your TorBox key saved in **Settings, TorBox**.

If the phone can't connect, set your Wi-Fi or Ethernet network to **Private** (Settings, Network & internet, your connection, Network profile type).

## Adding Torznab feeds

Open `settings.cmd` in Notepad **as administrator** (it's locked to admins because it holds your keys) and put your feeds on the `TORZNAB_URLS` line, separated by spaces. Keep the quotes:

```
set "TORZNAB_URLS=http://localhost:9117/api/v2.0/indexers/all/results/torznab/?apikey=KEY http://localhost:3333/torznab/"
```

Then restart the addon: run Setup.ps1 again, or restart the "Bad Wolf addon" task in Task Scheduler.

Where to get a feed link:

| App | Link |
| --- | --- |
| Jackett, every indexer | `http://localhost:9117/api/v2.0/indexers/all/results/torznab/?apikey=KEY` (API key is at the top of Jackett's page) |
| Jackett, one indexer | Its **Copy Torznab Feed** button, then add `?apikey=KEY` |
| Prowlarr, one indexer | `http://localhost:9696/ID/?apikey=KEY` (ID is in the indexer's address) |
| bitmagnet | `http://localhost:3333/torznab/` |
| Anything else | The Torznab link you'd give Sonarr or Radarr, with `?apikey=...` if it needs one |

`/api` is added to the end automatically, like Sonarr does, so either form of the link works.

Using Jackett instead of Prowlarr? Leave Prowlarr with no indexers. It does no harm. Or, if you run the addon yourself, leave `PROWLARR_API_KEY` empty.

## Usenet (NZBgeek and other Newznab indexers)

Usenet copies go through TorBox too, so you don't need a Usenet provider of your own, but your TorBox plan has to include Usenet.

1. In Prowlarr (http://localhost:9696): Indexers, Add Indexer, pick NZBgeek (or another Usenet indexer), paste its API key, Save.
2. That's all. The addon searches Prowlarr's Usenet indexers along with the torrent ones, and they show in Bad Wolf as "Usenet".

The NZB file is only downloaded from the indexer when you tap a Usenet copy (on this computer, so your indexer key never reaches the phone), so browsing books doesn't use up the indexer's daily download limit. TorBox accepts about 25 new Usenet downloads an hour.

## Away from home

The link above only works on your home Wi-Fi. Install [Tailscale](https://tailscale.com) on the PC, then pick one:

**Only the PC has Tailscale (Funnel).** Run this on the PC, and approve Funnel on the page it links to:

```
tailscale funnel --bg 7171
```

Install the addon on each phone with `https://your-pc.your-tailnet.ts.net/YOUR_ADDON_TOKEN/manifest.json`. The address is on the public internet, so the token is the only lock: don't share the link. An address that tries 10 wrong links is blocked for an hour. `tailscale funnel reset` turns it off.

**Every phone has Tailscale too (private).** Run `tailscale serve --bg 7171` instead and use the same kind of link. Only devices on your tailnet can reach it.

Don't forward port 7171 on your router. The token is the only lock on it.

## Running it yourself (any OS)

Needs Node 20 or newer, no packages:

```
PROWLARR_API_KEY=... TORZNAB_URLS="..." ADDON_TOKEN=... node server.mjs
```

Check it at http://localhost:7171/health. It should say `{"ok":true}`.

## Settings

| Name | What it does |
| --- | --- |
| `PROWLARR_API_KEY` | Prowlarr's key (Settings, General). Empty means don't use Prowlarr's search API. |
| `PROWLARR_URL` | Default `http://prowlarr:9696` (Setup.ps1 sets `http://localhost:9696`). |
| `TORZNAB_URLS` | Torznab feed links, separated by spaces, commas or semicolons. You need this, `PROWLARR_API_KEY`, or both. |
| `ADDON_TOKEN` | Required, 16+ characters. Part of the link, so anyone with the link can search. |
| `INDEXER_IDS` | Only search these Prowlarr indexers, e.g. `3,7`. The id is in the indexer's address in Prowlarr. Empty means all. |
| `MIN_SEEDERS` | Hide torrents with fewer seeders. Default 0 (the app hides slow ones itself, after checking what TorBox has cached). |
| `SEARCH_TIMEOUT_MS` | How long to wait for each backend. Default 30000. |

## Good to know

- Bad Wolf opens EPUB, PDF, CBZ and Kindle MOBI/AZW3 (turned into EPUB on the phone). Results are ranked EPUB first, then PDF, then Kindle. Kindle KFX files can't be opened.
- The same torrent found by Prowlarr and Jackett is shown once.
- If one backend is down or has a wrong key, the others still answer. The log says which one failed.
- Feeds that don't know the book categories are asked again without them. Results are still checked against the book's title and author.
- Usenet (NZB) results are skipped, because TorBox needs a torrent.
- Searches go to every indexer at once, so a book page can take up to about 45 seconds to show results. Slow or broken indexers are the usual cause. Disable them, or list your good Prowlarr ones in `INDEXER_IDS`.
- Logs: `addon.log` next to `server.mjs`. `phone-status.json` holds what the app is waiting for and what went wrong there; it stays on this PC.
- Updates: replace `server.mjs` and it starts itself again within seconds. It also starts again after a crash.
