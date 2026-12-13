@echo off
setlocal
cd /d "%~dp0"

echo [WWE Controller] Stopping old Node instances...
taskkill /IM node.exe /F >nul 2>&1

echo [WWE Controller] Launching Node.js canonical server...
start "" node server.js

echo [WWE Controller] Server loaded. Dashboard will open automatically!
timeout /t 2 >nul
start http://127.0.0.1:3002/dashboard
