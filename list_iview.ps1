# list_iview.ps1
# Reads what is on ABC iView for the window's What's new list (sbs_gui.ps1).
#
# iView has no dated list, so this merges the "Recently Added" and "A-Z" lists on
# its category pages, then looks up when each title was added: a film or special
# has its own date, and a series gets the date of its newest episode.
#
# Left out: news bulletins, trailers, live streams, and titles that are only in
# the children's or education sections.
#
# The first read looks up about 1,000 titles and takes a few minutes. The dates
# are kept in iview_dates.json, so later reads only look up what has changed.
#
#   iview_cache.json   the list itself, in the same form as sbs_cache.json

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$cacheFile = Join-Path $scriptDir "iview_cache.json"
$datesFile = Join-Path $scriptDir "iview_dates.json"
$api       = "https://api.iview.abc.net.au/v3"
$pages     = 'drama', 'comedy', 'docs', 'lifestyle', 'arts', 'news', 'film'
# Bulletins and daily news programs. Four Corners, Landline and so on are kept.
$bulletins = '^(ABC (Late )?News\b.*|News Breakfast|Weekend Breakfast|Afternoon Briefing|The World( This Week)?|The Business|The Pacific|BTN Newsbreak|Asia News Week)$'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
[Net.ServicePointManager]::DefaultConnectionLimit = 8

