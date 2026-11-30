# PotatoGuard installer. Run in a normal (not administrator) PowerShell:
#
#   powershell -ExecutionPolicy Bypass -File install.ps1                  everything
#   powershell -ExecutionPolicy Bypass -File install.ps1 -NoUpdatePause   leave Windows Update alone
#   powershell -ExecutionPolicy Bypass -File install.ps1 -WeekendUpdates  updates on Saturday and Sunday only
#   powershell -ExecutionPolicy Bypass -File install.ps1 -NoAdminPart     only the live guardian, no service changes
#
# The live guardian is installed for the signed-in user and never needs administrator rights.
# The admin part asks for administrator approval once.
param([switch]$NoAdminPart, [switch]$NoUpdatePause, [switch]$WeekendUpdates)

$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$dir  = Join-Path $env:ProgramData 'PCGuardian'
$task = 'PC Guardian'

# ---- live guardian (per user, unelevated) --------------------------------
# Installing replaces these scripts. Stop the tasks from firing mid-copy, or a
# wscript run can land on a half-replaced file and show a modal error.
Disable-ScheduledTask -TaskName 'PC Guardian' -ErrorAction SilentlyContinue | Out-Null
Disable-ScheduledTask -TaskName 'PC Guardian Watchdog' -ErrorAction SilentlyContinue | Out-Null

New-Item -ItemType Directory -Force -Path $dir | Out-Null
# The setup EXE reads these markers to drive its progress bar.
'>> [1/5] Copying the guardian files'
# The setup package is flat (everything beside this script); the repository
# keeps the same files in src\ and assets\. Either works.
function Src($name) {
    foreach ($d in $here, (Join-Path $here '..\src'), (Join-Path $here '..\assets')) {
        $p = Join-Path $d $name
        if (Test-Path $p) { return $p }
    }
    throw "$name is missing from the package"
}
foreach ($f in 'guardian.ps1', 'start.vbs', 'rescue.vbs', 'watchdog.ps1', 'watchdog.vbs', 'potatoguard.ico') {
    Copy-Item (Src $f) $dir -Force
}

# stop a copy that is already running, so the new one takes over
Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
    Where-Object { $_.CommandLine -match 'PCGuardian\\guardian\.ps1' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

'>> [2/5] Registering the guardian at sign-in'
$vbs      = Join-Path $dir 'start.vbs'
$me       = [Security.Principal.WindowsIdentity]::GetCurrent().Name
# //B = batch mode: a script error is logged, never shown as a dialog.
$action   = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "//B `"$vbs`""
$trigger  = New-ScheduledTaskTrigger -AtLogOn -User $me
# Always on, without touching a healthy guardian: it starts at logon and runs
# its own loop. Windows restarts the task only if the process exits, and the
# watchdog restarts it only if its heartbeat goes stale. Nothing polls it.
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -StartWhenAvailable -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Settings $settings -Force `
    -Description 'PotatoGuard: keeps this PC responsive. Log: %ProgramData%\PCGuardian\guardian.log' | Out-Null
Start-ScheduledTask -TaskName $task
"Live guardian installed and started. Log: $dir\guardian.log"

# ---- watchdog: restarts the guardian if it ever hangs or dies (FR-14) ----
'>> [3/5] Adding the watchdog'
$wdAction   = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "//B `"$(Join-Path $dir 'watchdog.vbs')`""
$wdTrigger  = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Minutes 10)
$wdSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 5)
Register-ScheduledTask -TaskName 'PC Guardian Watchdog' -Action $wdAction -Trigger $wdTrigger -Settings $wdSettings -Force `
    -Description 'PotatoGuard: restarts the guardian if its heartbeat goes stale.' | Out-Null

# ---- Start Menu shortcut for a one-shot rescue (FR-12) -------------------
'>> [4/5] Adding the Rescue shortcut'
try {
    $menu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
    $lnk  = Join-Path $menu 'PotatoGuard Rescue.lnk'
    $shell = New-Object -ComObject WScript.Shell
    $sc = $shell.CreateShortcut($lnk)
    $sc.TargetPath        = 'wscript.exe'
    $sc.Arguments         = "`"$(Join-Path $dir 'rescue.vbs')`""
    $sc.WorkingDirectory  = $dir
    $sc.IconLocation      = "$(Join-Path $dir 'potatoguard.ico'),0"
    $sc.Description       = 'Release memory and priority pressure now, without restarting the PC.'
    $sc.Save()
    "Start Menu shortcut: $lnk"
} catch { "Start Menu shortcut not created: $($_.Exception.Message)" }

# ---- admin part (services, telemetry tasks, Windows Update pause) --------
if ($NoAdminPart) { '>> [5/5] Service changes skipped'; 'Admin part skipped.'; exit 0 }
'>> [5/5] Applying the service changes'
$adminArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $here 'install-admin.ps1')`""
if ($NoUpdatePause) { $adminArgs += ' -NoUpdatePause' }
if ($WeekendUpdates) { $adminArgs += ' -WeekendUpdates' }
try {
    Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList $adminArgs
    $pf = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
    & (Join-Path $pf 'PCGuardian\guardian-admin.ps1') -List
} catch {
    "Admin part not installed: $($_.Exception.Message)"
    exit 1
}
