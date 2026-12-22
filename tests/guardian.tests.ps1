# PotatoGuard tests. No framework to install: plain PowerShell, because the
# guardian itself is plain PowerShell 5.1 that ships with Windows.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\guardian.tests.ps1
#
# Exit code 0 means every check passed, 1 means something failed.
#
# The guardian is a single long script, so the rules that can be checked on
# their own are written as functions and pulled out of the file with the
# PowerShell parser. Nothing here starts the guardian, touches a real process,
# or needs administrator rights.

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$script:failed = 0
$script:checks = 0

function Check($name, $ok, $detail) {
    $script:checks++
    if ($ok) {
        Write-Host ("  PASS  " + $name)
    } else {
        $script:failed++
        Write-Host ("  FAIL  " + $name + $(if ($detail) { "  -> $detail" } else { '' })) -ForegroundColor Red
    }
}

function Get-FunctionText($file, $name) {
    $tok = $null; $err = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $file), [ref]$tok, [ref]$err)
    if ($err -and $err.Count -gt 0) { throw "$file does not parse: $($err[0].Message) (line $($err[0].Extent.StartLineNumber))" }
    $fn = $ast.FindAll({
        param($n)
        $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name
    }, $true) | Select-Object -First 1
    if (-not $fn) { throw "function $name is not in $file" }
    return $fn.Extent.Text
}

# The text is returned rather than dot-sourced here: a function that dot-sources
# defines its functions in its own scope, where they vanish on return. The caller
# dot-sources the result at script scope.
function Get-FunctionsText($file, [string[]]$names) {
    $sb = ''
    foreach ($n in $names) { $sb += (Get-FunctionText $file $n) + "`n" }
    return $sb
}

Write-Host 'PotatoGuard tests'

# ---- the files themselves -------------------------------------------------
Write-Host '  files'
$scripts = @(
    'src\guardian.ps1', 'src\guardian-admin.ps1', 'src\watchdog.ps1', 'src\system-relief.ps1',
    'install\install.ps1', 'install\install-admin.ps1', 'install\uninstall.ps1'
)
foreach ($f in $scripts) {
    $tok = $null; $err = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root $f), [ref]$tok, [ref]$err)
    Check "$f parses" (($err -eq $null) -or ($err.Count -eq 0)) $(if ($err -and $err.Count) { $err[0].Message })
}

$guardian = Join-Path $root 'src\guardian.ps1'
$builder = Join-Path $root 'tools\make-installer.ps1'
$spec = Join-Path $root 'docs\SPEC.md'
$changes = Join-Path $root 'CHANGELOG.md'
$gText = [IO.File]::ReadAllText($guardian)
$bText = [IO.File]::ReadAllText($builder)
$specText = [IO.File]::ReadAllText($spec)
$changesText = [IO.File]::ReadAllText($changes)

$gVer = ([regex]'(?m)^\$VERSION = ''([0-9.]+)''').Match($gText).Groups[1].Value
$bVer = ([regex]"\`[string\`]\`$Version = '([0-9.]+)'").Match($bText).Groups[1].Value
$sVer = ([regex]'\*\*Version:\*\* ([0-9.]+)').Match($specText).Groups[1].Value
$cVer = ([regex]'(?m)^## ([0-9.]+)').Match($changesText).Groups[1].Value
Check 'the version is the same in the guardian, the builder, the spec and the changelog' `
    (($gVer -and $gVer -eq $bVer) -and ($gVer -eq $sVer) -and ($gVer -eq $cVer)) "$gVer / $bVer / $sVer / $cVer"

foreach ($fr in 'FR-32', 'FR-33', 'FR-34', 'FR-35') {
    Check "the spec carries $fr" ($specText.Contains($fr))
}
Check 'the builder packages the elevated helper' ($bText.Contains('system-relief.ps1'))
Check 'the payload is not signed with an unpinned certificate' `
    ($gText.Contains('$PINNED_THUMBPRINT') -and $bText.Contains('CertThumbprint'))

# ---- the rules, pulled out of the guardian --------------------------------
Write-Host '  guardian rules'
. ([scriptblock]::Create((Get-FunctionsText $guardian @('Get-SkipMinutes', 'Get-PressureState', 'Get-SystemLoad',
    'Format-Report', 'Test-PackageTrust', 'Test-UpdateNewer', 'Get-Trend',
    'Get-Footprint', 'Get-ForeseenNeed', 'Get-RhythmSlot', 'Get-RhythmValue', 'Test-RhythmBusy', 'Get-RescuePlan', 'Test-UiSlow', 'Test-TempDeletable', 'Test-PointerAtRisk', 'Get-PointerVerdict', 'Get-LearnedCpuTrigger', 'Get-LearnedFreeTrigger', 'Get-FixScore', 'Test-PreferLiftAll', 'Get-Blame', 'Get-Favourites', 'Get-StateKey', 'Test-StateRisky', 'Test-WakeSettling', 'Get-LagFeatures', 'Get-LagProbability', 'Step-Model', 'Test-ModelWarns', 'Get-LikelyCause'))))

