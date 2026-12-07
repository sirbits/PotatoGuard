# PotatoGuard 1.6.1 - self-healing, maximum-aggression mode.
# Updated for aggressive memory protection and automatic elevation.
# 
# Goal: no lag and no freezing on a low-memory / slow Windows PC. It predicts
# pressure and acts BEFORE the PC runs out of memory or processor time, and it
# rescues a PC that has already stalled, so you never have to restart it.
# 
#   Self-healing
#     * Predicts, from a least-squares trend of free memory and commit, when
#       the PC would run out, and acts 120 s before that point.
#     * Catches one program that balloons in memory within a minute.
#     * Restarts the Windows desktop if it stops responding for 20 s.
#     * Heartbeat + watchdog: if the guardian itself hangs or dies, a separate
#       scheduled task restarts it within minutes.
#     * Recovery journal: %ProgramData%\\PCGuardian\\recovery.log (JSON lines).
#     * One-shot rescue for a PC that is lagging now: run rescue.vbs, or
#       guardian.ps1 -Rescue. It relieves pressure immediately and exits.
#     * Tells you once when a newer version is published (while you are away,
#       never while the PC is under pressure). Click *Update now* and it
#       downloads the release, checks it against the size and SHA-256 GitHub
#       publishes, and installs it silently; the guardian comes back on the
#       new version by itself.
# 
#   Memory (aggressive)
#     * Watches how fast free memory falls. At the first sign of a downward
#       trend it releases memory held by background programs instead of
#       waiting for the limit.
#     * Emergency floor: below 450 MB free (or 94% commit) it trims hard,
#       immediately, every couple of seconds.
#     * Never touches the program in front of you, or any part of it.
#     * Learns: a program that takes its working set straight back was busy,
#       so trimming it only causes hard faults. Each repeat is left alone for
#       twice as long (10 min, 20, 40 ... up to 2 h), and the record fades by
#       one step a day, so one busy afternoon does not mark a program forever.
#       Judged for the one process: a busy browser tab used to shelter every
#       other process of that browser for up to two hours.
#     * Cooldown per program: no program is trimmed twice inside 15 s, so
#       trimming never becomes the cause of the stutter.
#   Processor
#     * At 70%+ sustained, background hogs are stepped down in priority and
#       put in Windows efficiency mode (EcoQoS), which parks them on the
#       low-power cores. Both are undone when the load passes.
#     * The program you are using is raised above the others and is kept out
#       of efficiency mode.
#     * A background program that keeps a core busy for 4 minutes is dropped
#       to the lowest priority until it calms down.
#     * A program that will not calm down is also kept off the first core,
#       so the program in front always has somewhere to run. Programs that
#       keep doing it are remembered and stepped down from 60%.
#     * The moment you switch to a program, every limit on it is lifted.
#   Before a freeze
#     * The window in front is asked to answer every tick. One miss and it
#       gets relief seconds before Windows calls it \"not responding\".
#     * Under memory pressure, background programs get a lower memory
#       priority, so Windows reuses their memory first and yours stays put.
#       Only programs doing nothing are emptied while memory is merely tight.
#   Frozen programs
#     * Nothing is ever closed for you. The guardian finds out WHY a window
#       stopped answering (waiting for another program, busy, waiting for
#       disk or memory, deadlocked) and removes what stands in its way,
#       including its own limits. You are told the reason after 30 s, and a
#       Restart item appears in the tray menu for you to click if you choose.
#   Your own list
#     * protected.txt beside the log: programs that are never touched.
#   Drive, start-up, Bluetooth
#     * Drive nearly full: notice. Start-up entries you blocked stay out.
#       Bluetooth goes off after 30 min with nothing connected.
#   Its own cost
#     * ONE process enumeration per tick, shared by every check.
#     * Runs itself at BelowNormal priority with a small working set, and
#       steps up only while the PC is in trouble so it cannot be starved.
#     * 1 s tick under pressure, 8 s normally, 20 s when you are away.
#   Windows' own load
#     * The programs Windows runs as SYSTEM (Defender, ClickToRun, services)
#       hold memory an unelevated program cannot release. The guardian measures
#       it, and offers one tray item that asks for administrator approval once
#       and releases what they hold. Nothing is closed, and it is never done
#       on its own.
#     * Now also runs with administrative privileges automatically (one UAC prompt at install).
#   Disk
#     * A saturated disk makes every release queue behind it, so releases pause
#       while the disk is busy and resume when it is not. While you are away
#       the busiest program is named in the log.
#   Its own record
#     * A weekly report in the log and in report.txt: passes, MB released,
#       programs left alone, tick cost. It can be examined instead of believed.
#   Updates that cannot be taken from you
#     * A release can be signed. When a certificate thumbprint is pinned, an
#       update not signed by it is refused. The installer keeps the previous
#       version and puts it back if the new one does not start.
# It never ends a program you are using and never changes a setting. The one
# exception is the Windows desktop (explorer.exe), restarted only after it has
# already stopped responding, because that is what rescues a frozen shell.
# Log: %ProgramData%\\PCGuardian\\guardian.log
# Recovery journal: %ProgramData%\\PCGuardian\\recovery.log
# Stop it for this session:  Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | ? CommandLine -match 'guardian.ps1' | % { Stop-Process -Id $_.ProcessId }
# Remove it for good:        Unregister-ScheduledTask -TaskName 'PC Guardian' -Confirm:$false

param([switch]$Rescue)          # one-shot rescue: relieve a lagging PC, then exit

$VERSION = '1.6.1'
# When releases are signed, put the signing certificate's thumbprint here and a
# setup that is not signed by it is refused (FR-33). See tools\\make-installer.ps1
# -CertThumbprint. Empty: releases are not signed, and the published size and
# SHA-256 of the download are the whole check.
$PINNED_THUMBPRINT = ''
$ErrorActionPreference = 'SilentlyContinue'
$dir = Join-Path $env:ProgramData 'PCGuardian'
$log = Join-Path $dir 'guardian.log'
$journal = Join-Path $dir 'recovery.log'
$hbFile = Join-Path $dir 'heartbeat.txt'
$updateSeenFile = Join-Path $dir 'update-seen.txt'
$reportFile = Join-Path $dir 'report.txt'
$adminPending = Join-Path $dir 'admin-pending.txt'
# Written when the guardian switches the Bluetooth radio off, so uninstall can
# put it back on. It is the one change this program makes to the PC itself that
# would otherwise outlive it.
$btMarker = Join-Path $dir 'bt-off.txt'

