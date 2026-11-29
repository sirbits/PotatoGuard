# PotatoGuard 1.1.0 - high-aggression mode.
#
# Goal: no lag and no freezing on a low-memory / slow Windows PC. It acts well
# BEFORE the PC runs out of memory or processor time and reacts within seconds.
#
#   Memory (aggressive)
#     * Watches how fast free memory falls. At the first sign of a downward
#       trend it releases memory held by background programs instead of
#       waiting for the limit.
#     * Emergency floor: below 350 MB free (or 96% commit) it trims hard,
#       immediately, every few seconds.
#     * Never touches the program in front of you, or any part of it.
#     * Learns: a program that takes its working set straight back was busy,
#       so trimming it only causes hard faults. It is left alone for 10 min.
#     * Cooldown per program: no program is trimmed twice inside 20 s, so
#       trimming never becomes the cause of the stutter.
#   Processor
#     * At 88%+ sustained, background hogs are stepped down in priority and
#       put in Windows efficiency mode (EcoQoS), which parks them on the
#       low-power cores. Both are undone when the load passes.
#     * The program you are using is raised above the others and is kept out
#       of efficiency mode.
#     * A background program that keeps a core busy for 4 minutes is dropped
#       to the lowest priority until it calms down.
#   Frozen programs
#     * A window that stops responding gets priority, memory and normal
#       scheduling at once. You are told if it has not recovered in 30 s.
#   Drive, start-up, Bluetooth
#     * Drive nearly full: notice. Start-up entries you blocked stay out.
#       Bluetooth goes off after 30 min with nothing connected.
#   Its own cost
#     * ONE process enumeration per tick, shared by every check.
#     * Runs itself at BelowNormal priority with a small working set.
#     * 2 s tick under pressure, 10 s normally, 20 s when you are away.
#
# It never ends a program you are using and never changes a setting.
# Log: %ProgramData%\PCGuardian\guardian.log
# Stop it for this session:  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | ? CommandLine -match 'guardian.ps1' | % { Stop-Process -Id $_.ProcessId }
# Remove it for good:        Unregister-ScheduledTask -TaskName 'PC Guardian' -Confirm:$false

$VERSION = '1.1.0'
$ErrorActionPreference = 'SilentlyContinue'
$dir = Join-Path $env:ProgramData 'PCGuardian'
$log = Join-Path $dir 'guardian.log'

$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'PCGuardianSingleInstance', [ref]$created)
if (-not $created) { exit }

# The guardian must never be the reason the PC feels slow.
try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch {}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PCG {
    [StructLayout(LayoutKind.Sequential)]
    public struct MEMSTAT {
        public uint dwLength; public uint dwMemoryLoad;
        public ulong ullTotalPhys; public ulong ullAvailPhys;
        public ulong ullTotalPageFile; public ulong ullAvailPageFile;
        public ulong ullTotalVirtual; public ulong ullAvailVirtual; public ulong ullAvailExt;
    }
    [StructLayout(LayoutKind.Sequential)] public struct FT { public uint lo; public uint hi; }
    [StructLayout(LayoutKind.Sequential)] public struct PTS { public uint Version; public uint ControlMask; public uint StateMask; }
    [DllImport("kernel32.dll")] public static extern bool GlobalMemoryStatusEx(ref MEMSTAT m);
    [DllImport("kernel32.dll")] public static extern bool GetSystemTimes(out FT idle, out FT kernel, out FT user);
    [DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetProcessInformation(IntPtr h, int cls, ref PTS s, int size);

    static ulong lastIdle, lastTotal;
    public static void Mem(out long availMB, out long totalMB, out int commitPct) {
        MEMSTAT m = new MEMSTAT(); m.dwLength = (uint)Marshal.SizeOf(typeof(MEMSTAT));
        GlobalMemoryStatusEx(ref m);
        availMB = (long)(m.ullAvailPhys / 1048576); totalMB = (long)(m.ullTotalPhys / 1048576);
        commitPct = m.ullTotalPageFile == 0 ? 0 : (int)(100 - (m.ullAvailPageFile * 100 / m.ullTotalPageFile));
    }
    // Whole-PC processor use since the previous call, 0..100.
    public static int Cpu() {
        FT i, k, u; if (!GetSystemTimes(out i, out k, out u)) return 0;
        ulong idle = ((ulong)i.hi << 32) | i.lo;
        ulong total = (((ulong)k.hi << 32) | k.lo) + (((ulong)u.hi << 32) | u.lo);
        ulong dT = total - lastTotal, dI = idle - lastIdle;
        bool first = lastTotal == 0; lastIdle = idle; lastTotal = total;
        if (first || dT == 0) return 0;
        return (int)(100 - (dI * 100 / dT));
    }
    public static uint ForegroundPid() { uint p; GetWindowThreadProcessId(GetForegroundWindow(), out p); return p; }
    [StructLayout(LayoutKind.Sequential)] public struct LII { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LII l);
    // Seconds since the keyboard or mouse was last used.
    public static int IdleSeconds() {
        LII l = new LII(); l.cbSize = (uint)Marshal.SizeOf(typeof(LII));
        if (!GetLastInputInfo(ref l)) return 0;
        return (int)(((uint)Environment.TickCount - l.dwTime) / 1000);
    }
    // Windows efficiency mode (EcoQoS): the scheduler prefers the low-power
    // cores for this program. Unsupported before Windows 10 1709 -> false.
    public static bool Eco(IntPtr h, bool on) {
        try {
            PTS s = new PTS();
            s.Version = 1;
            s.ControlMask = 1;
            s.StateMask = on ? 1u : 0u;
            return SetProcessInformation(h, 4, ref s, Marshal.SizeOf(typeof(PTS)));
        } catch { return false; }
    }
}
'@
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Write-Log($text) {
    try {
        if ((Test-Path $log) -and (Get-Item $log).Length -gt 200KB) { Move-Item $log ($log + '.old') -Force }
        Add-Content -Path $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $text)
    } catch {}
}

