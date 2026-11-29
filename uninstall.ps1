# Removes PotatoGuard and puts every service, task and setting back as it was.
# Run in a normal PowerShell; it asks for administrator approval once for the admin part.
$ErrorActionPreference = 'SilentlyContinue'

Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match 'PCGuardian\\guardian\.ps1' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
Unregister-ScheduledTask -TaskName 'PC Guardian' -Confirm:$false
Unregister-ScheduledTask -TaskName 'PC Guardian Watchdog' -Confirm:$false
Remove-Item (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\PotatoGuard Rescue.lnk') -Force -ErrorAction SilentlyContinue
Remove-Item (Join-Path $env:ProgramData 'PCGuardian\potatoguard.ico') -Force -ErrorAction SilentlyContinue
'Live guardian and watchdog stopped and removed.'

$pf    = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$admin = Join-Path $pf 'PCGuardian\guardian-admin.ps1'
if (Test-Path $admin) {
    Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$admin`" -Undo"
    'Admin part undone. Restart the PC so the services start again.'
}
"Logs and your lists are kept in $(Join-Path $env:ProgramData 'PCGuardian') and $(Join-Path $pf 'PCGuardian'); delete those folders if you do not want them."
