# list_sbs.ps1
# "What's new on SBS On Demand": asks how far back to look, then writes
# sbs_list.txt with the date, title and link of everything SBS added in that
# time. Copy a link from the list and paste it into scrape_sbs.ps1.
#
# There is no single "everything" feed any more, so this starts from SBS's
# "Recently Added", browse and home pages, follows every collection and page they
# lead to (using the same catalogue service as the website) and merges them.
# A title that is in none of those will not be listed.
#
# Optional, to skip the questions:  list_sbs.ps1 -Days 7 -Find "crime" -NoOpen
#   -Days 0 = everything, any date.
#   -Refresh = read SBS again now.
#   -CacheOnly = update sbs_cache.json and leave sbs_list.txt alone (sbs_gui.ps1).
#
# One read is about 600 requests, and SBS blocks an address that sends too many.
# So the titles are kept in sbs_cache.json for 12 hours: asking again for another
# period or word is instant and sends SBS nothing.

param([int]$Days = -1, [string]$Find, [switch]$NoOpen, [switch]$Refresh, [switch]$CacheOnly)

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$listFile  = Join-Path $scriptDir "sbs_list.txt"
$cacheFile = Join-Path $scriptDir "sbs_cache.json"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

if ($Days -lt 0) {
    Write-Host ""
    Write-Host "List what SBS On Demand added in the last..."
    Write-Host "  1 = 2 days"
    Write-Host "  2 = 1 week"
    Write-Host "  3 = 1 month"
    Write-Host "  4 = 6 months"
    Write-Host "  5 = 1 year"
    Write-Host "  6 = Everything, any date"
    Write-Host "  Q = Quit"
    $choices = @{ '1' = 2; '2' = 7; '3' = 31; '4' = 183; '5' = 366; '6' = 0 }
    do {
        $c = (Read-Host "Choose").Trim()
        if ($c -eq 'q') { exit }
    } until ($choices.ContainsKey($c))
    $Days = $choices[$c]
    if (-not $PSBoundParameters.ContainsKey('Find')) {
        $Find = Read-Host "Only titles containing (or press Enter for all)"
    }
}
$Find = "$Find".Trim()

# Reads one whole collection or page (50 titles at a time). Runs in several
# threads at once, so it must not use anything defined outside it.
$readNode = {
    param($path, $shared)                            # e.g. collections/true-crime
    $items = @(); $links = @(); $cursor = $null; $err = $null
    for ($n = 1; $n -le 100; $n++) {
        $u = "https://catalogue.pr.sbsod.com/$path"
        if ($cursor) { $u += "?cursor=" + [uri]::EscapeDataString($cursor) }
        $text = $null
        for ($try = 1; $try -le 3 -and -not $text; $try++) {
            if ($shared.Blocked) { $err = "stopped"; break }
            try {
                $q = [Net.HttpWebRequest]::Create($u)
                $q.Timeout = 20000; $q.ReadWriteTimeout = 20000
                $q.AutomaticDecompression = 'GZip, Deflate'
                $a = $q.GetResponse()
                try {   # read as UTF-8, or accented titles are garbled
                    $text = (New-Object IO.StreamReader($a.GetResponseStream(), [Text.Encoding]::UTF8)).ReadToEnd()
                } finally { $a.Close() }
            } catch {
                $err = "$_"
                if ($err -match '\((403|429)\)') { $shared.Blocked = $true; break }
                if ($err -match '\(404\)') { $err = $null; break }   # a dead link on SBS's side
                Start-Sleep -Seconds $try
            }
        }
        if (-not $text) { break }
        $err = $null
        $d = $text | ConvertFrom-Json
        $items += @($d.items | Where-Object { $_ })
        foreach ($sec in $d.sections) {              # a page is a set of shelves
            $items += $sec
            $items += @($sec.items | Where-Object { $_ })
        }
        $cursor = $d.meta.nextCursor
        if (-not $cursor) { break }
    }
    foreach ($i in $items) {
        if (-not $i.slug) { continue }
        if ($i.entityType -in 'CURATED_COLLECTION', 'DYNAMIC_COLLECTION') { $links += "collections/$($i.slug)" }
        elseif ($i.entityType -eq 'PAGE') { $links += "pages/$($i.slug)" }
    }
    $keep = @($items | Where-Object { $_.entityType -in 'MOVIE', 'TV_PROGRAM', 'TV_SERIES' })
    [pscustomobject]@{ Path = $path; Items = $keep; Links = @($links | Select-Object -Unique); Error = $err }
}

