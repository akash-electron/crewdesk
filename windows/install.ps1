#Requires -RunAsAdministrator
# Installs Crewdesk on this Windows machine so it runs 24x7:
#  - starts when Windows boots (no one needs to log in)
#  - restarts by itself within seconds if it ever stops
#  - backs up tickets and the team list every day at 03:00 (keeps 30 days)
#  - opens the port in the firewall for the local network only
#  - turns off sleep while on power
# Safe to run again: it replaces the old setup (use it after updating the files).
#
# Run in an Administrator PowerShell, from the project folder:
#   powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
# Optional: -Port 4000
#           -PublicUrl http://name:4000   the address developers use from anywhere.
#                                         If Tailscale is installed it is detected automatically.

param([int]$Port = 4000, [string]$PublicUrl = "")
$ErrorActionPreference = "Stop"

$App = Split-Path -Parent $PSScriptRoot          # folder that holds server.js
$ServerTask = "Crewdesk"
$BackupTask = "CrewdeskBackup"

function Say($text) { Write-Host "  $text" }
function Step($text) { Write-Host ""; Write-Host "> $text" -ForegroundColor Cyan }

if (-not (Test-Path (Join-Path $App "server.js"))) { throw "server.js not found in $App. Keep the windows folder inside the project folder." }

# 1. Node.js
Step "Checking Node.js"
$nodeCmd = Get-Command node -ErrorAction SilentlyContinue
if (-not $nodeCmd) { throw "Node.js is not installed. Install the LTS version from https://nodejs.org, then run this again." }
$node = $nodeCmd.Source
$ver = (& $node -v).Trim()
if ([int]($ver.TrimStart("v").Split(".")[0]) -lt 20) { throw "Node $ver is too old. Install Node 20 or newer from https://nodejs.org." }
Say "Node $ver at $node"

New-Item -ItemType Directory -Force (Join-Path $App "logs"), (Join-Path $App "backups") | Out-Null

# 2. Stop an older copy if one is running
Step "Stopping any running copy"
foreach ($t in $ServerTask, $BackupTask) {
  if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $t -Confirm:$false
  }
}
Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue |
  ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 1

# 3. Remote access (home and office): detect Tailscale
Step "Checking remote access (Tailscale)"
$ts = Get-Command tailscale -ErrorAction SilentlyContinue
$tsExe = if ($ts) { $ts.Source } elseif (Test-Path "C:\Program Files\Tailscale\tailscale.exe") { "C:\Program Files\Tailscale\tailscale.exe" } else { $null }
if (-not $PublicUrl -and $tsExe) {
  try {
    $status = & $tsExe status --json | ConvertFrom-Json
    $dns = "$($status.Self.DNSName)".TrimEnd(".")
    if ($dns) { $PublicUrl = "http://${dns}:$Port" }
    elseif ($status.Self.TailscaleIPs) { $PublicUrl = "http://$($status.Self.TailscaleIPs[0]):$Port" }
  } catch { Say "Tailscale is installed but not signed in. Open Tailscale, sign in, then run this again." }
}
if ($PublicUrl) { Say "Remote address: $PublicUrl" }
else {
  Write-Host "  Tailscale not found: only computers on this office network can connect." -ForegroundColor Yellow
  Write-Host "  For access from home: install Tailscale (https://tailscale.com/download), sign in, run this again." -ForegroundColor Yellow
}

# 4. Runner: keeps the server alive, restarting it 5 seconds after any stop
Step "Writing the runner"
$runner = Join-Path $PSScriptRoot "run-server.cmd"
$runnerText = @"
@echo off
rem Created by install.ps1. Keeps Crewdesk running.
cd /d "$App"
set PORT=$Port
set PUBLIC_URL=$PublicUrl
:loop
echo [%date% %time%] starting server >> logs\server.log
"$node" server.js >> logs\server.log 2>&1
echo [%date% %time%] server stopped, restarting in 5 seconds >> logs\server.log
ping -n 6 127.0.0.1 >nul
goto loop
"@
Set-Content -Path $runner -Value $runnerText -Encoding ASCII
Say $runner

