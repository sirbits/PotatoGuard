# PotatoGuard installer. Run in a normal (not administrator) PowerShell:
#
#   powershell -ExecutionPolicy Bypass -File install.ps1                  everything
#   powershell -ExecutionPolicy Bypass -File install.ps1 -NoUpdatePause   leave Windows Update alone
#   powershell -ExecutionPolicy Bypass -File install.ps1 -WeekendUpdates  updates on Saturday and Sunday only
#   powershell -ExecutionPolicy Bypass -File install.ps1 -NoAdminPart     only the live guardian, no service changes
#   powershell -ExecutionPolicy Bypass -File install.ps1 -ManualUpdates   PotatoGuard updates wait for a click
#
# The live guardian is installed for the signed-in user and now runs with
# administrator rights (RunLevel Highest, FR-58); a normal-rights install falls
# back to a limited per-user task. The admin part asks for approval once, here.
#
# Two safety rules this installer follows (FR-33):
#   * the new files are staged and checked before the running guardian is
#     touched, so a copy that dies half way leaves the old install working;
#   * after the swap it waits for a real heartbeat from the new version, and puts
#     the previous files back if one does not arrive.
param([switch]$NoAdminPart, [switch]$NoUpdatePause, [switch]$WeekendUpdates, [switch]$AutoUpdates, [switch]$ManualUpdates,
      [switch]$NoElevate, [string]$ForUser = '')

