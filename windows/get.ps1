# Crewdesk: download, unzip and set up in one go. In PowerShell, run:
#   irm https://raw.githubusercontent.com/akash-electron/crewdesk/main/windows/get.ps1 | iex
# Also updates an existing install: your tickets and team are kept.
$ErrorActionPreference = "Stop"
$Url    = "https://raw.githubusercontent.com/akash-electron/crewdesk/main/windows/get.ps1"
$Zip    = "https://github.com/akash-electron/crewdesk/archive/refs/heads/main.zip"
$Target = "C:\crewdesk"

# Needs administrator: reopen as admin if this window isn't
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
  Write-Host "Asking for administrator permission..."
  Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -NoExit -Command `"irm $Url | iex`""
  return
}

try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
  $tmp = Join-Path $env:TEMP ("crewdesk-" + [guid]::NewGuid().ToString("N"))
  New-Item -ItemType Directory -Force $tmp | Out-Null

  Write-Host "Downloading Crewdesk..." -ForegroundColor Cyan
  Invoke-WebRequest -UseBasicParsing -Uri $Zip -OutFile (Join-Path $tmp "crewdesk.zip")
  Expand-Archive -Path (Join-Path $tmp "crewdesk.zip") -DestinationPath $tmp -Force
  $src = Get-ChildItem $tmp -Directory | Where-Object { Test-Path (Join-Path $_.FullName "server.js") } | Select-Object -First 1
  if (-not $src) { throw "The download did not contain server.js." }

  # Stop the running server first, so its files can be replaced
  if (Get-ScheduledTask -TaskName "Crewdesk" -ErrorAction SilentlyContinue) { Stop-ScheduledTask -TaskName "Crewdesk" -ErrorAction SilentlyContinue }
  Get-NetTCPConnection -LocalPort 4000 -State Listen -ErrorAction SilentlyContinue |
    ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 1

  Write-Host "Copying into $Target (your tickets and team are kept)..." -ForegroundColor Cyan
  New-Item -ItemType Directory -Force $Target | Out-Null
  Copy-Item -Path (Join-Path $src.FullName "*") -Destination $Target -Recurse -Force
  Get-ChildItem $Target -Recurse -File | Unblock-File
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue

  Write-Host "Running setup..." -ForegroundColor Cyan
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Target "windows\install.ps1")
} catch {
  Write-Host ""
  Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
  Write-Host "Take a photo of this window and send it." -ForegroundColor Red
}