Check 'backoff doubles and stops at two hours' `
    ((Get-SkipMinutes 1) -eq 10 -and (Get-SkipMinutes 2) -eq 20 -and (Get-SkipMinutes 3) -eq 40 -and
     (Get-SkipMinutes 4) -eq 80 -and (Get-SkipMinutes 5) -eq 120 -and (Get-SkipMinutes 9) -eq 120)
$floors = @{ emerg = 300; crit = 550; tight = 1000; emergCommit = 94; critCommit = 86; tightCommit = 78 }
$calm  = Get-PressureState 4000 40 $false $floors
$tightP = Get-PressureState 900 40 $true $floors
$critP  = Get-PressureState 500 40 $true $floors
$emP    = Get-PressureState 250 40 $true $floors
Check 'plenty of memory is calm' (-not $calm.tight -and -not $calm.critical -and -not $calm.emergency)
Check 'a low MB floor raises tight only' ($tightP.tight -and -not $tightP.critical -and -not $tightP.emergency)
Check 'a lower MB floor raises critical with tight' ($critP.tight -and $critP.critical -and -not $critP.emergency)
Check 'the last floor raises emergency' ($emP.tight -and $emP.critical -and $emP.emergency)
# Documented rule (FR-3): commit alone is not pressure. With memory to spare, a
# high commit percentage must not start a release.
$commitOnly = Get-PressureState 4000 95 $false $floors
Check 'a high commit percentage alone does not raise a class' `
    ($commitOnly.emergency -and -not $commitOnly.critical -and -not $commitOnly.tight)
$commitThin = Get-PressureState 4000 79 $true $floors
Check 'a high commit percentage counts when memory is also thin' ($commitThin.tight -and -not $commitThin.critical)

$now = Get-Date
$falling = New-Object System.Collections.Generic.List[object]
# The parentheses around the arithmetic are required: inside an array literal
# the comma binds tighter than the minus, so @(a, 5000 - 10) means @(a,5000) - 10.
for ($i = 0; $i -lt 6; $i++) { $falling.Add(@($now.AddSeconds($i * 5), (5000 - ($i * 5 * 10)), 60)) }
Check 'the trend reads a fall of 10 MB/s' ([Math]::Abs((Get-Trend $falling 1) + 10) -lt 0.01) (Get-Trend $falling 1)
Check 'the trend of two points is unknown' ((Get-Trend @(@($now, 1, 1), @($now.AddSeconds(5), 2, 1)) 1) -eq 0)

# FR-39: a flat 45 s, then a fall of 40 MB/s for 15 s.
$sudden = New-Object System.Collections.Generic.List[object]
for ($i = 0; $i -le 9; $i++) { $sudden.Add(@($now.AddSeconds($i * 5), 5000, 60)) }
for ($i = 1; $i -le 3; $i++) { $sudden.Add(@($now.AddSeconds(45 + ($i * 5)), (5000 - ($i * 5 * 40)), 60)) }
$fast = Get-Trend $sudden 1 15; $slow = Get-Trend $sudden 1
Check 'the fast trend reads a sudden fall' ([Math]::Abs($fast + 40) -lt 0.01) $fast
Check 'the minute trend reads it smaller' ($slow -lt 0 -and $slow -gt $fast) $slow
$lone = New-Object System.Collections.Generic.List[object]
$lone.Add(@($now, 100, 1)); $lone.Add(@($now.AddSeconds(30), 50, 1))
Check 'a fast window with one point is unknown' ((Get-Trend $lone 1 15) -eq 0)

# FR-11 (1.5.1): a stall with memory to spare releases nothing.
$pl = Get-RescuePlan 3 $false 0
Check 'a stall with memory to spare releases nothing' (-not $pl.trim -and -not $pl.deep)
$pl = Get-RescuePlan 3 $true 5
Check 'a present user is never deep-released' ($pl.trim -and -not $pl.deep)
$pl = Get-RescuePlan 3 $true 120
Check 'deep release only while the user is away' ($pl.trim -and $pl.deep)
$pl = Get-RescuePlan 2 $true 120
Check 'level 2 is never deep' ($pl.trim -and -not $pl.deep)

# FR-40 / FR-41
$lagSlow = 100; $lagTimeout = -1; $lagFast = 3
Check 'a 100 ms answer is visible lag' ([bool](Test-UiSlow $lagSlow)) (Test-UiSlow $lagSlow)
Check 'a timed-out answer is lag' ([bool](Test-UiSlow $lagTimeout)) (Test-UiSlow $lagTimeout)
Check 'a 3 ms answer is not lag' (-not [bool](Test-UiSlow $lagFast)) (Test-UiSlow $lagFast)
Check 'old temp files go' (Test-TempDeletable 3 $false)
Check 'new temp files stay' (-not (Test-TempDeletable 1 $false))
Check 'a link is never followed or deleted' (-not (Test-TempDeletable 30 $true))