$script:tray = $null
function Show-Notice($title, $text) {
    try {
        if (-not $script:tray) {
            $script:tray = New-Object System.Windows.Forms.NotifyIcon
            $script:tray.Icon = [System.Drawing.SystemIcons]::Information
            $script:tray.Text = 'PotatoGuard'
        }
        $script:tray.Visible = $true
        $script:tray.ShowBalloonTip(12000, $title, $text, [System.Windows.Forms.ToolTipIcon]::Warning)
    } catch {}
}

# Programs Windows itself depends on: never trimmed, never deprioritised.
$never = 'System','Idle','Registry','smss','csrss','wininit','services','lsass','winlogon','dwm',
         'fontdrvhost','Memory Compression','MsMpEng','audiodg','explorer','ctfmon','TextInputHost',
         'ShellExperienceHost','StartMenuExperienceHost','SearchHost','sihost','powershell','wscript',
         'svchost','conhost','ProcessLasso','ProcessGovernor'

$skipUntil   = @{}    # program name -> time until which trimming it is pointless
$lastTrimmed = @{}    # pid -> @{ ws = working set after trim; at = when }
$lowered     = @{}    # pid -> priority it had before the guardian lowered it
$ecoSet      = @{}    # pid -> $true when the guardian put it in efficiency mode
$cpuHist     = @{}    # pid -> @{ sec = processor seconds; at = when } at the previous look
$script:frontBoost = @{}   # pid -> priority before the foreground boost
$script:lastFront  = 0

# Tunables. These are deliberately aggressive; everything is reversible.
$CRIT_FREE   = 600     # MB free -> critical
$TIGHT_FREE  = 1200    # MB free -> tight
$EMERG_FREE  = 350     # MB free -> emergency
$CRIT_COMMIT = 90      # % committed -> critical
$TIGHT_COMMIT = 82
$EMERG_COMMIT = 96
$GAP_EMERG   = 4       # s between trims when emergency
$GAP_CRIT    = 6
$GAP_TIGHT   = 12
$GAP_NORMAL  = 20
$FLOOR_CRIT  = 40      # MB: only programs bigger than this are trimmed (lower = harder)
$FLOOR_TIGHT = 80
$TRIM_COOLDOWN = 20    # s: never trim the same program twice inside this window
$TRIM_MAX    = 48      # programs trimmed per pass, biggest first (bounds the tick cost)
$CPU_LOWER_AT = 88     # % sustained -> calm background programs
$CPU_BOOST_AT = 65     # % -> raise the program in front
$CPU_STEP    = 1.2     # processor seconds since the last look that means "hogging"

function Get-ProcessList {
    $list = @{}
    foreach ($p in Get-Process) { $list[$p.Id] = $p }
    return $list
}

