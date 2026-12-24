@echo off
rem sbs_gui.bat - opens the window version of the downloader.
cd /d "%~dp0"
if not exist "%~dp0sbs_gui.ps1" (
  echo.
  echo    The other files are not here. If you opened this from inside the zip,
  echo    unzip everything into a folder first, then open sbs_gui.bat from there.
  echo.
  pause
  exit /b 1
)
start "SBS downloader is opening, please wait" powershell -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0sbs_gui.ps1"