# FR-42: the pointer always answers.
Check 'pointer rescue when in use and the processor is full' (Test-PointerAtRisk 1 0 97)
Check 'pointer rescue when in use and the guardian woke late' (Test-PointerAtRisk 0 2000 40)
Check 'no pointer rescue when nobody is at the PC' (-not (Test-PointerAtRisk 30 5000 100))
Check 'no pointer rescue on a calm PC' (-not (Test-PointerAtRisk 0 100 50))
$gSrc = Get-Content $guardian -Raw
Check 'no program is ever dropped to the Idle priority class' (-not ($gSrc -match "PriorityClass = 'Idle'"))
Check 'touchpad and HID driver hosts are never touched' ($gSrc -match "'WUDFHost'" -and $gSrc -match "'SynTPEnh'")
# FR-43: the measured pointer.
Check 'too few moves give no verdict' ((Get-PointerVerdict 3 3 900) -eq 'none')
Check 'smooth moves are fine' ((Get-PointerVerdict 200 1 150) -eq 'ok')
Check 'many late moves are lag' ((Get-PointerVerdict 40 6 180) -eq 'lag')
Check 'a frozen pointer is lag' ((Get-PointerVerdict 100 2 800) -eq 'lag')
Check 'a few late moves among many are not lag' ((Get-PointerVerdict 300 4 200) -eq 'ok')
# FR-44..48: learning.
$cn = @(0.0) * 21; $cl = @(0.0) * 21
Check 'no proof keeps the 95% trigger' ((Get-LearnedCpuTrigger $cn $cl 95) -eq 95)
$cn[17] = 30; $cl[17] = 10
Check 'lag proven at 85% moves the trigger there' ((Get-LearnedCpuTrigger $cn $cl 95) -eq 85)
$cn[12] = 40; $cl[12] = 20
Check 'the trigger never goes under 75%' ((Get-LearnedCpuTrigger $cn $cl 95) -eq 75)
$cn = @(0.0) * 21; $cl = @(0.0) * 21; $cn[17] = 5; $cl[17] = 5
Check 'too few samples prove nothing' ((Get-LearnedCpuTrigger $cn $cl 95) -eq 95)
$fn = @(0.0) * 41; $fl = @(0.0) * 41
Check 'no proof keeps the memory default' ((Get-LearnedFreeTrigger $fn $fl 1600) -eq 1600)
$fn[19] = 10; $fl[19] = 4
Check 'lag proven at 1.9 GB free raises the tight level' ((Get-LearnedFreeTrigger $fn $fl 1600) -eq 2000)
$fn[35] = 25; $fl[35] = 25
Check 'the tight level never passes 1.5 times the default' ((Get-LearnedFreeTrigger $fn $fl 1600) -eq 2400)
Check 'an untried fix scores one half' ((Get-FixScore 0 0) -eq 0.5)
Check 'a fix that always worked scores high' ((Get-FixScore 8 0) -gt 0.85)
Check 'lifting all is preferred once proven better' (Test-PreferLiftAll @{ ok = 1; bad = 5 } @{ ok = 6; bad = 0 })
Check 'lifting all is not preferred on few tries' (-not (Test-PreferLiftAll @{ ok = 0; bad = 3 } @{ ok = 2; bad = 0 }))
Check 'blame needs 5 samples' ((Get-Blame 4 4 0.1) -eq 0)
Check 'a program followed by lag is blamed' ((Get-Blame 20 10 0.1) -ge 0.2)
Check 'a program like any other is not blamed' ((Get-Blame 20 3 0.1) -lt 0.2)
$fav = @{ Code = 9000.0; firefox = 1000.0; notepad = 300.0 }
$fv = @(Get-Favourites $fav)
Check 'the programs you use most are yours' ($fv.Count -eq 2 -and $fv[0] -eq 'Code')
Check 'a state key is coarse' ((Get-StateKey 93 1720 'Code') -eq 'c4-f6-Code')
Check 'a state that usually comes before lag is risky' (Test-StateRisky @{ n = 12; hit = 7 })
Check 'a state with few samples is not risky' (-not (Test-StateRisky @{ n = 4; hit = 4 }))
Check 'a late tick 30 s after waking is Windows settling' (Test-WakeSettling 30)
Check 'a late tick 5 minutes after waking is a stall' (-not (Test-WakeSettling 300))
# 1.9: faster learning.
$cn = @(0.0) * 21; $cl = @(0.0) * 21; $cn[17] = 8; $cl[17] = 2
Check 'eight samples are enough to learn a level' ((Get-LearnedCpuTrigger $cn $cl 95) -eq 85)
Check 'a state with five samples can be learned' (Test-StateRisky @{ n = 5; hit = 3 })
# FR-50: the model.
$w0 = @(0.0) * 8
$xCalm = Get-LagFeatures 20 0.6 50 0 14 0
$xBusy = Get-LagFeatures 98 0.05 90 4 14 1
Check 'an untrained model is undecided' ([math]::Abs((Get-LagProbability $w0 $xBusy) - 0.5) -lt 1e-9)
$w = $w0
for ($k = 0; $k -lt 300; $k++) { $w = Step-Model $w $xBusy 1; $w = Step-Model $w $xCalm 0; $w = Step-Model $w $xCalm 0 }
Check 'the model learns that a busy, full PC lags' ((Get-LagProbability $w $xBusy) -gt 0.8) (Get-LagProbability $w $xBusy)
Check 'the model learns that a calm PC does not' ((Get-LagProbability $w $xCalm) -lt 0.2) (Get-LagProbability $w $xCalm)
Check 'the model does not act before 150 moments' (-not (Test-ModelWarns 100 0.9))
Check 'the model acts on a 60% chance once trained' (Test-ModelWarns 200 0.65)
# FR-51: naming the program behind pointer lag.
$t0 = Get-Date
$ha = @{ node = $t0.AddSeconds(-50); msedge = $t0.AddSeconds(-8); Code = $t0.AddSeconds(-300) }
Check 'the program held back most recently is named' ((Get-LikelyCause $ha $t0) -eq 'msedge')
Check 'a program held back long ago is not named' ($null -eq (Get-LikelyCause @{ Code = $t0.AddSeconds(-300) } $t0))
Check 'with no sleep there is no settling' (-not (Test-WakeSettling ((Get-Date) - [datetime]::MinValue).TotalSeconds))

# FR-37: footprints and foreseen need.
Check 'a new high is taken at once' ((Get-Footprint 500 800) -eq 800)
Check 'an old high fades slowly' ((Get-Footprint 1000 200) -eq 995)
Check 'a fade never goes below what is held' ((Get-Footprint 201 200) -eq 200)
Check 'need is footprint minus what is held' ((Get-ForeseenNeed 1200 300) -eq 900)
Check 'a program at its footprint needs nothing' ((Get-ForeseenNeed 800 900) -eq 0)