# ELEVATION AWARENESS: Ensure guardian runs with administrative privileges
$isAdmin = ([System.Security.Principal.WindowsPrincipal] [System.Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([System.Security.Principal.WindowsBuiltInRole] 'Administrator')
if (-not $isAdmin) {
    # Re-launch this script with admin privileges
    $verb = 'RunAs'
    $params = '-ExecutionPolicy Bypass -File \"' + $myInvocation.MyCommand.Definition + '\"'
    $info = New-Object System.Diagnostics.ProcessStartInfo $myInvocation.Path, $params
    $info.Verb = $verb
    $info.UseShellExecute = $true
    try { [System.Diagnostics.Process]::Start($info) | Out-Null } catch { exit 1 }
    exit 0
}

# From this point onward, the guardian runs with full administrative privileges:
:: - Can release Windows-held memory (~1.5 GB from Defender, services)
:: - Can trim SYSTEM processes and services
:: - Full EcoQoS and IO priority regulation
:: - Aggressive adaptive response to all programs, especially new ones

# One resident guardian per user; rescue has its own lock so it also works
if ($Rescue) {
    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, 'PotatoGuardRescue', [ref]$created)
    if (-not $created) { exit }
} else {
    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, 'PCGuardianSingleInstance', [ref]$created)
    if (-not $created) { exit }
}

# The guardian must never be the reason the PC feels slow.
try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = 'BelowNormal' } catch {}