# 5. Scheduled task: start at boot as SYSTEM, never time out
Step "Creating the startup task '$ServerTask'"
$action = New-ScheduledTaskAction -Execute $runner -WorkingDirectory $App
$trigger = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
  -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $ServerTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
  -Description "Crewdesk for the team (port $Port). Folder: $App" | Out-Null
Say "Starts at every boot, restarts itself if it stops."

# 6. Daily backup task
Step "Creating the daily backup task '$BackupTask'"
$backup = Join-Path $PSScriptRoot "backup.ps1"
$bAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$backup`""
$bTrigger = New-ScheduledTaskTrigger -Daily -At 3am
$bSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -StartWhenAvailable
Register-ScheduledTask -TaskName $BackupTask -Action $bAction -Trigger $bTrigger -Principal $principal -Settings $bSettings `
  -Description "Daily backup of Crewdesk data. Folder: $App\backups" | Out-Null
Say "Every day at 03:00 into $App\backups (keeps 30 days)."

# 7. Firewall: office network, plus Tailscale if present
Step "Opening port $Port for the local network"
Get-NetFirewallRule -DisplayName "Crewdesk*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
New-NetFirewallRule -DisplayName "Crewdesk (TCP $Port)" -Direction Inbound -Protocol TCP -LocalPort $Port `
  -Action Allow -Profile Private, Domain | Out-Null
Say "Allowed on Private and Domain networks (not Public)."
if ($tsExe) {
  New-NetFirewallRule -DisplayName "Crewdesk (TCP $Port, Tailscale)" -Direction Inbound -Protocol TCP -LocalPort $Port `
    -RemoteAddress 100.64.0.0/10 -Action Allow -Profile Any | Out-Null
  Say "Allowed from Tailscale devices (100.64.0.0/10), for access from home."
}
$public = Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq "Public" }
if ($public) {
  Write-Host "  WARNING: this network is set to Public, so other computers cannot connect." -ForegroundColor Yellow
  Write-Host "  Fix: Settings > Network & internet > your network > Network profile type: Private" -ForegroundColor Yellow
}

# 8. Keep the machine awake on power
Step "Turning off sleep while plugged in"
powercfg /change standby-timeout-ac 0
powercfg /change hibernate-timeout-ac 0
Say "Sleep and hibernate disabled on AC power. (Screen can still turn off.)"

# 9. Start and check
Step "Starting the server"
Start-ScheduledTask -TaskName $ServerTask
$ok = $false
for ($i = 0; $i -lt 15 -and -not $ok; $i++) {
  Start-Sleep -Seconds 1
  try { Invoke-WebRequest -UseBasicParsing -Uri "http://localhost:$Port/" -TimeoutSec 2 | Out-Null; $ok = $true } catch {}
}
if (-not $ok) { throw "The server did not start. See $App\logs\server.log" }

$ip = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
  Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" -and $_.InterfaceAlias -notmatch "vEthernet|VirtualBox|VMware|WSL|Loopback|Bluetooth" } |
  Sort-Object InterfaceMetric | Select-Object -First 1 -ExpandProperty IPAddress
$team = Get-Content (Join-Path $App "team.json") -Raw | ConvertFrom-Json

Write-Host ""
Write-Host "Crewdesk is running." -ForegroundColor Green
Say "On this machine:   http://localhost:$Port"
if ($ip) { Say "Office network:    http://${ip}:$Port" }
if ($PublicUrl) { Say "From anywhere:     $PublicUrl  (Tailscale)" }
Say "Team join code:    $($team.joinCode)"
Say "Owner token:       in $App\developers.json"
Say "Logs:              $App\logs\server.log"
Write-Host ""
if ($tsExe) {
  Say "Tailscale tips: in the Tailscale admin page, turn on 'Disable key expiry' for this machine,"
  Say "and in the Tailscale app enable 'Run unattended', so it stays connected without anyone logged in."
} else {
  Say "Tip: reserve this IP in your router (DHCP reservation) so the address never changes."
}