$kinds  = @{ 'MOVIE' = 'Film'; 'TV_PROGRAM' = 'Program'; 'TV_SERIES' = 'Series' }
$failed = @(); $titles = $null; $readAt = Get-Date

if (-not $Refresh -and (Test-Path $cacheFile)) {
    $age = (Get-Date) - (Get-Item $cacheFile).LastWriteTime
    if ($age.TotalHours -lt 12) {
        try {
            $titles = @([IO.File]::ReadAllText($cacheFile) | ConvertFrom-Json | ForEach-Object { $_ })
            $readAt = (Get-Item $cacheFile).LastWriteTime
            Write-Host ""
            Write-Host "Using the titles read from SBS at $($readAt.ToString('h:mm tt')) (kept for 12 hours)."
        } catch { $titles = $null }
    }
}

if (-not $titles) {
    Write-Host ""
    Write-Host "Reading SBS's collections (usually a minute or two)..."
    $todo = @('collections/recently-added', 'collections/browse-by-collection', 'collections/browse-by-movie-collection',
              'collections/browse-by-language', 'pages/home', 'pages/movies', 'pages/tv-shows')
    $known = @{}; $todo | ForEach-Object { $known[$_] = $true }
    $results = @()
    $shared = [hashtable]::Synchronized(@{ Blocked = $false })
    $pool = [runspacefactory]::CreateRunspacePool(1, 3)
    $pool.Open()
    # Each round reads what the one before led to. Rounds 4 and 5 found nothing new.
    for ($round = 1; $round -le 3 -and $todo.Count -and -not $shared.Blocked; $round++) {
        $jobs = foreach ($t in $todo) {
            $ps = [powershell]::Create()
            $ps.RunspacePool = $pool
            [void]$ps.AddScript($readNode.ToString()).AddArgument($t).AddArgument($shared)
            [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke() }
        }
        $next = @(); $n = 0
        foreach ($j in $jobs) {
            $r = $j.PS.EndInvoke($j.Handle)[0]
            $j.PS.Dispose(); $n++
            $results += $r
            foreach ($l in $r.Links) { if (-not $known[$l]) { $known[$l] = $true; $next += $l } }
            Write-Progress -Activity "Reading SBS collections, round $round" -Status "$n of $($todo.Count)" -PercentComplete (100 * $n / $todo.Count)
            if ($CacheOnly) { Write-Host "PROGRESS $round $n $($todo.Count)" }     # for sbs_gui.ps1
        }
        Write-Host "  Round ${round}: read $($todo.Count)"
        $todo = $next
    }
    Write-Progress -Activity "Reading SBS collections" -Completed
    $pool.Close()

    $failed = @($results | Where-Object { $_.Error })
    foreach ($f in $failed) { Write-Host "  WARNING: could not read all of '$($f.Path)' - $($f.Error)" }

    if ($shared.Blocked) {
        Write-Host ""
        Write-Host "SBS is refusing requests from this address at the moment, usually because too"
        Write-Host "many were sent in a short time. No new list was written. Try again in a few hours."
        if (-not $NoOpen) { Read-Host "Press Enter to close" }
        exit 1
    }

    $seen = @{}
    # recently-added is read first, so its copy of a title is the one kept.
    $titles = @(foreach ($r in $results) {
        foreach ($i in $r.Items) {
            if (-not $i.slug -or -not $i.availability.start) { continue }
            if ($i.entityType -ne 'TV_SERIES' -and -not $i.mpxMediaID) { continue }
            switch ($i.entityType) {
                'MOVIE'      { $link = "https://www.sbs.com.au/ondemand/movie/$($i.slug)/$($i.mpxMediaID)" }
                'TV_PROGRAM' { $link = "https://www.sbs.com.au/ondemand/tv-program/$($i.slug)/$($i.mpxMediaID)" }
                'TV_SERIES'  { $link = "https://www.sbs.com.au/ondemand/tv-series/$($i.slug)" }
            }
            if ($seen[$link]) { continue }
            $seen[$link] = $true
            $start = $i.availability.start
            if ($start -is [datetime]) { $start = $start.ToUniversalTime().ToString('o') }
            [pscustomobject]@{ Start = $start; Kind = $kinds["$($i.entityType)"]; Title = "$($i.title)"; Year = $i.releaseYear
                               Link = $link; Recent = ($r.Path -eq 'collections/recently-added') }
        }
    })
    if ($titles.Count -eq 0) {
        Write-Host "ERROR: nothing could be read from SBS, so no list was written. Try again later."
        if (-not $NoOpen) { Read-Host "Press Enter to close" }
        exit 1
    }
    # Only a complete read is worth keeping.
    if ($failed.Count -eq 0) { [IO.File]::WriteAllText($cacheFile, (ConvertTo-Json $titles -Compress)) }
}

