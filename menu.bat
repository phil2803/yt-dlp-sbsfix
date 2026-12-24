@echo off
rem menu.bat - one-key launcher for the SBS / iView / BBC downloader.
setlocal
cd /d "%~dp0"
if not exist "download_sbs.ps1" (
  echo.
  echo    The other files are not here. If you opened this from inside the zip,
  echo    unzip everything into a folder first, then open menu.bat from there.
  echo.
  pause
  exit /b 1
)

rem Offer to fetch yt-dlp and ffmpeg if they are missing. "where" looks in this
rem folder and on the PATH.
set need=
if not exist "yt-dlp.exe" set need=1
where /q ffmpeg.exe || set need=1
where /q ffprobe.exe || set need=1
if defined need (
  powershell -NoProfile -ExecutionPolicy Bypass -File "get_tools.ps1"
  if errorlevel 2 (echo.) else (echo. & pause)
)

rem The first time, make the two queue files.
if not exist "sbs_queue.txt" (
  >"sbs_queue.txt" (
    echo # Links to download from SBS, iView, ABC Listen and YouTube, one per line.
    echo # Lines that start with # are ignored.
    echo #
    echo # Videos go to D:\video, or to your Videos folder if there is no D: drive.
    echo # To choose a folder yourself, edit its line here and remove the # at the start.
    echo # sbstv     = D:\video\sbs\tv
    echo # sbsmovies = D:\video\sbs\movies
    echo # iview     = D:\video\iview
    echo # youtube   = D:\video\youtube
    echo # abclisten = D:\audio\abc listen
    echo # default   = D:\video\misc
    echo.
  )
)
if not exist "bbc_queue.txt" (
  >"bbc_queue.txt" (
    echo # Links to download from BBC iPlayer, one per line. This needs a UK VPN.
    echo # To choose the folder yourself, edit this line and remove the # at the start.
    echo # bbc = D:\video\bbc
    echo.
  )
)

:menu
cls
echo.
echo    SBS / ABC iView / BBC iPlayer downloader
echo    =======================================
echo.
echo    [L]  List what's new on SBS                 (list_sbs.ps1)
echo    [1]  Scrape a series page into a queue      (scrape_sbs.ps1)
echo.
echo    [2]  Download AU queue - SBS/iView/YouTube  (download_sbs.ps1)
echo    [3]  Download BBC queue - brings up UK VPN   (download_bbc.ps1)
echo.
echo    [E]  Edit  sbs_list.txt    (what's new list, made by L)
echo    [4]  Edit  sbs_queue.txt   (AU sources)
echo    [5]  Edit  bbc_queue.txt   (BBC, UK only)
echo    [6]  View  downloaded.txt  (archive of finished items)
echo.
echo    [U]  Look for updates      (yt-dlp and this downloader)
echo    [Q]  Quit
echo.
choice /c 123456LEQU /n /m "Choose: "
set c=%errorlevel%
echo.

if %c%==1 powershell -ExecutionPolicy Bypass -File "scrape_sbs.ps1"
if %c%==2 (powershell -ExecutionPolicy Bypass -File "download_sbs.ps1" & echo. & pause)
if %c%==3 (powershell -ExecutionPolicy Bypass -File "download_bbc.ps1" & echo. & pause)
if %c%==4 start "" notepad "sbs_queue.txt"
if %c%==5 start "" notepad "bbc_queue.txt"
if %c%==6 start "" notepad "downloaded.txt"
if %c%==7 (powershell -ExecutionPolicy Bypass -File "list_sbs.ps1" & echo. & pause)
if %c%==8 start "" notepad "sbs_list.txt"
if %c%==9 goto :eof
if %c%==10 (powershell -NoProfile -ExecutionPolicy Bypass -File "get_tools.ps1" -Update & echo. & pause)
goto menu
