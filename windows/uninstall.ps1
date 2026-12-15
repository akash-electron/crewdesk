#Requires -RunAsAdministrator
# Stops Crewdesk and removes its startup task, backup task and firewall rule.
# Your data (data.json, developers.json, team.json, backups) is NOT deleted.
#   powershell -ExecutionPolicy Bypass -File .\windows\uninstall.ps1

param([int]$Port = 4000)

foreach ($t in "Crewdesk", "CrewdeskBackup") {
  if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) {
    Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $t -Confirm:$false
    Write-Host "Removed task $t"
  }
}
Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue |
  ForEach-Object { Stop-Process -Id $_.OwningProcess -Force -ErrorAction SilentlyContinue; Write-Host "Stopped the server" }
Get-NetFirewallRule -DisplayName "Crewdesk*" -ErrorAction SilentlyContinue | Remove-NetFirewallRule
Write-Host "Removed the firewall rule. Your data files were kept."
Write-Host "Note: sleep settings were left as they are. To restore: powercfg /change standby-timeout-ac 30"
