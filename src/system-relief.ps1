# PotatoGuard system relief - the one action the live guardian cannot take.
#
# The live guardian runs as you and can never touch the programs Windows runs as
# SYSTEM (Defender, Office ClickToRun, services), where a large part of the
# memory of a busy PC sits. This script is started by *Free memory held by
# Windows (admin)* in the tray menu, so Windows asks for approval once.
#
# It closes nothing. It only asks Windows to release the working sets of the
# largest SYSTEM programs: pages they are not reading are dropped and read back
# from disk if they are ever needed. System-critical processes are never touched.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File system-relief.ps1
#
# Exit code 0 whenever the pass ran, even if it freed nothing; 1 if it was not
# started with administrator rights (nothing is changed in that case).

$ErrorActionPreference = 'SilentlyContinue'
$dir = Join-Path $env:ProgramData 'PCGuardian'
$log = Join-Path $dir 'guardian.log'

# A system-critical process paged out at the wrong moment is a hang, and this
# program exists to prevent hangs. Everything here is left alone.
$never = 'System','Idle','Registry','smss','csrss','wininit','services','lsass','winlogon','dwm',
         'fontdrvhost','Memory Compression','svchost','WUDFHost','SecurityHealthService','audiodg',
         'csrss','wininit'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PGSeDebug {
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr p, uint acc, out IntPtr tok);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool LookupPrivilegeValue(string host, string name, out long luid);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr tok, bool all, ref TP newState, int len, IntPtr prev, IntPtr ret);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("psapi.dll")] static extern bool EmptyWorkingSet(IntPtr h);
    // Pack = 1 puts the LUID at offset 4 and the attributes at 12, which is
    // exactly what TOKEN_PRIVILEGES looks like (count, luid, attributes).
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    struct TP { public int Count; public long Luid; public int Attributes; }
    public static bool EnableDebug() {
        IntPtr tok; long luid;
        if (!OpenProcessToken(GetCurrentProcess(), 0x28, out tok)) return false;   // QUERY | ADJUST
        try {
            if (!LookupPrivilegeValue(null, "SeDebugPrivilege", out luid)) return false;
            TP tp = new TP(); tp.Count = 1; tp.Luid = luid; tp.Attributes = 2;      // SE_PRIVILEGE_ENABLED
            return AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
        } finally { CloseHandle(tok); }
    }
    public static bool Trim(IntPtr h) { return EmptyWorkingSet(h); }
}
'@

function Write-Line($text) {
    try { Add-Content -Path $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $text) } catch {}
}

$me = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Line 'system relief: not started with administrator rights; nothing was changed'
    exit 1
}
[void][PGSeDebug]::EnableDebug()

$spare = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
foreach ($n in $never) { [void]$spare.Add($n) }

# The largest SYSTEM programs, biggest first. Only the working set is released:
# nothing is stopped, nothing is closed, no setting is changed.
$cand = @(Get-Process | Where-Object {
    $_.SessionId -eq 0 -and $_.WorkingSet64 -ge 40MB -and $_.Id -ne $PID -and -not $spare.Contains($_.Name)
} | Sort-Object WorkingSet64 -Descending | Select-Object -First 12)

$freed = 0; $done = 0
foreach ($p in $cand) {
    $before = $p.WorkingSet64
    try {
        if ([PGSeDebug]::Trim($p.Handle)) {
            $p.Refresh()
            $got = [int](($before - $p.WorkingSet64) / 1MB)
            if ($got -gt 0) { $freed += $got; $done++ }
        }
    } catch {}
}

$free = 0; $total = 0
try {
    $os = Get-CimInstance Win32_OperatingSystem
    $free = [int]($os.FreePhysicalMemory / 1KB)
    $total = [int]($os.TotalVisibleMemorySize / 1KB)
} catch {}
Write-Line "system relief (admin): released $freed MB from $done of the programs Windows runs; free memory now $free MB of $total MB"
exit 0
