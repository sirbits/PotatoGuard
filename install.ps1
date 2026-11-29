# PotatoGuard installer. Run in a normal (not administrator) PowerShell:
#
#   powershell -ExecutionPolicy Bypass -File install.ps1                  everything
#   powershell -ExecutionPolicy Bypass -File install.ps1 -NoUpdatePause   leave Windows Update alone
#   powershell -ExecutionPolicy Bypass -File install.ps1 -NoAdminPart     only the live guardian, no service changes
#
# The live guardian is installed for the signed-in user and never needs administrator rights.
# The admin part asks for administrator approval once.
param([switch]$NoAdminPart, [switch]$NoUpdatePause)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$dir  = Join-Path $env:ProgramData 'PCGuardian'
$task = 'PC Guardian'

# ---- live guardian (per user, unelevated) --------------------------------
New-Item -ItemType Directory -Force -Path $dir | Out-Null
Copy-Item (Join-Path $here 'guardian.ps1') $dir -Force
Copy-Item (Join-Path $here 'start.vbs') $dir -Force

# stop a copy that is already running, so the new one takes over
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match 'PCGuardian\\guardian\.ps1' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

$vbs      = Join-Path $dir 'start.vbs'
$me       = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$action   = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$vbs`""
$trigger  = New-ScheduledTaskTrigger -AtLogOn -User $me
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Settings $settings -Force `
    -Description 'PotatoGuard: keeps this PC responsive. Log: %ProgramData%\PCGuardian\guardian.log' | Out-Null
Start-ScheduledTask -TaskName $task
"Live guardian installed and started. Log: $dir\guardian.log"

# ---- admin part (services, telemetry tasks, Windows Update pause) --------
if ($NoAdminPart) { 'Admin part skipped.'; exit 0 }
$adminArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $here 'install-admin.ps1')`""
if ($NoUpdatePause) { $adminArgs += ' -NoUpdatePause' }
try {
    Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList $adminArgs
    $pf = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
    & (Join-Path $pf 'PCGuardian\guardian-admin.ps1') -List
} catch {
    "Admin part not installed: $($_.Exception.Message)"
    exit 1
}
