# scrape_sbs.ps1
# Expand an SBS / ABC iView / BBC iPlayer series page into individual episode
# URLs and auto-append them to the right queue: BBC URLs go to bbc_queue.txt
# (needs a UK VPN, run via download_bbc.ps1), everything else to sbs_queue.txt.
#
#   SBS  : yt-dlp cannot enumerate SBS series landing pages, so we scrape the
#          episode links straight out of the page HTML.
#   iView: episode lists come from ABC's JSON API (yt-dlp's show extractor broke).
#   BBC  : yt-dlp enumerates /iplayer/episodes/<id> natively.
#   ABC Listen: program pages walked via ?page=N; episodes queued
#          to sbs_queue.txt and saved as MP3 under D:\audio\abc listen\<Program>.
#   YouTube: queued as-is.

# -Url <link> -OutFile <file> = expand that one link, write the links found to
# the file, ask nothing and leave the queues alone (used by sbs_gui.ps1).
# Each line is the link, then a tab and the title where the site gives one.
param([string]$Url, [string]$OutFile)
$askFor = $Url; $single = [bool]$Url; $asked = $false
$names = @{}                                     # link -> title
if ($single) { $ProgressPreference = 'SilentlyContinue'; try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch {} }

$scriptDir      = Split-Path -Parent $MyInvocation.MyCommand.Path
$queueFile      = Join-Path $scriptDir "sbs_queue.txt"
$bbcQueueFile   = Join-Path $scriptDir "bbc_queue.txt"
$ytdlp          = Join-Path $scriptDir "yt-dlp.exe"

if (-not (Test-Path $ytdlp)) {
    Write-Host "ERROR: yt-dlp.exe not found in $scriptDir"
    if (-not $single) { Read-Host "Press Enter to close" }
    exit 1
}

# SBS page -> episode/video links found in its HTML (each ends in a numeric ID).
function Get-SbsLinks($html) {
    $m = [regex]::Matches($html, '/ondemand/(?:watch|tv-series|tv-program|movie)/[^"'']*?/\d{6,}')
    $m | ForEach-Object { "https://www.sbs.com.au" + $_.Value } | Select-Object -Unique
}

# SBS collection (/ondemand/collection/<slug>) -> all its titles, from SBS's
# catalogue API (the same one the website uses). It returns 50 titles a time;
# meta.nextCursor is passed back as ?cursor= until there is none left.
# Returns $null if the API can't be reached, so the caller can fall back to
# reading the page itself.
function Get-SbsCollectionTitlesApi($slug) {
    $titles = [System.Collections.Generic.List[object]]::new()
    $api = "https://catalogue.pr.sbsod.com/collections/$slug"
    $cursor = $null
    for ($page = 1; $page -le 100; $page++) {
        $u = $api
        if ($cursor) { $u = "$api" + "?cursor=" + [uri]::EscapeDataString($cursor) }
        try { $d = Invoke-RestMethod $u -ErrorAction Stop } catch { if ($page -eq 1) { return $null } else { break } }
        foreach ($it in $d.items) {
            $titles.Add([pscustomobject]@{ Type = "$($it.entityType)"; Title = "$($it.title)"; Slug = "$($it.slug)"; Id = "$($it.mpxMediaID)" })
        }
        $cursor = $d.meta.nextCursor
        if (-not $cursor) { break }
    }
    $titles
}

# Fallback: read the titles from the collection page itself (only the first 50).
# The page has no plain links: its title list sits in a packed data block
# (streamController.enqueue("...")). That block is a flat JSON array where an
# object such as {"_58":373} means key = item 58, value = item 373. Each title
# is an object with entityType (MOVIE / TV_PROGRAM / TV_SERIES), slug and,
# for single videos, mpxMediaID.
function Get-SbsCollectionTitles($html) {
    $m = [regex]::Match($html, 'streamController\.enqueue\(("(?:[^"\\]|\\.)*")\)')
    if (-not $m.Success) { return @() }
    $text = ('[' + $m.Groups[1].Value + ']' | ConvertFrom-Json)[0]
    $arr  = $text | ConvertFrom-Json
    $titles = [System.Collections.Generic.List[object]]::new()
    $seen = @{}
    foreach ($o in $arr) {
        if ($o -isnot [System.Management.Automation.PSCustomObject]) { continue }
        $d = @{}
        foreach ($p in $o.PSObject.Properties) {
            if ($p.Name -notmatch '^_(\d+)$') { continue }
            $k = $arr[[int]$matches[1]]
            $v = $p.Value
            if ($v -is [int] -or $v -is [long]) {
                if ($v -ge 0 -and $v -lt $arr.Count) { $v = $arr[$v] } else { $v = $null }
            }
            if ($k -is [string]) { $d[$k] = $v }
        }
        if (-not $d.slug -or -not $d.entityType) { continue }
        $key = "$($d.entityType)|$($d.slug)"
        if ($seen[$key]) { continue }
        $seen[$key] = $true
        $titles.Add([pscustomobject]@{ Type = "$($d.entityType)"; Title = "$($d.title)"; Slug = "$($d.slug)"; Id = "$($d.mpxMediaID)" })
    }
    $titles
}