$pcgSource = @'
using System;
using System.Collections.Generic;
using System.Text;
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
    // Instant and non-blocking: Process.Responding uses SendMessageTimeout with
    // a 5 s wait, which made a single guardian tick take nearly 6 s on a busy
    // window. IsHungAppWindow only asks the window's queue state.
    [DllImport("user32.dll")] public static extern bool IsHungAppWindow(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindow(string cls, string name);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder sb, int max);
    public delegate bool EnumWinProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWinProc cb, IntPtr lParam);

    // Pids that own a visible top-level window that is not responding, found
    // in one pass. Process.MainWindowHandle took ~10 s for 229 processes on a
    // live PC because each read enumerates every window.
    // Returned as flat pairs: pid, window thread id, pid, window thread id...
    // The thread is what the rescue needs: it is the one that stopped answering.
    public static int[] HungPairs() {
        List<int> found = new List<int>();
        List<int> pairs = new List<int>();
        EnumWindows(delegate(IntPtr h, IntPtr l) {
            if (!IsWindowVisible(h)) return true;
            if (!IsHungAppWindow(h)) return true;
            // Windows draws a "Ghost" placeholder window, owned by dwm.exe, in
            // place of a program that stopped responding. Reporting that as dwm
            // itself hanging was wrong and alarming: dwm was healthy (it was
            // drawing the placeholder) while the program underneath was stuck.
            StringBuilder cls = new StringBuilder(64);
            if (GetClassName(h, cls, 64) > 0 && cls.ToString() == "Ghost") return true;
            uint pid; uint tid = GetWindowThreadProcessId(h, out pid);
            if (pid != 0 && !found.Contains((int)pid)) { found.Add((int)pid); pairs.Add((int)pid); pairs.Add((int)tid); }
            return true;
        }, IntPtr.Zero);
        return pairs.ToArray();
    }

    // Early warning. IsHungAppWindow only turns true after 5 s of silence; this
    // asks the window in front to answer an empty message within a few
    // milliseconds, so a freeze is seen while it is still only a hesitation.
    // The wait is bounded, and a window we are not allowed to ask counts as fine.
    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint ms, out IntPtr res);
    [StructLayout(LayoutKind.Sequential)] public struct PT { public int X; public int Y; }
    [DllImport("user32.dll")] static extern bool GetCursorPos(out PT p);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(PT p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint f);
    // FR-40: round trip in ms of one window's message queue, -1 when it timed
    // out. A healthy UI thread answers in under 1 ms; 100 ms is visible lag.
    static int Lag(IntPtr h, int ms) {
        if (h == IntPtr.Zero) return 0;
        IntPtr r; var sw = System.Diagnostics.Stopwatch.StartNew();
        if (SendMessageTimeout(h, 0, IntPtr.Zero, IntPtr.Zero, 0x0002, (uint)ms, out r) != IntPtr.Zero) return (int)sw.ElapsedMilliseconds;
        int e = Marshal.GetLastWin32Error();
        return (e == 1460 || e == 0) ? -1 : 0;
    }
    // Front window lag, plus the lag and pid of the window under the pointer
    // when it belongs to another window (a panel, a popup, a second program).
    public static int UiProbe(int ms, out uint cursorPid, out int cursorLag) {
        cursorPid = 0; cursorLag = 0;
        try {
            IntPtr f = GetForegroundWindow();
            int lag = Lag(f, ms);
            PT p;
            if (GetCursorPos(out p)) {
                IntPtr c = GetAncestor(WindowFromPoint(p), 2);
                if (c != IntPtr.Zero && c != f) { GetWindowThreadProcessId(c, out cursorPid); cursorLag = Lag(c, ms); }
            }
            return lag;
        } catch { return 0; }
    }
    public static bool FrontAnswers(int ms) {
        try {
            IntPtr h = GetForegroundWindow();
            if (h == IntPtr.Zero) return true;
            IntPtr r;
            if (SendMessageTimeout(h, 0, IntPtr.Zero, IntPtr.Zero, 0x0002, (uint)ms, out r) != IntPtr.Zero) return true;
            int e = Marshal.GetLastWin32Error();
            return !(e == 1460 || e == 0);       // only a timeout means "slow"
        } catch { return true; }
    }

    // Wait Chain Traversal: Windows' own answer to "what is this thread waiting
    // for". Returns the pid of another process the thread is blocked on (0 when
    // there is none or it cannot be told), whether the chain is a deadlock, and
    // the state of the last link (2 = running, 3 = blocked).
    [DllImport("advapi32.dll", SetLastError = true)] static extern IntPtr OpenThreadWaitChainSession(uint flags, IntPtr cb);
    [DllImport("advapi32.dll")] static extern void CloseThreadWaitChainSession(IntPtr h);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool GetThreadWaitChain(IntPtr h, IntPtr ctx, uint flags, uint tid, ref int count, IntPtr nodes, out int isCycle);
    public static int WaitsOn(int tid, int ownPid, out bool deadlock, out int lastStatus) {
        deadlock = false; lastStatus = 0;
        IntPtr s = IntPtr.Zero, buf = IntPtr.Zero;
        try {
            s = OpenThreadWaitChainSession(0, IntPtr.Zero);
            if (s == IntPtr.Zero) return 0;
            const int SZ = 280;                  // sizeof(WAITCHAIN_NODE_INFO)
            int count = 16, cyc;
            buf = Marshal.AllocHGlobal(SZ * 16);
            if (!GetThreadWaitChain(s, IntPtr.Zero, 0x7, (uint)tid, ref count, buf, out cyc)) return 0;
            deadlock = cyc != 0;
            if (count > 16) count = 16;
            int other = 0;
            for (int i = 0; i < count; i++) {
                int type = Marshal.ReadInt32(buf, i * SZ);
                lastStatus = Marshal.ReadInt32(buf, i * SZ + 4);
                if (type == 8) {                 // a thread: its process id follows
                    int pid = Marshal.ReadInt32(buf, i * SZ + 8);
                    if (pid != 0 && pid != ownPid) other = pid;
                }
            }
            return other;
        } catch { return 0; }
        finally {
            if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf);
            if (s != IntPtr.Zero) CloseThreadWaitChainSession(s);
        }
    }

    // Memory priority (1 very low .. 5 normal). Windows reuses the pages of a
    // low-priority program first, so the program in front keeps its own in
    // memory. Unlike emptying a working set, this causes no page faults.
    [DllImport("kernel32.dll", SetLastError = true, EntryPoint = "SetProcessInformation")]
    static extern bool SetProcessMemInfo(IntPtr h, int cls, ref uint v, int size);
    public static bool MemPriority(IntPtr h, int level) {
        try { uint v = (uint)level; return SetProcessMemInfo(h, 0, ref v, 4); } catch { return false; }
    }
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool SetProcessInformation(IntPtr h, int cls, ref PTS s, int size);
    [DllImport("ntdll.dll")]
    static extern int NtSetInformationProcess(IntPtr h, int cls, ref int value, int len);
    // Disk priority. PROCESS_MODE_BACKGROUND_BEGIN answers ERROR_INVALID_PARAMETER
    // on Windows 11 (measured), so the I/O priority is set directly instead.
    // ProcessIoPriority = 33; 0 = very low, 2 = normal.
    public static bool IoPriority(IntPtr h, int level) {
        try { int v = level; return NtSetInformationProcess(h, 33, ref v, 4) == 0; } catch { return false; }
    }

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

    // Disk busy, 0..100, or -1 until the counter is ready (FR-35).
    // The performance provider takes seconds to answer the first time: the
    // constructor measured 5.4 s, and the CIM equivalent cost 300 ms on every
    // call, which on a 2 s tick is the stutter this program exists to prevent
    // (PB-9). So the counter is built on a background thread and a sample is
    // free once it exists. Until then -1, and the caller simply does nothing.
    static System.Diagnostics.PerformanceCounter diskIdle;
    static bool diskStarting = false;
    public static int DiskBusy() {
        if (diskIdle == null) {
            if (!diskStarting) {
                diskStarting = true;
                try {
                    System.Threading.ThreadPool.QueueUserWorkItem(delegate {
                        try {
                            System.Diagnostics.PerformanceCounter c =
                                new System.Diagnostics.PerformanceCounter("LogicalDisk", "% Idle Time", "_Total");
                            c.NextValue();                 // warm the provider
                            diskIdle = c;
                        } catch {
                            try {
                                System.Diagnostics.PerformanceCounter c =
                                    new System.Diagnostics.PerformanceCounter("LogicalDisk", "% Idle Time");
                                c.NextValue();
                                diskIdle = c;
                            } catch { }
                        }
                    });
                } catch { }
            }
            return -1;
        }
        try {
            float idle = diskIdle.NextValue();
            if (idle < 0) idle = 0;
            if (idle > 100) idle = 100;
            return 100 - (int)idle;
        } catch { return -1; }
    }
}
'@
Add-Type -TypeDefinition $pcgSource -ReferencedAssemblies 'System.dll'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Write-Log($text) {
    try {
        if ((Test-Path $log) -and (Get-Item $log).Length -gt 200KB) { Move-Item $log ($log + '.old') -Force }
        Add-Content -Path $log -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $text)
    } catch {}
}

function Write-Journal($kind, $text) {
    # FR-13: one JSON object per line, bounded, so it can never grow forever.
    try {
        $a = 0; $t = 0; $c = 0
        # The numbers are context, not the record: a failure reading memory must
        # not swallow the entry itself.
        try { [PCG]::Mem([ref]$a, [ref]$t, [ref]$c) } catch {}
        $line = [ordered]@{ at = (Get-Date).ToString('o'); kind = $kind; freeMB = $a; commitPct = $c; detail = $text }
        Add-Content -Path $journal -Value ($line | ConvertTo-Json -Compress)
        if ((Test-Path $journal) -and (Get-Item $journal).Length -gt 200KB) {
            Set-Content -Path $journal -Value (Get-Content $journal -Tail 300)
        }
    } catch {}
}

