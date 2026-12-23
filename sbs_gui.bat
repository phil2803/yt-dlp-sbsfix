@echo off
rem sbs_gui.bat - opens the window version of the downloader.
cd /d "%~dp0"
start "" powershell -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0sbs_gui.ps1"