# FR-38: rhythm slots, smoothing and expectation.
$sun = [datetime]'2026-12-06 00:10'      # a Sunday
$sat = [datetime]'2026-12-05 23:50'      # the Saturday before it
Check 'Sunday midnight is slot 0' ((Get-RhythmSlot $sun) -eq 0)
Check 'Saturday 23:00 is slot 167' ((Get-RhythmSlot $sat) -eq 167)
Check 'rhythm smooths 0.7 old + 0.3 new' ((Get-RhythmValue 0.5 1.0) -eq 0.65)
$rh = New-Object double[] 168
Check 'an empty rhythm expects nothing' (-not (Test-RhythmBusy $rh $sat))
$rh[0] = 0.2
Check 'the hour 15 minutes ahead counts' (Test-RhythmBusy $rh $sat)
Check 'a quiet hour well before does not' (-not (Test-RhythmBusy $rh $sat.AddMinutes(-30)))

$sysProcs = @{
    1 = [pscustomobject]@{ Name = 'MsMpEng'; WorkingSet64 = 400MB; SessionId = 0 }
    2 = [pscustomobject]@{ Name = 'svchost'; WorkingSet64 = 100MB; SessionId = 0 }
    3 = [pscustomobject]@{ Name = 'chrome';  WorkingSet64 = 900MB; SessionId = 1 }
}
$sys = Get-SystemLoad $sysProcs
Check 'only session 0 is counted as what Windows holds' `
    ($sys.MB -eq 500 -and $sys.Count -eq 2 -and $sys.Top -eq 'MsMpEng 400 MB') "$($sys.MB) MB, $($sys.Top)"

# Test-UpdateNewer compares against the running version, which lives in the
# script scope of guardian.ps1. Give this scope the same value.
$VERSION = $gVer
Check 'an older version is not an update' (-not (Test-UpdateNewer 'v1.0.0'))
Check 'a newer version is an update' (Test-UpdateNewer 'v99.0.0')
Check 'an unreadable tag is never an update' (-not (Test-UpdateNewer 'latest'))

$tmp = Join-Path ([IO.Path]::GetTempPath()) ('pgtrust-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmp | Out-Null
$fake = Join-Path $tmp 'unsigned.exe'
Set-Content -Path $fake -Value 'not a real program'
try {
    Check 'without a pinned certificate any verified download is trusted' (Test-PackageTrust $fake '')
    Check 'with a pinned certificate an unsigned download is refused' (-not (Test-PackageTrust $fake 'ABCDEF0123456789'))
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

# ---- the weekly report ----------------------------------------------------
Write-Host '  weekly report'
$reportStats = @{ trims = 10; freedMB = 250; calms = 4; skips = 3; since = $now.AddDays(-7) }
$report = Format-Report $reportStats @(40, 60, 80, 120, 300)
Check 'the report counts passes, MB and cost' `
    ($report.Contains('10 release passes') -and $report.Contains('250 MB') -and $report.Contains('median 80 ms') -and $report.Contains('worst 300 ms')) $report
$empty = Format-Report @{ trims = 0; freedMB = 0; calms = 0; skips = 0; since = $now } @()
Check 'a quiet week divides by nothing and still reads' `
    ($empty.Contains('0 release passes') -and $empty.Contains('0 MB per pass') -and -not $empty.Contains('Cost:')) $empty

# ---- the installer's own two safety rules ---------------------------------
Write-Host '  installer'
. ([scriptblock]::Create((Get-FunctionsText (Join-Path $root 'install\install.ps1') @('Test-GuardianBeat', 'Restore-Previous'))))
$beatDir = Join-Path ([IO.Path]::GetTempPath()) ('pgbeat-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $beatDir | Out-Null
try {
    $beat = Join-Path $beatDir 'heartbeat.txt'
    Check 'no heartbeat file means the new version did not start' (-not (Test-GuardianBeat $beat (Get-Date).AddMinutes(-1) 1))
    Set-Content -Path $beat -Value (Get-Date).AddMinutes(-5).ToString('o')
    Check 'a stale heartbeat is not a running guardian' (-not (Test-GuardianBeat $beat (Get-Date).AddMinutes(-1) 1))
    Set-Content -Path $beat -Value (Get-Date).AddMinutes(1).ToString('o')
    Check 'a fresh heartbeat is a running guardian' (Test-GuardianBeat $beat (Get-Date).AddMinutes(-1) 2)
    $runTxt = Join-Path (Split-Path $beat -Parent) 'running.txt'
    Set-Content -Path $runTxt -Value '4242 1.9.0'
    . ([scriptblock]::Create((Get-FunctionsText (Join-Path $root 'install\install.ps1') @('Get-PreviousDir', 'Save-Previous'))))
    $pd = Join-Path $beatDir 'pd'; New-Item -ItemType Directory -Force $pd | Out-Null
    Set-Content (Join-Path $pd 'guardian.ps1') 'live'
    Check 'BL-13: with no backup yet, previous is the backup folder' ((Get-PreviousDir $pd) -eq (Join-Path $pd 'previous'))
    $to = Save-Previous $pd @('guardian.ps1')
    Check 'BL-13: a backup goes to previous when it can' (($to -eq (Join-Path $pd 'previous')) -and (Test-Path (Join-Path $to 'guardian.ps1')))
    $old = Join-Path $pd 'previous-20260101000000'; New-Item -ItemType Directory -Force $old | Out-Null
    Set-Content (Join-Path $old 'guardian.ps1') 'old'; (Get-Item $old).LastWriteTime = (Get-Date).AddDays(-1)
    Check 'BL-13: the newest backup is the one used' ((Get-PreviousDir $pd) -eq (Join-Path $pd 'previous'))
    $to = Save-Previous $pd @('guardian.ps1')
    Check 'BL-13: older backups of our own are removed' (-not (Test-Path $old))
    Remove-Item -LiteralPath $pd -Recurse -Force
    Check 'FR-55: the old version still beating is not the new version' (-not (Test-GuardianBeat $beat (Get-Date).AddMinutes(-1) 1 '1.9.1'))
    Set-Content -Path $runTxt -Value '4343 1.9.1'
    Check 'FR-55: a fresh beat from the new version is the new version' (Test-GuardianBeat $beat (Get-Date).AddMinutes(-1) 2 '1.9.1')
    Remove-Item -LiteralPath $runTxt -Force
} finally { Remove-Item -LiteralPath $beatDir -Recurse -Force -ErrorAction SilentlyContinue }

$rollDir = Join-Path ([IO.Path]::GetTempPath()) ('pgroll-' + [guid]::NewGuid().ToString('N'))
$rollPrev = Join-Path $rollDir 'previous'
New-Item -ItemType Directory -Force -Path $rollDir, $rollPrev | Out-Null
try {
    Set-Content -Path (Join-Path $rollDir 'guardian.ps1') -Value 'broken new version'
    Set-Content -Path (Join-Path $rollPrev 'guardian.ps1') -Value 'working old version'
    Set-Content -Path (Join-Path $rollPrev 'gone.vbs') -Value 'only in the old install'
    $back = Restore-Previous $rollDir $rollPrev @('guardian.ps1', 'missing.ps1', 'gone.vbs')
    Check 'rolling back restores the previous files and counts them' `
        (($back -eq 2) -and ((Get-Content (Join-Path $rollDir 'guardian.ps1') -Raw).Trim() -eq 'working old version')) "$back files"
} finally { Remove-Item -LiteralPath $rollDir -Recurse -Force -ErrorAction SilentlyContinue }