if ($CacheOnly) { exit 0 }

$now   = Get-Date
$since = if ($Days -gt 0) { $now.Date.AddDays(-$Days) } else { [datetime]::MinValue }
$new   = @(); $returning = @()
foreach ($t in $titles) {
    if ($Find -and $t.Title.IndexOf($Find, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
    $start = $t.Start
    if ($start -isnot [datetime]) {
        $start = [datetime]::Parse($start, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
    }
    $start = $start.ToLocalTime()
    if ($start -gt $now) { continue }                # listed, but not available yet
    $row = [pscustomobject]@{ Date = $start; Kind = $t.Kind; Title = $t.Title; Year = $t.Year; Link = $t.Link }
    if ($start -ge $since) { $new += $row }
    elseif ($t.Recent -and $t.Kind -eq 'Series') { $returning += $row }
}

$new       = @($new | Sort-Object @{ Expression = { $_.Date.Date }; Descending = $true }, Title)
$returning = @($returning | Sort-Object Title)
$period = if ($Days -gt 0) { "added in the last $Days days" } else { "everything found, any date" }
if ($Find) { $period += ", titles containing '$Find'" }

$out = [Collections.Generic.List[string]]::new()
$out.Add("SBS On Demand - $period")
$out.Add("Read from SBS $($readAt.ToString('d MMM yyyy HH:mm')). $($new.Count) title(s), newest first.")
$out.Add("Copy the link under a title and paste it into scrape_sbs.ps1.")
if ($failed.Count) { $out.Add("NOTE: $($failed.Count) collection(s) could not be read, so some titles may be missing.") }
$out.Add("_" * 78)
$day = $null
foreach ($t in $new) {
    $d = $t.Date.ToString('ddd d MMM yyyy')
    if ($d -ne $day) { $out.Add(""); $out.Add("=== $d ==="); $day = $d }
    $y = if ($t.Year) { " ($($t.Year))" } else { "" }
    $out.Add(""); $out.Add("$($t.Title)$y  [$($t.Kind)]"); $out.Add($t.Link)
}
if ($returning.Count) {
    $out.Add(""); $out.Add("_" * 78); $out.Add("")
    $out.Add("OLDER SERIES IN SBS'S 'RECENTLY ADDED' ($($returning.Count))")
    $out.Add("Often a new season or new episodes. SBS only gives the date the series first")
    $out.Add("appeared, so these could not be matched to the period you chose.")
    foreach ($t in $returning) { $out.Add(""); $out.Add("$($t.Title)  [Series, first added $($t.Date.ToString('MMM yyyy'))]"); $out.Add($t.Link) }
}
[IO.File]::WriteAllLines($listFile, $out, (New-Object Text.UTF8Encoding $true))

Write-Host ""
Write-Host "$($new.Count) title(s): $period."
if ($returning.Count) { Write-Host "Plus $($returning.Count) older series that SBS lists as recently added." }
Write-Host "Saved to $listFile"
if (-not $NoOpen) { Start-Process $listFile }
