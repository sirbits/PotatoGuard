<#
  selftest.ps1 - on-demand self-test of the tray "Restart (not responding)" path.

  Two cases, both driven through the real guardian code and the real menu item:

    1. Forced   A window whose UI thread blocks for good. The click must close it
                and start a fresh copy, and both the log and the recovery journal
                must record it.
    2. Polite   A window that reports as not responding (it stalls the message
                Windows uses to ask "are you alive?") but answers the close
                request normally. The click must let it close on its own terms,
                record that, and NOT start a second copy.

  It runs in a SEPARATE powershell process and only ever touches processes called
  "pgselftestprobe" and "pgselftestpolite" - the running guardian is never
  signalled.

  This file is deliberately NOT in the installer payload and NOT part of the
  guardian loop (install.ps1 and make-installer.ps1 both list their files one by
  one). It is a development tool: run it from the repository.

    powershell -NoProfile -ExecutionPolicy Bypass -File selftest.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File selftest.ps1 -KeepTemp

  Exit code 0 means every check passed, 1 means something failed (and the failing
  check is printed), 2 means the test could not be run at all.
#>
[CmdletBinding()]
param(
    [switch]$KeepTemp
)

$ErrorActionPreference = 'Stop'

$script:failures = 0
$script:checks = 0

function Check($name, $ok, $detail) {
    $script:checks++
    if ($ok) {
        Write-Host ("  PASS  " + $name)
    } else {
        $script:failures++
        Write-Host ("  FAIL  " + $name + $(if ($detail) { "  -> $detail" } else { '' })) -ForegroundColor Red
    }
}

function Compile-Probe($csc, $name, $source) {
    $cs = Join-Path $temp ($name + '.cs')
    $exe = Join-Path $temp ($name + '.exe')
    Set-Content -Path $cs -Value $source -Encoding ASCII
    $out = & $csc /nologo /target:winexe "/out:$exe" /r:System.Windows.Forms.dll /r:System.Drawing.dll $cs 2>&1
    if (-not (Test-Path $exe)) { throw ("probe " + $name + " did not compile: " + (($out | Select-Object -First 3) -join ' ')) }
    return $exe
}

function Wait-Hung($processId) {
    # Process.Responding is what the guardian itself reads, so it is the right
    # oracle here. On the polite probe the check itself stalls for the timeout.
    for ($i = 0; $i -lt 8; $i++) {
        $p = Get-Process -Id $processId -ErrorAction SilentlyContinue
        if (-not $p) { return $false }
        if (-not $p.Responding) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return $false
}

function Wait-Gone($processId, $seconds) {
    for ($i = 0; $i -lt ($seconds * 2); $i++) {
        if (-not (Get-Process -Id $processId -ErrorAction SilentlyContinue)) { return $true }
        Start-Sleep -Milliseconds 500
    }
    return (-not (Get-Process -Id $processId -ErrorAction SilentlyContinue))
}

function Stop-Probes {
    foreach ($p in @(Get-Process -Name $probeForced, $probePolite -ErrorAction SilentlyContinue)) {
        if ($p.Path -eq $exeForced -or $p.Path -eq $exePolite) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch {}
        }
    }
}

function Clear-Records {
    Remove-Item $log, $journal -ErrorAction SilentlyContinue
}

function Read-Records($path) {
    if (Test-Path $path) { return (Get-Content $path -Raw) } else { return '' }
}