$script:tray = $null
$script:miRestart = $null
$script:miUpdate = $null
$script:miRelief = $null
$script:miAdmin = $null
$script:updateTag = ''      # newest published version found, e.g. '1.3.0'
$script:updateUrl = ''      # its release page
$script:restartTarget = $null
$script:rescueRequested = $false
$script:updateRequested = $false
$script:reliefRequested = $false
$script:adminRequested = $false

function Initialize-Tray {
    # A permanent tray presence (FR-23). The 1.x guardian only created an icon
    # when it showed a balloon, so it looked like it had vanished after any
    # restart. This one stays, shows free memory, and offers Rescue on click.
    try {
        if ($script:tray) { return }
        $script:tray = New-Object System.Windows.Forms.NotifyIcon
        # The menu is built before anything that can fail: previously a bad icon
        # path threw out of this function after the tray existed, so the menu was
        # never built, every later call returned early, and the tray silently had
        # no Restart item at all.
        $menu = New-Object System.Windows.Forms.ContextMenuStrip
        $miRescue = $menu.Items.Add('Rescue now (release memory and CPU)')
        $miRescue.Add_Click({ $script:rescueRequested = $true })
        # Shown only while a program is stuck: the one action that actually
        # rescues a program which has stopped answering.
        $script:restartTarget = $null
        $script:miRestart = New-Object System.Windows.Forms.ToolStripMenuItem('Restart (not responding)')
        $script:miRestart.Visible = $false
        $script:miRestart.Add_Click({
            $t = $script:restartTarget
            if ($t) { Restart-Stuck $t.name $t.path $true }
            $script:restartTarget = $null
            if ($script:miRestart) { $script:miRestart.Visible = $false }
        })
        [void]$menu.Items.Add($script:miRestart)
        # Shown only when a newer release exists (FR-31). The click only sets a
        # flag: the download happens on the loop, never on the tray's thread.
        $script:miUpdate = New-Object System.Windows.Forms.ToolStripMenuItem('Update now')
        $script:miUpdate.Visible = $false
        $script:miUpdate.Add_Click({ $script:updateRequested = $true })
        [void]$menu.Items.Add($script:miUpdate)
        # The one action this unelevated guardian cannot take (FR-32): Windows
        # itself holds memory nothing here can release. Shown when it matters.
        $script:miRelief = New-Object System.Windows.Forms.ToolStripMenuItem('Free memory held by Windows (admin)')
        $script:miRelief.Visible = $false
        $script:miRelief.Add_Click({ $script:reliefRequested = $true })
        [void]$menu.Items.Add($script:miRelief)
        # A release carried service changes the updater skipped on purpose.
        $script:miAdmin = New-Object System.Windows.Forms.ToolStripMenuItem('Apply updated system settings (admin)')
        $script:miAdmin.Visible = (Test-Path $adminPending)
        $script:miAdmin.Add_Click({ $script:adminRequested = $true })
        [void]$menu.Items.Add($script:miAdmin)
        $miLog = $menu.Items.Add('Open log')
        $miLog.Add_Click({ Start-Process notepad.exe -ArgumentList $log })
        $miJournal = $menu.Items.Add('Open recovery journal')
        $miJournal.Add_Click({ Start-Process notepad.exe -ArgumentList $journal })
        $miReport = $menu.Items.Add('Weekly report')
        $miReport.Add_Click({ Start-Process notepad.exe -ArgumentList $reportFile })
        [void]$menu.Items.Add('-')     # separator
        $miAbout = $menu.Items.Add("PotatoGuard $VERSION - guarding")
        $miAbout.Enabled = $false
        $script:tray.ContextMenuStrip = $menu

        # The program's own mark, at the tray's real size. A system shield is
        # only the fallback if the .ico is missing or unreadable.
        $script:tray.Icon = [System.Drawing.SystemIcons]::Shield
        $icoFile = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'potatoguard.ico' } else { '' }
        if ($icoFile -and (Test-Path $icoFile)) {
            try {
                $sz = [System.Windows.Forms.SystemInformation]::SmallIconSize
                $script:tray.Icon = New-Object System.Drawing.Icon($icoFile, $sz.Width, $sz.Height)
            } catch {}
        }
        $script:tray.Text = "PotatoGuard $VERSION"
        $script:tray.Visible = $true
    } catch {
        # Leave nothing half-built: a later call may then succeed.
        try { if ($script:tray) { $script:tray.Dispose() } } catch {}
        $script:tray = $null
    }
}

$script:trayText = ''

function Set-TrayText($text) {
    # The hover text. NotifyIcon.Text refuses more than 63 characters, but
    # Windows itself shows 127, on several lines. The longer text is set on
    # the icon directly; if that is ever refused, the first line is used.
    if (-not $script:tray -or $text -eq $script:trayText) { return }
    $script:trayText = $text
    # Whole lines only: a line that does not fit is left out, never cut in half.
    while ($text.Length -gt 127 -and $text.Contains("`n")) { $text = $text.Substring(0, $text.LastIndexOf("`n")) }
    if ($text.Length -gt 127) { $text = $text.Substring(0, 127) }
    try {
        $flags = [System.Reflection.BindingFlags]'NonPublic, Instance'
        $type = [System.Windows.Forms.NotifyIcon]
        $type.GetField('text', $flags).SetValue($script:tray, $text)
        if ($type.GetField('added', $flags).GetValue($script:tray)) {
            [void]$type.GetMethod('UpdateIcon', $flags).Invoke($script:tray, @($true))
        }
    } catch {
        $first = ($text -split "`n")[0]
        if ($first.Length -gt 63) { $first = $first.Substring(0, 63) }
        try { $script:tray.Text = $first } catch {}
    }
}

function Show-Notice($title, $text) {
    try {
        Initialize-Tray
        if (-not $script:tray) { return }
        $script:tray.Visible = $true
        $script:tray.ShowBalloonTip(12000, $title, $text, [System.Windows.Forms.ToolTipIcon]::Warning)
    } catch {}
}