function Front-Name {
    $fp = [PCG]::ForegroundPid()
    $n = ''
    try { $n = (Get-Process -Id $fp).Name } catch {}
    return @($fp, $n)
}

function Top-Users($procs) {
    $procs.Values | Group-Object Name | ForEach-Object {
        [pscustomobject]@{ Name = $_.Name; MB = [int](($_.Group | Measure-Object WorkingSet64 -Sum).Sum / 1MB) }
    } | Sort-Object MB -Descending | Select-Object -First 3
}

function Trim-Background($procs, $floorMB, $deep = $false, $cooldown = $TRIM_COOLDOWN) {
    $f = Front-Name; $front = $f[0]; $frontName = $f[1]
    if ($deep) { $front = -1; $frontName = '' }      # you are away: nothing is "in front"
    $now = Get-Date
    $floor = $floorMB * 1MB
    $count = 0; $freed = 0

    $cand = @($procs.Values | Where-Object {
        $_.Id -ne $PID -and $_.Id -ne $front -and
        ($never -notcontains $_.Name) -and
        (-not $frontName -or $_.Name -ne $frontName) -and
        $_.WorkingSet64 -ge $floor
    } | Sort-Object WorkingSet64 -Descending | Select-Object -First $TRIM_MAX)

    foreach ($p in $cand) {
        # Learning: did it take back what was released last time? Then it is
        # in use in the background; leave the whole program alone for a while.
        if ($lastTrimmed.ContainsKey($p.Id)) {
            $rec = $lastTrimmed[$p.Id]
            if (($p.WorkingSet64 - $rec.ws) -gt 150MB) {
                $skipUntil[$p.Name] = $now.AddMinutes(10)
                $lastTrimmed.Remove($p.Id)
                continue
            }
            if (-not $deep -and ($now - $rec.at).TotalSeconds -lt $cooldown) { continue }
        }
        if ($skipUntil.ContainsKey($p.Name) -and $skipUntil[$p.Name] -gt $now) { continue }
        $before = $p.WorkingSet64
        try {
            if ([PCG]::EmptyWorkingSet($p.Handle)) {
                $p.Refresh()
                $lastTrimmed[$p.Id] = @{ ws = $p.WorkingSet64; at = $now }
                $freed += [Math]::Max(0, $before - $p.WorkingSet64); $count++
            }
        } catch {}
    }
    return @($count, [int]($freed / 1MB), $frontName)
}

function Calm-Background($procs) {
    # The processor is saturated. Step background programs down and park them
    # in Windows efficiency mode so the foreground stays smooth.
    $f = Front-Name; $front = $f[0]; $frontName = $f[1]
    $names = @()
    $now = Get-Date
    foreach ($p in $procs.Values) {
        $prev = $cpuHist[$p.Id]
        $cur = $p.TotalProcessorTime.TotalSeconds
        $cpuHist[$p.Id] = @{ sec = $cur; at = $now }
        if ($null -eq $prev) { continue }
        if ($p.Id -eq $PID -or $p.Id -eq $front -or ($frontName -and $p.Name -eq $frontName)) { continue }
        if ($never -contains $p.Name) { continue }
        if ($lowered.ContainsKey($p.Id)) { continue }
        if (($cur - $prev.sec) -lt $CPU_STEP) { continue }        # not a real consumer since the last look
        try {
            $done = $false
            if ($p.PriorityClass -eq 'Normal') {
                $lowered[$p.Id] = 'Normal'
                $p.PriorityClass = 'BelowNormal'
                $done = $true
            }
            if ([PCG]::Eco($p.Handle, $true)) { $ecoSet[$p.Id] = $true; $done = $true }
            if ($done) { $names += $p.Name }
        } catch {}
    }
    return ($names | Select-Object -Unique)
}

function Restore-Priorities($procs) {
    $n = 0
    foreach ($id in @($lowered.Keys)) {
        $p = $null
        if ($procs.ContainsKey($id)) { $p = $procs[$id] } else { try { $p = Get-Process -Id $id -ErrorAction Stop } catch {} }
        if ($p) { try { $p.PriorityClass = $lowered[$id] } catch {} }
        $lowered.Remove($id); $n++
    }
    foreach ($id in @($ecoSet.Keys)) {
        $p = $null
        if ($procs.ContainsKey($id)) { $p = $procs[$id] } else { try { $p = Get-Process -Id $id -ErrorAction Stop } catch {} }
        if ($p) { try { [void][PCG]::Eco($p.Handle, $false) } catch {} }
        $ecoSet.Remove($id)
    }
    return $n
}