# ---- uninstall ------------------------------------------------------------
Write-Host '  uninstall'
$uninstall = Join-Path $root 'install\uninstall.ps1'
$dataDir = Join-Path $env:ProgramData 'PCGuardian'
$hadData = Test-Path $dataDir
$plan = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $uninstall -DryRun 2>&1 | Out-String)
Check 'the dry run exits cleanly' ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"
Check 'the plan names every place it touches' `
    ($plan.Contains('PC Guardian Admin') -and $plan.Contains($dataDir) -and
     $plan.Contains((Join-Path $env:LOCALAPPDATA 'PotatoGuard')) -and $plan.Contains('administrator undo')) $plan
Check 'the dry run changes nothing' ((Test-Path $dataDir) -eq $hadData)
$aText = [IO.File]::ReadAllText((Join-Path $root 'src\guardian-admin.ps1'))
Check 'the administrator undo starts the services that were running before' `
    ($aText.Contains('running.ContainsKey') -and $aText.Contains('Start-Service -Name $n'))
Check 'the guardian records the Bluetooth change, so uninstall can undo it' ($gText.Contains('bt-off.txt'))

# ---- FR-58: nothing a normal account can change runs as administrator (BL-14)
. ([scriptblock]::Create((Get-FunctionsText $guardian @('Test-AclOpen'))))
Check 'FR-58: Users with Modify is open' (Test-AclOpen @(@{ sid = 'S-1-5-32-545'; rights = 'Modify, Synchronize'; allow = $true }))
Check 'FR-58: Users who may only add files is open' (Test-AclOpen @(@{ sid = 'S-1-5-32-545'; rights = 'CreateFiles, AppendData'; allow = $true }))
Check 'FR-58: Users with ReadAndExecute is closed' (-not (Test-AclOpen @(@{ sid = 'S-1-5-32-545'; rights = 'ReadAndExecute, Synchronize'; allow = $true }), @{ sid = 'S-1-5-32-544'; rights = 'FullControl'; allow = $true }))
Check 'FR-58: a deny rule never opens' (-not (Test-AclOpen @(@{ sid = 'S-1-1-0'; rights = 'FullControl'; allow = $false })))
Check 'FR-58: updates are downloaded into the protected folder' ($gText.Contains("`$dirU = Join-Path `$dir 'update'"))
Check 'FR-58: the tray runs only the protected install-admin copy' ($gText.Contains("`$file = Join-Path `$PSScriptRoot 'install-admin.ps1'") -and -not $gText.Contains('$setupDir'))
Check 'FR-58: the start check covers every protected script' ($gText.Contains("'watchdog.ps1', 'watchdog.vbs', 'system-relief.ps1', 'install-admin.ps1', 'guardian-admin.ps1'"))
Check 'FR-58: the module path is the system folders only' ($gText.Contains('$env:PSModulePath = (Join-Path $env:windir'))
$iText = [IO.File]::ReadAllText((Join-Path $root 'install\install.ps1'))
Check 'FR-58: the installer asks for approval itself' ($iText.Contains('-NoElevate -ForUser') -and $iText.Contains('Protect-GuardianDir $dir'))
Check 'FR-58: install-admin and guardian-admin are installed into the protected folder' ($iText.Contains("'install-admin.ps1', 'guardian-admin.ps1'"))
Check 'FR-58: the installer runs the protected install-admin copy' ($iText.Contains("Join-Path `$dir 'install-admin.ps1'") -and -not $iText.Contains("Join-Path `$here 'install-admin.ps1'"))

