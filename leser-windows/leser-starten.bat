@echo off
rem Adresse des Kiosks und (falls gesetzt) der Leser-Schluessel:
set KIOSK=http://192.168.2.40:3050
set KEY=
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0acr122u-bridge.ps1" -Kiosk "%KIOSK%" -Key "%KEY%"
pause
