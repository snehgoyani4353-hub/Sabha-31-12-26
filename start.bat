@echo off
title Kirtan Yuva Sabha — Live Multi-Device Sync Server
echo Starting Kirtan Yuva Sabha Live Sync Server on Port 4173...
echo Keep this window OPEN during the entire live event!
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0serve-sync.ps1" -Root "%~dp0dist" -Port 4173
pause