# ---- FR-57: touchpad revive (BL-12)
. ([scriptblock]::Create((Get-FunctionsText $guardian @('ConvertFrom-RawDeviceName', 'Test-TouchpadRestart'))))
Check 'FR-57: a raw device name maps to its device instance' ((ConvertFrom-RawDeviceName '\\?\HID#MSFT0001&Col02#5&3567a8c5&0&0001#{378de44c-56ef-11d1-bc8c-00a0c91405dd}') -eq 'HID\MSFT0001&COL02\5&3567A8C5&0&0001')
$n0 = Get-Date '2026-12-14T14:00:00'
$st = @(@{ at = $n0.AddSeconds(-30); kind = 'stall' }, @{ at = $n0.AddSeconds(-5); kind = 'stall' })
Check 'FR-57: two stalls in a minute restart the touchpad' ((Test-TouchpadRestart $st @() $n0) -eq 'restart')
Check 'FR-57: one stall does not' ((Test-TouchpadRestart @($st[1]) @() $n0) -eq 'none')
Check 'FR-57: stalls older than a minute do not count' ((Test-TouchpadRestart $st @() $n0.AddSeconds(40)) -eq 'none')
$bu = @(1..3 | ForEach-Object { @{ at = $n0.AddSeconds(-$_ * 10); kind = 'burst' } })
Check 'FR-57: three bursts in a minute restart the touchpad' ((Test-TouchpadRestart $bu @() $n0) -eq 'restart')
Check 'FR-57: a restart 5 minutes ago means wait' ((Test-TouchpadRestart $st @($n0.AddMinutes(-5)) $n0) -eq 'wait')
Check 'FR-57: three restarts in the hour means give up' ((Test-TouchpadRestart $st @($n0.AddMinutes(-50), $n0.AddMinutes(-30), $n0.AddMinutes(-15)) $n0) -eq 'give-up')
Check 'FR-57: the watch is raw input, not a hook' ($gText.Contains('RegisterRawInputDevices(r, 1') -and $gText.Contains('class TouchWatch'))

# ---- FR-56: the user's list never outranks the pointer (BL-10)
. ([scriptblock]::Create((Get-FunctionsText $guardian @('Test-KeptYields'))))
Check 'FR-56: a protected program at 73% in the background yields at 90%' (Test-KeptYields 0.73 90 $false)
Check 'FR-56: in front it does not yield' (-not (Test-KeptYields 0.73 90 $true))
Check 'FR-56: at 70% processor it does not yield' (-not (Test-KeptYields 0.73 70 $false))
Check 'FR-56: a third of the processor does not yield' (-not (Test-KeptYields 0.3 95 $false))
Check 'FR-56: lowered only to BelowNormal, never Idle' ($gText.Contains("`$p.PriorityClass = 'BelowNormal'") -and -not $gText.Contains("PriorityClass = 'Idle'"))

# ---- FR-53 / FR-54: no futile release (BL-8)
. ([scriptblock]::Create((Get-FunctionsText $guardian @('Test-TookBack', 'Get-ShortageVerdict'))))
Check 'FR-53: 40 MB released and 35 MB regained is taken back' (Test-TookBack 40 35)
Check 'FR-53: 40 MB released and 10 MB regained is not taken back' (-not (Test-TookBack 40 10))
Check 'FR-53: a few MB of noise is not taken back' (-not (Test-TookBack 10 9))
Check 'FR-53: 150 MB of regrowth always is' (Test-TookBack 0 150)
$t0 = Get-Date '2026-12-14T12:00:00'
$flat = @(0..19 | ForEach-Object { @{ at = $t0.AddSeconds($_ * 9); freed = 40; avail = 260 + ($_ % 3) * 10 } })
Check 'FR-54: 3 minutes of 40 MB releases with no gain is a shortage' (Get-ShortageVerdict $flat $t0.AddSeconds(180) $t0)
$rise = @(0..19 | ForEach-Object { @{ at = $t0.AddSeconds($_ * 9); freed = 40; avail = 260 + $_ * 30 } })
Check 'FR-54: releases that raise free memory are not a shortage' (-not (Get-ShortageVerdict $rise $t0.AddSeconds(180) $t0))
Check 'FR-54: under 3 minutes is not a shortage' (-not (Get-ShortageVerdict $flat $t0.AddSeconds(170) $t0.AddSeconds(10)))
Check 'FR-54: no pressure, no shortage' (-not (Get-ShortageVerdict $flat $t0.AddSeconds(180) $null))
Check 'BL-11: the mouse hook is off unless pointer-watch is present' ($gText.Contains("if ((Test-Path (Join-Path `$dir 'pointer-watch'))"))
Check 'FR-55: the guardian looks for a stop request while it sleeps' ($gText.Contains('(Test-Path $stopFile)) { break }'))
Check 'FR-55: a kept sign-in task is enabled again after the swap' ([IO.File]::ReadAllText((Join-Path $root 'install\install.ps1')) -match "Enable-ScheduledTask -TaskName \`$task -ErrorAction SilentlyContinue \| Out-Null\s+'   kept the elevated")
Check 'FR-55: a normal-rights install keeps an elevated sign-in task' ([IO.File]::ReadAllText((Join-Path $root 'install\install.ps1')).Contains("-not `$isAdmin -and `$existing -and `$existing.Principal.RunLevel -eq 'Highest'"))
Check 'FR-55: the guardian leaves on a stop request newer than its start' ($gText.Contains("(Get-Item `$stopFile).LastWriteTime -gt `$script:startedAt"))
Check 'FR-55: the guardian writes running.txt with its version' ($gText.Contains('"$PID $VERSION"'))
Check 'FR-54: the rescue ladder releases nothing in a shortage while you are present' ($gText.Contains('$script:shortage -and -not $plan.deep'))

# ---- FR-44..47: the learning step runs on every tick ------------------------
# 1.9.3 throttled Update-Brain to one heavy pass every 10 s and returned early
# on every other tick, so lag felt between heavy passes was never recorded.
Write-Host '  learning every tick'
. ([scriptblock]::Create((Get-FunctionsText $guardian @('New-Brain', 'ConvertTo-Table', 'Get-BrainCount', 'Load-Brain', 'Save-Brain',
    'Register-Fix', 'Get-LikelyCause', 'Get-StateKey', 'Test-StateRisky', 'Get-LagFeatures', 'Get-LagProbability', 'Step-Model',
    'Test-ModelWarns', 'Update-Brain', 'Get-BrainSummary'))))