# FR-58: the guardian runs as administrator, so only an administrator may put
# files where it runs them from. Ask for approval here, once, for everything.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $NoElevate) {
    $sw = @($PSBoundParameters.Keys | Where-Object { $_ -ne 'ForUser' } | ForEach-Object { "-$_" }) -join ' '
    $who = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $out = Join-Path $env:TEMP ('pg-install-' + [guid]::NewGuid().ToString('n') + '.txt')
    $cmd = "& '$PSCommandPath' $sw -NoElevate -ForUser '$who' *> '$out'; exit `$LASTEXITCODE"
    try {
        $p = Start-Process powershell.exe -Verb RunAs -Wait -PassThru -WindowStyle Hidden -ErrorAction Stop `
            -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $cmd
        if (Test-Path $out) { Get-Content $out; Remove-Item $out -Force -ErrorAction SilentlyContinue }
        exit $p.ExitCode
    } catch {
        $t = Get-ScheduledTask -TaskName 'PC Guardian' -ErrorAction SilentlyContinue
        if ($t -and $t.Principal.RunLevel -eq 'Highest') {
            'Administrator approval was not given. The guardian runs with administrator rights, so only an administrator can update it. Nothing was changed.'
            exit 1
        }
        '>> administrator approval not given: installing a guardian that runs with normal rights'
    }
}

$ErrorActionPreference = 'Stop'
$here  = $PSScriptRoot
$dir   = Join-Path $env:ProgramData 'PCGuardian'
$task  = 'PC Guardian'
$stage = Join-Path $dir 'staging'
$prev  = Join-Path $dir 'previous'
$files = 'guardian.ps1', 'start.vbs', 'rescue.vbs', 'watchdog.ps1', 'watchdog.vbs', 'potatoguard.ico', 'system-relief.ps1',
         'install-admin.ps1', 'guardian-admin.ps1'    # FR-58: the tray's admin items run these protected copies

# The setup package is flat (everything beside this script); the repository
# keeps the same files in src\ and assets\. Either works.
function Src($name) {
    foreach ($d in $here, (Join-Path $here '..\src'), (Join-Path $here '..\assets')) {
        $p = Join-Path $d $name
        if (Test-Path $p) { return $p }
    }
    throw "$name is missing from the package"
}

# Did the guardian that we just started report in? The heartbeat file holds an
# ISO timestamp written by the live process, so this answers "is the new version
# actually running" rather than "was a task registered" (FR-14, FR-33).
function Test-GuardianBeat($beatFile, $since, $timeoutSeconds, $version = '') {
    # FR-55: with $version, the beat counts only when running.txt names that
    # version, so the old guardian's heartbeat never passes for the new one.
    $runFile = Join-Path (Split-Path $beatFile -Parent) 'running.txt'
    $deadline = (Get-Date).AddSeconds($timeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-Path $beatFile) {
            try {
                $t = [datetime]::Parse((Get-Content $beatFile -Raw).Trim())
                $isNew = (-not $version) -or ((Test-Path $runFile) -and
                    ((Get-Content $runFile -Raw).Trim() -match (' ' + [regex]::Escape($version) + '$')))
                if ($t -gt $since -and $isNew) { return $true }
            } catch {}
        }
        Start-Sleep -Seconds 1
    }
    return $false
}

# Put the files from the previous install back and report how many moved.
# FR-55: stop the running guardian without needing its rights. It runs
# elevated, so its command line is hidden from a normal installer and
# Stop-Process is refused. The single-instance lock tells whether it runs; a
# stop request makes 1.9.1 and later leave by themselves; an older copy is
# stopped by one elevated step.
function Test-GuardianRunning {
    $m = $null
    try {
        if ([System.Threading.Mutex]::TryOpenExisting('PCGuardianSingleInstance', [ref]$m)) { $m.Dispose(); return $true }
        return $false
    } catch { return $true }    # it exists, owned by an elevated guardian
}
function Stop-Guardian($dir) {
    if (-not (Test-GuardianRunning)) { return 'not running' }
    try { Set-Content -Path (Join-Path $dir 'stop.request') -Value (Get-Date -Format o) -Encoding ascii } catch {}
    $deadline = (Get-Date).AddSeconds(45)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-GuardianRunning)) { return 'handed over' }
        Start-Sleep -Milliseconds 500
    }
    $kill = 'Get-CimInstance Win32_Process -Filter "Name=''powershell.exe''" | Where-Object { $_.CommandLine -match ''PCGuardian\\guardian\.ps1'' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }'
    $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($kill))
    try { & ([scriptblock]::Create($kill)) 2>$null } catch {}   # refused when it runs elevated
    if (Test-GuardianRunning) {
        try { Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList '-NoProfile', '-EncodedCommand', $enc } catch {}
    }
    Start-Sleep -Milliseconds 500
    if (Test-GuardianRunning) { return 'still running' } else { return 'stopped' }
}

# FR-33: the backup lives in previous\, or, when an elevated install left that
# folder owned by Administrators, in a fresh previous-<time>\ of our own. The
# newest one that holds a guardian is the backup.
function Get-PreviousDir($dir) {
    $c = @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^previous(-\d{14})?$' -and (Test-Path (Join-Path $_.FullName 'guardian.ps1')) } |
        Sort-Object LastWriteTime -Descending)
    if ($c.Count) { return $c[0].FullName }
    return (Join-Path $dir 'previous')
}
function Save-Previous($dir, $files) {
    $fill = {
        param($to)
        New-Item -ItemType Directory -Force -Path $to | Out-Null
        foreach ($f in $files) { $p = Join-Path $dir $f; if (Test-Path $p) { Copy-Item $p $to -Force -ErrorAction Stop } }
        (Get-Item -LiteralPath $to).LastWriteTime = Get-Date
    }
    $main = Join-Path $dir 'previous'
    $to = $main
    try {
        if (Test-Path $main) { Remove-Item -LiteralPath $main -Recurse -Force -ErrorAction Stop }
        & $fill $main
    } catch {
        $to = Join-Path $dir ('previous-' + (Get-Date -Format 'yyyyMMddHHmmss'))
        & $fill $to
    }
    # Older backups of our own are no longer needed; ones we cannot delete stay.
    Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^previous(-\d{14})?$' -and $_.FullName -ne $to } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
    return $to
}

# FR-58 / SR-14: nothing a normal account can change runs as administrator.
# The folder and everything in it belong to Administrators; Users may read and
# run, and may write only the two files the normal-rights watchdog keeps.
function Test-AclOpen($rules) {
    # $rules: @{ sid; rights (string); allow (bool) }. Open = a non-admin group
    # (Users, Authenticated Users, Everyone, Interactive) may write or delete.
    foreach ($r in $rules) {
        if (-not $r.allow) { continue }
        if ($r.sid -notin 'S-1-5-32-545', 'S-1-5-11', 'S-1-1-0', 'S-1-5-4') { continue }
        if ($r.rights -match 'FullControl|Modify|Write|CreateFiles|AppendData|Delete|ChangePermissions|TakeOwnership') { return $true }
    }
    return $false
}
function Get-AclRules($path) {
    $a = Get-Acl -LiteralPath $path
    foreach ($r in $a.Access) {
        $sid = try { $r.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { "$($r.IdentityReference)" }
        @{ sid = $sid; rights = "$($r.FileSystemRights)"; allow = ($r.AccessControlType -eq 'Allow') }
    }
    $o = try { (New-Object Security.Principal.NTAccount($a.Owner)).Translate([Security.Principal.SecurityIdentifier]).Value } catch { '' }
    if ($o -and $o -notin 'S-1-5-32-544', 'S-1-5-18') { @{ sid = 'S-1-1-0'; rights = 'ChangePermissions'; allow = $true } }   # a non-admin owner can rewrite the ACL
}
function Test-GuardianDirOpen($dir) {
    if (Test-AclOpen @(Get-AclRules $dir)) { return $true }
    foreach ($f in 'guardian.ps1', 'start.vbs', 'rescue.vbs', 'watchdog.ps1', 'watchdog.vbs', 'system-relief.ps1', 'install-admin.ps1', 'guardian-admin.ps1') {
        $p = Join-Path $dir $f
        if ((Test-Path $p) -and (Test-AclOpen @(Get-AclRules $p))) { return $true }
    }
    return $false
}
function Protect-GuardianDir($dir) {
    & icacls.exe $dir /setowner '*S-1-5-32-544' /T /C /Q 2>&1 | Out-Null
    & icacls.exe $dir /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' /Q 2>&1 | Out-Null
    $ok = ($LASTEXITCODE -eq 0)
    & icacls.exe (Join-Path $dir '*') /reset /T /C /Q 2>&1 | Out-Null
    foreach ($f in 'watchdog.log', 'watchdog-restart.txt') {
        $p = Join-Path $dir $f
        if (-not (Test-Path $p)) { New-Item -ItemType File -Path $p -Force | Out-Null }
        & icacls.exe $p /grant '*S-1-5-32-545:M' /Q 2>&1 | Out-Null
    }
    return $ok
}

function Restore-Previous($dir, $prev, $files) {
    $back = 0
    foreach ($f in @($files)) {
        $p = Join-Path $prev $f
        if (Test-Path $p) { Copy-Item $p $dir -Force; $back++ }
    }
    return $back
}

New-Item -ItemType Directory -Force -Path $dir | Out-Null
# BL-1: PotatoGuard's own updates. Automatic unless -ManualUpdates; a silent
# update passes neither switch and keeps the choice already made.
$manualMarker = Join-Path $dir 'manual-updates'
if ($ManualUpdates) { Set-Content -Path $manualMarker -Value 'updates wait for a click' }
elseif ($AutoUpdates) { Remove-Item -LiteralPath $manualMarker -Force -ErrorAction SilentlyContinue }

# ---- stage first, so a failure here changes nothing -----------------------
'>> [1/5] Copying the guardian files'
# FR-58: close the folder before staging, so nothing can change a file between
# the check and the copy. A normal-rights install (approval refused, no
# elevated guardian) leaves it as it is: what it installs runs with normal rights.
if ($isAdmin -and (Test-Path $dir)) { [void](Protect-GuardianDir $dir) }
if (Test-Path $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stage | Out-Null
foreach ($f in $files) { Copy-Item (Src $f) $stage -Force }
foreach ($f in $files) {
    if (-not (Test-Path (Join-Path $stage $f))) { throw "$f did not copy; the guardian was not changed" }
}

# Keep the version that is running now, so it can be put back. A previous\
# folder left by an elevated install is owned by Administrators and cannot be
# replaced by a normal install; the backup then goes to a fresh folder of our
# own (Save-Previous). Still best effort: no backup never aborts the install.
if (Test-Path (Join-Path $dir 'guardian.ps1')) {
    try { $prev = Save-Previous $dir $files }
    catch { '>> previous backup not refreshed (continuing): ' + $_.Exception.Message; $prev = Get-PreviousDir $dir }
} else { $prev = Get-PreviousDir $dir }

# ---- live guardian (per user, unelevated) --------------------------------
# Installing replaces these scripts. Stop the tasks from firing mid-copy, or a
# wscript run can land on a half-replaced file and show a modal error.
Disable-ScheduledTask -TaskName 'PC Guardian' -ErrorAction SilentlyContinue | Out-Null
Disable-ScheduledTask -TaskName 'PC Guardian Watchdog' -ErrorAction SilentlyContinue | Out-Null

try {
    foreach ($f in $files) { Copy-Item (Join-Path $stage $f) $dir -Force }
} catch {
    # SR-11: a copy that fails half way must not leave a mix of versions, nor
    # both tasks disabled so that nothing starts at the next sign-in.
    if (Test-Path $prev) { [void](Restore-Previous $dir $prev $files) }
    Enable-ScheduledTask -TaskName 'PC Guardian' -ErrorAction SilentlyContinue | Out-Null
    Enable-ScheduledTask -TaskName 'PC Guardian Watchdog' -ErrorAction SilentlyContinue | Out-Null
    throw "the new files could not be copied ($($_.Exception.Message)); the previous version was kept"
}
Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
if ($isAdmin) { "   folder protected: $(if (Protect-GuardianDir $dir) { 'only administrators can change it' } else { 'FAILED' })" }

# stop a copy that is already running, so the new one takes over (FR-55)
$newVersion = ''
if ((Get-Content (Join-Path $dir 'guardian.ps1') -TotalCount 120 | Out-String) -match "\`$VERSION = '([^']+)'") { $newVersion = $Matches[1] }
"   running guardian: $(Stop-Guardian $dir)"

'>> [2/5] Registering the guardian at sign-in'
$vbs      = Join-Path $dir 'start.vbs'
$me       = if ($ForUser) { $ForUser } else { [Security.Principal.WindowsIdentity]::GetCurrent().Name }
# //B = batch mode: a script error is logged, never shown as a dialog.
$action   = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "//B `"$vbs`""
$trigger  = New-ScheduledTaskTrigger -AtLogOn -User $me
# Always on, without touching a healthy guardian: it starts at logon and runs
# its own loop. Windows restarts the task only if the process exits, and the
# watchdog restarts it only if its heartbeat goes stale. Nothing polls it.
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -StartWhenAvailable -MultipleInstances IgnoreNew
# Run the live guardian elevated (RunLevel Highest) so it can also release
# Windows-held memory and trim SYSTEM processes - the freeze-prevention work
# that needs administrator rights. If that cannot be registered (for example a
# standard user), fall back to a normal per-user task so the guardian still runs.
$runDesc = 'PotatoGuard: keeps this PC responsive. Log: %ProgramData%\PCGuardian\guardian.log'
# FR-55: a normal-rights upgrade must not downgrade an elevated registration.
# Re-registering with RunLevel Highest needs administrator rights; the old
# fallback silently swapped it for a limited task, and the guardian lost the
# rights it needs. A task that is already elevated is kept as it is.
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$existing = Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue
if (-not $isAdmin -and $existing -and $existing.Principal.RunLevel -eq 'Highest') {
    # The swap above disabled it; Register-ScheduledTask used to enable it again.
    Enable-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue | Out-Null
    '   kept the elevated sign-in task'
} else {
    try {
        $principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Highest
        Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force -Description $runDesc | Out-Null
    } catch {
        Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Settings $settings -Force -Description $runDesc | Out-Null
    }
}

$beat = Join-Path $dir 'heartbeat.txt'
$startedAt = Get-Date
Start-ScheduledTask -TaskName $task

# The new version must prove it is alive: a registered task proves nothing.
if (-not (Test-GuardianBeat $beat $startedAt 120 $newVersion)) {
    if (Test-Path $prev) {
        # Stop the attempt first: with MultipleInstances IgnoreNew a half-started
        # new process would keep the previous version from being started.
        [void](Stop-Guardian $dir)
        $n = Restore-Previous $dir $prev $files
        "The new version did not start within 120 seconds: put the previous version back ($n files) and started it."
        try {
            Add-Content -Path (Join-Path $dir 'guardian.log') -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') +
                "  update: the new version did not start; rolled back to the previous version ($n files)")
        } catch {}
        Start-ScheduledTask -TaskName $task
        $rolledBack = $true
    } else {
        "The guardian did not report a heartbeat within 120 seconds. Log: $dir\guardian.log"
        exit 1
    }
} else {
    "Live guardian installed and started. Log: $dir\guardian.log"
}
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
$pending  = Join-Path $dir 'admin-pending.txt'
$pf       = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$installed = Join-Path $pf 'PCGuardian\guardian-admin.ps1'
if ($NoAdminPart) {
    '>> [5/5] Service changes skipped'
    # An update that skips the admin part must still be able to apply a release
    # that changed the service settings (FR-32). Compare what is installed with
    # what this package carries, and leave a marker the tray item clears.
    $same = $false
    if (Test-Path $installed) {
        try {
            $same = ((Get-FileHash $installed -Algorithm SHA256).Hash -eq
                     (Get-FileHash (Src 'guardian-admin.ps1') -Algorithm SHA256).Hash)
        } catch { $same = $false }
    }
    if ($same) {
        Remove-Item -LiteralPath $pending -Force -ErrorAction SilentlyContinue
        'Admin part skipped; the service settings on this PC are already current.'
    } else {
        Set-Content -Path $pending -Value 'This version carries service changes that need administrator approval. Right-click the tray icon and choose Apply updated system settings.'
        'Admin part skipped; this version carries service changes, and the tray menu now offers to apply them.'
    }
    if ($rolledBack) { exit 1 }
    exit 0
}
'>> [5/5] Applying the service changes'
Remove-Item -LiteralPath $pending -Force -ErrorAction SilentlyContinue
# FR-58: run the copy that was just placed in the protected folder, not the
# one in the user-writable setup package: it copies guardian-admin.ps1 from
# beside itself and registers that as SYSTEM.
$adminArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $dir 'install-admin.ps1')`""
if ($NoUpdatePause) { $adminArgs += ' -NoUpdatePause' }
if ($WeekendUpdates) { $adminArgs += ' -WeekendUpdates' }
try {
    Start-Process powershell.exe -Verb RunAs -Wait -WindowStyle Hidden -ArgumentList $adminArgs
    & (Join-Path $pf 'PCGuardian\guardian-admin.ps1') -List
} catch {
    "Admin part not installed: $($_.Exception.Message)"
    exit 1
}
if ($rolledBack) { exit 1 }