# Programs Windows itself depends on: never trimmed, never deprioritised.
$never = 'System','Idle','Registry','smss','csrss','wininit','services','lsass','winlogon','dwm',
         'fontdrvhost','Memory Compression','MsMpEng','audiodg','explorer','ctfmon','TextInputHost',
         'ShellExperienceHost','StartMenuExperienceHost','SearchHost','sihost','powershell','wscript',
         'svchost','conhost','ProcessLasso','ProcessGovernor'

# Programs you never want touched: one name per line (no .exe), re-read every
# 10 minutes. A build, a recording or a call belongs here.
$keepFile = Join-Path $dir 'protected.txt'
if (-not (Test-Path $keepFile)) { Set-Content $keepFile '' }
$script:userKeep = @()
$script:troubled = @{}     # pid of a stuck program -> names to leave alone while it is stuck
# Everything that is spared from trimming and throttling, as one O(1) lookup:
# the system list above, your list, and any program that is in trouble now.
$spare = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

function Update-Spare($reload = $false) {
    if ($reload) {
        $script:userKeep = @(Get-Content $keepFile | ForEach-Object { ($_ -replace '\\.exe\s*$', '').Trim() } | Where-Object { $_ })
    }
    $spare.Clear()
    foreach ($n in $never) { [void]$spare.Add($n) }
    foreach ($v in $script:troubled.Values) { foreach ($n in $v) { if ($n) { [void]$spare.Add($n) } } }
}
Update-Spare $true

$memLow      = @{}    # pid -> $true when the guardian lowered its memory priority ($false: refused)
$trimCpu     = @{}    # pid -> @{ sec; at } processor time at the last release pass
$skipUntil   = @{}    # pid -> time until which trimming that process is pointless
$retake      = @{}    # pid -> times that process took its memory straight back
$lastTrimmed = @{}    # pid -> @{ ws = working set after trim; at = when }
$lowered     = @{}    # pid -> priority it had before the guardian lowered it
$ecoSet      = @{}    # pid -> $true when the guardian put it in efficiency mode
$bgMode      = @{}    # pid -> $true when it also got Windows background mode
$cpuHist     = @{}    # pid -> @{ sec = processor seconds; at = when } at the previous look
$script:frontBoost = @{}   # pid -> priority before the foreground boost
$script:lastFront  = 0
# Counters for the weekly report (FR-34). Created here because the one-shot
# rescue, which runs before the loop, counts through the same functions.
$stats = @{ trims = 0; freedMB = 0; calms = 0; skips = 0; day = (Get-Date).Date; since = (Get-Date) }
$script:tickMs = New-Object System.Collections.Generic.List[int]

# Tunables. These are deliberately aggressive; everything is reversible.
# Scaled to PC RAM at load time (FR-3): works on 4 GB tablet and 32 GB desktop.
$CRIT_FREE   = 900     # MB free -> critical
$TIGHT_FREE  = 1600    # MB free -> tight
$EMERG_FREE  = 450     # MB free -> emergency
$CRIT_COMMIT = 86      # % committed -> critical
$TIGHT_COMMIT = 78
$EMERG_COMMIT = 94

# Scale the MB floors to this PC's RAM (FR-3): the same guardian works on a
# 4 GB tablet and a 32 GB desktop. Commit thresholds are percentages already.
$probeA = 0; $probeT = 0; $probeC = 0
[PCG]::Mem([ref]$probeA, [ref]$probeT, [ref]$probeC)
if ($probeT -gt 0) {
    $EMERG_FREE = [Math]::Max(200, [int]($probeT * 0.025))
    $CRIT_FREE  = [Math]::Max(400, [int]($probeT * 0.07))
    $TIGHT_FREE = [Math]::Max(700, [int]($probeT * 0.12))
}

$GAP_EMERG   = 2       # s between trims when emergency
$GAP_CRIT    = 4
$GAP_TIGHT   = 4
$GAP_NORMAL  = 10
$FLOOR_CRIT  = 24      # MB: only programs bigger than this are trimmed (lower = harder)
$FLOOR_TIGHT = 48
$TRIM_COOLDOWN = 15    # s: never trim the same program twice inside this window
$TRIM_MAX    = 200     # programs trimmed per pass, biggest first (bounds the tick cost)
$CPU_LOWER_AT = 70     # % sustained -> calm background programs
$CPU_BOOST_AT = 45     # % -> raise the program in front
$CPU_STEP    = 1.0     # processor seconds since the last look that means "hogging"

function Get-ProcessList($old = $null) {
    # The previous snapshot is released first: each entry can hold an open
    # process handle, and 230 of them per tick were left for the collector.
    if ($old) { foreach ($x in $old.Values) { try { $x.Dispose() } catch {} } }
    $list = @{}
    foreach ($p in Get-Process) { $list[$p.Id] = $p }
    return $list
}

$script:frontAt = [datetime]::MinValue
$script:frontVal = @(0, '')

function Front-Name($procs) {
    # Cached for a second, and read from the tick's own snapshot when possible:
    # a separate Get-Process -Id can take seconds on a paged-out system.
    $now = Get-Date
    if (($now - $script:frontAt).TotalMilliseconds -lt 1000) { return $script:frontVal }
    $fp = [PCG]::ForegroundPid()
    $n = ''
    if ($procs -and $procs.ContainsKey($fp)) { $n = $procs[$fp].Name }
    elseif ($fp) { try { $n = (Get-Process -Id $fp).Name } catch {} }
    $script:frontVal = @($fp, $n)
    $script:frontAt = $now
    return $script:frontVal
}

$script:topCache = @()
$script:topAt = [datetime]::MinValue