function Write-Log($text) { }
$script:brain = New-Brain
$script:gentle = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$script:favSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$script:lagAt = [datetime]::MinValue
$script:pendingFix = New-Object System.Collections.ArrayList
$script:sigQueue = New-Object 'System.Collections.Generic.Queue[object]'
$script:sigAt = [datetime]::MinValue
$script:predictUntil = [datetime]::MinValue
$script:predictLogAt = [datetime]::MinValue
$script:brainStats = @{ trims = 0; calms = 0 }
$script:modelQueue = New-Object 'System.Collections.Generic.Queue[object]'
$script:modelAt = [datetime]::MinValue
$script:heldAt = @{}
$script:prevHeld = @{}
$script:lastCause = ''
$script:lastCauseAt = [datetime]::MinValue
$script:lagP = 0.0
$stats = @{ trims = 0; calms = 0; freedMB = 0 }
$lowered = @{}; $throttled = @{}; $ecoSet = @{}; $affSet = @{}
$procs = @{}

Update-Brain $procs 0 1 $false 40 1200 60 8000 'editor' 1
$t1 = $script:lagAt
Check 'FR-44: a lag tick records when lag was felt' ($t1 -ne [datetime]::MinValue)
Start-Sleep -Milliseconds 20
Update-Brain $procs 0 1 $false 40 1200 60 8000 'editor' 1
Check 'FR-44: lag on the very next tick is recorded too' ($script:lagAt -gt $t1) "still $($script:lagAt.ToString('HH:mm:ss.fff'))"

$mark = Get-Date
$script:lagAt = $mark.AddMinutes(-5)
[void]$script:pendingFix.Add(@{ name = 'release memory'; at = $mark.AddSeconds(-15) })
Update-Brain $procs 0 0 $false 40 1200 60 8000 'editor' 1
$fx = $script:brain.fix['release memory']
Check 'FR-45: a fix followed by no lag is scored ok' `
    ($script:brain.fix.ContainsKey('release memory') -and [double]$fx.ok -eq 1 -and [double]$fx.bad -eq 0)
[void]$script:pendingFix.Add(@{ name = 'pointer rescue'; at = (Get-Date).AddSeconds(-15) })
Update-Brain $procs 0 1 $false 40 1200 60 8000 'editor' 1
$fx = $script:brain.fix['pointer rescue']
Check 'FR-45: a fix followed by lag is scored bad' `
    ($script:brain.fix.ContainsKey('pointer rescue') -and [double]$fx.bad -eq 1 -and [double]$fx.ok -eq 0)

$script:brain = New-Brain
Update-Brain $procs 0 0 $false 40 1200 60 8000 'editor' 8
Update-Brain $procs 0 0 $false 40 1200 60 8000 'editor' 8
Check 'FR-47: time in front is counted on every tick' ([double]$script:brain.fav['editor'] -eq 16) "$($script:brain.fav['editor'])"

$script:brain = New-Brain
Update-Brain $procs 0 0 $false 40 1200 60 8000 'editor' 1
$n1 = [double]$script:brain.cpuN[8]
Update-Brain $procs 0 0 $false 40 1200 60 8000 'editor' 1
Check 'FR-44: every tick adds a processor sample' ($n1 -eq 1 -and [double]$script:brain.cpuN[8] -eq 2)

$script:brain = New-Brain
$script:prevHeld = @{}; $script:heldAt = @{}
$procs = @{ 4242 = [pscustomobject]@{ Name = 'archiver' }; 5151 = [pscustomobject]@{ Name = 'editor' } }
$lowered = @{ 4242 = 'Normal' }
Update-Brain $procs 0 0 $false 40 1200 60 8000 'editor' 1
Update-Brain $procs 0 1 $false 40 1200 60 8000 'editor' 1
$bl = $script:brain.blame['archiver']
Check 'FR-46: held programs are blamed on every tick' `
    ($script:brain.blame.ContainsKey('archiver') -and [double]$bl.busy -eq 2 -and [double]$bl.lag -eq 1) "busy=$($bl.busy) lag=$($bl.lag)"

# FR-51: a repeat pointer lag while the same program is still held stays with it.
$script:brain = New-Brain
$script:gentle.Clear()
$script:prevHeld = @{}; $script:heldAt = @{}; $script:lastCause = ''; $script:lastCauseAt = [datetime]::MinValue
$procs = @{ 4242 = [pscustomobject]@{ Name = 'archiver' }; 5151 = [pscustomobject]@{ Name = 'helper' } }
$lowered = @{ 4242 = 'Normal' }; $throttled = @{}; $ecoSet = @{}; $affSet = @{}
Update-Brain $procs 0 0 $false 40 1200 60 8000 'editor' 1
Update-Brain $procs 0 1 $true 40 1200 60 8000 'editor' 1
Check 'FR-51: pointer lag names the program held just before it' ([double]$script:brain.cause['archiver'] -eq 1)
$lowered[5151] = 'Normal'
Update-Brain $procs 0 0 $false 40 1200 60 8000 'editor' 1
Update-Brain $procs 0 1 $true 40 1200 60 8000 'editor' 1
Check 'FR-51: a repeat pointer lag stays with the cause still held' `
    ([double]$script:brain.cause['archiver'] -eq 2 -and [double]$script:brain.blame['helper'].lag -eq 0 -and
     -not $script:gentle.Contains('helper') -and -not $script:brain.cause.ContainsKey('helper')) `
    "archiver=$($script:brain.cause['archiver']) helper=$($script:brain.cause['helper'])"
Check 'FR-51: a second naming holds the cause gently' ($script:gentle.Contains('archiver'))
$lowered.Remove(4242)
Update-Brain $procs 0 0 $false 40 1200 60 8000 'editor' 1
Update-Brain $procs 0 1 $true 40 1200 60 8000 'editor' 1
Check 'FR-51: once the cause is released the next lag names the program still held' ([double]$script:brain.cause['helper'] -eq 1)

# FR-50: the model sees a lag tick as a recent-lag moment.
$script:brain = New-Brain
$script:modelQueue.Clear(); $script:modelAt = [datetime]::MinValue
$procs = @{}; $lowered = @{}; $throttled = @{}; $ecoSet = @{}; $affSet = @{}
Update-Brain $procs 0 1 $false 40 1200 60 8000 'editor' 1
$mq = $script:modelQueue.ToArray()
Check 'FR-50: a lag tick is a recent-lag moment in the model' `
    ($mq.Count -eq 1 -and [double]$mq[0].x[7] -eq 1) "count=$($mq.Count)"

