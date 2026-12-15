@echo off
rem Crewdesk check-up: double-click it and take one photo of the window.
cd /d "%~dp0.."
echo ===== Crewdesk check-up =====
echo Folder: %cd%
if exist server.js (echo server.js: found) else (echo server.js: MISSING - files are not in this folder)
echo.
echo --- Node.js ---
where node 2>nul || echo node: NOT FOUND
if exist "C:\Program Files\nodejs\node.exe" echo also at C:\Program Files\nodejs\node.exe
echo.
echo --- Startup task ---
schtasks /query /tn Crewdesk /v /fo list 2>nul | findstr /i /c:"Status" /c:"Last Run Time" /c:"Last Result" /c:"Task To Run" /c:"Run As User" || echo Task "Crewdesk": NOT FOUND - run setup.cmd
echo.
echo --- Is the server answering? ---
powershell -NoProfile -Command "try { $r = Invoke-WebRequest -UseBasicParsing http://localhost:4000/ -TimeoutSec 3; 'YES (HTTP ' + $r.StatusCode + ')' } catch { 'NO: ' + $_.Exception.Message }"
echo.
echo --- Last lines of logs\server.log ---
if exist logs\server.log (powershell -NoProfile -Command "Get-Content logs\server.log -Tail 12") else (echo no server.log - the server was never started)
echo.
echo --- Last lines of logs\setup.log ---
if exist logs\setup.log (powershell -NoProfile -Command "Get-Content logs\setup.log | Select-String -NotMatch 'token' | Select-Object -Last 12 | ForEach-Object { $_.Line }") else (echo no setup.log)
echo.
echo --- Tailscale Funnel ---
tailscale funnel status 2>nul || "C:\Program Files\Tailscale\tailscale.exe" funnel status 2>nul || echo tailscale: not found
echo.
echo ===== Take a photo of this window =====
pause