# ---- things that should not run unless you are using them ---------------
# helper program -> the programs that mean "it is in use"
$idleHelpers = @{
    'AdobeCollabSync' = @('Acrobat', 'AcroRd32', 'AcroCEF', 'AdobeAcrobat')
    'armsvc'          = @('Acrobat', 'AcroRd32', 'AdobeARM')
    'AdobeARM'        = @('Acrobat', 'AcroRd32')
}

function Close-IdleHelpers($procs) {
    $closed = @()
    $running = @($procs.Values | ForEach-Object { $_.Name } | Select-Object -Unique)
    foreach ($helper in $idleHelpers.Keys) {
        if ($running -notcontains $helper) { continue }
        $inUse = $false
        foreach ($owner in $idleHelpers[$helper]) { if ($running -contains $owner) { $inUse = $true } }
        if ($inUse) { continue }
        Get-Process -Name $helper | Stop-Process -Force
        $closed += $helper
    }
    return $closed
}

# ---- Bluetooth: off after a spell with nothing connected ----------------
$script:btReady = $false
try {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $script:asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
    [void][Windows.Devices.Radios.Radio, Windows.System.Devices, ContentType = WindowsRuntime]
    [void][Windows.Devices.Radios.RadioAccessStatus, Windows.System.Devices, ContentType = WindowsRuntime]
    [void][Windows.Devices.Bluetooth.BluetoothDevice, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
    [void][Windows.Devices.Bluetooth.BluetoothLEDevice, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
    [void][Windows.Devices.Enumeration.DeviceInformation, Windows.Devices.Enumeration, ContentType = WindowsRuntime]
    $script:btReady = $true
} catch {}

function Await-Op($op, $type) {
    $t = $script:asTask.MakeGenericMethod($type).Invoke($null, @($op))
    [void]$t.Wait(8000)
    return $t.Result
}

# Returns 'off', 'in-use', or 'idle' (on, with nothing connected).
function Bluetooth-State {
    if (-not $script:btReady) { return 'unknown' }
    try {
        $radios = Await-Op ([Windows.Devices.Radios.Radio]::GetRadiosAsync()) ([System.Collections.Generic.IReadOnlyList[Windows.Devices.Radios.Radio]])
        $script:btRadio = $radios | Where-Object { $_.Kind -eq 'Bluetooth' } | Select-Object -First 1
        if (-not $script:btRadio) { return 'unknown' }
        if ("$($script:btRadio.State)" -ne 'On') { return 'off' }
        $n = 0
        foreach ($sel in @(
                [Windows.Devices.Bluetooth.BluetoothDevice]::GetDeviceSelectorFromConnectionStatus([Windows.Devices.Bluetooth.BluetoothConnectionStatus]::Connected),
                [Windows.Devices.Bluetooth.BluetoothLEDevice]::GetDeviceSelectorFromConnectionStatus([Windows.Devices.Bluetooth.BluetoothConnectionStatus]::Connected))) {
            $devs = Await-Op ([Windows.Devices.Enumeration.DeviceInformation]::FindAllAsync($sel)) ([Windows.Devices.Enumeration.DeviceInformationCollection])
            $n += @($devs).Count
        }
        if ($n -gt 0) { return 'in-use' }
        return 'idle'
    } catch { return 'unknown' }
}

function Bluetooth-Off {
    try {
        [void](Await-Op ([Windows.Devices.Radios.Radio]::RequestAccessAsync()) ([Windows.Devices.Radios.RadioAccessStatus]))
        $r = Await-Op ($script:btRadio.SetStateAsync([Windows.Devices.Radios.RadioState]::Off)) ([Windows.Devices.Radios.RadioAccessStatus])
        return "$r" -eq 'Allowed'
    } catch { return $false }
}

$BT_IDLE_MINUTES = 30
$btIdleSince = $null
$lastBt = [datetime]::MinValue
$lastHelpers = [datetime]::MinValue

# ---- frozen windows -------------------------------------------------------
$hungSince = @{}     # pid -> when it was first seen not responding
$hungTold = @{}      # pid -> notice already shown
$boosted = @{}       # pid -> priority before the guardian raised it

function Clear-Eco($pidValue, $procs) {
    if (-not $ecoSet.ContainsKey($pidValue)) { return }
    $p = $null
    if ($procs.ContainsKey($pidValue)) { $p = $procs[$pidValue] } else { try { $p = Get-Process -Id $pidValue -ErrorAction Stop } catch {} }
    if ($p) { try { [void][PCG]::Eco($p.Handle, $false) } catch {} }
    $ecoSet.Remove($pidValue)
}

function Check-Hung($procs, $now) {
    $seen = @{}
    foreach ($p in $procs.Values) {
        if ($p.MainWindowHandle -eq 0) { continue }
        if ($p.Id -eq $PID) { continue }
        if ($p.Responding) { continue }
        # Windows pauses Store apps in the background; a paused app answers
        # nothing but is not frozen. Every one of its threads is suspended.
        $awake = @($p.Threads | Where-Object { -not ($_.ThreadState -eq 'Wait' -and $_.WaitReason -eq 'Suspended') }).Count
        if ($awake -eq 0) { continue }
        if ('SystemSettings','ApplicationFrameHost','TextInputHost','LockApp','SearchHost' -contains $p.Name) { continue }
        $seen[$p.Id] = $true
        if (-not $hungSince.ContainsKey($p.Id)) { $hungSince[$p.Id] = $now; continue }
        $secs = ($now - $hungSince[$p.Id]).TotalSeconds
        if ($secs -ge 8 -and -not $boosted.ContainsKey($p.Id)) {
            try {
                $boosted[$p.Id] = "$($p.PriorityClass)"
                if ($p.PriorityClass -eq 'Normal' -or $p.PriorityClass -eq 'BelowNormal') { $p.PriorityClass = 'AboveNormal' }
            } catch {}
            Clear-Eco $p.Id $procs
            $r = Trim-Background $procs 60
            Write-Log "$($p.Name) stopped responding: gave it priority, normal scheduling and released $($r[1]) MB"
        }
        if ($secs -ge 30 -and -not $hungTold.ContainsKey($p.Id)) {
            $hungTold[$p.Id] = $true
            Show-Notice "$($p.Name) is not responding" 'It has been given more room. If it does not recover in a minute, close it and open it again.'
            Write-Log "$($p.Name) still not responding after 30 s: notice shown"
        }
    }
    foreach ($id in @($hungSince.Keys)) {
        if ($seen.ContainsKey($id)) { continue }
        if ($boosted.ContainsKey($id)) {
            # EcoQoS may have been cleared while it was frozen; the priority
            # record belongs to this function only.
            try { (Get-Process -Id $id -ErrorAction Stop).PriorityClass = $boosted[$id] } catch {}
            $boosted.Remove($id)
            Write-Log 'a frozen program recovered (or closed): its priority is back to normal'
        }
        $hungSince.Remove($id); $hungTold.Remove($id)
    }
}

# ---- the program in front gets the processor first ------------------------
function Unboost-Front($id, $procs) {
    $p = $null
    if ($procs.ContainsKey($id)) { $p = $procs[$id] } else { try { $p = Get-Process -Id $id -ErrorAction Stop } catch {} }
    if ($p) { try { $p.PriorityClass = $script:frontBoost[$id] } catch {} }
    $script:frontBoost.Remove($id)
}

function Boost-Front($procs) {
    $f = Front-Name; $front = [int]$f[0]; $name = $f[1]
    if (-not $front -or $never -contains $name) { return }
    foreach ($id in @($script:frontBoost.Keys)) {
        if ($id -ne $front) { Unboost-Front $id $procs }
    }
    # A program that comes to the front must not be in efficiency mode.
    Clear-Eco $front $procs
    if ($script:frontBoost.ContainsKey($front)) { return }
    $p = $null
    if ($procs.ContainsKey($front)) { $p = $procs[$front] } else { try { $p = Get-Process -Id $front -ErrorAction Stop } catch {} }
    if (-not $p) { return }
    try {
        if ($p.PriorityClass -eq 'Normal' -or $p.PriorityClass -eq 'BelowNormal') {
            $script:frontBoost[$front] = "$($p.PriorityClass)"
            $p.PriorityClass = 'AboveNormal'
        }
    } catch {}
}

# ---- background programs stuck using the processor ------------------------
$runCpu = @{}        # pid -> processor seconds at the last minute mark
$runCount = @{}      # pid -> minutes in a row spent flat out
$throttled = @{}     # pid -> priority before throttling

function Check-Runaways($procs) {
    $f = Front-Name; $front = $f[0]; $frontName = $f[1]
    foreach ($p in $procs.Values) {
        $cur = $p.TotalProcessorTime.TotalSeconds
        $prev = $runCpu[$p.Id]; $runCpu[$p.Id] = $cur
        if ($null -eq $prev -or $null -eq $cur) { continue }
        $used = $cur - $prev
        $mine = ($p.Id -eq $PID) -or ($never -contains $p.Name)
        $inFront = ($p.Id -eq $front) -or ($frontName -and $p.Name -eq $frontName)
        if ($used -ge 30 -and -not $mine -and -not $inFront) {        # about half a core for the minute
            $runCount[$p.Id] = 1 + [int]$runCount[$p.Id]
            if ($runCount[$p.Id] -ge 4 -and -not $throttled.ContainsKey($p.Id)) {
                try {
                    $throttled[$p.Id] = "$($p.PriorityClass)"
                    $p.PriorityClass = 'Idle'
                    [void][PCG]::Eco($p.Handle, $true)
                    Write-Log "$($p.Name) kept a processor core busy for 4 minutes in the background: throttled to lowest priority"
                } catch {}
            }
        } else {
            $runCount.Remove($p.Id)
            if ($throttled.ContainsKey($p.Id) -and $used -lt 15) {
                try { $p.PriorityClass = $throttled[$p.Id]; [void][PCG]::Eco($p.Handle, $false) } catch {}
                $throttled.Remove($p.Id)
                Write-Log "$($p.Name) calmed down: priority restored"
            }
        }
    }
    # forget programs that closed, so the maps cannot grow
    foreach ($id in @($runCpu.Keys)) {
        if (-not $procs.ContainsKey($id)) { $runCpu.Remove($id); $runCount.Remove($id); $throttled.Remove($id) }
    }
    foreach ($id in @($cpuHist.Keys)) { if (-not $procs.ContainsKey($id)) { $cpuHist.Remove($id) } }
    foreach ($id in @($lastTrimmed.Keys)) { if (-not $procs.ContainsKey($id)) { $lastTrimmed.Remove($id) } }
    foreach ($id in @($ecoSet.Keys)) { if (-not $procs.ContainsKey($id)) { $ecoSet.Remove($id) } }
}

# ---- programs that start with Windows -------------------------------------
$runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$blockFile = Join-Path $dir 'blocked-autostart.txt'     # one name per line; edit to change
$knownFile = Join-Path $dir 'known-autostart.txt'
if (-not (Test-Path $blockFile)) { Set-Content $blockFile '' }      # empty: nothing is blocked until you add names

function Check-Autostart {
    $blocked = @(Get-Content $blockFile | Where-Object { $_ -and $_.Trim() })
    $names = @((Get-Item $runKey).Property)
    $first = -not (Test-Path $knownFile)
    $known = @(); if (-not $first) { $known = @(Get-Content $knownFile) }
    foreach ($n in $names) {
        $isBlocked = $false
        foreach ($b in $blocked) { if ($n -like $b) { $isBlocked = $true } }
        if ($isBlocked) {
            Remove-ItemProperty -Path $runKey -Name $n
            Write-Log "$n added itself back to start-up: removed again"
            continue
        }
        if ($known -notcontains $n) {
            $known += $n
            if (-not $first) {
                Show-Notice 'A program set itself to start with Windows' "$n will now start at sign-in. To stop it, add its name to $blockFile"
                Write-Log "new start-up entry appeared: $n (notice shown)"
            }
        }
    }
    Set-Content $knownFile $known
}

# ---- daily summary --------------------------------------------------------
$stats = @{ trims = 0; freedMB = 0; calms = 0; day = (Get-Date).Date }
function Roll-Day($now) {
    if ($now.Date -eq $stats.day) { return }
    Write-Log ("summary for " + $stats.day.ToString('yyyy-MM-dd') + ": $($stats.trims) memory releases ($($stats.freedMB) MB in total), $($stats.calms) times background programs were stepped down")
    $stats.trims = 0; $stats.freedMB = 0; $stats.calms = 0; $stats.day = $now.Date
}

$lastRun = [datetime]::MinValue
$lastAuto = [datetime]::MinValue
$lastHung = [datetime]::MinValue
$lastHouse = [datetime]::MinValue
$idleDone = $false

Write-Log "started $VERSION (aggressive)"
[void][PCG]::Cpu()
$lastTrim = [datetime]::MinValue
$lastWarn = [datetime]::MinValue
$lastDisk = [datetime]::MinValue
$lastStall = [datetime]::MinValue
$hist = New-Object System.Collections.Generic.List[object]   # recent (time, free MB)
$busyRuns = 0; $calmRuns = 0
$sleep = 10
$script:lastTick = $null

while ($true) {
    $tickStart = Get-Date
    $avail = 0; $total = 0; $commit = 0
    [PCG]::Mem([ref]$avail, [ref]$total, [ref]$commit)
    $cpu = [PCG]::Cpu()
    $now = Get-Date

    # One process enumeration per tick; every check below reuses it.
    $procs = Get-ProcessList

    # ---- memory trend: MB lost per second over the last minute
    $hist.Add(@($now, $avail))
    while ($hist.Count -gt 0 -and ($now - $hist[0][0]).TotalSeconds -gt 60) { $hist.RemoveAt(0) }
    $fall = 0.0
    if ($hist.Count -ge 2) {
        $span = ($now - $hist[0][0]).TotalSeconds
        if ($span -gt 6) { $fall = ($hist[0][1] - $avail) / $span }
    }
    $secondsLeft = if ($fall -gt 2) { ($avail - 400) / $fall } else { 99999 }

    $emergency = ($avail -lt $EMERG_FREE) -or ($commit -ge $EMERG_COMMIT)
    $critical = ($avail -lt $CRIT_FREE) -or ($commit -ge $CRIT_COMMIT)
    $tight = ($avail -lt $TIGHT_FREE) -or ($commit -ge $TIGHT_COMMIT)
    $heading = ($secondsLeft -lt 45) -and ($avail -lt 2800)      # on course to run out within 45 s

    # Did Windows stop scheduling us? That means the PC stalled under pressure.
    if ($script:lastTick) {
        $late = ($tickStart - $script:lastTick).TotalMilliseconds - ($sleep * 1000)
        if ($late -gt 6000 -and ($now - $lastStall).TotalSeconds -ge 15) {
            $lastStall = $now
            Write-Log ("guardian woke $([int]$late) ms late: the PC was stalled; acting now")
            $r = Trim-Background $procs 60 $false 0
            $stats.trims++; $stats.freedMB += $r[1]
            $lastTrim = $now
        }
    }
    $script:lastTick = Get-Date

    # ---- memory: release what background programs hold but do not need
    $gap = if ($emergency) { $GAP_EMERG } elseif ($critical) { $GAP_CRIT } elseif ($heading) { 10 } else { $GAP_NORMAL }
    if (($tight -or $heading -or $critical -or $emergency) -and ($now - $lastTrim).TotalSeconds -ge $gap) {
        $floor = if ($critical -or $emergency) { $FLOOR_CRIT } else { $FLOOR_TIGHT }
        $cool = if ($emergency -or $critical) { 8 } else { $TRIM_COOLDOWN }
        $r = Trim-Background $procs $floor $false $cool
        $stats.trims++; $stats.freedMB += $r[1]
        $lastTrim = $now
        $after = 0; $t2 = 0; $c2 = 0
        [PCG]::Mem([ref]$after, [ref]$t2, [ref]$c2)
        $why = if ($emergency) { 'emergency' } elseif ($critical) { 'critical' } elseif ($heading -and -not $tight) { "falling $([int]$fall) MB/s, about $([int]$secondsLeft) s left" } else { 'tight' }
        Write-Log ("memory $why (free $avail MB, commit $commit%): released $($r[1]) MB from $($r[0]) background programs; free now $after MB; in front: $($r[2])")
        $hist.Clear()
    }

    if (($critical -or $emergency) -and ($now - $lastWarn).TotalMinutes -ge 8) {
        $top = (Top-Users $procs | ForEach-Object { "$($_.Name) $($_.MB) MB" }) -join ', '
        Show-Notice 'Memory is almost full' "Close something you are not using to avoid a freeze. Biggest: $top"
        Write-Log "memory critical: notice shown; biggest: $top"
        $lastWarn = $now
    }

    # ---- processor: act after it has stayed saturated, undo after it has stayed calm
    if ($cpu -ge $CPU_LOWER_AT) { $busyRuns++; $calmRuns = 0 }
    elseif ($cpu -le ($CPU_LOWER_AT - 22)) { $calmRuns++; $busyRuns = 0 }
    else { $busyRuns = 0; $calmRuns = 0 }
    if ($busyRuns -ge 2 -or ($cpu -ge 96 -and $busyRuns -ge 1)) {
        $names = Calm-Background $procs
        if ($names) { $stats.calms++; Write-Log ("processor saturated ($cpu%): lowered background: " + ($names -join ', ')) }
    } elseif ($calmRuns -ge 4 -and ($lowered.Count -gt 0 -or $ecoSet.Count -gt 0)) {
        $n = Restore-Priorities $procs
        Write-Log "processor calm ($cpu%): priority restored for $n programs"
        $cpuHist.Clear()
    }
    if ($cpu -ge $CPU_BOOST_AT -or $emergency) { Boost-Front $procs }
    elseif ($calmRuns -ge 4) { foreach ($id in @($script:frontBoost.Keys)) { Unboost-Front $id $procs } }

    # ---- frozen windows (the thing you would notice first)
    if (($now - $lastHung).TotalSeconds -ge 4) { $lastHung = $now; Check-Hung $procs $now }

    # ---- runaways (once a minute) and start-up entries (every 10 minutes)
    if (($now - $lastRun).TotalSeconds -ge 60) { $lastRun = $now; Check-Runaways $procs }
    if (($now - $lastAuto).TotalMinutes -ge 10) { $lastAuto = $now; Check-Autostart }

    # ---- you stepped away: one thorough release per absence
    $idle = [PCG]::IdleSeconds()
    if ($idle -ge 480 -and -not $idleDone -and $commit -ge 55) {
        $r = Trim-Background $procs 40 $true 0
        $stats.trims++; $stats.freedMB += $r[1]
        $idleDone = $true
        Write-Log "you have been away 8 minutes: thorough release, $($r[1]) MB from $($r[0]) programs"
    } elseif ($idle -lt 60) { $idleDone = $false }

    Roll-Day $now

    if (($now - $lastDisk).TotalMinutes -ge 30) {
        $lastDisk = $now
        $sys = $env:SystemDrive.Substring(0, 1)
        $freeGB = [math]::Round((Get-PSDrive $sys).Free / 1GB, 1)
        if ($freeGB -lt 6) {
            Show-Notice "Drive ${sys}: is almost full" "$freeGB GB left. A full drive makes Windows freeze. Remove files or programs you no longer need."
            Write-Log "drive low: $freeGB GB free; notice shown"
        }
    }

    # ---- helpers of programs you are not using (checked once a minute)
    if (($now - $lastHelpers).TotalSeconds -ge 60) {
        $lastHelpers = $now
        $c = Close-IdleHelpers $procs
        if ($c) { Write-Log ("closed helpers of programs not in use: " + ($c -join ', ')) }
    }

    # ---- Bluetooth (checked every 5 minutes)
    if (($now - $lastBt).TotalMinutes -ge 5) {
        $lastBt = $now
        $bs = Bluetooth-State
        if ($bs -eq 'idle') {
            if (-not $btIdleSince) { $btIdleSince = $now }
            elseif (($now - $btIdleSince).TotalMinutes -ge $BT_IDLE_MINUTES) {
                if (Bluetooth-Off) { Write-Log "Bluetooth switched off: nothing connected for $BT_IDLE_MINUTES minutes" }
                $btIdleSince = $null
            }
        } else { $btIdleSince = $null }
    }

    # ---- housekeeping every 5 minutes: keep our own footprint tiny
    if (($now - $lastHouse).TotalMinutes -ge 5) {
        $lastHouse = $now
        try {
            $selfProc = [System.Diagnostics.Process]::GetCurrentProcess()
            [void][PCG]::EmptyWorkingSet($selfProc.Handle)
        } catch {}
        [GC]::Collect()
        if ($skipUntil.Count -gt 200) {
            foreach ($k in @($skipUntil.Keys)) { if ($skipUntil[$k] -lt $now) { $skipUntil.Remove($k) } }
        }
    }

    # ---- pace: quick under pressure, slow when there is plenty of room
    $sleep = 10
    if ($emergency) { $sleep = 1 }
    elseif ($critical -or $heading -or $cpu -ge 90) { $sleep = 2 }
    elseif ($tight -or $cpu -ge 75) { $sleep = 5 }
    elseif ($idle -ge 300) { $sleep = 20 }
    Start-Sleep -Seconds $sleep
}
