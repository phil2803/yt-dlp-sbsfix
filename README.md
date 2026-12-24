# SBS / ABC iView / BBC iPlayer downloader (Windows)

## Download

**[Download sbsdownloader.zip](https://github.com/phil2803/yt-dlp-sbsfix/releases/latest/download/sbsdownloader.zip)**

Unzip it into a folder and open `sbs_gui.bat`. It fetches the other programs it needs.

## What it does

A small set of PowerShell scripts around the **official [yt-dlp](https://github.com/yt-dlp/yt-dlp)**
that download full episodes (with English subtitles) from **SBS On Demand**, **ABC iView**,
**BBC iPlayer** and **YouTube** into `.mkv` files, sorted into per-show folders. It also
saves **ABC Listen** radio and podcast episodes as `.mp3`.

It also includes **`sbsfix`, a yt-dlp plugin that makes SBS On Demand work again** on the
official yt-dlp release.

## Why the SBS plugin?

SBS switched off the old public SMIL API, so stock yt-dlp fails on every SBS video with
`Unable to download SMIL file: HTTP Error 410: Gone`
([yt-dlp#16529](https://github.com/yt-dlp/yt-dlp/issues/16529)).

**The fix is by [@0xvd](https://github.com/0xvd)** in
[yt-dlp PR #16543](https://github.com/yt-dlp/yt-dlp/pull/16543) (`[ie/sbs] Fix extractor`),
which uses SBS's logged-in playback API. Until that PR is merged, the usual workaround is to
run 0xvd's fork or a self-built exe.

`sbsfix` packages the same extractor code (from 0xvd's `fix_sbs` branch) as a
[yt-dlp plugin](https://github.com/yt-dlp/yt-dlp#plugins) that overrides the built-in SBS
extractor. That means you can:

- keep using the **official** `yt-dlp.exe`,
- update it normally with `yt-dlp -U` (the plugin lives outside the exe and survives updates),
- delete the plugin folder once PR #16543 lands upstream.

All credit for the extractor goes to 0xvd. This repo only repackages it.

### Update 19 Nov 2026: "DRM is required for this stream"

On 18 Nov 2026 SBS changed its playback API, and every video started failing with
"This video is only available for registered users" (the API itself says
`DRM is required for this stream, but no DRM was requested`). The plugin now uses the fix
posted on the Whirlpool SBS forum and shared in
[PR #16543](https://github.com/yt-dlp/yt-dlp/pull/16543#issuecomment-6994440135).
The request lists SBS's DRM stream types, and SBS then also returns its plain `AES_HLS`
stream. The plugin downloads only that unprotected stream and skips anything with DRM.
If you downloaded the plugin before 19 Nov, replace `sbsfix.py` with the current one.

### Using just the plugin

You don't need the scripts to use the plugin. Copy the `yt-dlp-plugins` folder next to your
`yt-dlp.exe` (or into any
[plugin location](https://github.com/yt-dlp/yt-dlp#installing-plugins)):

```
yt-dlp.exe
yt-dlp-plugins\
    sbsfix\
        yt_dlp_plugins\
            extractor\
                sbsfix.py
```

Check it loaded:

```
yt-dlp -v --simulate https://www.sbs.com.au/ondemand
...
[debug] Extractor Plugins: sbsfix (SBSIE)
```

SBS now requires a (free) SBS On Demand account, so pass `-u EMAIL -p PASSWORD`
(or use `--netrc` with machine `sbs`). Cookies are not supported.

> Plugins work with the official Windows `yt-dlp.exe` and with pip installs.

### Using it on a Mac

The scripts are Windows only, but the SBS plugin works with yt-dlp on any system. Mac
users on Whirlpool [have the plugin working](https://whrl.pl/RgYqgQ). The Homebrew steps below
haven't been tried on a Mac yet, so please open an issue to say how you go.

If you installed yt-dlp in `/usr/local/bin` without Homebrew, follow
[GBDesk's Mac steps](https://whrl.pl/RgYqid) instead.

1. Install [Homebrew](https://brew.sh) if you don't have it, then in Terminal:
   ```
   brew install yt-dlp ffmpeg
   ```
2. Download this repo (green **Code** button, then **Download ZIP**) and unzip it. Copy its
   `yt-dlp-plugins` folder into your home folder, the one with your user name.
3. Check that the plugin loads. This should print a line with `sbsfix (SBSIE)`:
   ```
   yt-dlp -v 2>&1 | grep sbsfix
   ```
4. Download an episode or movie, using your own SBS On Demand email and the link from your browser:
   ```
   yt-dlp -u "YOUR_SBS_EMAIL" --write-subs --sub-langs en --convert-subs srt --remux-video mkv -P ~/Movies/SBS "SBS_LINK"
   ```
   It asks for your SBS password (nothing shows as you type) and saves to `Movies/SBS`.

Use links that end in a number. Series pages need the scraper, which is Windows only for now.
Macs can't play `.mkv` files in QuickTime, so use [VLC](https://www.videolan.org/vlc/).

## Window version

Prefer a window to a menu? Double-click `sbs_gui.bat`. It needs nothing extra beyond the
[setup below](#setup), and it uses the same folder, scripts, queue and login as the menu, so
you can switch between the two.

- **Add shows:** drag a link from your browser onto the window, or copy it and press Ctrl+V.
  A film or single episode goes straight into the queue. A series, collection, program,
  playlist or channel opens a list, so you can tick the episodes you want.
- **What's new:** search, tick and add recent SBS and iView titles, or choose one site. Choose
  *Coming up* to see what SBS has announced; a film added early waits in the queue until it is
  available. F5 reads the chosen site again (a minute or two each the first time; iView is
  quicker after that). With both chosen, an SBS list under 3 hours old is left alone.
- **iView dates:** a series shows the date of its newest episode, and ticking it lists that
  season. Paste the show's link to get every season. Daily news programs, trailers, live streams
  and titles only in the children's or education sections are left out.
- **Queue:** Start, Stop, reorder and remove, even while it is downloading. Stop, then Start,
  carries on where it left off, and the bar shows how far each unfinished item got.
- **Settings:** output folders, and your SBS login if it isn't already in `download_sbs.ps1`.
  A login saved here is encrypted by Windows for your user on that PC.
- **Keys:** Ins or Space ticks the selected rows, Shift+click selects a range, Del removes from
  the queue, and Alt shows the letter for each button.
- **Find a download:** select it in the queue and press **Open folder**. The file is highlighted.
- **Updates:** once a day, when it opens, it looks for a newer yt-dlp and a newer version of this
  downloader. It only says something if there is one. **Update yt-dlp** does it for you.
- **Help (F1):** the steps, the keys, what to do when something fails, and the version you have.

Windows blocks dragging from a browser onto a window that is running as administrator. If that
happens, the window says so and offers to reopen normally. BBC needs a VPN, so it is only in the menu.

**Already using an older copy?** Unzip the new
[sbsdownloader.zip](https://github.com/phil2803/yt-dlp-sbsfix/releases/latest/download/sbsdownloader.zip)
over the old files, all of them, because the window needs the updated scripts. Your queue and `downloaded.txt` are kept, but
`download_sbs.ps1` is replaced, so put your SBS login and any changes of your own back in.
This also fixes videos coming out short after a download was cut off and restarted.

## The scripts

| File | What it does |
|------|--------------|
| `download_sbs.ps1` | Main downloader. Works through `sbs_queue.txt` (SBS / iView / ABC Listen / YouTube), skips anything already in `downloaded.txt`, retries failures, sorts output into show folders. Drops any WireGuard tunnel first, since SBS/iView are Australia-only. |
| `download_bbc.ps1` | BBC downloader. Brings up a UK WireGuard tunnel, **checks you really are on a UK IP**, runs `bbc_queue.txt`, then drops the tunnel. |
| `scrape_sbs.ps1` | Expands a series/show page into individual episode URLs and appends them to the right queue. Handles SBS series pages (yt-dlp can't), every season of an iView show (via ABC's API), every episode of an ABC Listen program, and BBC `/episodes/` pages. |
| `list_sbs.ps1` | Lists what's new on SBS On Demand, with dates and links, for the period you choose. |
| `list_iview.ps1` | Reads what's new on ABC iView for the window version. |
| `sbs_gui.bat`, `sbs_gui.ps1`, `sbs_gui.ico` | The window version (see above). |
| `get_tools.ps1` | Fetches yt-dlp, ffmpeg and Deno from their official pages if they are missing, and looks for updates. The window and the menu run it for you. |
| `menu.bat` | Optional one-key menu for all of the above. |
| `yt-dlp-plugins\sbsfix` | The SBS fix plugin (see above). |

### Setup

1. Download **[sbsdownloader.zip](https://github.com/phil2803/yt-dlp-sbsfix/releases/latest/download/sbsdownloader.zip)**
   and unzip all of it into a folder of its own.
2. Open `sbs_gui.bat` (the window) or `menu.bat` (the menu). The first time, it offers to download
   the programs it needs, about 180 MB. Say yes and they go into the same folder:
   - `yt-dlp.exe` from [yt-dlp](https://github.com/yt-dlp/yt-dlp/releases/latest)
   - `ffmpeg.exe` and `ffprobe.exe` from [gyan.dev](https://github.com/GyanD/codexffmpeg/releases/latest),
     one of the Windows builds that [ffmpeg.org](https://ffmpeg.org/download.html) links to
   - `deno.exe` (only for YouTube) from [Deno](https://github.com/denoland/deno/releases/latest)

   Each download is checked against the SHA-256 that GitHub lists for it, and is thrown away if it
   doesn't match. Programs you already have are left alone. You can also put them in the folder yourself.
3. **SBS only:** in the window, fill in your SBS On Demand login on the Settings tab. For the menu,
   open `download_sbs.ps1` and fill it in near the top:
   ```powershell
   $sbsUser = "YOUR_SBS_EMAIL"
   $sbsPass = "YOUR_SBS_PASSWORD"
   ```
4. **Where to save:** in the window, choose folders on the Settings tab. The menu makes
   `sbs_queue.txt` and `bbc_queue.txt` the first time it runs, with the folders at the top.
   Press 4 or 5 in the menu to change them.
5. **BBC only:** install [WireGuard](https://www.wireguard.com/install/), get a UK server
   `.conf` from your VPN provider's manual-setup page, and set its path in `download_bbc.ps1`:
   ```powershell
   [string]$Conf = "C:\vpn\uk-london.conf"
   ```

### Use

1. Add URLs to `sbs_queue.txt` (one per line), or run `scrape_sbs.ps1` and paste a
   series/show URL to have the episodes added for you.
2. Run `download_sbs.ps1` (AU sources) or `download_bbc.ps1` (BBC; asks for admin once
   because WireGuard needs it).

Or just run `menu.bat`.

### What's new on SBS

Run `list_sbs.ps1` (or press L in the menu). Choose how far back to look, from 2 days to a year
or everything, and optionally type a word to search the titles for. It writes `sbs_list.txt`,
newest first, with a link under each title. Paste the links you want into `scrape_sbs.ps1`.

- Reading SBS takes a minute or two. The titles are then kept in `sbs_cache.json` for 12 hours, so
  asking again for another period or word is instant. `list_sbs.ps1 -Refresh` reads SBS again, but
  don't do that repeatedly: SBS temporarily blocks an address that sends too many requests.
- A series with a new season keeps the date it first appeared, so older series in SBS's own
  "Recently Added" collection are listed separately at the end.
- SBS has no complete list any more. This merges its collections and browse pages, so a title that
  is in none of them won't show up.
- To skip the questions: `list_sbs.ps1 -Days 7 -Find "crime"`.

If Windows says "running scripts is disabled", run them as
`powershell -ExecutionPolicy Bypass -File download_sbs.ps1`.

### Queue file options

```
sbstv     = D:\video\sbs\tv        # base folders (first lines of the queue)
sbsmovies = D:\video\sbs\movies
iview     = D:\video\iview
youtube   = D:\video\youtube
abclisten = D:\audio\abc listen
default   = D:\video\misc
bbc       = D:\video\bbc           # (in bbc_queue.txt)

DEST=E:\somewhere\else             # manual destination for the lines that follow
DEST=AUTO                          # back to auto-routing
# comment lines are ignored
```

### Notes and gotchas

- **Geography:** SBS and iView are Australia-only and BBC iPlayer is UK-only. Keep BBC in its own
  queue and never mix them in one run.
- **SBS series pages** can't be downloaded directly. Use `scrape_sbs.ps1` or paste episode URLs
  (the ones ending in a number). One-off programs (`/ondemand/tv-program/...`) and movies can
  be pasted into the scraper or straight into the queue.
- **SBS collections** (`/ondemand/collection/<name>`, e.g. the Up series) can be pasted into the
  scraper. It queues every film and one-off program in the collection, plus every episode of each
  series in it.
- **ABC Listen:** paste an episode link to get that episode, or a program link
  (`https://www.abc.net.au/listen/programs/<name>`) into the scraper to get every episode.
  Files go to `abc listen\<Program>` as MP3.
- **iView:** `/show/<name>` alone downloads only the latest season. Use the scraper for all
  seasons, or `/show/<name>/series/2` for a specific one.
- **BBC:** a wall of "Downloading MPD manifest" lines and a few m3u8 403 warnings are normal.
- YouTube is capped at 1080p. Paste a channel (`https://www.youtube.com/@name`) or playlist link
  into the scraper to queue each video on its own line, so you can check and trim the list before
  downloading. A channel link lists its normal videos only (not Shorts or live streams).
- DRM services (Netflix, Stan, Disney+, Prime) won't work.
- Re-running is safe. To force a re-download, remove the item's line from `downloaded.txt`.

Only download content you're entitled to watch, and respect each service's terms.

## Licence

[Unlicense](LICENSE) (public domain), the same as yt-dlp.