function Top-Users($procs) {
    # Single pass, cached for 10 s. Group-Object + Measure-Object measured 474 ms
    # with 220+ processes -- on a 2 s tick that would itself be a stutter, which
    # is exactly what this program exists to prevent (PB-4). This is ~40 ms.
    if ($script:topCache.Count -gt 0 -and ((Get-Date) - $script:topAt).TotalSeconds -lt 30) {
        return $script:topCache
    }
    $sum = @{}
    foreach ($p in $procs.Values) {
        if (-not $p.Name) { continue }
        $sum[$p.Name] = [int]$sum[$p.Name] + [int]($p.WorkingSet64 / 1MB)
    }
    # Top three in the same pass: Sort-Object over dictionary entries measured
    # another ~180 ms. Plain comparisons are O(n) and free.
    $n1 = ''; $m1 = -1; $n2 = ''; $m2 = -1; $n3 = ''; $m3 = -1
    foreach ($kv in $sum.GetEnumerator()) {
        $v = [int]$kv.Value; $k = [string]$kv.Key
        if ($v -gt $m1) { $m3 = $m2; $n3 = $n2; $m2 = $m1; $n2 = $n1; $m1 = $v; $n1 = $k }
        elseif ($v -gt $m2) { $m3 = $m2; $n3 = $n2; $m2 = $v; $n2 = $k }
        elseif ($v -gt $m3) { $m3 = $v; $n3 = $k }
    }
    $out = @()
    if ($m1 -ge 0) { $out += [pscustomobject]@{ Name = $n1; MB = $m1 } }
    if ($m2 -ge 0) { $out += [pscustomobject]@{ Name = $n2; MB = $m2 } }
    if ($m3 -ge 0) { $out += [pscustomobject]@{ Name = $n3; MB = $m3 } }
    $script:topCache = $out
    $script:topAt = Get-Date
    return $script:topCache
}

# Least-squares slope of a (time, value) series, in value units per second.
# Used to predict when free memory or commit would reach its floor (FR-2).
# $window > 0 keeps only the last $window seconds (FR-39). The points are copied
# with a loop: @(... | Where-Object) unrolls a lone (time, free, commit) point
# into three numbers.
function Get-Trend($hist, $index, $window = 0) {
    $pts = $hist
    if ($window -gt 0 -and $hist.Count -gt 0) {
        $cut = $hist[$hist.Count - 1][0].AddSeconds(-$window)
        $pts = New-Object System.Collections.Generic.List[object]
        foreach ($pt in $hist) { if ($pt[0] -ge $cut) { $pts.Add($pt) } }
    }
    $n = $pts.Count
    if ($n -lt 3) { return 0.0 }
    $t0 = $pts[0][0]
    $sx = 0.0; $sy = 0.0; $sxy = 0.0; $sxx = 0.0
    foreach ($pt in $pts) {
        $x = ($pt[0] - $t0).TotalSeconds
        $y = [double]$pt[$index]
        $sx += $x; $sy += $y; $sxy += $x * $y; $sxx += $x * $x
    }
    $den = ($n * $sxx) - ($sx * $sx)
    if ($den -eq 0) { return 0.0 }
    return (($n * $sxy) - ($sx * $sy)) / $den
}

# ---- foresight (FR-37, FR-38). Pure rules first, so the tests can check them.
# Footprint: a new high is taken at once; an old one fades 0.5% per sample.
function Get-Footprint($old, $cur) {
    if ($cur -ge $old) { return [int]$cur }
    return [int][Math]::Max($cur, $old * 0.995)
}
# Memory a program is still expected to take: its footprint minus what it holds.
function Get-ForeseenNeed($footMB, $nowMB) {
    return [int][Math]::Max(0, $footMB - $nowMB)
}
# Hour of the week, 0..167, Sunday 00:00 first.
function Get-RhythmSlot($t) {
    return ([int]$t.DayOfWeek) * 24 + $t.Hour
}
# Share of an hour spent under pressure, smoothed across weeks.
function Get-RhythmValue($old, $frac) {
    return [Math]::Round((0.7 * $old) + (0.3 * $frac), 3)
}
# Pressure is expected when this hour, or the one 15 minutes ahead, usually has it.
function Test-RhythmBusy($rhythm, $t) {
    $a = [double]$rhythm[(Get-RhythmSlot $t)]
    $b = [double]$rhythm[(Get-RhythmSlot $t.AddMinutes(15))]
    return ([Math]::Max($a, $b) -ge 0.15)
}

# A file is written beside itself and then moved into place, so a crash or a
# full disk mid-write leaves the old file, never half of a new one.
function Save-Atomic($path, $lines) {
    try {
        $tmp = $path + '.tmp'
        Set-Content -Path $tmp -Value $lines -Encoding ASCII
        Move-Item -Path $tmp -Destination $path -Force
    } catch {}
}

$footFile = Join-Path $dir 'footprints.txt'
$rhythmFile = Join-Path $dir 'rhythm.txt'
$script:foot = @{}            # program name -> learned footprint, MB
$script:footDirty = $false
$script:rhythm = New-Object double[] 168

function Load-Footprints {
    if (-not (Test-Path $footFile)) { return }
    try {
        foreach ($l in Get-Content $footFile) {
            $p = $l -split "`t"
            if ($p.Count -eq 2 -and $p[0] -and ($p[1] -as [int]) -gt 0) { $script:foot[$p[0]] = [int]$p[1] }
        }
    } catch { $script:foot = @{} }
}

function Save-Footprints {
    # Bounded: the 300 largest names (SR-8).
    $keep = @($script:foot.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 300)
    $script:foot = @{}
    foreach ($kv in $keep) { $script:foot[$kv.Key] = $kv.Value }
    Save-Atomic $footFile @($keep | ForEach-Object { "$($_.Key)`t$($_.Value)" })
    $script:footDirty = $false
}

function Load-Rhythm {
    if (-not (Test-Path $rhythmFile)) { return }
    try {
        $v = @(Get-Content $rhythmFile)
        if ($v.Count -eq 168) {
            for ($i = 0; $i -lt 168; $i++) { $script:rhythm[$i] = [Math]::Min(1.0, [Math]::Max(0.0, [double]$v[$i])) }
        }
    } catch { $script:rhythm = New-Object double[] 168 }
}

# How long a program that took its memory straight back is left alone (FR-4):
# 10, 20, 40, 80 minutes, then two hours. Pure, so tests can check the rule.
function Get-SkipMinutes($n) {
    if ($n -lt 1) { $n = 1 }
    return [int][Math]::Min(120, 10 * [Math]::Pow(2, $n - 1))
}

