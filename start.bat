@echo off
rem The 24/7 stream bot - see start.ps1. BizHawk is started through Windows (WMI),
rem not as a child of this window or of whatever ran this, so closing or updating
rem the program that started it can never close it.
rem   start.bat          - BizHawk with the stream launcher
rem   start.bat -Resume  - also the ROM and the newest autosave (after a crash)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0start.ps1" %*