$sbsUrls = [System.Collections.Generic.List[string]]::new()
$bbcUrls = [System.Collections.Generic.List[string]]::new()

while ($true) {
    if ($single) {
        if ($asked) { break }
        $asked = $true; $url = $askFor
    } else { $url = Read-Host "`nEnter an SBS, iView, ABC Listen, BBC or YouTube URL (or press Enter to finish)" }
    $url = $url.Trim()
    if ($url -eq "") { break }

    $urls    = $null
    $isBbc   = $false

    if ($url -match "sbs\.com\.au") {
        # SBS: scrape episode links (each ends in a numeric ID) from the HTML.
        Write-Host "Scraping SBS page: $url"
        try {
            $html = (Invoke-WebRequest $url -UseBasicParsing -ErrorAction Stop).Content
        } catch {
            Write-Host "ERROR: Could not fetch page - $_"; continue
        }
        if ($url -match "/ondemand/collection/") {
            # Collection = a shelf of titles (films, one-off programs, series).
            # Films and one-offs are queued directly; each series page is
            # fetched and its episodes queued, as for a normal series page.
            $collected = [System.Collections.Generic.List[string]]::new()
            $slug = ($url -replace '[?#].*$', '' -replace '/$', '') -replace '^.*/collection/', ''
            $all = Get-SbsCollectionTitlesApi $slug
            if ($null -eq $all) {
                Write-Host "  (SBS catalogue API unavailable - reading the page instead, first 50 titles only)"
                $all = Get-SbsCollectionTitles $html
            }
            # Collections of collections (e.g. browse-by-collection) are skipped:
            # paste the individual collection link instead.
            $titles = @($all | Where-Object { $_.Type -in 'MOVIE', 'TV_PROGRAM', 'TV_SERIES' })
            if ($titles.Count -eq 0 -and @($all).Count -gt 0) {
                Write-Host "This page lists other collections, not shows. Paste one of those collection links instead."; continue
            }
            foreach ($t in $titles) {
                switch ($t.Type) {
                    "MOVIE"      { if ($t.Id) { $u = "https://www.sbs.com.au/ondemand/movie/$($t.Slug)/$($t.Id)"; $collected.Add($u); $names[$u] = $t.Title } }
                    "TV_PROGRAM" { if ($t.Id) { $u = "https://www.sbs.com.au/ondemand/tv-program/$($t.Slug)/$($t.Id)"; $collected.Add($u); $names[$u] = $t.Title } }
                    "TV_SERIES"  {
                        try {
                            $sh = (Invoke-WebRequest "https://www.sbs.com.au/ondemand/tv-series/$($t.Slug)" -UseBasicParsing -ErrorAction Stop).Content
                            $eps = @(Get-SbsLinks $sh)
                            Write-Host "  $($t.Title): $($eps.Count) episode(s)"
                            $eps | ForEach-Object { $collected.Add($_) }
                        } catch {
                            Write-Host "  $($t.Title): could not fetch series page - $_"
                        }
                    }
                }
            }
            Write-Host "Collection has $($titles.Count) title(s)"
            $urls = $collected | Select-Object -Unique
            if (-not $urls) { Write-Host "No titles found on the collection page (SBS may have changed its layout)."; continue }
        } else {
            $urls = Get-SbsLinks $html
        }
        # One-off pages (tv-program, movie) only link to themselves; if nothing
        # was found but the URL itself ends in a video ID, queue it as-is.
        if (-not $urls -and $url -match "/\d{6,}/?$") { $urls = @($url.TrimEnd('/')) }
    }
    elseif ($url -match "iview\.abc\.net\.au") {
        # iView: enumerate via ABC's own JSON API. (yt-dlp's iView show/series
        # extractor broke in Oct 2026 - "Unable to extract initial state" on every
        # show - but it still downloads single /video/ episodes fine.)
        #   /show/<name>               -> every season listed by the API
        #   /show/<name>/series/<N>    -> just that season
        #   anything with /video/<id>  -> queued as-is
        # Episode URLs use the /show/<name>/series/<N>/video/<id> deeplink form so
        # download_sbs.ps1 still routes them to iview\<Show Name>.
        $api = "https://api.iview.abc.net.au/v3"
        $url = $url -replace '[?#].*$', '' -replace '/series/?$', '' -replace '/$', ''
        $collected = [System.Collections.Generic.List[string]]::new()
        if ($url -match "/video/[A-Za-z0-9]+$") {
            $collected.Add($url)
        } elseif ($url -match "iview\.abc\.net\.au/show/([^/]+)(?:/series/([^/]+))?$") {
            $slug = $matches[1]
            $seasonPaths = @()
            if ($matches[2]) {
                $seasonPaths = @("/series/$slug/$($matches[2])")
                Write-Host "Expanding iView season: $slug series $($matches[2])"
            } else {
                Write-Host "Expanding iView show (all seasons): $slug"
                try {
                    $show = Invoke-RestMethod "$api/show/$slug" -ErrorAction Stop
                    $seasonPaths = @($show._embedded.seriesList | ForEach-Object { $_._links.self.href })
                } catch {
                    Write-Host "ERROR: iView API lookup failed for '$slug' - $_"; continue
                }
            }
            foreach ($sp in $seasonPaths) {
                try {
                    $season = Invoke-RestMethod "$api$sp" -ErrorAction Stop
                } catch {
                    Write-Host "  $sp : could not fetch - $_"; continue
                }
                $eps = $season._embedded.videoEpisodes
                if ($eps.items) { $eps = $eps.items }
                # API lists newest first; reverse so the queue runs Ep 1 upwards.
                $epUrls = @($eps | ForEach-Object { "https://iview.abc.net.au" + $_._links.deeplink.href })
                [array]::Reverse($epUrls)
                $eps | ForEach-Object { $names["https://iview.abc.net.au" + $_._links.deeplink.href] = "$($_.showTitle) $($_.title)" }
                Write-Host "  $($season.displaySubtitle): $($epUrls.Count) episode(s)"
                $epUrls | ForEach-Object { $collected.Add($_) }
            }
        } else {
            Write-Host "Unrecognised iView URL (expected /show/<name>...): $url"; continue
        }
        $urls = $collected | Select-Object -Unique
    }
    elseif ($url -match "bbc\.co\.uk") {
        $isBbc = $true
        # BBC iPlayer. A single /episode/<pid> link is queued directly as its clean
        # page URL - running yt-dlp on it does a full extraction (~40 s) and prints
        # the raw bbci.co.uk stream URL, which has no title (vf_... filenames),
        # routes to misc, and expires. An /episodes/<id> series page is listed
        # with --flat-playlist (a few seconds), keeping only episode page URLs.
        # NOTE: actual download needs a UK IP - listing works from anywhere.
        $collected = [System.Collections.Generic.List[string]]::new()
        if ($url -match "bbc\.co\.uk/iplayer/episode/([a-z0-9]+)") {
            $collected.Add("https://www.bbc.co.uk/iplayer/episode/$($matches[1])")
        } else {
            Write-Host "Expanding BBC iPlayer series: $url"
            $out = & $ytdlp --flat-playlist --no-warnings --print "%(url)s" $url 2>&1
            $out | ForEach-Object { "$_" } |
                Where-Object { $_ -match '^https://www\.bbc\.co\.uk/iplayer/episode/' } |
                ForEach-Object { $collected.Add($_) }
        }
        $urls = $collected | Select-Object -Unique
    }
    elseif ($url -match "abc\.net\.au/listen/programs/([^/?#]+)") {
        # ABC Listen (radio/podcast, MP3). yt-dlp downloads single episodes but
        # cannot list a program, so walk /listen/programs/<prog>?page=N (about 10
        # new episodes per page) until a page errors (404) or adds nothing.
        # Not /episodes?page=N: that 308-redirects and PowerShell 5.1 won't follow.
        $prog = $matches[1]
        $epRe = "/listen/programs/$([regex]::Escape($prog))/[^/""'\s?#]+/\d{6,}"
        if ($url -match "$epRe/?(?:[?#]|$)") {
            $urls = @($url -replace '[?#].*$', '' -replace '/$', '')
        } else {
            Write-Host "Listing ABC Listen program: $prog"
            $seen = [System.Collections.Generic.List[string]]::new()
            for ($p = 1; $p -le 200; $p++) {
                try {
                    $html = (Invoke-WebRequest "https://www.abc.net.au/listen/programs/$($prog)?page=$p" -UseBasicParsing -ErrorAction Stop).Content
                } catch { break }
                $new = 0
                foreach ($mm in [regex]::Matches($html, $epRe)) {
                    $u = "https://www.abc.net.au" + $mm.Value
                    if (-not $seen.Contains($u)) { $seen.Add($u); $new++ }
                }
                Write-Host "  page $p : $new new"
                if ($new -eq 0) { break }
            }
            $urls = $seen
        }
    }
    elseif ($url -match "youtube\.com|youtu\.be") {
        # YouTube: a single video is queued as-is. A channel or playlist is
        # listed with yt-dlp --flat-playlist (quick, no downloading) and each
        # video queued on its own line, so the list can be checked and trimmed
        # before downloading. A bare channel link (@name) gets /videos added
        # so only its normal videos are listed (not Shorts or live streams).
        if ($url -match "youtube\.com/(watch\?|shorts/[A-Za-z0-9_-]+|live/[A-Za-z0-9_-]+)|youtu\.be/") {
            $urls = @($url)
        } else {
            $listUrl = $url -replace '[?#].*$', '' -replace '/$', ''
            if ($url -match "[?&]list=") { $listUrl = $url }
            if ($listUrl -match "youtube\.com/(@[^/]+|channel/[^/]+|c/[^/]+|user/[^/]+)$") { $listUrl += "/videos" }
            Write-Host "Listing YouTube videos: $listUrl"
            $out = & $ytdlp --encoding utf-8 --flat-playlist --no-warnings --print "%(url)s %(title)s" $listUrl 2>&1
            $urls = @($out | ForEach-Object { $u, $name = "$_" -split ' ', 2; $names[$u] = $name; $u } |
                Where-Object { $_ -match '^https://www\.youtube\.com/(watch\?v=|shorts/)' } | Select-Object -Unique)
            if ($urls.Count -eq 0) {
                Write-Host "  Could not list the videos - queueing the link as-is (yt-dlp will download them all)."
                $urls = @($url)
            }
        }
    }
    else {
        Write-Host "Not an SBS, iView, ABC Listen, BBC or YouTube URL - skipping."; continue
    }

    if (-not $urls -or @($urls).Count -eq 0) {
        Write-Host "No episodes found (check the URL, or the page may need login)."
        continue
    }

    # Assign the list reference directly. Do NOT use `$target = if (...) {...}`:
    # an `if` used as an expression writes its branch to the output stream, and
    # because these are List[string] (enumerable) an EMPTY list unrolls to
    # nothing, leaving $target = $null (the "call a method on null" error).
    if ($isBbc) { $target = $bbcUrls } else { $target = $sbsUrls }
    Write-Host "Found $(@($urls).Count) episode(s):"
    $urls | ForEach-Object { Write-Host "  $_"; $target.Add($_) }
}

if ($single) {
    $found = @($sbsUrls) + @($bbcUrls)
    if ($OutFile) { [IO.File]::WriteAllLines($OutFile, [string[]]@($found | ForEach-Object { "$_`t$($names[$_])" })) }
    if ($found.Count) { exit 0 } else { exit 2 }
}

# Nothing entered / collected: just close, no prompt.
if ($sbsUrls.Count -eq 0 -and $bbcUrls.Count -eq 0) { exit }

# Auto-append each list to its queue (no confirmation).
if ($sbsUrls.Count -gt 0) {
    Add-Content $queueFile ("`n" + ($sbsUrls -join "`n"))
    Write-Host "`nAppended $($sbsUrls.Count) URL(s) to sbs_queue.txt  (run download_sbs.ps1)"
}
if ($bbcUrls.Count -gt 0) {
    Add-Content $bbcQueueFile ("`n" + ($bbcUrls -join "`n"))
    Write-Host "`nAppended $($bbcUrls.Count) URL(s) to bbc_queue.txt  (run download_bbc.ps1 - needs UK VPN)"
}

Read-Host "Press Enter to close"