# One lookup. Runs in several threads at once, so it must not use anything
# defined outside it. Kind = page, list, video or show.
$look = {
    param($api, $kind, $id, $shared)
    $out = [pscustomobject]@{ Kind = $kind; Id = $id; Items = @(); Start = ''; End = ''; Link = ''; Note = ''; Error = $null }
    function Get-Json($path) {
        for ($try = 1; $try -le 3; $try++) {
            if ($shared.Blocked) { $out.Error = 'stopped'; return }
            try {
                $q = [Net.HttpWebRequest]::Create("$api$path")
                $q.Timeout = 20000; $q.ReadWriteTimeout = 20000
                $q.AutomaticDecompression = 'GZip, Deflate'
                $a = $q.GetResponse()
                try { $text = (New-Object IO.StreamReader($a.GetResponseStream(), [Text.Encoding]::UTF8)).ReadToEnd() } finally { $a.Close() }
                $out.Error = $null
                return ($text | ConvertFrom-Json)
            } catch {
                $out.Error = "$_"
                if ($out.Error -match '\((403|429)\)') { $shared.Blocked = $true; return }
                if ($out.Error -match '\(404\)') { $out.Error = $null; return }      # gone from iView
                Start-Sleep -Seconds $try
            }
        }
    }
    # iView gives Sydney time without saying so. Kept as UTC, like SBS's.
    function Get-Utc($text) {
        if (-not $text) { return '' }
        $d = [datetime]::ParseExact($text, 'yyyy-MM-dd HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
        $z = [TimeZoneInfo]::FindSystemTimeZoneById('AUS Eastern Standard Time')
        if ($z.IsInvalidTime($d)) { $d = $d.AddHours(1) }      # the hour daylight saving skips
        [TimeZoneInfo]::ConvertTimeToUtc($d, $z).ToString('o')
    }
    if ($kind -eq 'page') {
        $d = Get-Json "/category/$id"
        $all = @($d._embedded.collections) + @($d._embedded.featured) + @($d._embedded.PSObject.Properties | ForEach-Object { $_.Value })
        $out.Items = @($all | Where-Object { $_.id -and $_.title -match '(^Recently Added$|A-Z$)' } | ForEach-Object { [pscustomobject]@{ Id = "$($_.id)"; Title = $_.title } } | Sort-Object Id -Unique)
    } elseif ($kind -eq 'list') {
        $d = Get-Json "/collection/$id"
        $out.Note = "$($d.title)"
        $out.Items = @(foreach ($i in $d.items) {
            if ($i.type -notin 'series', 'feature', 'episode') { continue }
            $path = "$($i._links.deeplink.href)"
            if ($path -notmatch '^/show/([^/]+)') { continue }
            [pscustomobject]@{ Type = $i.type; Id = "$($i.id)"; Slug = $matches[1]; Path = $path; Updated = "$($i.updated)"; Play = "$($i._links.highlightVideo.id)"
                               Title = $(if ($i.displayTitle) { $i.displayTitle } elseif ($i.showTitle) { $i.showTitle } else { $i.title }) }
        })
    } elseif ($kind -eq 'video') {
        $d = Get-Json "/video/$id"
        if ($d.pubDate) { $out.Start = Get-Utc $d.pubDate; $out.End = Get-Utc $d.expireDate }
    } else {
        $d = Get-Json "/show/$($id)?embed=seriesList,selectedSeries"
        $eps = @()
        $sel = $d._embedded.selectedSeries
        if ($sel) { $eps += @($sel._embedded.videoEpisodes.items; $sel._embedded.videoEpisodes) }
        # Every season has to be read: the newest episode can be a repeat from an old one.
        foreach ($s in @($d._embedded.seriesList | Where-Object { $_ -and $_.id -ne $sel.id })) {
            $x = Get-Json "$($s._links.self.href)"
            if ($out.Error) { break }
            $eps += @($x._embedded.videoEpisodes.items; $x._embedded.videoEpisodes)
        }
        $new = $eps | Where-Object { $_.pubDate -and $_.type -ne 'trailer' } | Sort-Object pubDate -Descending | Select-Object -First 1
        if ($new) {
            $out.Start = Get-Utc $new.pubDate; $out.End = Get-Utc $new.expireDate; $out.Note = "$($new.title)"
            $out.Link = "$($new._links.deeplink.href)" -replace '/video/.*$', ''
        }
    }
    $out
}

$shared = [hashtable]::Synchronized(@{ Blocked = $false })
$pool = [runspacefactory]::CreateRunspacePool(1, 4)
$pool.Open()
# Runs a set of lookups, a few at a time, and returns the answers in the same order.
function Invoke-Lookups($what, [int]$round, $jobs) {
    $jobs = @($jobs); $n = 0
    $run = foreach ($j in $jobs) {
        $ps = [powershell]::Create(); $ps.RunspacePool = $pool
        [void]$ps.AddScript($look.ToString()).AddArgument($api).AddArgument($j[0]).AddArgument($j[1]).AddArgument($shared)
        [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke() }
    }
    foreach ($r in $run) {
        $r.PS.EndInvoke($r.Handle)[0]
        $r.PS.Dispose(); $n++
        Write-Progress -Activity $what -Status "$n of $($jobs.Count)" -PercentComplete (100 * $n / $jobs.Count)
        if ($n -eq $jobs.Count -or $n % 5 -eq 0) { Write-Host "PROGRESS $round $n $($jobs.Count)" }      # for sbs_gui.ps1
    }
    Write-Progress -Activity $what -Completed
}
function Stop-Reading($why) {
    Write-Host ""; Write-Host $why
    exit 1
}
$refused = "iView is refusing requests from this address at the moment. The old list is kept. Try again in a few hours."

# ---- the lists
Write-Host "Reading iView's lists..."
$found = @(Invoke-Lookups 'Reading iView categories' 1 @($pages | ForEach-Object { , @('page', $_) }))
$lists = @($found | ForEach-Object { $_.Items } | Sort-Object Id -Unique)
if ($shared.Blocked) { Stop-Reading $refused }
if (@($found | Where-Object { $_.Error -or -not $_.Items.Count }).Count) { Stop-Reading "iView's category pages could not be read. The old list is kept." }
$read = @(Invoke-Lookups 'Reading iView lists' 2 @(@($lists | ForEach-Object { , @('list', $_.Id) }) + , @('list', 'recently-added')))
if ($shared.Blocked) { Stop-Reading $refused }
if (@($read | Where-Object { $_.Error -or -not $_.Items.Count }).Count) { Stop-Reading "Some of iView's lists could not be read. The old list is kept." }

$titles = [ordered]@{}; $dropped = @{}
foreach ($l in $read) {
    $recent = $l.Note -eq 'Recently Added'; $films = $l.Note -like 'Movies*'
    foreach ($i in $l.Items) {
        if ($i.Title -match $bulletins) { $dropped[$i.Title] = $true; continue }
        $key = if ($i.Type -eq 'feature') { "v:$($i.Id)" } else { "s:$($i.Slug)" }
        $t = $titles[$key]
        if (-not $t) {
            $t = [pscustomobject]@{ Key = $key; Title = $i.Title; Kind = $(if ($i.Type -eq 'feature') { 'Program' } else { 'Series' }); Link = $i.Path; Id = $i.Id; Slug = $i.Slug; Updated = ''; Play = ''; Recent = ''; Film = $false }
            $titles[$key] = $t
        }
        if ($films -and $i.Type -eq 'feature') { $t.Kind = 'Film' }
        if ($i.Type -eq 'series') { $t.Updated = $i.Updated; $t.Play = $i.Play }
        # The newest of its episodes in "Recently Added" (newest first), or just that it is there.
        if ($recent -and $i.Type -ne 'series' -and -not $t.Recent) { $t.Recent = $i.Id }
    }
}
Write-Host "  $($titles.Count) titles in $($read.Count) lists. Left out $($dropped.Count) news bulletins."

# ---- when each was added
$dates = @{}
if (Test-Path -LiteralPath $datesFile) {
    try { foreach ($d in ([IO.File]::ReadAllText($datesFile) | ConvertFrom-Json)) { foreach ($x in $d) { $dates[$x.Key] = $x } } } catch { $dates = @{} }
}
$utcNow = [datetime]::UtcNow.ToString('o'); $monthAgo = [datetime]::UtcNow.AddDays(-31).ToString('o')
# iView doesn't always mark a series as changed when it gets a new episode. So the
# ones still getting episodes are looked up every time, and the rest in turn.
$inTurn = @{}
foreach ($d in ($dates.Values | Where-Object { $_.Key -like 's:*' } | Sort-Object Checked | Select-Object -First 40)) { $inTurn[$d.Key] = $true }
$ask = @(foreach ($t in $titles.Values) {
    $d = $dates[$t.Key]
    $sign = if ($t.Kind -eq 'Series') { "$($t.Updated)|$($t.Play)|$($t.Recent)" } else { $t.Recent }
    $t | Add-Member Sign $sign
    if (-not $d -or -not $d.Start) { $t }
    elseif ($d.End -and [string]::CompareOrdinal($d.End, $utcNow) -lt 0) { $t }       # it had expired, so it has been added again
    elseif ($t.Kind -eq 'Series' -and ($d.Sign -ne $sign -or $inTurn[$t.Key] -or [string]::CompareOrdinal($d.Start, $monthAgo) -gt 0)) { $t }
    elseif ($t.Kind -ne 'Series' -and $sign -and -not $d.Sign) { $t }
})
$bad = 0
if ($ask.Count) {
    Write-Host "Looking up $($ask.Count) dates$(if ($ask.Count -gt 300) { ' (a few minutes the first time)' })..."
    $k = 0
    foreach ($r in (Invoke-Lookups 'Looking up dates' 3 @($ask | ForEach-Object { , @($(if ($_.Kind -eq 'Series') { 'show' } else { 'video' }), $(if ($_.Kind -eq 'Series') { $_.Slug } else { $_.Id })) }))) {
        $t = $ask[$k]; $k++
        if ($r.Error) { $bad++; continue }
        $dates[$t.Key] = [pscustomobject]@{ Key = $t.Key; Sign = $t.Sign; Checked = $utcNow; Start = $r.Start; End = $r.End; Link = $r.Link; Note = $r.Note }
    }
}
$pool.Close()
# Titles that have left iView are forgotten, so if one returns it gets a new date.
$keep = @($titles.Keys | Where-Object { $dates[$_] } | ForEach-Object { $dates[$_] })
# Note the ones that have left Recently Added, so that coming back counts as new. One whose
# lookup failed keeps its old mark, and so is tried again next time.
foreach ($k in @($titles.Keys)) { if ($titles[$k].Kind -ne 'Series' -and $dates[$k] -and -not $titles[$k].Sign) { $dates[$k].Sign = '' } }
if ($keep.Count) { [IO.File]::WriteAllText($datesFile, (ConvertTo-Json $keep -Compress)) }
if ($shared.Blocked) { Stop-Reading $refused }
if ($bad -gt 20) { Stop-Reading "$bad dates could not be looked up. The old list is kept. Refresh again to carry on from here." }
if ($bad) { Write-Host "  $bad could not be looked up this time." }

$list = @(foreach ($t in $titles.Values) {
    $d = $dates[$t.Key]
    if (-not $d -or -not $d.Start) { continue }                 # only a trailer so far, or gone
    $link = if ($d.Link) { $d.Link } else { $t.Link }
    [pscustomobject]@{ Start = $d.Start; End = $d.End; Kind = $t.Kind; Title = $t.Title; Year = ''; Link = "https://iview.abc.net.au$link"
                       Note = $(if ($t.Kind -eq 'Series' -and $d.Note) { "Newest: $($d.Note)" } else { '' }) }
})
if (-not $list.Count) { Stop-Reading "Nothing could be read from iView. The old list is kept." }
[IO.File]::WriteAllText($cacheFile, (ConvertTo-Json $list -Compress))
Write-Host "Read $($list.Count) titles from iView."
exit 0
