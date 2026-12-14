# Removes PotatoGuard completely, so the PC is as it was before it was
# installed. Run in a normal PowerShell:
#
#   powershell -ExecutionPolicy Bypass -File uninstall.ps1
#   powershell -ExecutionPolicy Bypass -File uninstall.ps1 -KeepData
#   powershell -ExecutionPolicy Bypass -File uninstall.ps1 -DryRun
#
# What it puts back, and what it removes:
#   * the guardian, the watchdog and any rescue or relief process it started;
#   * the two scheduled tasks of the live guardian (the SYSTEM task goes with the
#     administrator undo);
#   * every service start type, disabled scheduled task and registry value the
#     administrator part changed, and it starts the services that were running
#     before rather than leaving them stopped;
#   * the Bluetooth radio, if the guardian switched it off;
#   * the Rescue shortcut and the downloaded update;
#   * %ProgramData%\PCGuardian (log, recovery journal, protected and helper
#     lists), %LOCALAPPDATA%\PotatoGuard (the setup's unpacked files) and
#     %ProgramFiles%\PCGuardian (the administrator part and its state file).
#
# It asks for administrator approval once, for the service and registry part.
# -KeepData keeps %ProgramData%\PCGuardian for a bug report; everything else is
# still removed. -DryRun prints every step and changes nothing.
param([switch]$KeepData, [switch]$DryRun)

$ErrorActionPreference = 'SilentlyContinue'

function Say($text) { Write-Host $text }
# One step: what it does, or what it would do.
function Step($text) {
    if ($DryRun) { Write-Host ("would  " + $text) } else { Write-Host ("  " + $text) }
}

$dataDir     = Join-Path $env:ProgramData 'PCGuardian'
$localDir    = Join-Path $env:LOCALAPPDATA 'PotatoGuard'
$pf          = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$adminDir    = Join-Path $pf 'PCGuardian'
$adminScript = Join-Path $adminDir 'guardian-admin.ps1'
$btMarker    = Join-Path $dataDir 'bt-off.txt'
$rescueLnk   = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\PotatoGuard Rescue.lnk'
$allUsersLnk = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\PotatoGuard Rescue.lnk'

# A folder can be briefly locked (a dying process, the current directory), so
# removing it is retried rather than reported as done when it was not.
function Remove-Tree($path) {
    for ($i = 0; $i -lt 4; $i++) {
        Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path $path)) { return $true }
        Start-Sleep -Milliseconds 400
    }
    return (-not (Test-Path $path))
}

function Set-RadioOn {
    # The one change the guardian makes to the PC itself that would outlive it.
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
            $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
        [void][Windows.Devices.Radios.Radio, Windows.System.Devices, ContentType = WindowsRuntime]
        [void][Windows.Devices.Radios.RadioAccessStatus, Windows.System.Devices, ContentType = WindowsRuntime]
        $radios = $null
        $t = $asTask.MakeGenericMethod([System.Collections.Generic.IReadOnlyList[Windows.Devices.Radios.Radio]]).Invoke(
            $null, @([Windows.Devices.Radios.Radio]::GetRadiosAsync()))
        [void]$t.Wait(8000)
        $radios = $t.Result
        $bt = @($radios) | Where-Object { $_.Kind -eq 'Bluetooth' } | Select-Object -First 1
        if (-not $bt) { return $false }
        if ("$($bt.State)" -eq 'On') { return $true }
        $acc = $asTask.MakeGenericMethod([Windows.Devices.Radios.RadioAccessStatus]).Invoke(
            $null, @([Windows.Devices.Radios.Radio]::RequestAccessAsync()))
        [void]$acc.Wait(8000)
        $set = $asTask.MakeGenericMethod([Windows.Devices.Radios.RadioAccessStatus]).Invoke(
            $null, @($bt.SetStateAsync([Windows.Devices.Radios.RadioState]::On)))
        [void]$set.Wait(8000)
        return ("$($set.Result)" -eq 'Allowed')
    } catch { return $false }
}

Say ''
Say $(if ($DryRun) { 'PotatoGuard uninstall - nothing will be changed (-DryRun)' } else { 'Removing PotatoGuard' })
Say '--------------------------------------------------------------'

# ---- 1. its processes ----------------------------------------------------
Say 'Stopping it'
# FR-55: ask the guardian to leave first; an elevated one hides its command line.
if (-not $DryRun -and (Test-Path (Join-Path $env:ProgramData 'PCGuardian'))) {
    try { Set-Content -Path (Join-Path $env:ProgramData 'PCGuardian\stop.request') -Value (Get-Date -Format o) -Encoding ascii } catch {}
    Start-Sleep -Seconds 8
}
$pattern = 'PCGuardian\\(guardian|watchdog|system-relief)\.ps1|PotatoGuard\\setup\\(start|rescue|watchdog)\.vbs'
$running = @(Get-CimInstance Win32_Process |
    Where-Object { $_.CommandLine -match $pattern -and $_.Name -in @('powershell.exe', 'wscript.exe') })
if ($running.Count -eq 0) { Step 'nothing was running' }
foreach ($proc in $running) {
    Step "stop $($proc.Name) $($proc.ProcessId)"
    if (-not $DryRun) { Stop-Process -Id $proc.ProcessId -Force -ErrorAction SilentlyContinue }
}
if (-not $DryRun) { Start-Sleep -Milliseconds 500 }

