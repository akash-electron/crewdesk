#Requires -RunAsAdministrator
# Installs Crewdesk on this Windows machine so it runs 24x7:
#  - starts when Windows boots (no one needs to log in)
#  - restarts by itself within seconds if it ever stops
#  - backs up tickets and the team list every day at 03:00 (keeps 30 days)
#  - opens the port in the firewall for the local network only
#  - turns off sleep while on power
# Safe to run again: it replaces the old setup (use it after updating the files).
#
# Easiest: double-click setup.cmd in the project folder.
# Or, in an Administrator PowerShell from the project folder:
#   powershell -ExecutionPolicy Bypass -File .\windows\install.ps1
# Optional: -Port 4000
#           -PublicUrl http://name:4000   the address developers use from anywhere (Tailscale is detected automatically)
#           -OwnerName "Your Name"        the owner's name on first setup (asked if not given)
#           -NoTailscale                  don't offer to install Tailscale
#           -Public / -PrivateOnly        public https link for anyone (Tailscale Funnel), or Tailscale devices only (asked if not given)

param([int]$Port = 4000, [string]$PublicUrl = "", [string]$OwnerName = "", [switch]$NoTailscale, [switch]$Public, [switch]$PrivateOnly)
$ErrorActionPreference = "Stop"

$App = Split-Path -Parent $PSScriptRoot          # folder that holds server.js
$ServerTask = "Crewdesk"
$BackupTask = "CrewdeskBackup"

# Everything shown here is also saved to logs\setup.log
New-Item -ItemType Directory -Force (Join-Path $App "logs") | Out-Null
try { Start-Transcript -Path (Join-Path $App "logs\setup.log") -Force | Out-Null } catch {}
trap {
  Write-Host ""
  Write-Host "SETUP FAILED: $($_.Exception.Message)" -ForegroundColor Red
  Write-Host "  Take a photo of this screen, or run windows\doctor.cmd and send a photo of that." -ForegroundColor Red
  Write-Host "  Full log: $App\logs\setup.log" -ForegroundColor Red
  try { Stop-Transcript | Out-Null } catch {}
  break
}

function Say($text) { Write-Host "  $text" }
function Step($text) { Write-Host ""; Write-Host "> $text" -ForegroundColor Cyan }

if (-not (Test-Path (Join-Path $App "server.js"))) { throw "server.js not found in $App. Keep the windows folder inside the project folder." }

function Refresh-Path {
  $env:Path = [Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [Environment]::GetEnvironmentVariable("Path", "User")
}
function Winget-Install($id, $label) {
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw "$label is not installed and winget is not available to install it. Install $label yourself, then run this again."
  }
  Say "Installing $label (this can take a minute)..."
  winget install --exact --id $id --silent --accept-package-agreements --accept-source-agreements | Out-Host
  Refresh-Path
}

# 1. Node.js (installed automatically if missing)
Step "Checking Node.js"
$nodeCmd = Get-Command node -ErrorAction SilentlyContinue
if (-not $nodeCmd -and (Test-Path "C:\Program Files\nodejs\node.exe")) { Refresh-Path; $nodeCmd = Get-Command node -ErrorAction SilentlyContinue }
if (-not $nodeCmd) {
  Winget-Install "OpenJS.NodeJS.LTS" "Node.js"
  $nodeCmd = Get-Command node -ErrorAction SilentlyContinue
  if (-not $nodeCmd -and (Test-Path "C:\Program Files\nodejs\node.exe")) { $nodeCmd = Get-Command "C:\Program Files\nodejs\node.exe" }
  if (-not $nodeCmd) { throw "Node.js could not be installed. Install the LTS version from https://nodejs.org, then run this again." }
}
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

# 3. Owner name (first setup only)
$devsFile = Join-Path $App "developers.json"
if (-not (Test-Path $devsFile) -and -not $OwnerName) {
  Step "Setting up the owner"
  $OwnerName = Read-Host "  Your name, shown as the owner [$env:USERNAME]"
  if (-not $OwnerName) { $OwnerName = $env:USERNAME }
}
$OwnerName = ($OwnerName -replace '[^A-Za-z0-9 ._-]', '').Trim()

