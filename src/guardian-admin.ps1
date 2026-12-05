# PotatoGuard 1.0.0, administrator part.
# Runs as SYSTEM from the scheduled task "PC Guardian Admin" (at start-up and every 3 hours).
# Lives in Program Files so only an administrator can change it.
#
#   guardian-admin.ps1          apply: switch off the listed services and tasks, keep Windows Update paused
#   guardian-admin.ps1 -List    show what is managed and its state now (changes nothing, no admin needed)
#   guardian-admin.ps1 -Undo    put everything back as it was and remove the scheduled task
#
# Never listed here, on purpose: networking (Dhcp, Dnscache, WlanSvc, Wcmsvc, NlaSvc, netprofm,
# iphlpsvc, BFE, mpssvc, DusmSvc), hotspot and Wi-Fi Direct (SharedAccess, icssvc, WFDSConMgrSvc),
# drivers (WinDivert, Wintun), Defender (WinDefend, WdNisSvc, Sense, SecurityHealthService, wscsvc),
# audio (Audiosrv, AudioEndpointBuilder), certificates (CryptSvc, KeyIso, CertPropSvc),
# and the update services themselves (wuauserv, UsoSvc, WaaSMedicSvc, DoSvc, BITS):
# updates are paused, not broken, so Defender definitions and the Store keep working.
param([switch]$List, [switch]$Undo)

$ErrorActionPreference = 'SilentlyContinue'
$pf        = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$dir       = Join-Path $pf 'PCGuardian'
$stateFile = Join-Path $dir 'admin-state.json'
$log       = Join-Path $dir 'admin.log'
$taskName  = 'PC Guardian Admin'
$ABSENT    = '<absent>'

# ---- services: stopped and set to Disabled ------------------------------
$services = @(
    'SysMain',                 # preloads programs into memory; costs disk and memory here
    'WSearch',                 # file indexer; heavy on a slow processor
    'PcaSvc',                  # Program Compatibility Assistant
    'TrkWks',                  # Distributed Link Tracking
    'InventorySvc',            # Inventory and Compatibility Appraisal
    'DiagTrack',               # telemetry
    'dmwappushservice',        # telemetry push routing
    'diagnosticshub.standardcollector.service',
    'WerSvc', 'wercplsupport', # error reporting
    'MapsBroker',              # offline maps
    'RetailDemo',
    'XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc',
    'WMPNetworkSvc',           # Media Player network sharing
    'wisvc',                   # Windows Insider
    'WalletService',
    'SEMgrSvc',                # payments and NFC
    'AJRouter',                # AllJoyn
    'WpcMonSvc',               # parental controls
    'PhoneSvc',
    'MixedRealityOpenXRSvc', 'SharedRealitySvc', 'perceptionsimulation',
    'DsmSvc',                  # Device Setup Manager
    'WdiServiceHost', 'WdiSystemHost',   # diagnostic policy hosts
    'SensrSvc',                # sensor monitoring
    'stisvc',                  # Windows Image Acquisition (scanners/cameras)
    'RemoteRegistry',
    'Fax'
)

