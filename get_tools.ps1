# get_tools.ps1 - fetches the programs the downloader needs, if they are missing,
# and looks for newer versions.
#
#   yt-dlp.exe                 https://github.com/yt-dlp/yt-dlp
#   ffmpeg.exe, ffprobe.exe    https://github.com/GyanD/codexffmpeg  (gyan.dev, linked from ffmpeg.org)
#   deno.exe (for YouTube)     https://github.com/denoland/deno
#
# Each one comes from its maker's own release page on GitHub. The download is
# checked against the SHA-256 that GitHub lists for that file, and nothing is
# installed if it differs. A program that is already here is never replaced.
#
#   get_tools.ps1          say what is missing, ask, then fetch it
#   get_tools.ps1 -Yes     the same without asking (used by sbs_gui.ps1)
#   get_tools.ps1 -List    only return what is missing (used by sbs_gui.ps1)
#   get_tools.ps1 -Update  say if yt-dlp or the downloader is out of date, and offer to
#                          update (used by menu.bat)
#   -Check [-Now], -UpdateYtdlp   the same in two steps, without asking (sbs_gui.ps1)
#
# Keep this file plain ASCII: PowerShell 5.1 misreads anything else.
param([switch]$List, [switch]$Yes, [switch]$Update, [switch]$Check, [switch]$Now, [switch]$UpdateYtdlp)

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$packages = @(
    @{ Name = 'yt-dlp'; Repo = 'yt-dlp/yt-dlp';      Asset = '^yt-dlp\.exe$';                         MB = 23;  Files = @('yt-dlp.exe') }
    @{ Name = 'ffmpeg'; Repo = 'GyanD/codexffmpeg';  Asset = '^ffmpeg-.+-essentials_build\.zip$';     MB = 114; Files = @('ffmpeg.exe', 'ffprobe.exe') }
    @{ Name = 'deno';   Repo = 'denoland/deno';      Asset = '^deno-x86_64-pc-windows-msvc\.zip$';    MB = 42;  Files = @('deno.exe') }
)

# The scripts run yt-dlp.exe from this folder. yt-dlp finds the others here or
# anywhere on the PATH, so an ffmpeg installed some other way is fine too.
function Test-Tool([string]$file) {
    if (Test-Path -LiteralPath (Join-Path $scriptDir $file)) { return $true }
    return ($file -ne 'yt-dlp.exe' -and [bool](Get-Command $file -CommandType Application -ErrorAction SilentlyContinue))
}
function Get-Missing {
    foreach ($p in $packages) {
        $files = @($p.Files | Where-Object { -not (Test-Tool $_) })
        if ($files.Count) { [pscustomobject]@{ Name = $p.Name; MB = $p.MB; Files = $files; Package = $p } }
    }
}

# Working folders are named after the process that made them. One whose process
# has gone was left by a run that was stopped or closed.
Get-ChildItem -LiteralPath $scriptDir -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^get_tools_(\d+)\.tmp$' } | ForEach-Object {
    $owner = Get-Process -Id ([int]($_.Name -replace '\D')) -ErrorAction SilentlyContinue
    if (-not $owner -or $owner.ProcessName -notmatch '^(powershell|pwsh)$') { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
}

$missing = @(Get-Missing)
if ($List) { return $missing }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$ProgressPreference = 'SilentlyContinue'
$agent = 'sbsdownloader'

function Get-Reason($err) {
    $e = $err.Exception
    while ($e -and $e -isnot [Net.WebException] -and $e.InnerException) { $e = $e.InnerException }
    if ($e -is [Net.WebException]) {
        if ($e.Response) {
            $code = [int]$e.Response.StatusCode
            if ($code -in 403, 429) { return 'GitHub is refusing requests for now, usually because too many were sent. Try again in an hour.' }
            return "GitHub answered with error $code."
        }
        return 'Could not reach GitHub. Check your internet connection.'
    }
    return $e.Message
}