# 4. Remote access (home and office): Tailscale
Step "Checking remote access (Tailscale)"
function Find-Tailscale {
  $ts = Get-Command tailscale -ErrorAction SilentlyContinue
  if ($ts) { return $ts.Source }
  if (Test-Path "C:\Program Files\Tailscale\tailscale.exe") { return "C:\Program Files\Tailscale\tailscale.exe" }
  return $null
}
$tsExe = Find-Tailscale
if (-not $tsExe -and -not $PublicUrl -and -not $NoTailscale) {
  $answer = Read-Host "  Install Tailscale so your team can reach this server from anywhere? (only this server needs it) [Y/n]"
  if ($answer -notmatch '^(n|no)$') {
    Winget-Install "Tailscale.Tailscale" "Tailscale"
    $tsExe = Find-Tailscale
  }
}
if ($tsExe -and -not $PublicUrl) {
  $state = $null
  try { $state = (& $tsExe status --json | ConvertFrom-Json).BackendState } catch {}
  if ($state -ne "Running") {
    Say "Sign in to Tailscale: open the link shown below in a browser (use the account your team will share)..."
    & $tsExe up --unattended | Out-Host
  }
}
$funnel = $false
if (-not $PublicUrl -and $tsExe) {
  try {
    $status = & $tsExe status --json | ConvertFrom-Json
    $dns = "$($status.Self.DNSName)".TrimEnd(".")
    # Public link (Tailscale Funnel): https://<this-pc>.<tailnet>.ts.net works from any browser,
    # and nobody else has to install Tailscale. Everything still needs a token or the join code.
    $wantPublic = $Public
    if ($dns -and -not $Public -and -not $PrivateOnly) {
      Say "Public link: anyone can open the address, but only people with a token or the join code get in."
      $answer = Read-Host "  Give Crewdesk a public https link so nobody else needs Tailscale? [Y/n]"
      $wantPublic = $answer -notmatch '^(n|no)$'
    }
    if ($dns -and $wantPublic) {
      Say "Turning on Tailscale Funnel. If it shows a link, open it, allow Funnel for this machine, and it carries on..."
      & $tsExe funnel --bg $Port | Out-Host
      if ($LASTEXITCODE -eq 0) { $PublicUrl = "https://$dns"; $funnel = $true }
      else { Write-Host "  Funnel did not turn on; using the Tailscale-only address instead." -ForegroundColor Yellow }
    }
    if (-not $PublicUrl) {
      if ($dns) { $PublicUrl = "http://${dns}:$Port" }
      elseif ($status.Self.TailscaleIPs) { $PublicUrl = "http://$($status.Self.TailscaleIPs[0]):$Port" }
    }
  } catch { Say "Tailscale is installed but not signed in. Open Tailscale, sign in, then run this again." }
}
if ($PublicUrl) { Say "Remote address: $PublicUrl" }
else {
  Write-Host "  Tailscale not found: only computers on this office network can connect." -ForegroundColor Yellow
  Write-Host "  For access from home: install Tailscale (https://tailscale.com/download), sign in, run this again." -ForegroundColor Yellow
}

# 5. Runner: keeps the server alive, restarting it 5 seconds after any stop
Step "Writing the runner"
$runner = Join-Path $PSScriptRoot "run-server.cmd"
$runnerText = @"
@echo off
rem Created by install.ps1. Keeps Crewdesk running.
cd /d "$App"
set PORT=$Port
set PUBLIC_URL=$PublicUrl
set OWNER_NAME=$OwnerName
:loop
echo [%date% %time%] starting server >> logs\server.log
"$node" server.js >> logs\server.log 2>&1
echo [%date% %time%] server stopped, restarting in 5 seconds >> logs\server.log
ping -n 6 127.0.0.1 >nul
goto loop
"@
Set-Content -Path $runner -Value $runnerText -Encoding ASCII
Say $runner