# Services you want left alone on this PC: one name per line in keep-services.txt beside this script.
$keepFile = Join-Path $dir 'keep-services.txt'
if (Test-Path $keepFile) {
    $keep = @(Get-Content $keepFile | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $services = @($services | Where-Object { $keep -notcontains $_ })
}

# ---- scheduled tasks: disabled (telemetry jobs that eat the processor) ---
$tasks = @(
    '\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser',
    '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator',
    '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip',
    '\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector',
    '\Microsoft\Windows\Application Experience\ProgramDataUpdater',
    '\Microsoft\Windows\Autochk\Proxy',
    '\Microsoft\Windows\Feedback\Siuf\DmClient',
    '\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload',
    '\Microsoft\Windows\Windows Error Reporting\QueueReporting'
)

# ---- processes: ended whenever seen -------------------------------------
$procs = 'CompatTelRunner', 'DeviceCensus', 'Widgets', 'WidgetService', 'GameBarPresenceWriter'

# ---- registry values held in place --------------------------------------
$FAR = '2051-12-31T00:00:00Z'
$ux  = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
$reg = @(
    @{ Path = $ux; Name = 'PauseUpdatesExpiryTime';      Value = $FAR; Type = 'String' },
    @{ Path = $ux; Name = 'PauseFeatureUpdatesEndTime';  Value = $FAR; Type = 'String' },
    @{ Path = $ux; Name = 'PauseQualityUpdatesEndTime';  Value = $FAR; Type = 'String' },
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'NoAutoUpdate'; Value = 1; Type = 'DWord' },
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh'; Name = 'AllowNewsAndInterests'; Value = 0; Type = 'DWord' },      # Widgets off
    @{ Path = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection'; Name = 'AllowTelemetry'; Value = 0; Type = 'DWord' },
    # Give the program in front longer, fixed time slices: the classic
    # "Programs" scheduling setting, which keeps the UI responsive when a
    # background job is eating the processor. Undo puts the old value back.
    @{ Path = 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl'; Name = 'Win32PrioritySeparation'; Value = 38; Type = 'DWord' }
)
# pause start times: only filled in when missing
$pauseStarts = 'PauseUpdatesStartTime', 'PauseFeatureUpdatesStartTime', 'PauseQualityUpdatesStartTime'
# Undo always works from the full lists, whatever the update mode is today.
$allReg = $reg
$allStarts = $pauseStarts
$updateReg = @($reg | Where-Object { $_.Name -like 'Pause*' -or $_.Name -eq 'NoAutoUpdate' })
$liftNow = $false
# Three update modes, chosen at install:
#   (no marker)        Windows Update stays paused.
#   updates-weekends   paused Monday to Friday, allowed on Saturday and Sunday
#                      (install.ps1 -WeekendUpdates). This script runs at
#                      start-up and every 3 hours, so the switch follows the
#                      calendar within 3 hours.
#   no-update-pause    Windows Update is left alone (install.ps1 -NoUpdatePause).
$handBack = $false
if (Test-Path (Join-Path $dir 'no-update-pause')) {
    $reg = @($reg | Where-Object { $_.Name -notlike 'Pause*' -and $_.Name -ne 'NoAutoUpdate' })
    $pauseStarts = @()
    $handBack = $true      # a pause set by an earlier install is put back as it was
}
elseif (Test-Path (Join-Path $dir 'updates-weekends')) {
    $day = (Get-Date).DayOfWeek
    if ($day -eq 'Saturday' -or $day -eq 'Sunday') {
        $liftNow = $true
        $reg = @($reg | Where-Object { $_.Name -notlike 'Pause*' -and $_.Name -ne 'NoAutoUpdate' })
        $pauseStarts = @()
    }
}

function Write-Log($text) {
    if ((Test-Path $log) -and (Get-Item $log).Length -gt 200KB) {
        Set-Content -Path $log -Value (Get-Content $log -Tail 300) -Encoding utf8
    }
    Add-Content -Path $log -Value ("{0}  {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $text) -Encoding utf8
}

function Load-State {
    # running: whether each service was running before it was disabled, so undo
    # can start it again. A PC is only as it was if its services are running.
    $s = @{ services = @{}; tasks = @{}; reg = @{}; running = @{} }
    if (Test-Path $stateFile) {
        $j = Get-Content $stateFile -Raw | ConvertFrom-Json
        foreach ($k in 'services', 'tasks', 'reg', 'running') {
            if ($j.$k) { foreach ($p in $j.$k.PSObject.Properties) { $s[$k][$p.Name] = $p.Value } }
        }
    }
    return $s
}
function Save-State($s) { $s | ConvertTo-Json -Depth 4 | Set-Content -Path $stateFile -Encoding utf8 }

function Svc-Key($n) { "HKLM:\SYSTEM\CurrentControlSet\Services\$n" }
function Start-Name($v) { switch ([int]$v) { 2 { 'Automatic' } 3 { 'Manual' } 4 { 'Disabled' } default { "$v" } } }
function Reg-Get($e) { $v = (Get-ItemProperty -Path $e.Path -Name $e.Name).($e.Name); if ($null -eq $v) { $ABSENT } else { $v } }
function Split-Task($full) { $i = $full.LastIndexOf('\'); @($full.Substring(0, $i + 1), $full.Substring($i + 1)) }
function Is-Admin { ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }

$state = Load-State

# ======================= -List ===========================================
if ($List) {
    'SERVICES (now / before the Guardian)'
    foreach ($n in $services) {
        $k = Svc-Key $n
        if (-not (Test-Path $k)) { continue }
        $svc = Get-Service $n
        $was = if ($state.services.ContainsKey($n)) { Start-Name $state.services[$n] } else { 'not touched yet' }
        '  {0,-42} {1,-8} {2,-10} was {3}' -f $n, $svc.Status, (Start-Name (Get-ItemProperty $k).Start), $was
    }
    'SCHEDULED TASKS'
    foreach ($t in $tasks) {
        $p = Split-Task $t
        $st = (Get-ScheduledTask -TaskPath $p[0] -TaskName $p[1] -ErrorAction SilentlyContinue).State
        if ($st) { '  {0,-48} {1,-9} was {2}' -f $p[1], $st, $state.tasks[$t] }
    }
    'SETTINGS'
    foreach ($e in $reg) { '  {0,-28} {1,-22} was {2}' -f $e.Name, (Reg-Get $e), $state.reg["$($e.Path)|$($e.Name)"] }
    'TASK'
    $gt = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($gt) { "  $taskName : $($gt.State), last run $((Get-ScheduledTaskInfo -TaskName $taskName).LastRunTime)" } else {
        # a SYSTEM task is hidden from a non-admin look: "access denied" means it is there
        $hr = 0
        try { $sch = New-Object -ComObject Schedule.Service; $sch.Connect(); [void]$sch.GetFolder('\').GetTask($taskName) } catch { $hr = $_.Exception.HResult }
        if ($hr -eq -2147024891) { "  $taskName : installed (run as admin to see its last run)" } else { "  $taskName : not installed" }
    }
    'LAST ACTIONS'
    if (Test-Path $log) { Get-Content $log -Tail 8 | ForEach-Object { "  $_" } }
    exit 0
}

if (-not (Is-Admin)) { 'This needs an administrator PowerShell.'; exit 1 }

# ======================= -Undo ===========================================
if ($Undo) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
    foreach ($n in @($state.services.Keys)) {
        $v = [int]$state.services[$n]
        if ($v -ge 2 -and $v -le 4) { Set-Service -Name $n -StartupType (Start-Name $v) }
    }
    # A service that was running before PotatoGuard is started again, so the PC
    # is as it was rather than merely able to be. State files written before
    # 1.4.0 did not record this; for those, an Automatic service is taken to
    # have been running.
    $restarted = 0
    foreach ($n in @($state.services.Keys)) {
        if (-not (Test-Path (Svc-Key $n))) { continue }
        $wasRunning = if ($state.running.ContainsKey($n)) { "$($state.running[$n])" -eq 'Running' }
                      else { [int]$state.services[$n] -eq 2 }
        if (-not $wasRunning) { continue }
        if ((Get-Service $n).Status -ne 'Running') {
            try { Start-Service -Name $n -ErrorAction Stop; $restarted++ } catch {}
        }
    }
    foreach ($t in @($state.tasks.Keys)) {
        if ($state.tasks[$t] -ne 'Disabled') { $p = Split-Task $t; [void](Enable-ScheduledTask -TaskPath $p[0] -TaskName $p[1]) }
    }
    foreach ($e in $allReg) {
        $id = "$($e.Path)|$($e.Name)"
        if (-not $state.reg.ContainsKey($id)) { continue }
        $old = $state.reg[$id]
        if ($old -eq $ABSENT) { Remove-ItemProperty -Path $e.Path -Name $e.Name }
        else { Set-ItemProperty -Path $e.Path -Name $e.Name -Value $old -Type $e.Type }
    }
    foreach ($n in $allStarts) {
        $id = "$ux|$n"
        if ($state.reg.ContainsKey($id) -and $state.reg[$id] -eq $ABSENT) { Remove-ItemProperty -Path $ux -Name $n }
    }
    Remove-Item $stateFile -Force
    Write-Log 'undo: services, tasks and settings put back; scheduled task removed'
    "Undone. Everything is back as it was: $restarted services that were running before are started again."
    exit 0
}

# ======================= apply ===========================================
$changed = @(); $dirty = $false

foreach ($n in $services) {
    $k = Svc-Key $n
    if (-not (Test-Path $k)) { continue }
    $start = (Get-ItemProperty $k).Start
    if (-not $state.services.ContainsKey($n)) { $state.services[$n] = $start; $dirty = $true }
    if (-not $state.running.ContainsKey($n)) { $state.running[$n] = "$((Get-Service $n).Status)"; $dirty = $true }
    if ($start -ne 4) { Set-Service -Name $n -StartupType Disabled; $changed += "$n disabled" }
    if ((Get-Service $n).Status -ne 'Stopped') { Stop-Service -Name $n -Force; $changed += "$n stopped" }
}

foreach ($t in $tasks) {
    $p = Split-Task $t
    $task = Get-ScheduledTask -TaskPath $p[0] -TaskName $p[1] -ErrorAction SilentlyContinue
    if (-not $task) { continue }
    if (-not $state.tasks.ContainsKey($t)) { $state.tasks[$t] = "$($task.State)"; $dirty = $true }
    if ($task.State -ne 'Disabled') { [void](Disable-ScheduledTask -TaskPath $p[0] -TaskName $p[1]); $changed += "task $($p[1]) disabled" }
}

foreach ($e in $reg) {
    $id = "$($e.Path)|$($e.Name)"
    $cur = Reg-Get $e
    if (-not $state.reg.ContainsKey($id)) { $state.reg[$id] = $cur; $dirty = $true }
    if ("$cur" -ne "$($e.Value)") {
        if (-not (Test-Path $e.Path)) { [void](New-Item -Path $e.Path -Force) }
        Set-ItemProperty -Path $e.Path -Name $e.Name -Value $e.Value -Type $e.Type
        $changed += "$($e.Name) set (was $cur)"
    }
}
foreach ($n in $pauseStarts) {
    $id = "$ux|$n"
    $cur = (Get-ItemProperty -Path $ux -Name $n).$n
    if (-not $state.reg.ContainsKey($id)) { $state.reg[$id] = $(if ($null -eq $cur) { $ABSENT } else { $cur }); $dirty = $true }
    if (-not $cur) { Set-ItemProperty -Path $ux -Name $n -Value ((Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')) -Type String; $changed += "$n set" }
}

# Weekend: lift the pause so Windows Update can run, and ask it to look once a
# day. What was there before PotatoGuard is recorded first, so undo still works.
if ($liftNow) {
    foreach ($e in $updateReg) {
        $id = "$($e.Path)|$($e.Name)"
        $cur = Reg-Get $e
        if (-not $state.reg.ContainsKey($id)) { $state.reg[$id] = $cur; $dirty = $true }
        if ("$cur" -ne "$ABSENT") { Remove-ItemProperty -Path $e.Path -Name $e.Name; $changed += "$($e.Name) lifted for the weekend" }
    }
    foreach ($n in $allStarts) {
        $id = "$ux|$n"
        $cur = (Get-ItemProperty -Path $ux -Name $n).$n
        if (-not $state.reg.ContainsKey($id)) { $state.reg[$id] = $(if ($null -eq $cur) { $ABSENT } else { $cur }); $dirty = $true }
        if ($cur) { Remove-ItemProperty -Path $ux -Name $n }
    }
    $scanStamp = Join-Path $dir 'last-update-scan.txt'
    $uso = Join-Path $env:SystemRoot 'System32\UsoClient.exe'
    if ((Test-Path $uso) -and (-not (Test-Path $scanStamp) -or ((Get-Date) - (Get-Item $scanStamp).LastWriteTime).TotalHours -ge 20)) {
        & $uso StartScan
        Set-Content -Path $scanStamp -Value (Get-Date -Format 'o') -Encoding utf8
        $changed += 'weekend: Windows Update asked to check for updates'
    }
}

# "Leave Windows Update alone" chosen after an install that paused it: give
# every update value back exactly as it was found, once, then never touch it.
if ($handBack) {
    foreach ($e in $updateReg) {
        $id = "$($e.Path)|$($e.Name)"
        if (-not $state.reg.ContainsKey($id)) { continue }
        $old = $state.reg[$id]
        if ("$old" -eq "$ABSENT") { Remove-ItemProperty -Path $e.Path -Name $e.Name }
        else { Set-ItemProperty -Path $e.Path -Name $e.Name -Value $old -Type $e.Type }
        $state.reg.Remove($id); $dirty = $true
        $changed += "$($e.Name) handed back to Windows"
    }
    foreach ($n in $allStarts) {
        $id = "$ux|$n"
        if (-not $state.reg.ContainsKey($id)) { continue }
        if ("$($state.reg[$id])" -eq "$ABSENT") { Remove-ItemProperty -Path $ux -Name $n }
        $state.reg.Remove($id); $dirty = $true
    }
}

$ended = @()
foreach ($p in (Get-Process -Name $procs)) { $ended += $p.Name; Stop-Process -Id $p.Id -Force }
if ($ended) { $changed += 'ended: ' + (($ended | Select-Object -Unique) -join ', ') }

# Defender definitions once a day, so pausing updates never leaves the antivirus stale
$stamp = Join-Path $dir 'last-defender-update.txt'
$mp = Join-Path $pf 'Windows Defender\MpCmdRun.exe'
if ((Test-Path $mp) -and (-not (Test-Path $stamp) -or ((Get-Date) - (Get-Item $stamp).LastWriteTime).TotalHours -ge 24)) {
    & $mp -SignatureUpdate | Out-Null
    Set-Content -Path $stamp -Value "exit $LASTEXITCODE" -Encoding utf8
    $changed += "Defender definitions refreshed (exit $LASTEXITCODE)"
}

if ($dirty) { Save-State $state }
if ($changed) { Write-Log ($changed -join '; ') }
exit 0