# ---- 2. the live guardian's own tasks ------------------------------------
Say 'Removing its scheduled tasks'
foreach ($name in 'PC Guardian', 'PC Guardian Watchdog') {
    if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue) {
        Step "scheduled task '$name'"
        if (-not $DryRun) { Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue }
    }
}
# The administrator part's task is a SYSTEM task: undoing that part removes it,
# and it is listed here so the plan is complete.
Step "scheduled task 'PC Guardian Admin' (with the administrator undo)"

# ---- 3. the shortcut -----------------------------------------------------
Say 'Removing its shortcuts'
foreach ($lnk in $rescueLnk, $allUsersLnk) {
    if (Test-Path $lnk) {
        Step "shortcut $lnk"
        if (-not $DryRun) { Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue }
    }
}

# ---- 4. the Bluetooth radio, if it was switched off ----------------------
Say 'Putting the PC back'
if (Test-Path $btMarker) {
    Step 'switch Bluetooth back on (the guardian switched it off)'
    if (-not $DryRun) {
        if (Set-RadioOn) { Remove-Item -LiteralPath $btMarker -Force -ErrorAction SilentlyContinue }
        else { Say '  Bluetooth could not be switched back on here; turn it on in Settings if you want it.' }
    }
} else {
    Step 'Bluetooth was not touched by PotatoGuard'
}

# ---- 5. the administrator part: services, tasks, registry, its folder ----
$elevated = $false
if (Test-Path $adminScript) {
    if (-not (Test-Path (Join-Path $adminDir 'admin-state.json'))) {
        Say '  no record of the earlier settings was found: the undo can only restore what it finds'
    }
    Step 'undo the service, task and registry changes, and start the services that were running'
    Step "remove $adminDir"
    if (-not $DryRun) {
        $remove = "for (`$i = 0; `$i -lt 6; `$i++) { Remove-Item -LiteralPath '$adminDir' -Recurse -Force -ErrorAction SilentlyContinue; if (-not (Test-Path '$adminDir')) { break }; Start-Sleep -Milliseconds 500 }"
        $cmd = "& '$adminScript' -Undo; $remove"
        try {
            Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ErrorAction Stop -ArgumentList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $cmd)
            $elevated = $true
        } catch {
            Say '  Administrator approval was not given: the service and registry changes are still in place.'
        }
    }
} elseif (Test-Path $adminDir) {
    Step "remove $adminDir (no undo script to run)"
    if (-not $DryRun) {
        try {
            Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ErrorAction Stop -ArgumentList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command',
                "Remove-Item -LiteralPath '$adminDir' -Recurse -Force -ErrorAction SilentlyContinue")
            $elevated = $true
        } catch { Say '  Administrator approval was not given: the folder is still there.' }
    }
} else {
    Step 'the administrator part was never installed'
}

# ---- 6. its data and its unpacked setup ----------------------------------
Say 'Removing its files'
if (Test-Path $dataDir) {
    if ($KeepData) {
        Say "  keeping $dataDir (log, journal and lists), as asked"
    } else {
        Step "remove $dataDir"
        if (-not $DryRun) { [void](Remove-Tree $dataDir) }
    }
} else {
    Step "$dataDir is already gone"
}
if (Test-Path $localDir) {
    Step "remove $localDir (the setup's unpacked files and any downloaded update)"
    if (-not $DryRun) {
        # This folder holds this very script; the file is already read, so it can go.
        [void](Remove-Tree $localDir)
    }
} else {
    Step "$localDir is already gone"
}

# ---- 7. check, rather than claim ------------------------------------------
if ($DryRun) {
    Say ''
    Say 'Nothing was changed. Run again without -DryRun to do it.'
    exit 0
}

Say ''
Say 'Checking that nothing is left'
$residue = New-Object System.Collections.ArrayList
foreach ($p in @($dataDir, $localDir, $adminDir)) {
    if (Test-Path $p) { [void]$residue.Add($p) }
}
foreach ($n in 'PC Guardian', 'PC Guardian Watchdog') {
    if (Get-ScheduledTask -TaskName $n -ErrorAction SilentlyContinue) { [void]$residue.Add("scheduled task '$n'") }
}
foreach ($lnk in $rescueLnk, $allUsersLnk) {
    if (Test-Path $lnk) { [void]$residue.Add("shortcut $lnk") }
}
if (-not $elevated -and (Test-Path $adminScript)) { [void]$residue.Add('the administrator changes (approval was not given)') }

if ($residue.Count -eq 0) {
    Say '  nothing by PotatoGuard is left on this PC.'
    Say ''
    Say 'Done. Restart once so Windows settles the services and their start-up order.'
    exit 0
}
Say ''
Say 'These are still in place:'
foreach ($r in $residue) { Say "  - $r" }
Say ''
Say 'Finish them from an administrator PowerShell:'
if (Test-Path $adminScript) {
    Say "  & '$adminScript' -Undo"
    Say "  Remove-Item -LiteralPath '$adminDir' -Recurse -Force"
}
foreach ($p in @($dataDir, $localDir)) {
    if (Test-Path $p) { Say "  Remove-Item -LiteralPath '$p' -Recurse -Force" }
}
exit 1