$root = Split-Path $PSScriptRoot -Parent
$guardian = Join-Path $root 'src\guardian.ps1'
$temp = [System.IO.Path]::GetTempPath().TrimEnd('\')
$probeForced = 'pgselftestprobe'
$probePolite = 'pgselftestpolite'
$exeForced = Join-Path $temp ($probeForced + '.exe')
$exePolite = Join-Path $temp ($probePolite + '.exe')
$log = Join-Path $temp 'pg-selftest-guardian.log'
$journal = Join-Path $temp 'pg-selftest-journal.log'
# The guardian's other data files live beside its log: point them at the temp
# folder too, so the self-test never reads or writes ProgramData. Initialize-Tray
# and Write-Journal read these by name, so they must be set before it runs.
$selftestData = Join-Path $temp 'pg-selftest-data'
$dir = $selftestData
$manualFile = Join-Path $selftestData 'manual-updates'
$reportFile = Join-Path $selftestData 'report.txt'
$learnedFile = Join-Path $selftestData 'learned.txt'
$adminPending = Join-Path $selftestData 'admin-pending.txt'
$brainFile = Join-Path $selftestData 'brain.json'

if (-not (Test-Path $guardian)) { Write-Host "guardian.ps1 not found next to selftest.ps1"; exit 2 }
$vLine = (Select-String -Path $guardian -Pattern '^\$VERSION\s*=' | Select-Object -First 1).Line
$VERSION = if ($vLine) { [regex]::Match($vLine, "'([^']+)'").Groups[1].Value } else { '' }
if (-not $VERSION) { Write-Host "could not read `$VERSION from guardian.ps1"; exit 2 }

Write-Host "PotatoGuard $VERSION - tray restart self-test"
Write-Host ""

try {
    # ---- stage the probes ------------------------------------------------
    $csc = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $csc) { Write-Host "no C# compiler found (needed only by this test)"; exit 2 }

    $forcedSrc = @'
using System;
using System.Threading;
using System.Windows.Forms;

static class Prog
{
    [STAThread]
    static void Main()
    {
        Application.EnableVisualStyles();
        Form f = new Form();
        f.Text = "PGSelfTestProbe";
        f.Width = 320;
        f.Height = 120;
        System.Windows.Forms.Timer t = new System.Windows.Forms.Timer();
        t.Interval = 1500;
        t.Tick += delegate { t.Stop(); Thread.Sleep(240000); };   // UI thread stops pumping
        t.Start();
        Application.Run(f);
    }
}
'@
    # Windows asks "are you alive?" with WM_NULL. Stall that for longer than the
    # probe timeout, so every check calls this window not responding, but handle
    # WM_CLOSE normally so an ordinary close request still works.
    $politeSrc = @'
using System;
using System.Threading;
using System.Windows.Forms;

class PoliteForm : Form
{
    protected override void WndProc(ref Message m)
    {
        if (m.Msg == 0x0000) Thread.Sleep(6000);   // WM_NULL: look hung
        base.WndProc(ref m);                       // WM_CLOSE closes normally
    }
}

static class Prog
{
    [STAThread]
    static void Main()
    {
        Application.EnableVisualStyles();
        PoliteForm f = new PoliteForm();
        f.Text = "PGSelfTestPolite";
        f.Width = 320;
        f.Height = 120;
        Application.Run(f);
    }
}
'@
    [void](Compile-Probe $csc $probeForced $forcedSrc)
    [void](Compile-Probe $csc $probePolite $politeSrc)
    Check "both probes compile" ((Test-Path $exeForced) -and (Test-Path $exePolite))

    # ---- load the shipped guardian code, without its main loop -----------
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($guardian, [ref]$null, [ref]$parseErrors)
    if ($parseErrors -and $parseErrors.Count) { Write-Host "guardian.ps1 has parse errors"; exit 2 }
    $fns = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
    foreach ($f in $fns) { . ([scriptblock]::Create($f.Extent.Text)) }
    Check "guardian functions load from source ($($fns.Count) functions)" ($fns.Count -gt 20) "too few functions"
    # [PCG] is the C# helper compiled at the top of guardian.ps1, not a function:
    # without it Restart-Stuck fails with "Unable to find type [PCG]".
    $pcgNode = $ast.Find({ param($n)
        $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $n.Left -is [System.Management.Automation.Language.VariableExpressionAst] -and
        $n.Left.VariablePath.UserPath -eq 'pcgSource' }, $true)
    if (-not $pcgNode) { throw "pcgSource was not found in guardian.ps1" }
    $pcgText = $pcgNode.Right.Expression.Value   # here-string: CommandExpression -> StringConstantExpression
    if (-not $pcgText) { throw "pcgSource here-string is empty" }
    if (-not ('PCG' -as [type])) { Add-Type -TypeDefinition $pcgText -ReferencedAssemblies 'System.dll' }
    Check "guardian C# helper compiles ([PCG])" ([bool]('PCG' -as [type]))

    Add-Type -AssemblyName System.Windows.Forms | Out-Null
    Initialize-Tray
    Check "tray and restart item are built" ([bool]$script:tray -and [bool]$script:miRestart)

    # ===== Case 1: a genuinely stuck window is forced ====================
    Write-Host ""
    Write-Host "case 1: window that never answers (forced restart)"
    Clear-Records
    $probe = Start-Process $exeForced -PassThru
    $hung = Wait-Hung $probe.Id
    Check "probe window stops responding" $hung
    if (-not $hung) { throw "forced probe never hung" }
    $oldPid = $probe.Id

    Offer-Restart $probeForced $exeForced
    Check "restart is offered for the stuck probe" `
        ($script:miRestart.Available -and $script:restartTarget.name -eq $probeForced) `
        ("text='" + $script:miRestart.Text + "' available=" + $script:miRestart.Available)

    $menuShown = $false
    try { $script:tray.ContextMenuStrip.Show(300, 300); Start-Sleep -Milliseconds 800; $menuShown = $true } catch {}
    Check "restart item is visible when the menu opens" ($menuShown -and $script:miRestart.Visible)
    if ($menuShown) { $script:tray.ContextMenuStrip.Close() }

    $script:miRestart.PerformClick()
    [void](Wait-Gone $oldPid 8)

    $alive = @(Get-Process -Name $probeForced -ErrorAction SilentlyContinue)
    Check "the stuck process is gone" (-not (Get-Process -Id $oldPid -ErrorAction SilentlyContinue))
    Check "a fresh process was started" ($alive.Count -eq 1 -and $alive[0].Id -ne $oldPid) `
        ("instances=" + $alive.Count + " pids=" + ($alive.Id -join ','))
    Check "menu item is hidden and the target cleared" (-not $script:miRestart.Visible -and $null -eq $script:restartTarget)

    $logText = Read-Records $log
    Check "log records the forced restart" ($logText -match [regex]::Escape($probeForced) -and $logText -match 'started it again') `
        "log did not mention the restart"
    $journalText = Read-Records $journal
    Check "recovery journal has a hang-restart entry" ($journalText -match 'hang-restart') "no hang-restart entry"

    Stop-Probes
    Start-Sleep -Milliseconds 400

    # ===== Case 2: a stuck window that answers the close politely ========
    Write-Host ""
    Write-Host "case 2: window that answers the close request (polite close)"
    Clear-Records
    $probe = Start-Process $exePolite -PassThru
    $hung = Wait-Hung $probe.Id
    Check "polite probe also reports as not responding" $hung
    if (-not $hung) { throw "polite probe never reported as hung" }
    $politePid = $probe.Id

    Offer-Restart $probePolite $exePolite
    Check "restart is offered for the polite probe" `
        ($script:miRestart.Available -and $script:restartTarget.name -eq $probePolite) `
        ("text='" + $script:miRestart.Text + "' available=" + $script:miRestart.Available)

    $script:miRestart.PerformClick()
    $closed = Wait-Gone $politePid 20
    Start-Sleep -Seconds 2      # long enough for any relaunch to appear

    $again = @(Get-Process -Name $probePolite -ErrorAction SilentlyContinue)
    Check "it was allowed to close itself" $closed "process still running"
    Check "nothing was relaunched behind it" ($again.Count -eq 0) `
        ("instances=" + $again.Count + " pids=" + ($again.Id -join ','))
    $logText = Read-Records $log
    Check "log says it closed on request" ($logText -match 'answered the close request') `
        ("log was: " + $logText.Trim())
    $journalText = Read-Records $journal
    Check "no forced-restart entry was recorded" ($journalText -notmatch 'hang-restart')
    Check "menu item is hidden after a polite close" (-not $script:miRestart.Visible)

    Stop-Probes
}
catch {
    Write-Host ("  FAIL  test aborted: " + $_.Exception.Message) -ForegroundColor Red
    $script:failures++
}
finally {
    try { Stop-Probes } catch {}
    try { if ($script:tray) { $script:tray.Visible = $false; $script:tray.Dispose() } } catch {}
    if (-not $KeepTemp) {
        Remove-Item $exeForced, $exePolite,
                     (Join-Path $temp ($probeForced + '.cs')),
                     (Join-Path $temp ($probePolite + '.cs')),
                     $log, $journal -Force -ErrorAction SilentlyContinue
        if (Test-Path $selftestData) { Remove-Item $selftestData -Recurse -Force -ErrorAction SilentlyContinue }
    } else {
        Write-Host ""
        Write-Host "kept: $exeForced $exePolite $log $journal"
    }
}

Write-Host ""
if ($script:failures -eq 0) {
    Write-Host "self-test passed ($script:checks checks)" -ForegroundColor Green
    exit 0
}
Write-Host ("self-test FAILED: " + $script:failures + " of " + $script:checks + " checks") -ForegroundColor Red
exit 1