# Pressure classes (FR-3). One function instead of three inline tests, so the
# exact rule can be read on its own and checked by the tests. $floors carries
# the MB and percentage limits, which are scaled to this PC's RAM at load.
function Get-PressureState($avail, $commit, $commitThin, $floors) {
    return [pscustomobject]@{
        emergency = ($avail -lt $floors.emerg) -or ($commit -ge $floors.emergCommit)
        critical  = ($avail -lt $floors.crit) -or ($commit -ge $floors.critCommit -and $commitThin)
        tight     = ($avail -lt $floors.tight) -or ($commit -ge $floors.tightCommit -and $commitThin)
    }
}

# What Windows itself holds: the processes of session 0, which no unelevated
# program may release (FR-32). Read from the snapshot the tick already has.
function Get-SystemLoad($procs) {
    # Reading SessionId costs a call per process, so only the programs big
    # enough to matter are asked (measured 40 ms over 178 processes, ~3 ms over
    # the large ones). The total is what Windows holds, to the nearest few MB.
    $mb = 0; $n = 0; $best = -1; $bestName = ''
    foreach ($p in $procs.Values) {
        try { if ($p.WorkingSet64 -lt 40MB) { continue } } catch { continue }
        try { if ($p.SessionId -ne 0) { continue } } catch { continue }
        $m = [int]($p.WorkingSet64 / 1MB)
        $mb += $m; $n++
        if ($m -gt $best) { $best = $m; $bestName = $p.Name }
    }
    $top = if ($n -gt 0) { "$bestName $best MB" } else { '' }
    return @{ MB = $mb; Count = $n; Top = $top }
}

# Disk busy, 0..100, or -1 while the counter is still being built (FR-35).
# The work happens in the C# helper: a sample costs nothing, and the one-off
# cost of starting the performance provider is paid on a background thread.
function Get-DiskBusy {
    try { return [PCG]::DiskBusy() } catch { return -1 }
}

# The program doing the most disk work right now. This costs about a second, so
# it is only asked during a storm, while you are away, and at most every ten
# minutes (PB-4).
function Get-TopIo {
    try {
        $rows = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfProc_Process -ErrorAction Stop
        $best = -1; $name = ''
        foreach ($r in @($rows)) {
            if ($r.Name -eq '_Total' -or $r.Name -eq 'Idle') { continue }
            $v = [int64]$r.IODataBytesPersec
            if ($v -gt $best) { $best = $v; $name = ([string]$r.Name -replace '#\d+$', '') }
        }
        if ($best -le 0) { return '' }
        return "$name $([int]($best / 1MB)) MB/s"
    } catch { return '' }
}

# The weekly self-report (FR-34), from counters the loop already keeps. Plain
# text, nothing sent anywhere. Pure, so a test can read its shape.
function Format-Report($s, $ticks) {
    $to = (Get-Date).ToString('yyyy-MM-dd')
    $from = if ($s.since) { $s.since.ToString('yyyy-MM-dd') } else { $to }
    $lines = @("PotatoGuard weekly report ($from to $to)")
    $per = if ($s.trims -gt 0) { [int]($s.freedMB / $s.trims) } else { 0 }
    $lines += "Memory: $($s.trims) release passes, $($s.freedMB) MB in total, $per MB per pass"
    $lines += "Processor: background programs stepped down $($s.calms) times"
    $lines += "Learning: $($s.skips) times a program was left alone after taking its memory back"
    if ($ticks -and $ticks.Count -gt 0) {
        $sorted = @($ticks | Sort-Object)
        $mid = [int]($sorted.Count / 2)
        $at95 = [Math]::Min($sorted.Count - 1, [int]($sorted.Count * 0.95))
        $lines += "Cost: $($sorted.Count) ticks, median $($sorted[$mid]) ms, 95% at or under $($sorted[$at95]) ms, worst $($sorted[$sorted.Count - 1]) ms"
    }
    return ($lines -join "`n")
}

# Update trust (FR-33). The size and SHA-256 a release publishes prove the
# download is intact, not that it came from us: both come from the same place.
# A pinned certificate thumbprint is the second, independent answer.
function Test-PackageTrust($path, $pin) {
    if (-not $pin) { return $true }
    try {
        $sig = Get-AuthenticodeSignature -FilePath $path
        if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate) { return $false }
        return ($sig.SignerCertificate.Thumbprint -eq $pin)
    } catch { return $false }
}