# ------------------------------------------------------------------ updates
$ytdlp = Join-Path $scriptDir 'yt-dlp.exe'
$appRepo = 'phil2803/yt-dlp-sbsfix'
$latestFile = Join-Path $scriptDir 'get_tools_latest.txt'
function Get-YtdlpVersion {
    if (-not (Test-Path -LiteralPath $ytdlp)) { return }
    $v = [string](Get-Item -LiteralPath $ytdlp).VersionInfo.ProductVersion          # quick; starting yt-dlp is not
    if ($v -match '^\s*(\d{4}\.\d+\.\d+(\.\d+)?)') { return $matches[1] }
    return ([string](& $ytdlp --ignore-config --version 2>$null | Select-Object -First 1)).Trim()
}
function Get-AppVersion {
    $f = Join-Path $scriptDir 'version.txt'
    if (Test-Path -LiteralPath $f) { return [IO.File]::ReadAllText($f).Trim() }
}
function Test-Newer([string]$latest, [string]$here) {
    try { return ([version]$latest -gt [version]$here) } catch { return $false }
}
function Get-LatestTag($repo) {
    try { return ([string](Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases/latest" -UserAgent $agent -UseBasicParsing -TimeoutSec 30).tag_name).TrimStart('v') }
    catch {
        if ($_.Exception -is [Net.WebException] -and $_.Exception.Response -and [int]$_.Exception.Response.StatusCode -eq 404) { return '' }     # no release yet
        throw
    }
}
# The newest versions. GitHub is asked once a day at most, unless $fresh.
function Get-Latest([bool]$fresh) {
    $l = @{}
    if (-not $fresh -and (Test-Path -LiteralPath $latestFile) -and ((Get-Date) - (Get-Item -LiteralPath $latestFile).LastWriteTime).TotalHours -lt 24) {
        foreach ($line in [IO.File]::ReadAllLines($latestFile)) { $k, $v = $line -split ' ', 2; $l[$k] = $v }
        return $l
    }
    $l['yt-dlp'] = Get-LatestTag 'yt-dlp/yt-dlp'
    $l['app'] = Get-LatestTag $appRepo
    try { [IO.File]::WriteAllLines($latestFile, [string[]]@($l.Keys | ForEach-Object { "$_ $($l[$_])" })) } catch { }
    return $l
}
# yt-dlp's own updater, which checks what it downloads. "stable" is the official release.
function Update-Ytdlp {
    $old = Get-YtdlpVersion
    & $ytdlp --ignore-config --update-to stable 2>&1 | ForEach-Object { Write-Host "   $_" }
    $new = Get-YtdlpVersion
    if ($new -and $new -ne $old) { Write-Host "yt-dlp is now $new."; return $true }
    Write-Host "ERROR: yt-dlp is still $old."
    return $false
}
if ($UpdateYtdlp) { if (Update-Ytdlp) { exit 0 } else { exit 1 } }
if ($Check -or $Update) {
    $hereY = Get-YtdlpVersion; $hereA = Get-AppVersion
    if ($Check) { Write-Host "HERE yt-dlp $hereY"; Write-Host "HERE app $hereA" }
    try { $latest = Get-Latest ($Now -or $Update) } catch { Write-Host "ERROR: $(Get-Reason $_)"; exit 1 }
    $newY = Test-Newer $latest['yt-dlp'] $hereY; $newA = Test-Newer $latest['app'] $hereA
    if ($Check) {
        if ($newY) { Write-Host "NEWER yt-dlp $($latest['yt-dlp'])" }
        if ($newA) { Write-Host "NEWER app $($latest['app'])" }
        exit 0
    }
    if ($newY) {
        Write-Host "   yt-dlp $hereY is here, and $($latest['yt-dlp']) is out."
        & choice.exe /c YN /n /m '   Update it now? [Y/N] '
        if ($LASTEXITCODE -eq 1) { [void](Update-Ytdlp) }
    } elseif ($hereY) { Write-Host "   yt-dlp $hereY is the newest." }
    if ($newA) {
        Write-Host "   This downloader is version $hereA, and $($latest['app']) is out."
        & choice.exe /c YN /n /m '   Open its download page? [Y/N] '
        if ($LASTEXITCODE -eq 1) { Start-Process "https://github.com/$appRepo/releases/latest" }
    } else { Write-Host "   This downloader is version $hereA$(if ($latest['app']) { ', the newest' })." }
    exit 0
}
if (-not $missing.Count) { Write-Host 'All the programs are here.'; exit 0 }

if ($Yes) { try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch { } }
else {
    Write-Host ''
    Write-Host '   Some programs the downloader needs are missing:'
    foreach ($m in $missing) { Write-Host "      $($m.Files -join ', ')  (about $($m.MB) MB)$(if ($m.Name -eq 'deno') { '  only for YouTube' })" }
    Write-Host ''
    Write-Host "   They can be downloaded now from their makers' own pages on GitHub."
    & choice.exe /c YN /n /m '   Download them now? [Y/N] '
    if ($LASTEXITCODE -ne 1) { exit 2 }
    Write-Host ''
}
if (-not [Environment]::Is64BitOperatingSystem) { Write-Host 'ERROR: These programs need 64-bit Windows.'; exit 1 }

Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
# The newest release's file for a package: its link, size and SHA-256.
function Find-Download($package) {
    $r = Invoke-RestMethod -Uri "https://api.github.com/repos/$($package.Repo)/releases/latest" -UserAgent $agent -UseBasicParsing -TimeoutSec 30
    $a = @($r.assets | Where-Object { $_.name -match $package.Asset })[0]
    if (-not $a) { throw "The newest release ($($r.tag_name)) has no file for Windows." }
    if ([string]$a.digest -notmatch '^sha256:([0-9a-fA-F]{64})$') { throw 'GitHub lists no SHA-256 for it, so it cannot be checked.' }
    return @{ Url = $a.browser_download_url; Size = [long]$a.size; Hash = $matches[1]; Version = $r.tag_name; File = $a.name }
}
$script:lastTold = [datetime]::MinValue
function Show-Progress([long]$done, [long]$all, [switch]$Now) {
    if (-not $Now -and ((Get-Date) - $script:lastTold).TotalMilliseconds -lt 400) { return }
    $script:lastTold = Get-Date
    if ($Yes) { [Console]::Out.WriteLine("PROGRESS $([int]($done / 1MB)) $([int]($all / 1MB))") }
    else { [Console]::Out.Write("`r   {0} of {1} MB   ", [int]($done / 1MB), [int]($all / 1MB)) }
}
function Save-Download($url, $path, [long]$before, [long]$all) {
    $req = [Net.HttpWebRequest]::Create($url)
    $req.UserAgent = $agent; $req.Timeout = 30000; $req.ReadWriteTimeout = 30000
    $res = $req.GetResponse()
    try {
        $in = $res.GetResponseStream(); $out = [IO.File]::Create($path)
        try {
            $buf = New-Object byte[] 262144; $done = $before
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) { $out.Write($buf, 0, $n); $done += $n; Show-Progress $done $all }
        } finally { $out.Dispose(); $in.Dispose() }
    } finally { $res.Dispose() }
}
function Get-Sha256($path) {
    $sha = [Security.Cryptography.SHA256]::Create(); $fs = [IO.File]::OpenRead($path)
    try { return [BitConverter]::ToString($sha.ComputeHash($fs)).Replace('-', '') } finally { $fs.Dispose(); $sha.Dispose() }
}
# Moves a finished program into place. Antivirus can hold a new file for a moment.
function Move-Tool($from, $file) {
    $to = Join-Path $scriptDir $file
    for ($try = 1; ; $try++) {
        if (Test-Path -LiteralPath $to) { return }
        try { [IO.File]::Move($from, $to); return } catch { if ($try -ge 10) { throw "$file could not be saved: $($_.Exception.InnerException.Message)" } }
        Start-Sleep -Seconds 1
    }
}

$failed = 0
$jobs = @()
foreach ($m in $missing) {
    try { $jobs += @{ Missing = $m; Get = (Find-Download $m.Package) } }
    catch { $failed++; Write-Host "ERROR: $($m.Name): $(Get-Reason $_)" }
}
[long]$all = 0; foreach ($j in $jobs) { $all += $j.Get.Size }
[long]$before = 0
$work = Join-Path $scriptDir "get_tools_$PID.tmp"
try {
    if ($jobs.Count) {
        # The zips and what comes out of them are here together for a moment.
        $drive = $null; try { $drive = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot($scriptDir)) } catch { }     # none for a network folder
        if ($drive -and $drive.AvailableFreeSpace -lt 600MB) { throw "Drive $($drive.Name) needs at least 600 MB free." }
        [void](New-Item -ItemType Directory -Path $work -Force -ErrorAction Stop)
    }
    foreach ($j in $jobs) {
        $m = $j.Missing; $get = $j.Get
        try {
            Write-Host "Getting $($m.Name) $($get.Version) from github.com/$($m.Package.Repo)"
            $file = Join-Path $work "$($m.Name).download"
            Save-Download $get.Url $file $before $all
            if (-not $Yes) { Write-Host '' }
            if ((Get-Sha256 $file) -ne $get.Hash) { throw 'The download does not match the SHA-256 GitHub lists, so it was thrown away. Try again.' }
            if ($get.File -like '*.zip') {
                $zip = [IO.Compression.ZipFile]::OpenRead($file)
                try {
                    foreach ($f in $m.Files) {
                        $entry = @($zip.Entries | Where-Object { $_.Name -eq $f })[0]
                        if (-not $entry) { throw "$f is not in $($get.File)." }
                        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $work "$f.new"), $true)
                    }
                } finally { $zip.Dispose() }
                Remove-Item -LiteralPath $file
            } else { [IO.File]::Move($file, (Join-Path $work "$($m.Files[0]).new")) }
            foreach ($f in $m.Files) { Move-Tool (Join-Path $work "$f.new") $f }
            Write-Host "   Checked and saved: $($m.Files -join ', ')"
        } catch { $failed++; Write-Host "ERROR: $($m.Name): $(Get-Reason $_)" }
        $before += $get.Size
        Show-Progress $before $all -Now
        if (-not $Yes) { Write-Host '' }
    }
} catch { $failed++; Write-Host "ERROR: $(Get-Reason $_)" }
finally { if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue } }

# Antivirus can also remove a program just after it is saved.
foreach ($m in @(Get-Missing)) { if (-not $failed) { Write-Host "ERROR: $($m.Files -join ', ') was saved but is gone again. Your antivirus may have removed it." ; $failed++ } }
if ($failed) { exit 1 }
Write-Host 'All the programs are ready.'
exit 0
