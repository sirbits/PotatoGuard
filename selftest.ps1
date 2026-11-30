<#
  selftest.ps1 - on-demand self-test of the tray "Restart (not responding)" path.

  Stages a window whose UI thread deliberately stops answering, lets the real
  guardian code offer the restart, raises the menu item's Click exactly as a
  mouse click does, then checks that the stuck process was replaced by a fresh
  one and that the log and recovery journal recorded it.

  It runs a SEPARATE powershell process and only ever touches a process called
  "pgselftestprobe" - the running guardian is never signalled.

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

function Cleanup($probe) {
    foreach ($p in @(Get-Process -Name 'pgselftestprobe' -ErrorAction SilentlyContinue)) {
        if (-not $probe -or $p.Path -eq $probe) {
            try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch {}
        }
    }
    try { if ($script:tray) { $script:tray.Visible = $false; $script:tray.Dispose() } } catch {}
}

$root = $PSScriptRoot
$guardian = Join-Path $root 'guardian.ps1'
$temp = [System.IO.Path]::GetTempPath().TrimEnd('\')
$probeName = 'pgselftestprobe'
$probeExe = Join-Path $temp ($probeName + '.exe')
$probeCs = Join-Path $temp ($probeName + '.cs')
$log = Join-Path $temp 'pg-selftest-guardian.log'
$journal = Join-Path $temp 'pg-selftest-journal.log'

if (-not (Test-Path $guardian)) { Write-Host "guardian.ps1 not found next to selftest.ps1"; exit 2 }
$vLine = (Select-String -Path $guardian -Pattern '^\$VERSION\s*=' | Select-Object -First 1).Line
$VERSION = if ($vLine) { [regex]::Match($vLine, "'([^']+)'").Groups[1].Value } else { '' }
if (-not $VERSION) { Write-Host "could not read `$VERSION from guardian.ps1"; exit 2 }

Write-Host "PotatoGuard $VERSION - tray restart self-test"
Write-Host ""

try {
    # ---- stage the probe -------------------------------------------------
    $csc = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $csc) { Write-Host "no C# compiler found (needed only by this test)"; exit 2 }

    $src = @'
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
    Set-Content -Path $probeCs -Value $src -Encoding ASCII
    $out = & $csc /nologo /target:winexe "/out:$probeExe" /r:System.Windows.Forms.dll /r:System.Drawing.dll $probeCs 2>&1
    if (-not (Test-Path $probeExe)) { Write-Host "probe failed to compile:"; $out | Select-Object -First 5; exit 2 }

    # ---- load the shipped guardian code, without its main loop -----------
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($guardian, [ref]$null, [ref]$parseErrors)
    if ($parseErrors -and $parseErrors.Count) { Write-Host "guardian.ps1 has parse errors"; exit 2 }
    $fns = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
    foreach ($f in $fns) { . ([scriptblock]::Create($f.Extent.Text)) }
    Check "guardian functions load from source ($($fns.Count) functions)" ($fns.Count -gt 20) "too few functions"

    Add-Type -AssemblyName System.Windows.Forms | Out-Null
    Remove-Item $log, $journal -ErrorAction SilentlyContinue

    Initialize-Tray
    Check "tray and restart item are built" ([bool]$script:tray -and [bool]$script:miRestart)

    $probe = Start-Process $probeExe -PassThru
    $hung = $false
    for ($i = 0; $i -lt 15; $i++) {
        Start-Sleep -Seconds 1
        $p = Get-Process -Id $probe.Id -ErrorAction SilentlyContinue
        if ($p -and -not $p.Responding) { $hung = $true; break }
    }
    Check "probe window stops responding" $hung
    if (-not $hung) { throw "probe never hung" }
    $oldPid = $probe.Id

    # ---- offer, exactly as the guardian does -----------------------------
    Offer-Restart $probeName $probeExe
    Check "restart is offered for the probe" `
        ($script:miRestart.Available -and $script:restartTarget.name -eq $probeName) `
        ("text='" + $script:miRestart.Text + "' available=" + $script:miRestart.Available)

    # ---- the click, through the real context menu ------------------------
    $menuShown = $false
    try { $script:tray.ContextMenuStrip.Show(300, 300); Start-Sleep -Milliseconds 800; $menuShown = $true } catch {}
    Check "restart item is visible when the menu opens" ($menuShown -and $script:miRestart.Visible)
    if ($menuShown) { $script:tray.ContextMenuStrip.Close() }

    $script:miRestart.PerformClick()
    for ($i = 0; $i -lt 10; $i++) {
        Start-Sleep -Milliseconds 500
        if (-not (Get-Process -Id $oldPid -ErrorAction SilentlyContinue)) { break }
    }

    $alive = @(Get-Process -Name $probeName -ErrorAction SilentlyContinue)
    Check "the stuck process is gone" (-not (Get-Process -Id $oldPid -ErrorAction SilentlyContinue))
    Check "a fresh process was started" ($alive.Count -eq 1 -and $alive[0].Id -ne $oldPid) `
        ("instances=" + $alive.Count + " pids=" + ($alive.Id -join ','))
    Check "menu item is hidden and the target cleared" (-not $script:miRestart.Visible -and $null -eq $script:restartTarget)

    # ---- the record survives --------------------------------------------
    $logText = if (Test-Path $log) { Get-Content $log -Raw } else { '' }
    Check "log records the restart" ($logText -match [regex]::Escape($probeName) -and $logText -match 'started it again') `
        "log did not mention the restart"
    $journalText = if (Test-Path $journal) { Get-Content $journal -Raw } else { '' }
    Check "recovery journal has a hang-restart entry" ($journalText -match 'hang-restart') `
        "no hang-restart entry"
}
catch {
    Write-Host ("  FAIL  test aborted: " + $_.Exception.Message) -ForegroundColor Red
    $script:failures++
}
finally {
    Cleanup $probeExe
    if (-not $KeepTemp) {
        Remove-Item $probeExe, $probeCs, $log, $journal -Force -ErrorAction SilentlyContinue
    } else {
        Write-Host ""
        Write-Host "kept: $probeExe  $probeCs  $log  $journal"
    }
}

Write-Host ""
if ($script:failures -eq 0) {
    Write-Host "self-test passed ($script:checks checks)" -ForegroundColor Green
    exit 0
}
Write-Host ("self-test FAILED: " + $script:failures + " of " + $script:checks + " checks") -ForegroundColor Red
exit 1