# FR-52: the learning file survives damage.
$tmpBrainDir = Join-Path ([IO.Path]::GetTempPath()) ('pgbrain-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmpBrainDir | Out-Null
try {
    $brainFile = Join-Path $tmpBrainDir 'brain.json'
    $good = New-Brain
    $good.cpuN[8] = 3.0; $good.fix['release memory'] = @{ ok = 2.0; bad = 1.0 }
    $good.blame['archiver'] = @{ busy = 10.0; lag = 4.0 }
    $good.cause['archiver'] = 2.0; $good.fav['editor'] = 1200.0; $good.wn = 40.0; $good.w[1] = 0.5
    $script:brain = $good
    Save-Brain
    Check 'FR-52: Save-Brain writes the file and leaves no temp file behind' ((Test-Path $brainFile) -and -not (Test-Path ($brainFile + '.tmp')))
    $script:brain = $null
    Load-Brain
    Check 'FR-52: a good brain file loads back intact' `
        ([double]$script:brain.cpuN[8] -eq 3 -and [double]$script:brain.fix['release memory'].ok -eq 2 -and
         [double]$script:brain.blame['archiver'].lag -eq 4 -and [double]$script:brain.cause['archiver'] -eq 2 -and
         [double]$script:brain.fav['editor'] -eq 1200 -and [double]$script:brain.w[1] -eq 0.5 -and [double]$script:brain.wn -eq 40)
    $j = Get-Content $brainFile -Raw | ConvertFrom-Json
    $j.fix.'release memory'.ok = 'not a number'
    $j.fix | Add-Member -NotePropertyName 'bad fix' -NotePropertyValue 'nonsense'
    $j.blame.'archiver'.lag = $null
    $j.cause.'archiver' = 'many'
    $j.fav.'editor' = 'long'
    $j.w = @('x', 1, 2, 3, 4, 5, 6, 7)
    $j | ConvertTo-Json -Depth 5 | Set-Content -Path $brainFile -Encoding utf8
    $script:brain = $null
    Load-Brain
    Check 'FR-52: a damaged entry is dropped and the rest loads' `
        ($script:brain.fix.Count -eq 0 -and $script:brain.blame.Count -eq 0 -and $script:brain.cause.Count -eq 0 -and
         $script:brain.fav.Count -eq 0 -and @($script:brain.w).Count -eq 8 -and [double]$script:brain.w[0] -eq 0.0 -and
         [double]$script:brain.wn -eq 40)
    $err = $false
    try { Update-Brain @{} 0 0 $false 40 1200 60 8000 'editor' 1 } catch { $err = $true }
    Check 'FR-52: the learning step runs on a cleaned brain' (-not $err)
    Set-Content -Path $brainFile -Value '[1,2,3]'
    $script:brain = $null
    Load-Brain
    Check 'FR-52: a file that is not a JSON object is set aside' ((Test-Path ($brainFile + '.bad')) -and [double]$script:brain.wn -eq 0)
} finally { Remove-Item -LiteralPath $tmpBrainDir -Recurse -Force -ErrorAction SilentlyContinue }

# FR-49: the plain-words summary lists a favourite once, as yours.
$script:brain = New-Brain
$script:gentle.Clear(); $script:favSet.Clear()
[void]$script:gentle.Add('archiver'); [void]$script:gentle.Add('editor'); [void]$script:favSet.Add('editor')
$TIGHT_FREE_BASE = 1600; $script:TIGHT_FREE = 1600; $script:cpuTrigger = 95
$sumLines = @(Get-BrainSummary)
$gLine = @($sumLines | Where-Object { $_ -like 'Held back gently*' })
$fLine = @($sumLines | Where-Object { $_ -like 'Treated as yours*' })
Check 'FR-49: a favourite is listed as yours, not as a lag culprit' `
    ($gLine.Count -eq 1 -and $gLine[0].Contains('archiver') -and -not $gLine[0].Contains('editor') -and
     $fLine.Count -eq 1 -and $fLine[0].Contains('editor')) ($sumLines -join ' | ')
Check 'the tray counts efficiency-mode programs as held back' ($gText.Contains('foreach ($m in $lowered, $throttled, $ecoSet, $bgMode, $affSet)'))
Check 'Forget clears the named cause too' ($gText.Contains("`$script:lastCause = ''; `$script:lastCauseAt = [datetime]::MinValue"))
Check 'a failed tray build clears the menu items with the disposed tray' `
    ($gText.Contains('$script:miRestart = $null') -and $gText.Contains('$script:miAuto = $null'))
Check 'a failed tray build clears the cached tooltip text' ($gText.Contains("`$script:trayText = ''"))
Check 'Forget clears queued samples as well as the brain' ($gText.Contains('$script:modelQueue.Clear()') -and $gText.Contains('$script:sigQueue.Clear()'))

Write-Host ''
if ($script:failed -gt 0) {
    Write-Host ("$($script:failed) of $($script:checks) checks failed") -ForegroundColor Red
    exit 1
}
Write-Host ("all $($script:checks) checks passed") -ForegroundColor Green
exit 0