# 6. Scheduled task: start at boot as SYSTEM, never time out
Step "Creating the startup task '$ServerTask'"
$action = New-ScheduledTaskAction -Execute "cmd.exe" -Argument "/c `"$runner`"" -WorkingDirectory $App
$trigger = New-ScheduledTaskTrigger -AtStartup
$principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
  -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $ServerTask -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
  -Description "Crewdesk for the team (port $Port). Folder: $App" | Out-Null
Say "Starts at every boot, restarts itself if it stops."

# 7. Daily backup task
Step "Creating the daily backup task '$BackupTask'"
$backup = Join-Path $PSScriptRoot "backup.ps1"
$bAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$backup`""
$bTrigger = New-ScheduledTaskTrigger -Daily -At 3am
$bSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -StartWhenAvailable
Register-ScheduledTask -TaskName $BackupTask -Action $bAction -Trigger $bTrigger -Principal $principal -Settings $bSettings `
  -Description "Daily backup of Crewdesk data. Folder: $App\backups" | Out-Null
Say "Every day at 03:00 into $App\backups (keeps 30 days)."

# 8. Firewall: office network, plus Tailscale if present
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
$publicNets = Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq "Public" }
if ($publicNets) {
  Write-Host "  WARNING: this network is set to Public, so other computers cannot connect." -ForegroundColor Yellow
  Write-Host "  Fix: Settings > Network & internet > your network > Network profile type: Private" -ForegroundColor Yellow
}

# 9. Keep the machine awake, on the charger and on battery
Step "Turning off sleep (on the charger and on battery)"
# Run through cmd so a warning from powercfg (say, a PC with no lid or battery) can never stop setup
$powerOk = $true
foreach ($p in @(
  "/change standby-timeout-ac 0", "/change hibernate-timeout-ac 0",
  "/change standby-timeout-dc 0", "/change hibernate-timeout-dc 0",
  "/setacvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 0",
  "/setdcvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 0",
  "/setactive SCHEME_CURRENT")) {
  cmd /c "powercfg $p >nul 2>&1"
  if ($LASTEXITCODE -ne 0) { $powerOk = $false }
}
if (-not $powerOk) { Write-Host "  Some power settings don't apply to this PC (for example no lid or battery); that's fine." -ForegroundColor Yellow }
Say "No sleep, no hibernate, and closing the lid does nothing, on the charger and on battery."
Say "(Screen can still turn off. At critical battery Windows still shuts down, to protect the battery.)"

# 10. Start and check
Step "Starting the server"
function Wait-Server($seconds) {
  for ($i = 0; $i -lt $seconds; $i++) {
    Start-Sleep -Seconds 1
    try { Invoke-WebRequest -UseBasicParsing -Uri "http://localhost:$Port/" -TimeoutSec 2 | Out-Null; return $true } catch {}
  }
  return $false
}
Start-ScheduledTask -TaskName $ServerTask
$ok = Wait-Server 20
if (-not $ok) {
  $info = Get-ScheduledTaskInfo -TaskName $ServerTask -ErrorAction SilentlyContinue
  Write-Host "  The startup task did not start the server (task state: $((Get-ScheduledTask -TaskName $ServerTask).State), last result: $($info.LastTaskResult))." -ForegroundColor Yellow
  $log = Join-Path $App "logs\server.log"
  if (Test-Path $log) { Write-Host "  Last lines of server.log:" -ForegroundColor Yellow; Get-Content $log -Tail 15 | ForEach-Object { Write-Host "    $_" } }
  Say "Starting it directly for now..."
  Start-Process -FilePath "cmd.exe" -ArgumentList "/c `"$runner`"" -WorkingDirectory $App -WindowStyle Hidden
  $ok = Wait-Server 15
  if ($ok) { Write-Host "  Running now, but it may not start by itself after a restart. Send a photo of the lines above." -ForegroundColor Yellow }
}
if (-not $ok) {
  $log = Join-Path $App "logs\server.log"
  if (Test-Path $log) { Get-Content $log -Tail 20 | ForEach-Object { Write-Host "    $_" } }
  throw "The server did not start."
}

$ip = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
  Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" -and $_.InterfaceAlias -notmatch "vEthernet|VirtualBox|VMware|WSL|Loopback|Bluetooth" } |
  Sort-Object InterfaceMetric | Select-Object -First 1 -ExpandProperty IPAddress
$team = Get-Content (Join-Path $App "team.json") -Raw | ConvertFrom-Json
$owner = (Get-Content $devsFile -Raw | ConvertFrom-Json) | Where-Object { $_.role -eq "owner" -or $_.role -eq "admin" } | Select-Object -First 1
$url = if ($PublicUrl) { $PublicUrl } elseif ($ip) { "http://${ip}:$Port" } else { "http://localhost:$Port" }

Write-Host ""
Write-Host "Crewdesk is running." -ForegroundColor Green
Say "Dashboard:         $url"
if ($PublicUrl -and $ip) { Say "Office network:    http://${ip}:$Port" }
Say "Owner:             $($owner.name)"
Say "Owner token:       $($owner.token)"
Say "Team join code:    $($team.joinCode)"
Say "Logs:              $App\logs\server.log"
Write-Host ""
Write-Host "Next:" -ForegroundColor Cyan
Say "1. On your own computer, open $url and sign in with the owner token above."
Say "2. Click 'Connect my Claude' and run the one line it shows."
Say "3. Click 'Invite developers' and send your team the one line it shows."
Write-Host ""
if ($funnel) {
  Say "Public link is on: works from any browser or network, no Tailscale needed on other computers."
  Say "Keep the owner token secret, and send the invite line only to your team."
}
if ($tsExe) {
  Say "Tailscale tips: in the Tailscale admin page, turn on 'Disable key expiry' for this machine,"
  Say "and in the Tailscale app enable 'Run unattended', so it stays connected without anyone logged in."
} else {
  Say "Tip: reserve this IP in your router (DHCP reservation) so the address never changes."
}

try { Stop-Transcript | Out-Null } catch {}