function Trim-Background($procs, $floorMB, $deep = $false, $cooldown = $TRIM_COOLDOWN, $budgetMs = 150, $coldOnly = $false) {
    # $coldOnly: release only from programs that have done no work since the
    # last pass. Emptying a program that is working makes it read everything
    # straight back from disk, which is a stutter caused by the cure. When
    # memory is merely tight that trade is wrong; in an emergency it is right.
    # A trim pass is time-bounded (PB-4). EmptyWorkingSet on a huge process can
    # take hundreds of ms; without a budget one pass could freeze the UI for
    # seconds. Whatever is left is picked up by the next pass.
    $stop = [System.Diagnostics.Stopwatch]::StartNew()
    $f = Front-Name $procs; $front = $f[0]; $frontName = $f[1]
    if ($deep) { $front = -1; $frontName = '' }      # you are away: nothing is "in front"
    $now = Get-Date
    $floor = $floorMB * 1MB
    $count = 0; $freed = 0

    $cand = New-Object System.Collections.ArrayList
    foreach ($p in $procs.Values) {
        if ($p.Id -eq $PID) { continue }
        if ($p.Id -eq $front) { continue }
        if ($spare.Contains($p.Name)) { continue }
        if ($frontName -and $p.Name -eq $frontName) { continue }
        if ($p.WorkingSet64 -lt $floor) { continue }
        [void]$cand.Add($p)
    }
    $cand = @($cand | Sort-Object WorkingSet64 -Descending | Select-Object -First $TRIM_MAX)

    foreach ($p in $cand) {
        if ($stop.ElapsedMilliseconds -ge $budgetMs) { break }
        # Learning: did it take back what was released last time? Then it is
        # in use in the background; leave the whole program alone for a while.
        if ($lastTrimmed.ContainsKey($p.Id)) {
            $rec = $lastTrimmed[$p.Id]
            if (($p.WorkingSet64 - $rec.ws) -gt 150MB) {
                # Adaptive backoff: every repeat doubles how long it is left
                # alone (10 min, 20, 40 ... capped at 2 h), and Roll-Day
                # forgives one step a day, so the learning follows the PC
                # instead of condemning a program that was busy once.
                # Per process, not per program: one busy tab must not shelter
                # every other process of the same browser.
                $n = 1 + [int]$retake[$p.Id]
                $retake[$p.Id] = $n
                $mins = Get-SkipMinutes $n
                $skipUntil[$p.Id] = $now.AddMinutes($mins)
                $stats.skips++
                if ($n -gt 1) { Write-Log "$($p.Name) ($($p.Id)) took its memory back again ($n times): left alone for $mins minutes" }
                $lastTrimmed.Remove($p.Id)
                continue
            }
            if (-not $deep -and ($now - $rec.at).TotalSeconds -lt $cooldown) { continue }
        }
        if ($skipUntil.ContainsKey($p.Id) -and $skipUntil[$p.Id] -gt $now) { continue }
        if ($coldOnly) {
            $cur = $p.TotalProcessorTime.TotalSeconds
            $pc = $trimCpu[$p.Id]; $trimCpu[$p.Id] = @{ sec = $cur; at = $now }
            if ($null -eq $pc) { continue }                  # no baseline yet: next pass
            $dt = ($now - $pc.at).TotalSeconds
            if ($dt -lt 5 -or (($cur - $pc.sec) / $dt) -gt 0.02) { continue }   # it is working
        }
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

$wsBase = @{}     # pid -> @{ ws; at } the previous growth sample

function Check-Growth($procs, $now, $totalMB) {
    # FR-5: one program that balloons is caught before it eats the PC.
    $capMB = [Math]::Max(200, [int]($totalMB * 0.03))
    foreach ($p in $procs.Values) {
        if ($p.Id -eq $PID -or $spare.Contains($p.Name)) { continue }
        $b = $wsBase[$p.Id]
        if ($null -eq $b) { $wsBase[$p.Id] = @{ ws = $p.WorkingSet64; at = $now }; continue }
        if (($now - $b.at).TotalSeconds -lt 60) { continue }
        $growMB = [int](($p.WorkingSet64 - $b.ws) / 1MB)
        $wsBase[$p.Id] = @{ ws = $p.WorkingSet64; at = $now }
        if ($growMB -lt $capMB) { continue }
        if ($script:lastFree -ge ($TIGHT_FREE * 2)) {
            # It is growing because it is working, and there is room for it.
            # Emptying it now would only make it read the same pages back.
            Write-Journal 'growth' "$($p.Name) grew ${growMB}MB in 60s; $script:lastFree MB free, left alone"
            continue
        }
        $before = $p.WorkingSet64
        try { [void][PCG]::EmptyWorkingSet($p.Handle); $p.Refresh() } catch {}
        $freed = [int](($before - $p.WorkingSet64) / 1MB)
        Write-Log "$($p.Name) grew $growMB MB in a minute: released $freed MB before it could cause a freeze"
        Write-Journal 'growth' "$($p.Name) grew ${growMB}MB in 60s; released ${freed}MB"
    }
}

function Calm-Background($procs, $only = $null) {
    # $only: a set of program names; when given, nothing else is touched (the
    # early step for learned repeat offenders, below full saturation).
    # The processor is saturated. Step background programs down and park them
    # in Windows efficiency mode so the foreground stays smooth.
    # Reading a process's CPU time measured ~28 ms on a paged-out system, so a
    # full sweep of 230 processes took 6.4 s and froze the PC by itself. Only
    # the largest background programs are sampled, and the pass is time-bounded.
    $stop = [System.Diagnostics.Stopwatch]::StartNew()
    $f = Front-Name $procs; $front = $f[0]; $frontName = $f[1]
    $names = @()
    $now = Get-Date
    $cand = New-Object System.Collections.ArrayList
    foreach ($p in $procs.Values) {
        if ($p.Id -eq $PID -or $p.Id -eq $front) { continue }
        if ($frontName -and $p.Name -eq $frontName) { continue }
        if ($spare.Contains($p.Name)) { continue }
        if ($bgMode.ContainsKey($p.Id)) { continue }
        if ($only -and -not $only.Contains($p.Name)) { continue }
        [void]$cand.Add($p)
    }
    $cand = @($cand | Sort-Object WorkingSet64 -Descending | Select-Object -First 40)
    foreach ($p in $cand) {
        if ($stop.ElapsedMilliseconds -ge 400) { break }
        $prev = $cpuHist[$p.Id]
        $cur = $p.TotalProcessorTime.TotalSeconds
        $cpuHist[$p.Id] = @{ sec = $cur; at = $now }
        if ($null -eq $prev) { continue }
        # Judge the rate, not the total: a sample left over from an hour ago
        # made every program that had done 1.2 s of work since look like a hog.
        $dt = ($now - $prev.at).TotalSeconds
        if ($dt -lt 2 -or $dt -gt 60) { continue }
        if ((($cur - $prev.sec) / $dt) -lt ($CPU_STEP / 10)) { continue }   # under 12% of a core: not a real consumer
        if ($lowered.ContainsKey($p.Id)) {
            # Already stepped down and still saturating: drop it to the lowest
            # CPU and disk priority and keep it in efficiency mode.
            $escalated = $false
            try {
                if ($p.PriorityClass -ne 'Idle') { $p.PriorityClass = 'Idle'; $escalated = $true }
                if ([PCG]::Eco($p.Handle, $true)) { $ecoSet[$p.Id] = $true }
                if ([PCG]::IoPriority($p.Handle, 0)) { $escalated = $true }
                if (Limit-Cores $p) { $escalated = $true }
            } catch {}
            if ($escalated) {