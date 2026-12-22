# Installs the administrator part of PotatoGuard. install.ps1 runs this elevated; you can also
# run it yourself from an administrator PowerShell.
param([switch]$NoUpdatePause, [switch]$WeekendUpdates)

$ErrorActionPreference = 'Stop'
$pf     = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$dir    = Join-Path $pf 'PCGuardian'
$script = Join-Path $dir 'guardian-admin.ps1'
$marker = Join-Path $dir 'no-update-pause'
$weekend = Join-Path $dir 'updates-weekends'

New-Item -ItemType Directory -Force -Path $dir | Out-Null
# Beside this script in the protected folder, the setup package, or src\ in the repository.
$source = Join-Path $PSScriptRoot 'guardian-admin.ps1'
if (-not (Test-Path $source)) { $source = Join-Path $PSScriptRoot '..\src\guardian-admin.ps1' }
Copy-Item $source $script -Force
if ($NoUpdatePause) { Set-Content -Path $marker -Value 'Windows Update is left alone.' }
elseif (Test-Path $marker) { Remove-Item -LiteralPath $marker -Force }
# Updates on Saturday and Sunday only. -NoUpdatePause wins if both are given.
if ($WeekendUpdates -and -not $NoUpdatePause) { Set-Content -Path $weekend -Value 'Windows Update is allowed on Saturday and Sunday.' }
elseif (Test-Path $weekend) { Remove-Item -LiteralPath $weekend -Force }

$action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`""
$atStart   = New-ScheduledTaskTrigger -AtStartup
$repeat    = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(5) -RepetitionInterval (New-TimeSpan -Hours 3)
$principal = New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest      # SYSTEM, by SID so it works in any language
$settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
Register-ScheduledTask -TaskName 'PC Guardian Admin' -Action $action -Trigger $atStart, $repeat -Principal $principal -Settings $settings -Force `
    -Description 'PotatoGuard: keeps unneeded Microsoft services off and Windows Update paused. Undo: guardian-admin.ps1 -Undo' | Out-Null

& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script
