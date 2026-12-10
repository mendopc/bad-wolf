# Prowlarr addon for Bad Wolf

Lets Bad Wolf search your own Prowlarr indexers. Results show up two ways:

- **On every book's page**, under "From your addons": open any book (Open Library, Gutenberg, another addon) and the addon looks it up in Prowlarr by title and author.
- **In Search**, as raw results straight from your indexers.

Tapping a result sends it to your TorBox, waits until TorBox has it (usually seconds for cached books), then downloads the EPUB or PDF to the phone and opens it. If there are several books in one torrent, you choose one. If it takes longer, it keeps going in TorBox and shows under "Downloading now" on Home.

Nothing is stored on your computer. This server only answers searches.

```
Phone (Bad Wolf) ──search──▶ this addon ──▶ Prowlarr ──▶ your indexers
       │                                     
       └──magnet──▶ TorBox ──EPUB/PDF──▶ Phone
```

## Set up (Windows with Docker Desktop)

1. **Start Prowlarr first.** In this folder, run:

   ```
   docker compose up -d prowlarr flaresolverr
   ```

   Open http://localhost:9696, set a login, then add your indexers (Indexers, Add Indexer). Pick ones that have the **Books** or **Audio/Audiobook** categories. Test a search in Prowlarr's Search page to make sure books come back.

   If an indexer fails because of Cloudflare, go to Settings, Indexers, add a **FlareSolverr** proxy with host `http://flaresolverr:8191/` and a tag such as `flare`. Then add that tag to the indexer.

2. **Make the settings file.** Copy `.env.example` to `.env` and fill in:
   - `PROWLARR_API_KEY`: in Prowlarr, Settings, General, API Key.
   - `ADDON_TOKEN`: a long random password. In PowerShell:

     ```
     -join ((48..57)+(65..90)+(97..122) | Get-Random -Count 32 | % {[char]$_})
     ```

3. **Start the addon:**

   ```
   docker compose up -d --build
   ```

   To check that it's running, open http://localhost:7171/health. It should say `{"ok":true}`.

4. **Find your PC's address.** Run `ipconfig` and note the IPv4 address, for example `192.168.1.50`. When Windows asks about the firewall for Docker, allow private networks. If the phone can't connect, allow inbound TCP port 7171 on private networks in Windows Defender Firewall.

5. **Install it in Bad Wolf.** Go to Settings, Addons, and paste:

   ```
   http://192.168.1.50:7171/YOUR_ADDON_TOKEN/manifest.json
   ```

   Type the `http://` yourself. Without it, the app assumes https.

   You also need your TorBox key saved in Settings, TorBox.

## Away from home

The link above only works on your home Wi-Fi. To use it anywhere, install [Tailscale](https://tailscale.com) on the PC and the phone, then run this on the PC:

```
tailscale serve --bg 7171
```

Install the addon with the `https://your-pc.your-tailnet.ts.net/YOUR_ADDON_TOKEN/manifest.json` link that Tailscale shows. It's HTTPS and only devices on your tailnet can reach it.

Don't forward port 7171 on your router. The token is the only lock on it.

## Settings (.env)

| Name | What it does |
| --- | --- |
| `PROWLARR_API_KEY` | Required. |
| `ADDON_TOKEN` | Required, 16+ characters. Part of the link, so anyone with the link can search. |
| `INDEXER_IDS` | Only search these indexers, e.g. `3,7`. The id is in the indexer's address in Prowlarr. Empty means all. |
| `MIN_SEEDERS` | Hide torrents with fewer seeders. Default 0 (the app hides slow ones itself, after checking what TorBox has cached). |

## Good to know

- Bad Wolf opens EPUB, PDF and CBZ. Results are ranked EPUB first, then PDF. Kindle files (MOBI/AZW3) are listed last, because the app can't open them yet.
- Searches go to every indexer at once, so a book page can take up to about 45 seconds to show results. Slow or broken indexers are the usual cause. Disable them in Prowlarr, or list your good ones in `INDEXER_IDS`.
- Logs: `docker logs badwolf-addon`.
