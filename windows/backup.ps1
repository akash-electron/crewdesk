# Daily backup of Crewdesk data. install.ps1 schedules this for 03:00.
# Copies data.json, developers.json and team.json into backups\YYYY-MM-DD and keeps the last 30 days.
# Run by hand any time: powershell -ExecutionPolicy Bypass -File .\windows\backup.ps1

$App = Split-Path -Parent $PSScriptRoot
$root = Join-Path $App "backups"
$dest = Join-Path $root (Get-Date -Format "yyyy-MM-dd")
New-Item -ItemType Directory -Force $dest | Out-Null

foreach ($f in "data.json", "developers.json", "team.json") {
  $p = Join-Path $App $f
  if (Test-Path $p) { Copy-Item $p $dest -Force }
}

Get-ChildItem $root -Directory | Sort-Object Name -Descending | Select-Object -Skip 30 |
  Remove-Item -Recurse -Force

# Keep the log from growing forever: start a new one when it passes 10 MB
$log = Join-Path $App "logs\server.log"
if ((Test-Path $log) -and (Get-Item $log).Length -gt 10MB) {
  Copy-Item $log (Join-Path $App "logs\server.old.log") -Force
  Clear-Content $log -ErrorAction SilentlyContinue
}
