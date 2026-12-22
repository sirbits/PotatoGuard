# PotatoGuard 1.9.6 - self-healing, maximum-aggression mode.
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
#     * Recovery journal: %ProgramData%\PCGuardian\recovery.log (JSON lines).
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
#       gets relief seconds before Windows calls it "not responding".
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
#
#   Windows' own load
#     * The programs Windows runs as SYSTEM (Defender, ClickToRun, services)
#       hold memory an unelevated program cannot release. The guardian measures
#       it, and offers one tray item that asks for administrator approval once
#       and releases what they hold. Nothing is closed, and it is never done
#       on its own.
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
#
# It never ends a program you are using and never changes a setting. The one
# exception is the Windows desktop (explorer.exe), restarted only after it has
# already stopped responding, because that is what rescues a frozen shell.
# Log: %ProgramData%\PCGuardian\guardian.log
# Recovery journal: %ProgramData%\PCGuardian\recovery.log
# Stop it for this session:  Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | ? CommandLine -match 'guardian.ps1' | % { Stop-Process -Id $_.ProcessId }
# Remove it for good:        Unregister-ScheduledTask -TaskName 'PC Guardian' -Confirm:$false

param([switch]$Rescue)          # one-shot rescue: relieve a lagging PC, then exit

# FR-58: an elevated PowerShell must not load modules from the user's own
# Documents, which any program running as the user can write.
$env:PSModulePath = (Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\Modules') + ';' + (Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules')

$VERSION = '1.9.6'
# When releases are signed, put the signing certificate's thumbprint here and a
# setup that is not signed by it is refused (FR-33). See tools\make-installer.ps1
# -CertThumbprint. Empty: releases are not signed, and the published size and
# SHA-256 of the download are the whole check.
$PINNED_THUMBPRINT = ''
$ErrorActionPreference = 'SilentlyContinue'
$dir = Join-Path $env:ProgramData 'PCGuardian'
$log = Join-Path $dir 'guardian.log'
$journal = Join-Path $dir 'recovery.log'
$hbFile = Join-Path $dir 'heartbeat.txt'
$updateSeenFile = Join-Path $dir 'update-seen.txt'
$manualFile = Join-Path $dir 'manual-updates'        # BL-1: present = updates wait for a click
$updatedFromFile = Join-Path $dir 'updated-from.txt' # BL-1: the version an automatic update replaced
$reportFile = Join-Path $dir 'report.txt'
$adminPending = Join-Path $dir 'admin-pending.txt'
# Written when the guardian switches the Bluetooth radio off, so uninstall can
# put it back on. It is the one change this program makes to the PC itself that
# would otherwise outlive it.
$btMarker = Join-Path $dir 'bt-off.txt'

# One resident guardian per user; rescue has its own lock so it also works
# while the guardian is running.
if ($Rescue) {
    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, 'PotatoGuardRescue', [ref]$created)
    if (-not $created) { exit }
} else {
    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, 'PCGuardianSingleInstance', [ref]$created)
    if (-not $created) { exit }
    # FR-55: say who is running, so an installer without our rights can tell
    # the new version from the old one, and clear any stale stop request.
    $script:startedAt = Get-Date
    $stopFile = Join-Path $dir 'stop.request'
    try { Set-Content -Path (Join-Path $dir 'running.txt') -Value "$PID $VERSION" -Encoding ascii } catch {}
    try { Remove-Item -LiteralPath $stopFile -Force -ErrorAction SilentlyContinue } catch {}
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
// FR-57: touchpad stall and burst watch. Raw input is a copy Windows posts to
// this thread on the side; unlike a hook it is never in the pointer's path.
public static class TouchWatch {
    [StructLayout(LayoutKind.Sequential)] struct RID { public ushort Page, Usage; public uint Flags; public IntPtr Target; }
    [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr h; public uint msg; public IntPtr w; public IntPtr l; public uint t; public int x; public int y; }
    [StructLayout(LayoutKind.Sequential)] struct PT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] struct RC { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential)] struct CI { public int cb; public int flags; public IntPtr cur; public PT pt; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateWindowEx(int ex, string cls, string name, int style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr p);
    [DllImport("user32.dll")] static extern bool RegisterRawInputDevices(RID[] d, uint n, uint size);
    [DllImport("user32.dll")] static extern uint GetRawInputData(IntPtr h, uint cmd, byte[] data, ref uint size, uint hsize);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern uint GetRawInputDeviceInfo(IntPtr dev, uint cmd, StringBuilder data, ref uint size);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
    [DllImport("user32.dll")] static extern IntPtr DispatchMessage(ref MSG m);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out PT p);
    [DllImport("user32.dll")] static extern bool GetCursorInfo(ref CI c);
    [DllImport("user32.dll")] static extern bool GetClipCursor(out RC r);
    [DllImport("user32.dll")] static extern int GetSystemMetrics(int i);
    static System.Threading.Thread thread;
    static readonly object gate = new object();
    static readonly Dictionary<IntPtr, string> names = new Dictionary<IntPtr, string>();
    static int stalls, bursts; static string lastDev = "";
    static PT lastPos; static int stallStart, acc; static bool stallCounted;
    static int lastRaw, burstStart, burstN; static bool burstCounted;
    public static volatile bool Running;
    public static bool Start() {
        if (thread != null) return Running;
        thread = new System.Threading.Thread(Loop); thread.IsBackground = true; thread.Start();
        for (int i = 0; i < 30 && !Running; i++) System.Threading.Thread.Sleep(100);
        return Running;
    }
    public static int[] Take() { lock (gate) { int[] r = new int[] { stalls, bursts }; stalls = 0; bursts = 0; return r; } }
    public static string LastDevice() { lock (gate) { return lastDev; } }
    static string Name(IntPtr dev) {
        string n; if (names.TryGetValue(dev, out n)) return n;
        uint size = 0; GetRawInputDeviceInfo(dev, 0x20000007, null, ref size);
        StringBuilder sb = new StringBuilder((int)size + 1); GetRawInputDeviceInfo(dev, 0x20000007, sb, ref size);
        n = sb.ToString(); names[dev] = n; return n;
    }
    static bool Free(PT p) {
        CI c = new CI(); c.cb = Marshal.SizeOf(typeof(CI));
        if (GetCursorInfo(ref c) && (c.flags & 1) == 0) return false;               // hidden
        int vx = GetSystemMetrics(76), vy = GetSystemMetrics(77), vw = GetSystemMetrics(78), vh = GetSystemMetrics(79);
        RC r; if (GetClipCursor(out r) && (r.R - r.L < vw || r.B - r.T < vh)) return false;   // confined
        if (p.X <= vx || p.Y <= vy || p.X >= vx + vw - 1 || p.Y >= vy + vh - 1) return false;  // against an edge
        return true;
    }
    static void Loop() {
        IntPtr wnd = CreateWindowEx(0, "STATIC", "PotatoGuardTouch", 0, 0, 0, 0, 0, new IntPtr(-3), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
        RID[] r = new RID[1]; r[0].Page = 1; r[0].Usage = 2; r[0].Flags = 0x100; r[0].Target = wnd;   // mice, even in the background
        Running = wnd != IntPtr.Zero && RegisterRawInputDevices(r, 1, (uint)Marshal.SizeOf(typeof(RID)));
        if (!Running) return;
        GetCursorPos(out lastPos);
        uint hs = (uint)(IntPtr.Size == 8 ? 24 : 16);
        MSG m;
        while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) {
            if (m.msg == 0xFF) {
                try {
                    uint sz = 0; GetRawInputData(m.l, 0x10000003, null, ref sz, hs);
                    byte[] b = new byte[sz];
                    if (sz >= hs + 20 && GetRawInputData(m.l, 0x10000003, b, ref sz, hs) == sz && BitConverter.ToInt32(b, 0) == 0) {
                        IntPtr dev = IntPtr.Size == 8 ? new IntPtr(BitConverter.ToInt64(b, 8)) : new IntPtr(BitConverter.ToInt32(b, 8));
                        int flags = BitConverter.ToUInt16(b, (int)hs);
                        int d = Math.Abs(BitConverter.ToInt32(b, (int)hs + 12)) + Math.Abs(BitConverter.ToInt32(b, (int)hs + 16));
                        if ((flags & 1) == 0 && d > 0) See(dev, d, Environment.TickCount);   // relative moves only
                    }
                } catch { }
            }
            DispatchMessage(ref m);
        }
    }
    static void See(IntPtr dev, int d, int now) {
        // burst: silence, then many reports at once
        if (now - lastRaw >= 500) { burstStart = now; burstN = 1; burstCounted = false; }
        else if (now - burstStart <= 50) {
            burstN++;
            if (burstN >= 12 && !burstCounted) { burstCounted = true; lock (gate) { bursts++; lastDev = Name(dev); } }
        }
        lastRaw = now;
        // stall: moving, pointer still
        PT p; GetCursorPos(out p);
        if (p.X != lastPos.X || p.Y != lastPos.Y) { lastPos = p; acc = 0; stallCounted = false; return; }
        if (acc == 0) stallStart = now;
        acc += d;
        if (!stallCounted && now - stallStart >= 1500 && acc >= 60 && Free(p)) {
            stallCounted = true; lock (gate) { stalls++; lastDev = Name(dev); }
        }
    }
}
'@
Add-Type -TypeDefinition $pcgSource -ReferencedAssemblies 'System.dll'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# ---- FR-43: pointer lag sensor ---------------------------------------------
# Windows stamps every mouse and touchpad event with the time it happened, then
# passes it through each low-level mouse hook before the pointer moves. This
# hook is installed last, so it is called first: the gap between that stamp
# and now is how long the pointer waited (behind a starved hook or a stalled
# input thread). The hook runs on its own thread at the top priority, does a
# subtraction and a few additions, and never blocks; Windows' own timeout and a
# re-hook every minute bound any risk. Touch and pen events are not counted.
# Turned off by a file named no-pointer-watch beside the log.
$pointerSource = @'
using System;
using System.Threading;
using System.Runtime.InteropServices;
public static class PointerWatch {
    delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr h; public uint msg; public IntPtr w; public IntPtr l; public uint t; public int x; public int y; }
    [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int id, HookProc fn, IntPtr mod, uint tid);
    [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
    [DllImport("user32.dll")] static extern IntPtr SetTimer(IntPtr h, IntPtr id, uint ms, IntPtr fn);
    [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string name);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentThread();
    [DllImport("kernel32.dll")] static extern bool SetThreadPriority(IntPtr t, int p);
    static HookProc proc;                     // kept alive: the hook calls it
    static IntPtr hook = IntPtr.Zero;
    static Thread thread;
    static readonly ManualResetEvent ready = new ManualResetEvent(false);
    static readonly object gate = new object();
    static int moves, slow, maxMs;
    static readonly IntPtr fake = Marshal.AllocHGlobal(32);
    public static volatile bool Running;
    public static bool IncludeInjected;       // tests only: SendInput events are injected
    public static bool Start() {
        if (thread != null) return Running;
        thread = new Thread(Loop); thread.IsBackground = true; thread.Start();
        ready.WaitOne(3000);
        return Running;
    }
    static IntPtr Hook() { return SetWindowsHookEx(14, proc, GetModuleHandle(null), 0); }   // WH_MOUSE_LL
    static void Loop() {
        SetThreadPriority(GetCurrentThread(), 15);                    // time critical
        proc = Callback;
        hook = Hook();
        Running = hook != IntPtr.Zero;
        ready.Set();
        if (!Running) return;
        SetTimer(IntPtr.Zero, IntPtr.Zero, 60000, IntPtr.Zero);
        MSG m;
        while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) {
            if (m.msg == 0x113) {             // WM_TIMER: re-hook, in case Windows dropped it
                IntPtr h = Hook();
                if (h != IntPtr.Zero) { UnhookWindowsHookEx(hook); hook = h; }
            }
        }
    }
    static IntPtr Callback(int code, IntPtr w, IntPtr l) {
        try {
            if (code >= 0 && (int)w == 0x200 && l != IntPtr.Zero) {         // WM_MOUSEMOVE
                int flags = Marshal.ReadInt32(l, 12);
                int time = Marshal.ReadInt32(l, 16);
                long extra = Marshal.ReadIntPtr(l, IntPtr.Size == 8 ? 24 : 20).ToInt64();
                bool touch = (extra & 0xFFFFFF00L) == 0xFF515700L;           // touch or pen
                if (!touch && ((flags & 1) == 0 || IncludeInjected)) {
                    int d = Environment.TickCount - time;
                    if (d < 0 || d > 600000) d = 0;
                    lock (gate) { moves++; if (d >= 100) slow++; if (d > maxMs) maxMs = d; }
                }
            }
        } catch { }
        return CallNextHookEx(IntPtr.Zero, code, w, l);
    }
    // moves, slow moves (100 ms+), worst wait in ms since the last call; resets.
    public static int[] Take() { lock (gate) { int[] r = { moves, slow, maxMs }; moves = 0; slow = 0; maxMs = 0; return r; } }
    public static int SlowSoFar() { lock (gate) { return slow; } }
    // Runs the hook's code path once, so it is back in memory after a trim.
    public static void Warm() {
        Marshal.WriteInt32(fake, 12, 1);                                   // injected
        Marshal.WriteIntPtr(fake, IntPtr.Size == 8 ? 24 : 20, (IntPtr)0xFF515700L);   // and marked as touch: never counted
        Callback(0, (IntPtr)0x200, fake);
    }
}
'@
$script:ptrWatch = $false
$script:ptrLagRun = 0
# BL-11: off by default. The hook sits in the path of every mouse move, and a
# busy .NET process (GC pauses, long ticks, self-trim) made the pointer lag.
if ((Test-Path (Join-Path $dir 'pointer-watch')) -and -not (Test-Path (Join-Path $dir 'no-pointer-watch'))) {
    try { Add-Type -TypeDefinition $pointerSource; $script:ptrWatch = [PointerWatch]::Start() } catch {}
}

# FR-58: an elevated guardian closes its own folder if anything left it open.
if (-not $Rescue -and ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $script:dirWasOpen = $false
    try {
        if (Test-GuardianDirOpen $dir) { $script:dirWasOpen = $true; [void](Protect-GuardianDir $dir) }
    } catch {}
}

# FR-57: start the raw-input touchpad watch (no hook; off with no-touchpad-revive).
if (-not $Rescue -and -not (Test-Path (Join-Path $dir 'no-touchpad-revive'))) {
    try { $script:touchWatch = [TouchWatch]::Start() } catch { $script:touchWatch = $false }
}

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
$script:balloonUpdate = $false   # FR-31: the balloon on screen is the update offer
$script:reliefRequested = $false
$script:adminRequested = $false

function Initialize-Tray {
    # A permanent tray presence (FR-23). The 1.x guardian only created an icon
    # when it showed a balloon, so it looked like it had vanished after any
    # restart. This one stays, shows free memory, and offers Rescue on click.
    try {
        if ($script:tray) { return }
        $script:tray = New-Object System.Windows.Forms.NotifyIcon
        # FR-31: one click on the update pop-up installs it. Like the menu item,
        # the click only sets a flag; the loop does the download.
        $script:tray.Add_BalloonTipClicked({ if ($script:balloonUpdate) { $script:updateRequested = $true; $script:balloonUpdate = $false } })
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
        # BL-1: new versions install by themselves while you are away (default).
        $script:miAuto = New-Object System.Windows.Forms.ToolStripMenuItem('Install updates automatically')
        $script:miAuto.Checked = -not (Test-Path $manualFile)
        $script:miAuto.Add_Click({
            if (Test-Path $manualFile) { Remove-Item -LiteralPath $manualFile -Force -ErrorAction SilentlyContinue; $script:miAuto.Checked = $true }
            else { Set-Content -Path $manualFile -Value 'updates wait for a click'; $script:miAuto.Checked = $false }
        })
        [void]$menu.Items.Add($script:miAuto)
        # FR-49: what the guardian has learned about this PC, and a way to forget it.
        $miLearned = $menu.Items.Add('What PotatoGuard learned')
        $miLearned.Add_Click({
            try { Set-Content -Path $learnedFile -Value (@("PotatoGuard $VERSION - what it learned about this PC") + (Get-BrainSummary)) -Encoding utf8 } catch {}
            Start-Process notepad.exe -ArgumentList $learnedFile
        })
        $miForget = $menu.Items.Add('Forget what was learned')
        $miForget.Add_Click({
            $script:brain = New-Brain
            $script:modelQueue.Clear(); $script:sigQueue.Clear(); $script:pendingFix.Clear()
            $script:lagAt = [datetime]::MinValue; $script:predictUntil = [datetime]::MinValue
            $script:modelAt = [datetime]::MinValue; $script:sigAt = [datetime]::MinValue
            $script:heldAt = @{}; $script:prevHeld = @{}
            $script:lastCause = ''; $script:lastCauseAt = [datetime]::MinValue; $script:lagP = 0.0
            Apply-Brain; Save-Brain
            Write-Log 'learning reset by the user: starting from nothing'
        })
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
        # Leave nothing half-built: a later call may then succeed. The menu items
        # go with the disposed tray, or Offer-Restart/Set-TrayText would keep
        # poking items that are no longer on any menu.
        try { if ($script:tray) { $script:tray.Dispose() } } catch {}
        $script:tray = $null
        $script:miRestart = $null
        $script:miUpdate = $null
        $script:miRelief = $null
        $script:miAdmin = $null
        $script:miAuto = $null
        $script:restartTarget = $null
        $script:trayText = ''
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

function Show-Notice($title, $text, $isUpdate = $false) {
    try {
        Initialize-Tray
        if (-not $script:tray) { return }
        $script:tray.Visible = $true
        $script:balloonUpdate = [bool]$isUpdate
        $icon = if ($isUpdate) { [System.Windows.Forms.ToolTipIcon]::Info } else { [System.Windows.Forms.ToolTipIcon]::Warning }
        $script:tray.ShowBalloonTip(30000, $title, $text, $icon)
    } catch {}
}

# Programs Windows itself depends on: never trimmed, never deprioritised.
$never = 'System','Idle','Registry','smss','csrss','wininit','services','lsass','winlogon','dwm',
         'fontdrvhost','Memory Compression','MsMpEng','audiodg','explorer','ctfmon','TextInputHost',
         'ShellExperienceHost','StartMenuExperienceHost','SearchHost','sihost','powershell','wscript',
         'svchost','conhost','ProcessLasso','ProcessGovernor',
         # FR-42: the pointer path. Touchpad, pen and HID drivers run in WUDFHost
         # and in the vendor helpers below; a trimmed or lowered one makes the
         # pointer lag, jump or vanish while touch still works.
         'WUDFHost','SynTPEnh','SynTPHelper','SynTPEnhService','ETDCtrl','ETDService','ETDTouch',
         'Apoint','ApMsgFwd','HidMonitorSvc','DellTPad','DellTouchpad','PenService',
         'TabTip','TouchpadService','LogiOptions','logioptionsplus_agent'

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
        $script:userKeep = @(Get-Content $keepFile | ForEach-Object { ($_ -replace '\.exe\s*$', '').Trim() } | Where-Object { $_ })
    }
    $spare.Clear()
    foreach ($n in $never) { [void]$spare.Add($n) }
    foreach ($n in $script:userKeep) { [void]$spare.Add($n) }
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
$TRIM_MAX    = 200      # programs trimmed per pass, biggest first (bounds the tick cost)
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
    # Single pass, cached for 30 s. Group-Object + Measure-Object measured 474 ms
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

# FR-53: did a program take back what was released from it? Regaining most
# of a release, however small, means it is in use: releasing it again only
# makes it read the same pages back from the disk. Pure, for the tests.
function Test-TookBack($freedMB, $regainMB) {
    if ($regainMB -ge 150) { return $true }
    return ($regainMB -ge 16) -and ($regainMB -ge 0.75 * [double]$freedMB)
}

# FR-54: is the release futile? $passes holds @{ at; freed; avail } for each
# release pass while memory was critical. Three minutes of releases that did
# not raise free memory by a quarter of what they released (and 150 MB) mean
# the programs need more than this PC has: releasing more is only churn.
function Get-ShortageVerdict($passes, $now, $since) {
    if ($null -eq $since -or ($now - $since).TotalSeconds -lt 180) { return $false }
    $win = @($passes | Where-Object { ($now - $_.at).TotalSeconds -le 180 })
    if ($win.Count -lt 4) { return $false }
    $freed = 0; foreach ($w in $win) { $freed += [int]$w.freed }
    if ($freed -lt 50) { return $false }
    $gain = [int]$win[-1].avail - [int]$win[0].avail
    return $gain -lt [Math]::Max(150, $freed * 0.25)
}

# FR-56: a program on the user's list yields to the pointer when it hogs the
# processor from the background. $share is its part of the whole processor
# (0..1). Pure, for the tests.
function Test-KeptYields($share, $cpu, $isFront) {
    return (-not $isFront) -and ($cpu -ge 85) -and ($share -ge 0.5)
}

# FR-57: touchpad revive. Pure rules first, for the tests.
# "\\?\HID#MSFT0001&Col02#5&3567a8c5&0&0001#{guid}" -> "HID\MSFT0001&COL02\5&3567A8C5&0&0001"
function ConvertFrom-RawDeviceName($name) {
    if (-not $name) { return '' }
    $n = $name -replace '^\\\\\?\\', '' -replace '#\{[^}]*\}$', ''
    return ($n -replace '#', '\').ToUpperInvariant()
}
# $events: @{ at; kind = 'stall' | 'burst' }; $restarts: times of earlier restarts.
function Test-TouchpadRestart($events, $restarts, $now) {
    $recent = @($events | Where-Object { ($now - $_.at).TotalSeconds -le 60 })
    $s = @($recent | Where-Object { $_.kind -eq 'stall' }).Count
    $b = @($recent | Where-Object { $_.kind -eq 'burst' }).Count
    if ($s -lt 2 -and $b -lt 3) { return 'none' }
    if (@($restarts | Where-Object { ($now - $_).TotalMinutes -lt 10 }).Count) { return 'wait' }
    if (@($restarts | Where-Object { ($now - $_).TotalMinutes -lt 60 }).Count -ge 3) { return 'give-up' }
    return 'restart'
}
$script:tpEvents = New-Object System.Collections.Generic.List[object]
$script:tpRestarts = New-Object System.Collections.Generic.List[datetime]
$script:tpDev = $null; $script:tpNoticeAt = [datetime]::MinValue; $script:tpNoAdminSaid = $false
function Find-Touchpad {
    if ($script:tpDev) { return $script:tpDev }
    $tp = Get-PnpDevice -PresentOnly -Class HIDClass -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match 'touch ?pad' } | Select-Object -First 1
    if (-not $tp) { return $null }
    $par = (Get-PnpDeviceProperty -InstanceId $tp.InstanceId -KeyName DEVPKEY_Device_Parent -ErrorAction SilentlyContinue).Data
    $script:tpDev = @{ id = $tp.InstanceId.ToUpperInvariant(); parent = $par }
    return $script:tpDev
}
function Restart-Touchpad($tp) {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        if (-not $script:tpNoAdminSaid) { $script:tpNoAdminSaid = $true; Write-Log 'touchpad froze, but restarting it needs administrator rights this guardian does not have' }
        return $false
    }
    $target = if ($tp.parent) { $tp.parent } else { $tp.id }
    $out = & pnputil.exe /restart-device "$target" 2>&1 | Out-String
    $ok = ($LASTEXITCODE -eq 0)
    if (-not $ok) {
        try { Disable-PnpDevice -InstanceId $target -Confirm:$false -ErrorAction Stop; Start-Sleep -Milliseconds 500; Enable-PnpDevice -InstanceId $target -Confirm:$false -ErrorAction Stop; $ok = $true } catch {}
    }
    return $ok
}
function Step-Touchpad($now) {
    $t = [TouchWatch]::Take()
    if ($t[0] -eq 0 -and $t[1] -eq 0 -and $script:tpEvents.Count -eq 0) { return }
    $tp = Find-Touchpad
    $fromTp = $tp -and ((ConvertFrom-RawDeviceName ([TouchWatch]::LastDevice())) -eq $tp.id)
    if ($fromTp) {
        for ($i = 0; $i -lt $t[0]; $i++) { $script:tpEvents.Add(@{ at = $now; kind = 'stall' }) }
        for ($i = 0; $i -lt $t[1]; $i++) { $script:tpEvents.Add(@{ at = $now; kind = 'burst' }) }
        if ($t[0] -or $t[1]) { Write-Log "touchpad: $($t[0]) stalls, $($t[1]) bursts (FR-57)" }
    }
    while ($script:tpEvents.Count -gt 0 -and ($now - $script:tpEvents[0].at).TotalSeconds -gt 60) { $script:tpEvents.RemoveAt(0) }
    $v = Test-TouchpadRestart $script:tpEvents $script:tpRestarts $now
    if ($v -eq 'restart') {
        $ok = Restart-Touchpad $tp
        if ($ok) {
            $script:tpRestarts.Add($now); $script:tpEvents.Clear()
            Write-Log "touchpad froze (pointer stuck while touch works): restarted $($tp.parent)"
            Write-Journal 'touchpad' "restarted $($tp.parent) after stalls/bursts"
        }
    } elseif ($v -eq 'give-up' -and ($now - $script:tpNoticeAt).TotalHours -ge 6) {
        $script:tpNoticeAt = $now
        Show-Notice 'The touchpad keeps freezing' 'PotatoGuard restarted it 3 times this hour. Update the touchpad driver from your PC maker, or clean and dry the touchpad.'
        Write-Journal 'touchpad' 'still freezing after 3 restarts in an hour: user told'
    }
    while ($script:tpRestarts.Count -gt 0 -and ($now - $script:tpRestarts[0]).TotalMinutes -gt 60) { $script:tpRestarts.RemoveAt(0) }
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
        if (-not $deep -and $script:favSet -and $script:favSet.Contains($p.Name)) { continue }   # FR-47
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
            if (Test-TookBack ([int]$rec.freed) ([int](($p.WorkingSet64 - $rec.ws) / 1MB))) {   # FR-53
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
                $lastTrimmed[$p.Id] = @{ ws = $p.WorkingSet64; at = $now; freed = [int](($before - $p.WorkingSet64) / 1MB) }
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

# ---- FR-42: the pointer always answers ------------------------------------
# A touchpad or mouse move passes through every low-level mouse hook before the
# pointer moves; touch input does not. A background program that holds such a
# hook and is starved (efficiency mode, off a core, at the bottom of the queue)
# makes the pointer lag, jump or vanish while the touch screen still works.
# While the user is at the PC and it is under strain, efficiency mode and core
# limits are lifted at once and none are set for the next 2 minutes.
$script:pointerSafeUntil = [datetime]::MinValue
$script:pointerLogAt = [datetime]::MinValue

function Test-PointerSafe { return (Get-Date) -lt $script:pointerSafeUntil }

# Pure decision, under test: idle seconds, tick lateness in ms, processor %.
function Test-PointerAtRisk($idleSec, $lateMs, $cpuPct, $cpuAt = 95) {
    if ($idleSec -gt 5) { return $false }          # nobody is moving the pointer
    return ($lateMs -ge 1500) -or ($cpuPct -ge $cpuAt)   # $cpuAt: learned, FR-44
}

# FR-43, pure, under test: 'none' (too few moves to judge), 'ok' or 'lag'.
function Get-PointerVerdict($moves, $slow, $maxMs) {
    if ($moves -lt 5) { return 'none' }
    if ($slow -ge 3 -and ($slow * 10) -ge $moves) { return 'lag' }   # 10%+ of moves 100 ms late
    if ($slow -ge 2 -and $maxMs -ge 500) { return 'lag' }            # the pointer froze
    return 'ok'
}

function Rescue-Pointer($procs, $why) {
    $script:pointerSafeUntil = (Get-Date).AddMinutes(2)
    $n = 0
    foreach ($id in @($affSet.Keys)) {
        $p = $null; if ($procs.ContainsKey($id)) { $p = $procs[$id] }
        Restore-Cores $id $p; $n++
    }
    foreach ($id in @($ecoSet.Keys) + @($throttled.Keys)) {
        if (-not $procs.ContainsKey($id)) { continue }
        try { if ([PCG]::Eco($procs[$id].Handle, $false)) { $n++ } } catch {}
    }
    $ecoSet.Clear()
    foreach ($id in @($throttled.Keys)) {
        if (-not $procs.ContainsKey($id)) { continue }
        try { if ("$($procs[$id].PriorityClass)" -eq 'Idle') { $procs[$id].PriorityClass = 'BelowNormal' } } catch {}
    }
    if ($n -gt 0 -and ((Get-Date) - $script:pointerLogAt).TotalSeconds -ge 60) {
        $script:pointerLogAt = Get-Date
        Write-Log "pointer rescue ($why): lifted efficiency mode and core limits on $n background programs so the mouse and touchpad answer"
    }
}

# ---- learning (BL-2..BL-7, FR-44..FR-49) -----------------------------------
# PotatoGuard learns from what you feel, not from guesses. Every tick while you
# are at the PC it notes the processor, free memory, who it is holding back and
# whether you felt lag (the measured pointer, the window in front, a stall).
# From that, in one small file (brain.json beside the log):
#   * FR-44 the processor and memory levels where lag starts on this PC become
#     its triggers, clamped to safe ranges;
#   * FR-45 every fix is scored by whether lag stopped within 10 s, and the
#     stronger fix is used first once it has proved itself;
#   * FR-46 programs that are followed by lag whenever they are held back are
#     held back gently from then on (never efficiency mode or off a core);
#   * FR-47 the programs you use most are treated as yours: never trimmed
#     except in an emergency, never held back hard;
#   * FR-48 the states that came before lag are remembered; when one returns,
#     room is made before the lag;
#   * FR-49 what it learned is written in plain words to learned.txt and the
#     weekly report.
# Every count fades 10% a day, so a lesson that stops being true is forgotten.
# Delete brain.json (or use the tray item) to start from nothing.
$brainFile = Join-Path $dir 'brain.json'
$learnedFile = Join-Path $dir 'learned.txt'
$TIGHT_FREE_BASE = $TIGHT_FREE
$script:cpuTrigger = 95
$script:gentle = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$script:favSet = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$script:lagAt = [datetime]::MinValue
$script:pendingFix = New-Object System.Collections.ArrayList
$script:sigQueue = New-Object 'System.Collections.Generic.Queue[object]'
$script:sigAt = [datetime]::MinValue
$script:predictUntil = [datetime]::MinValue
$script:predictLogAt = [datetime]::MinValue
$script:brainStats = @{ trims = 0; calms = 0 }

function New-Brain {
    return @{ cpuN = @(0.0) * 21; cpuL = @(0.0) * 21; freeN = @(0.0) * 41; freeL = @(0.0) * 41
              fix = @{}; blame = @{}; fav = @{}; sig = @{}; cause = @{}; w = @(0.0) * 8; wn = 0.0; day = (Get-Date).Date.ToString('yyyy-MM-dd') }
}

function ConvertTo-Table($o) {
    $h = @{}
    if ($o -is [System.Collections.IDictionary]) { foreach ($k in @($o.Keys)) { $h[$k] = $o[$k] } }
    elseif ($o -is [System.Management.Automation.PSCustomObject]) { foreach ($p in $o.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    return $h
}

# FR-52: one finite number from brain.json, or $null when the value is not one.
# A damaged entry is dropped at load; before this, one bad value threw inside
# Update-Brain on every tick and the learning step silently stopped for good.
function Get-BrainCount($v) {
    if ($null -eq $v -or $v -is [bool] -or $v -is [array]) { return $null }
    try {
        if ($v -is [string]) {
            $d = 0.0
            if (-not [double]::TryParse($v, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $null }
        } else {
            $d = [double]$v
        }
    } catch { return $null }
    if ([double]::IsNaN($d) -or [double]::IsInfinity($d)) { return $null }
    return $d
}

function Load-Brain {
    $b = New-Brain
    try {
        if (Test-Path $brainFile) {
            $j = Get-Content $brainFile -Raw | ConvertFrom-Json
            if ($null -eq $j -or $j -isnot [System.Management.Automation.PSCustomObject]) { throw 'learning file is not a JSON object' }
            foreach ($k in 'cpuN', 'cpuL', 'freeN', 'freeL', 'w') {
                $a = @()
                foreach ($v in @($j.$k)) {
                    $d = Get-BrainCount $v
                    if ($null -eq $d) { $a = @(); break }
                    $a += $d
                }
                if ($a.Count -eq $b[$k].Count) { $b[$k] = $a }
            }
            foreach ($k in 'fix', 'blame', 'sig') {
                $t = @{}
                $raw = ConvertTo-Table $j.$k
                $f1 = 'n'; $f2 = 'hit'
                if ($k -eq 'fix') { $f1 = 'ok'; $f2 = 'bad' } elseif ($k -eq 'blame') { $f1 = 'busy'; $f2 = 'lag' }
                foreach ($n in @($raw.Keys)) {
                    if (-not "$n") { continue }
                    $e = ConvertTo-Table $raw[$n]
                    $a = Get-BrainCount $e[$f1]; $c = Get-BrainCount $e[$f2]
                    if ($null -eq $a -or $null -eq $c) { continue }
                    $entry = @{}; $entry[$f1] = $a; $entry[$f2] = $c
                    $t["$n"] = $entry
                }
                $b[$k] = $t
            }
            foreach ($k in 'fav', 'cause') {
                $t = @{}
                $raw = ConvertTo-Table $j.$k
                foreach ($n in @($raw.Keys)) {
                    $d = Get-BrainCount $raw[$n]
                    if ($null -ne $d -and "$n") { $t["$n"] = $d }
                }
                $b[$k] = $t
            }
            $d = Get-BrainCount $j.wn
            if ($null -ne $d) { $b.wn = $d }
            if ($j.day) { $b.day = "$($j.day)" }
        }
    } catch {
        # A damaged file is kept aside for a look, and learning starts again.
        try { Move-Item -LiteralPath $brainFile -Destination ($brainFile + '.bad') -Force } catch {}
        try { Write-Log 'learning file was damaged: kept as brain.json.bad, starting from nothing' } catch {}
    }
    $script:brain = $b
}

function Save-Brain {
    # Write beside the file and swap it in: a crash mid-write then leaves the
    # last good brain.json instead of a cut-off one that Load-Brain discards.
    try {
        $tmp = $brainFile + '.tmp'
        $script:brain | ConvertTo-Json -Depth 4 -Compress | Set-Content -Path $tmp -Encoding utf8
        Move-Item -LiteralPath $tmp -Destination $brainFile -Force
    } catch {}
}

# ---- pure rules, under test ----
# FR-44: the lowest processor level (5% steps, from 60%) where a quarter or
# more of 8+ samples felt lag (1.9: was 20); the default when nothing is proven. 75..95.
function Get-LearnedCpuTrigger($n, $l, $default = 95) {
    for ($i = 12; $i -le 19; $i++) {
        if ($n[$i] -ge 8 -and ($l[$i] / $n[$i]) -ge 0.25) { return [math]::Max(75, [math]::Min($default, $i * 5)) }
    }
    return $default
}
# FR-44: the highest free-memory level (100 MB steps) where a quarter or more of
# 8+ samples felt lag becomes the "tight" level. Never below the default and
# never above 1.5 times it.
function Get-LearnedFreeTrigger($n, $l, $default) {
    for ($i = $n.Count - 1; $i -ge 0; $i--) {
        if ($n[$i] -ge 8 -and ($l[$i] / $n[$i]) -ge 0.25) {
            return [int][math]::Max($default, [math]::Min($default * 1.5, ($i + 1) * 100))
        }
    }
    return $default
}
# FR-45: chance a fix works, with one success and one failure assumed.
function Get-FixScore($ok, $bad) { return ([double]$ok + 1) / ([double]$ok + [double]$bad + 2) }
# FR-45: lift every limit at once when that has clearly worked better.
function Test-PreferLiftAll($pointer, $all) {
    if (-not $all -or ([double]$all.ok + [double]$all.bad) -lt 3) { return $false }
    $p = if ($pointer) { Get-FixScore $pointer.ok $pointer.bad } else { 0.5 }
    return (Get-FixScore $all.ok $all.bad) -ge ($p + 0.15)
}
# FR-46: how much more often lag follows while this program is held back than
# on average. 0 until 5 samples.
function Get-Blame($busy, $lag, $baseRate) {
    if ([double]$busy -lt 5) { return 0 }
    return ([double]$lag / [double]$busy) - $baseRate
}
# FR-47: the programs you keep in front: 15+ minutes (fading), top five.
function Get-Favourites($fav) {
    return @($fav.GetEnumerator() | Where-Object { [double]$_.Value -ge 900 } |
        Sort-Object { [double]$_.Value } -Descending | Select-Object -First 5 | ForEach-Object { $_.Key })
}
# FR-48: a state, coarse enough to recur: processor in 20% steps, free memory in
# 250 MB steps, and the program in front.
function Get-StateKey($cpu, $free, $front) {
    return "c$([math]::Min(4, [int][math]::Floor($cpu / 20)))-f$([math]::Min(8, [int][math]::Floor($free / 250)))-$front"
}
function Test-StateRisky($s) { return $s -and [double]$s.n -ge 5 -and ([double]$s.hit / [double]$s.n) -ge 0.5 }

# ---- learning step, once a tick ----
function Register-Fix($name) {
    [void]$script:pendingFix.Add(@{ name = $name; at = (Get-Date) })
}

# ---- FR-50: a small learning model -------------------------------------------
# Logistic regression, trained online one moment at a time (8 numbers, no
# library): from the processor, memory, commit, how many programs are held
# back, the hour and whether lag was just felt, the chance of lag in the next
# 30 s. Lag is rare, so a lag moment weighs 4 times a calm one.
function Get-LagFeatures($cpu, $freeFrac, $commit, $held, $hour, $recentLag) {
    $a = 2 * [math]::PI * $hour / 24
    return @(1.0, ($cpu / 100.0), (1.0 - [math]::Max(0, [math]::Min(1, $freeFrac))), ($commit / 100.0),
             [math]::Min(1.0, $held / 5.0), [math]::Sin($a), [math]::Cos($a), [double]$recentLag)
}
function Get-LagProbability($w, $x) {
    $z = 0.0; for ($i = 0; $i -lt $x.Count; $i++) { $z += [double]$w[$i] * [double]$x[$i] }
    $z = [math]::Max(-30, [math]::Min(30, $z))
    return 1.0 / (1.0 + [math]::Exp(-$z))
}
function Step-Model($w, $x, $y, $lr = 0.05) {
    $p = Get-LagProbability $w $x
    $g = ($p - $y) * $(if ($y -ge 1) { 4.0 } else { 1.0 })
    $n = @(0.0) * $w.Count
    for ($i = 0; $i -lt $w.Count; $i++) { $n[$i] = [double]$w[$i] - $lr * ($g * [double]$x[$i] + 0.001 * [double]$w[$i]) }
    return $n
}
# Acts only once it has seen 150 moments, and only on a 60% chance or more.
function Test-ModelWarns($wn, $p) { return [double]$wn -ge 150 -and $p -ge 0.6 }

# ---- FR-51: the program behind pointer lag ------------------------------------
# Pointer lag that starts within a minute of a program being held back points at
# that program: the newest one is named, blamed three times over, and held
# gently at once after the second time.
function Get-LikelyCause($heldAt, $now) {
    $best = $null; $bestAt = [datetime]::MinValue
    foreach ($k in $heldAt.Keys) {
        $t = $heldAt[$k]
        if (($now - $t).TotalSeconds -le 60 -and $t -gt $bestAt) { $best = $k; $bestAt = $t }
    }
    return $best
}

$script:modelQueue = New-Object 'System.Collections.Generic.Queue[object]'
$script:modelAt = [datetime]::MinValue
$script:heldAt = @{}
$script:prevHeld = @{}
$script:lastCause = ''                  # FR-51: cause named on the previous pointer lag
$script:lastCauseAt = [datetime]::MinValue
$script:lagP = 0.0

# $lagW: 0 none, 1 lag, 2 strong lag (a frozen pointer or a stall) counted twice.
# 1.9: present means input within 10 s (was 5); time in front counts within 60 s.
# Every tick runs the whole learning step: 1.9.3's 10 s throttle dropped lag
# events that landed between heavy ticks, so lagAt, fix scores and fav time
# went wrong. It is cheap without the throttle because the blame counters are
# updated in place instead of through a helper call (13 ms -> 0.6 ms per tick).
function Update-Brain($procs, $idleSec, $lagW, $ptrLag, $cpu, $free, $commit, $total, $frontName, $tickSec) {
    $b = $script:brain; $now = Get-Date
    $lagNow = $lagW -gt 0
    $present = $idleSec -le 10
    if ($lagNow) { $script:lagAt = $now }
    if (($now - $script:lagAt).TotalSeconds -le 5) {
        if ($stats.trims -gt $script:brainStats.trims) { Register-Fix 'release memory' }
        if ($stats.calms -gt $script:brainStats.calms) { Register-Fix 'step down background' }
    }
    $script:brainStats.trims = $stats.trims; $script:brainStats.calms = $stats.calms
    for ($i = $script:pendingFix.Count - 1; $i -ge 0; $i--) {
        $f = $script:pendingFix[$i]
        if (($now - $f.at).TotalSeconds -lt 10) { continue }
        $field = if ($script:lagAt -gt $f.at.AddSeconds(2)) { 'bad' } else { 'ok' }
        if (-not $b.fix.ContainsKey($f.name)) { $b.fix[$f.name] = @{ ok = 0.0; bad = 0.0 } }
        $b.fix[$f.name][$field] = [double]$b.fix[$f.name][$field] + 1
        $script:pendingFix.RemoveAt($i)
    }
    # who is held back now, and since when (FR-51)
    $held = @{}
    foreach ($m in $lowered, $throttled, $ecoSet, $affSet) {
        foreach ($id in $m.Keys) { if ($procs.ContainsKey($id) -and $procs[$id].Name) { $held[$procs[$id].Name] = $true } }
    }
    foreach ($n in $held.Keys) { if (-not $script:prevHeld.ContainsKey($n)) { $script:heldAt[$n] = $now } }
    foreach ($n in @($script:heldAt.Keys)) { if (-not $held.ContainsKey($n)) { $script:heldAt.Remove($n) } }
    $script:prevHeld = $held
    $explained = $false
    if ($ptrLag) {
        # FR-51: while a named cause is still held back, a repeat pointer lag
        # belongs to it. Removing it from heldAt on the first naming (1.9.5 and
        # earlier) made the next lag of the same hold name whichever other
        # program happened to be held next, a bystander.
        $c = $null
        if ($script:lastCause -and $held.ContainsKey($script:lastCause) -and ($now - $script:lastCauseAt).TotalSeconds -le 60) { $c = $script:lastCause }
        if (-not $c) { $c = Get-LikelyCause $script:heldAt $now }
        if ($c) {
            $explained = $true      # the lag has a named cause: bystanders are not blamed for it
            $script:lastCause = $c; $script:lastCauseAt = $now
            $b.cause[$c] = [double]$b.cause[$c] + 1
            if (-not $b.blame.ContainsKey($c)) { $b.blame[$c] = @{ busy = 0.0; lag = 0.0 } }
            $b.blame[$c].busy = [double]$b.blame[$c].busy + 3
            $b.blame[$c].lag = [double]$b.blame[$c].lag + 3
            $secs = [int]($now - $script:heldAt[$c]).TotalSeconds
            if ($secs -le 60) { Write-Log "pointer lag began $secs s after $c was held back: $c is the likely cause ($([int]$b.cause[$c]) times)" }
            else { Write-Log "pointer lag again while $c is still held back ($secs s after it started): $c is the likely cause ($([int]$b.cause[$c]) times)" }
            if ($b.cause[$c] -ge 2 -and -not $script:gentle.Contains($c)) {
                [void]$script:gentle.Add($c)
                Write-Log "learned: $c holds up the pointer when held back hard; it is held back gently from now on"
            }
        }
    }
    if ($frontName -and $idleSec -lt 60) { $b.fav[$frontName] = [double]$b.fav[$frontName] + $tickSec }
    # FR-50: features now; the label comes 30 s later
    $freeFrac = if ($total -gt 0) { $free / $total } else { 0.5 }
    # FR-50: "lag in the last minute" includes the tick the lag is felt on;
    # leaving that tick out taught the model the one moment it most needs.
    $recent = if (($now - $script:lagAt).TotalSeconds -le 60) { 1 } else { 0 }
    $x = Get-LagFeatures $cpu $freeFrac $commit $held.Count $now.Hour $recent
    $script:lagP = Get-LagProbability $b.w $x
    if ($lagNow) { foreach ($e in $script:modelQueue) { if (($now - $e.at).TotalSeconds -le 30) { $e.y = 1 } } }
    while ($script:modelQueue.Count -gt 0 -and ($now - $script:modelQueue.Peek().at).TotalSeconds -gt 30) {
        $e = $script:modelQueue.Dequeue()
        $b.w = Step-Model $b.w $e.x $e.y
        $b.wn = [double]$b.wn + 1
    }
    if (-not $present) { return }
    if (($now - $script:modelAt).TotalSeconds -ge 5) {
        $script:modelAt = $now
        $script:modelQueue.Enqueue(@{ at = $now; x = $x; y = $(if ($lagNow) { 1 } else { 0 }) })
    }
    # FR-44 (a strong lag counts twice)
    $ci = [math]::Min(20, [math]::Max(0, [int][math]::Floor($cpu / 5)))
    $fi = [math]::Min(40, [math]::Max(0, [int][math]::Floor($free / 100)))
    $wgt = [math]::Max(1, $lagW)
    $b.cpuN[$ci] += $wgt; $b.freeN[$fi] += $wgt
    if ($lagNow) { $b.cpuL[$ci] += $wgt; $b.freeL[$fi] += $wgt }
    if (-not $explained) {
        # In place, not through a helper: 20 held programs at 0.35 ms a call
        # was the whole 10 s throttle's reason to exist.
        foreach ($n in $held.Keys) {
            if (-not $b.blame.ContainsKey($n)) { $b.blame[$n] = @{ busy = 0.0; lag = 0.0 } }
            $bl = $b.blame[$n]
            $bl.busy = [double]$bl.busy + $wgt
            if ($lagNow) { $bl.lag = [double]$bl.lag + $wgt }
        }
    }
    # FR-48
    if ($lagNow) { foreach ($e in $script:sigQueue) { if (($now - $e.at).TotalSeconds -le 60) { $e.hit = $true } } }
    while ($script:sigQueue.Count -gt 0 -and ($now - $script:sigQueue.Peek().at).TotalSeconds -gt 60) {
        $e = $script:sigQueue.Dequeue()
        if (-not $b.sig.ContainsKey($e.key)) { $b.sig[$e.key] = @{ n = 0.0; hit = 0.0 } }
        $sg = $b.sig[$e.key]
        $sg.n = [double]$sg.n + 1
        if ($e.hit) { $sg.hit = [double]$sg.hit + 1 }
    }
    $key = Get-StateKey $cpu $free $frontName
    if (($now - $script:sigAt).TotalSeconds -ge 10) {
        $script:sigAt = $now
        $script:sigQueue.Enqueue(@{ at = $now; key = $key; hit = $lagNow })
    }
    $why = ''
    if (-not $lagNow -and (Test-StateRisky $b.sig[$key])) { $why = "lag usually follows this state ($key)" }
    elseif (-not $lagNow -and (Test-ModelWarns $b.wn $script:lagP)) { $why = "the model gives lag a $([int](100 * $script:lagP))% chance in the next 30 s" }
    if ($why) {
        if ($now -ge $script:predictUntil -and ($now - $script:predictLogAt).TotalMinutes -ge 5) {
            $script:predictLogAt = $now
            Write-Log "learned: $why; making room before it comes"
        }
        $script:predictUntil = $now.AddSeconds(30)
    }
}

# Every few minutes: turn the counts into the triggers and sets the loop uses.
function Apply-Brain {
    $b = $script:brain
    $script:cpuTrigger = Get-LearnedCpuTrigger $b.cpuN $b.cpuL 95
    $script:TIGHT_FREE = Get-LearnedFreeTrigger $b.freeN $b.freeL $TIGHT_FREE_BASE
    $sumN = 0.0; $sumL = 0.0
    for ($i = 0; $i -lt $b.cpuN.Count; $i++) { $sumN += $b.cpuN[$i]; $sumL += $b.cpuL[$i] }
    $base = if ($sumN -gt 0) { $sumL / $sumN } else { 0 }
    $script:gentle.Clear(); $script:favSet.Clear()
    foreach ($n in @($b.blame.Keys)) { if ((Get-Blame $b.blame[$n].busy $b.blame[$n].lag $base) -ge 0.2) { [void]$script:gentle.Add($n) } }
    foreach ($n in (Get-Favourites $b.fav)) { [void]$script:favSet.Add($n); [void]$script:gentle.Add($n) }
    foreach ($n in @($b.cause.Keys)) { if ([double]$b.cause[$n] -ge 2) { [void]$script:gentle.Add($n) } }   # FR-51
}

# Once a day every count fades 10%. Only visits keys that have non-trivial counts.
function Fade-Brain {
    $b = $script:brain
    foreach ($k in 'cpuN', 'cpuL', 'freeN', 'freeL') { $b[$k] = @($b[$k] | ForEach-Object { $_ * 0.9 }) }
    foreach ($t in $b.fix, $b.blame, $b.sig) {
        foreach ($n in @($t.Keys)) {
            $sum = 0.0
            foreach ($f in @($t[$n].Keys)) {
                $v = [double]$t[$n][$f] * 0.9
                $t[$n][$f] = $v
                $sum += $v
            }
            if ($sum -lt 1) { $t.Remove($n) }
        }
    }
    foreach ($n in @($b.fav.Keys)) { $v = [double]$b.fav[$n] * 0.9; if ($v -lt 60) { $b.fav.Remove($n) } else { $b.fav[$n] = $v } }
    foreach ($n in @($b.cause.Keys)) { $v = [double]$b.cause[$n] * 0.9; if ($v -lt 0.5) { $b.cause.Remove($n) } else { $b.cause[$n] = $v } }
    $b.day = (Get-Date).Date.ToString('yyyy-MM-dd')
}

# A program held back gently: never efficiency mode, never off a core.
function Test-Gentle($name) { return (Test-PointerSafe) -or ($name -and $script:gentle.Contains($name)) }

# FR-49: what was learned, in plain words.
function Get-BrainSummary {
    $b = $script:brain; $lines = @()
    $lines += if ($script:cpuTrigger -lt 95) { "Lag starts near $($script:cpuTrigger)% processor here, so the pointer is protected from there (default 95%)." } else { 'Processor: no lag level proven yet; the pointer is protected from 95%.' }
    $lines += if ($script:TIGHT_FREE -gt $TIGHT_FREE_BASE) { "Lag starts below about $($script:TIGHT_FREE) MB free here, so memory is freed from there (default $TIGHT_FREE_BASE MB)." } else { "Memory: freed from $TIGHT_FREE_BASE MB free (default; no earlier lag level proven)." }
    $fx = @($b.fix.GetEnumerator() | ForEach-Object { $t = [double]$_.Value.ok + [double]$_.Value.bad; if ($t -ge 3) { "$($_.Key) worked $([int](100 * [double]$_.Value.ok / $t))% of $([int]$t) times" } })
    if ($fx.Count) { $lines += 'Fixes: ' + ($fx -join '; ') + '.' }
    if ($script:gentle.Count) {
        # Favourites are held gently too (Apply-Brain adds them): list each
        # program once, under the reason it is actually held.
        $gentleOnly = @($script:gentle | Where-Object { -not $script:favSet.Contains($_) } | Sort-Object)
        if ($gentleOnly.Count) { $lines += 'Held back gently (lag followed when held hard): ' + ($gentleOnly -join ', ') + '.' }
    }
    if ($script:favSet.Count) { $lines += 'Treated as yours (held back gently, never trimmed except in an emergency): ' + (@($script:favSet | Sort-Object) -join ', ') + '.' }
    $cz = @($b.cause.GetEnumerator() | Sort-Object { [double]$_.Value } -Descending | Select-Object -First 3 | ForEach-Object { "$($_.Key) ($([math]::Round([double]$_.Value)) times)" })
    if ($cz.Count) { $lines += 'Named as the cause of pointer lag: ' + ($cz -join ', ') + '.' }
    $lines += if ([double]$b.wn -ge 150) { "Prediction model: trained on $([int]$b.wn) moments; it acts on a 60%+ chance of lag in the next 30 s (now $([int](100 * $script:lagP))%)." } else { "Prediction model: still learning ($([int]$b.wn) of 150 moments)." }
    $risky = @($b.sig.GetEnumerator() | Where-Object { Test-StateRisky $_.Value } | ForEach-Object { $_.Key })
    if ($risky.Count) { $lines += "States that come before lag, acted on early: $($risky.Count)." }
    $lines += 'Everything fades 10% a day. To start from nothing, use Forget what was learned in the tray menu.'
    return $lines
}

Load-Brain
Apply-Brain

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
                # FR-42: never the Idle priority class. A starved program that
                # holds a low-level mouse hook makes Windows wait on it for every
                # pointer move. BelowNormal still yields to the program in front.
                if ([PCG]::IoPriority($p.Handle, 0)) { $escalated = $true }
                if (-not (Test-Gentle $p.Name)) {                  # FR-46/47: gentle programs too
                    if ([PCG]::Eco($p.Handle, $true)) { $ecoSet[$p.Id] = $true }
                    if (Limit-Cores $p) { $escalated = $true }
                }
            } catch {}
            if ($escalated) {
                $bgMode[$p.Id] = $true; $names += $p.Name
                Write-Log "$($p.Name) kept saturating the processor in the background: lowest disk priority, kept off the first core"
            }
            continue
        }
        try {
            $done = $false
            if ($p.PriorityClass -eq 'Normal') {
                $lowered[$p.Id] = 'Normal'
                $p.PriorityClass = 'BelowNormal'
                $done = $true
            }
            if (-not (Test-Gentle $p.Name) -and [PCG]::Eco($p.Handle, $true)) { $ecoSet[$p.Id] = $true; $done = $true }
            if ($done) { $names += $p.Name }
        } catch {}
    }
    $names = @($names | Select-Object -Unique)
    Note-Offence $names
    return $names
}

function Restore-Priorities($procs) {
    $n = 0
    foreach ($id in @($affSet.Keys)) {
        $p = $null
        if ($procs.ContainsKey($id)) { $p = $procs[$id] }
        Restore-Cores $id $p
    }
    # Restore disk priority first, so the recorded priority is the last word.
    foreach ($id in @($bgMode.Keys)) {
        $p = $null
        if ($procs.ContainsKey($id)) { $p = $procs[$id] } else { try { $p = Get-Process -Id $id -ErrorAction Stop } catch {} }
        if ($p) { try { [void][PCG]::IoPriority($p.Handle, 2) } catch {} }
        $bgMode.Remove($id)
    }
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

# ---- a processor core kept clear for the program in front -----------------
# On a 4-core PC a background program that will not calm down is kept off the
# first core (where Windows also does its own interrupt work), so whatever you
# are using always has somewhere to run. Undone with the other limits.
$affSet = @{}        # pid -> the cores it was allowed before
$script:bgMask = [long]0
$coreCount = [Environment]::ProcessorCount
if ($coreCount -ge 3 -and $coreCount -le 32) { $script:bgMask = (([long]1 -shl $coreCount) - 1) -band (-bnot [long]1) }

# FR-56: lower (BelowNormal only) a protected program that holds half the
# processor from the background while the PC is saturated; restore it at once
# when it comes to the front, calms down, or the PC has room again.
$script:keptLow = @{}      # pid -> @{ name; prio } lowered under FR-56
$script:keptCpu = @{}      # pid -> @{ sec; at; hits }
$script:keptAt = [datetime]::MinValue
function Step-KeptYield($procs, $cpu, $now) {
    if (-not $script:userKeep -or ($now - $script:keptAt).TotalSeconds -lt 5) { return }
    if ($cpu -lt 85 -and $script:keptLow.Count -eq 0) { $script:keptCpu.Clear(); return }
    $script:keptAt = $now
    $frontId = (Front-Name $procs)[0]
    $neverSet = @{}; foreach ($n in $never) { $neverSet[$n] = $true }
    foreach ($p in $procs.Values) {
        if (-not $p.Name -or $neverSet.ContainsKey($p.Name) -or -not ($script:userKeep -contains $p.Name)) { continue }
        $sec = 0.0; try { $sec = $p.TotalProcessorTime.TotalSeconds } catch { continue }
        $old = $script:keptCpu[$p.Id]
        $script:keptCpu[$p.Id] = @{ sec = $sec; at = $now; hits = $(if ($old) { $old.hits } else { 0 }) }
        if (-not $old) { continue }
        $dt = ($now - $old.at).TotalSeconds; if ($dt -le 0) { continue }
        $share = ($sec - $old.sec) / $dt / $coreCount
        $isFront = ($p.Id -eq $frontId)
        if ($script:keptLow.ContainsKey($p.Id)) {
            if ($isFront -or $share -lt 0.25 -or $cpu -le 60) {
                try { $p.PriorityClass = $script:keptLow[$p.Id].prio } catch {}
                $script:keptLow.Remove($p.Id)
                Write-Log "$($p.Name) priority restored (FR-56)"
            }
            continue
        }
        if (Test-KeptYields $share $cpu $isFront) {
            $script:keptCpu[$p.Id].hits = $old.hits + 1
            if ($script:keptCpu[$p.Id].hits -lt 2) { continue }
            try {
                $prio = $p.PriorityClass
                if ($prio -in 'Normal', 'AboveNormal', 'High') {
                    $p.PriorityClass = 'BelowNormal'
                    $script:keptLow[$p.Id] = @{ name = $p.Name; prio = $prio }
                    Write-Log ("$($p.Name) ($($p.Id)) is on your list but held {0}% of the processor in the background: lowered to BelowNormal so the pointer answers (FR-56)" -f [int](100 * $share))
                    Write-Journal 'kept-yield' ("$($p.Name) {0}% of the processor at $cpu%" -f [int](100 * $share))
                }
            } catch {}
        } else { $script:keptCpu[$p.Id].hits = 0 }
    }
    foreach ($id in @($script:keptLow.Keys)) { if (-not $procs.ContainsKey($id)) { $script:keptLow.Remove($id) } }
    foreach ($id in @($script:keptCpu.Keys)) { if (-not $procs.ContainsKey($id)) { $script:keptCpu.Remove($id) } }
}

function Limit-Cores($p) {
    if (-not $script:bgMask -or $affSet.ContainsKey($p.Id)) { return $false }
    try {
        $orig = $p.ProcessorAffinity.ToInt64()
        $new = $orig -band $script:bgMask
        if ($new -eq 0 -or $new -eq $orig) { return $false }
        $p.ProcessorAffinity = [IntPtr]$new
        $affSet[$p.Id] = $orig
        return $true
    } catch { return $false }
}

function Restore-Cores($id, $p) {
    if (-not $affSet.ContainsKey($id)) { return }
    if ($p) { try { $p.ProcessorAffinity = [IntPtr]$affSet[$id] } catch {} }
    $affSet.Remove($id)
}

# ---- learning: programs that keep saturating the processor ----------------
# A program stepped down three times is remembered (names only, in
# learned-hogs.txt beside the log; delete the file to forget). While one of
# them is busy in the background it is stepped down at 70% processor instead
# of 88%, before the PC is saturated.
$hogFile = Join-Path $dir 'learned-hogs.txt'
$script:offence = @{}
$hogs = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
if (Test-Path $hogFile) { foreach ($n in @(Get-Content $hogFile | Select-Object -First 40)) { if ($n -and $n.Trim()) { [void]$hogs.Add($n.Trim()) } } }

function Note-Offence($names) {
    foreach ($n in $names) {
        if (-not $n -or $hogs.Contains($n)) { continue }
        $script:offence[$n] = 1 + [int]$script:offence[$n]
        if ($script:offence[$n] -ge 3 -and $hogs.Count -lt 40) {
            [void]$hogs.Add($n)
            try { Set-Content -Path $hogFile -Value @($hogs) } catch {}
            Write-Log "$n keeps saturating the processor in the background: it will be stepped down earlier from now on"
        }
    }
}

function Release-Program($name, $procs) {
    # Give one program back everything the guardian took from it: priority,
    # efficiency mode, disk priority, memory priority. Used the moment a
    # program comes to the front, and for a stuck program and whatever it is
    # waiting for. A limit left on the program you are now using, or on the one
    # holding something it needs, is how a guard turns into the cause.
    if (-not $name) { return 0 }
    if (($lowered.Count + $ecoSet.Count + $bgMode.Count + $throttled.Count + $memLow.Count + $affSet.Count) -eq 0) { return 0 }
    $ids = @{}
    foreach ($m in $lowered, $ecoSet, $bgMode, $throttled, $memLow, $affSet) { foreach ($k in $m.Keys) { $ids[$k] = $true } }
    $n = 0
    foreach ($id in @($ids.Keys)) {
        if (-not $procs.ContainsKey($id)) { continue }
        $p = $procs[$id]
        if ($p.Name -ne $name) { continue }
        $any = $false
        try {
            if ($affSet.ContainsKey($id)) { Restore-Cores $id $p; $any = $true }
            if ($bgMode.ContainsKey($id)) { [void][PCG]::IoPriority($p.Handle, 2); $bgMode.Remove($id); $any = $true }
            if ($throttled.ContainsKey($id)) {
                $p.PriorityClass = $throttled[$id]; [void][PCG]::Eco($p.Handle, $false)
                $throttled.Remove($id); $runCount.Remove($id); $any = $true
            }
            if ($lowered.ContainsKey($id)) { $p.PriorityClass = $lowered[$id]; $lowered.Remove($id); $any = $true }
            if ($ecoSet.ContainsKey($id)) { [void][PCG]::Eco($p.Handle, $false); $ecoSet.Remove($id); $any = $true }
            if ($memLow.ContainsKey($id)) {
                if ($memLow[$id]) { [void][PCG]::MemPriority($p.Handle, 5); $any = $true }
                $memLow.Remove($id)
            }
        } catch {}
        if ($any) { $n++ }
    }
    return $n
}

function Lower-MemPriority($procs, $all = $false) {
    # Prevention, not cure: tell Windows which programs' memory to reuse first.
    # Its own memory manager then takes the oldest pages of background
    # programs, and the program in front keeps what it is using. Nothing is
    # emptied, so nothing has to be read back.
    $f = Front-Name $procs; $front = $f[0]; $frontName = $f[1]
    $cand = New-Object System.Collections.ArrayList
    foreach ($p in $procs.Values) {
        if ($p.WorkingSet64 -lt 60MB) { continue }
        if ($memLow.ContainsKey($p.Id) -or $p.Id -eq $PID -or $p.Id -eq $front) { continue }
        if ($spare.Contains($p.Name) -or ($frontName -and $p.Name -eq $frontName)) { continue }
        [void]$cand.Add($p)
    }
    # Biggest first: those are the pages worth telling Windows to reuse. The
    # cap used to fall on whichever programs the process order happened to
    # reach, so the real memory holders could keep normal priority. Under
    # critical pressure every background program gets the hint, not only the
    # largest, because the whole of free memory is then at stake.
    $cand = @($cand | Sort-Object WorkingSet64 -Descending)
    if (-not $all) { $cand = @($cand | Select-Object -First 32) }
    foreach ($p in $cand) {
        $ok = $false
        try { $ok = [PCG]::MemPriority($p.Handle, 2) } catch {}
        $memLow[$p.Id] = [bool]$ok          # a refusal is remembered, not retried every pass
    }
}

function Restore-MemPriority($procs) {
    foreach ($id in @($memLow.Keys)) {
        if ($memLow[$id] -and $procs.ContainsKey($id)) { try { [void][PCG]::MemPriority($procs[$id].Handle, 5) } catch {} }
        $memLow.Remove($id)
    }
}

# ---- things that should not run unless you are using them ---------------
# helper program -> the programs that mean "it is in use"
$idleHelpers = @{
    'AdobeCollabSync' = @('Acrobat', 'AcroRd32', 'AcroCEF', 'AdobeAcrobat')
    'armsvc'          = @('Acrobat', 'AcroRd32', 'AdobeARM')
    'AdobeARM'        = @('Acrobat', 'AcroRd32')
    'AcroTray'        = @('Acrobat', 'AcroRd32')
    'GoogleCrashHandler'   = @('chrome')
    'GoogleCrashHandler64' = @('chrome')
}

# Your own additions, one per line, in idle-helpers.txt beside the log:
#   helper = program, program     closed while none of those programs is open
#   helper                        closed whenever it sits idle in the background
# The built-in list is short on purpose: only helpers that do nothing useful
# once their program is closed.
$helperFile = Join-Path $dir 'idle-helpers.txt'
if (-not (Test-Path $helperFile)) {
    Set-Content $helperFile '# helper = program, program   (closed while none of those programs is open)', '# helper                      (closed whenever it sits idle in the background)'
}
$script:userHelpers = @{}
$helperCpu = @{}     # pid -> processor seconds at the previous look

function Load-Helpers {
    $h = @{}
    foreach ($line in @(Get-Content $helperFile)) {
        $line = "$line".Trim()
        if (-not $line -or $line.StartsWith('#')) { continue }
        $parts = $line.Split('=', 2)
        $name = ($parts[0] -replace '\.exe\s*$', '').Trim()
        if (-not $name) { continue }
        $owners = @()
        if ($parts.Count -gt 1) { $owners = @($parts[1].Split(',') | ForEach-Object { ($_ -replace '\.exe\s*$', '').Trim() } | Where-Object { $_ }) }
        $h[$name] = $owners
    }
    $script:userHelpers = $h
}
Load-Helpers

function Close-IdleHelpers($procs) {
    # A helper is closed only when all of this is true: its program is not
    # open, it is not on a spared list, it has no window, and it has done no
    # work since the last look a minute ago. The last test is what keeps an
    # updater from being closed in the middle of an update.
    $closed = @()
    $all = @{}
    foreach ($k in $idleHelpers.Keys) { $all[$k] = $idleHelpers[$k] }
    foreach ($k in $script:userHelpers.Keys) { $all[$k] = $script:userHelpers[$k] }
    $running = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $procs.Values) { if ($p.Name) { [void]$running.Add($p.Name) } }
    $f = Front-Name $procs
    $seen = @{}
    foreach ($p in $procs.Values) {
        if (-not $p.Name -or -not $all.ContainsKey($p.Name)) { continue }
        if ($p.Id -eq $PID -or $spare.Contains($p.Name) -or $p.Name -eq $f[1]) { continue }
        $inUse = $false
        foreach ($owner in $all[$p.Name]) { if ($running.Contains($owner)) { $inUse = $true; break } }
        if ($inUse) { continue }
        $seen[$p.Id] = $true
        $cur = $p.TotalProcessorTime.TotalSeconds
        $prev = $helperCpu[$p.Id]; $helperCpu[$p.Id] = $cur
        if ($null -eq $cur -or $null -eq $prev -or ($cur - $prev) -gt 0.5) { continue }   # first sight, unreadable, or busy
        try { if ($p.MainWindowHandle -ne [IntPtr]::Zero) { continue } } catch { continue }
        try { $p.Kill(); $closed += $p.Name } catch {}
    }
    foreach ($id in @($helperCpu.Keys)) { if (-not $seen.ContainsKey($id)) { $helperCpu.Remove($id) } }
    return @($closed | Select-Object -Unique)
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
# Stagger the expensive periodic checks from startup instead of all at once.
$lastBt = Get-Date
$lastHelpers = Get-Date

# ---- frozen windows -------------------------------------------------------
$hungSince = @{}     # pid -> when it was first seen not responding
$hungTold = @{}      # pid -> notice already shown
$hungRestarted = @{} # pid -> restart already attempted
$hungMiss = @{}      # pid -> ticks in a row it was not seen hung
$script:hangLogged = @{}  # pid -> when it was last written to the log
$script:lastFree = 0     # free MB at the last memory read, for hang logs
$script:lastCommit = 0   # commit % at the last memory read
$boosted = @{}       # pid -> priority before the guardian raised it

# Nothing is restarted without a click: even Task Manager can be in the middle
# of something, and ending any program can lose unsaved work.

function Restart-Stuck($name, $path, $gentle = $false) {
    # Once a program has stopped answering, raising its priority or freeing
    # memory does nothing for it: it is blocked, not busy. Closing it and
    # starting it again is the last resort, never the first step.
    $before = @(Get-Process -Name $name -ErrorAction SilentlyContinue)
    # PB-7: IsHungAppWindow answers at once; Process.Responding can block for seconds.
    $stuck = @($before | Where-Object { $_.MainWindowHandle -ne 0 -and [PCG]::IsHungAppWindow($_.MainWindowHandle) })
    if ($stuck.Count -eq 0) { return }
    if ($gentle) {
        # You asked for this restart, so give the program a chance to exit
        # properly (and to offer to save) before anything is forced.
        foreach ($s in $stuck) { try { [void]$s.CloseMainWindow() } catch {} }
        Start-Sleep -Seconds 3
        $stillStuck = @(Get-Process -Name $name -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 -and [PCG]::IsHungAppWindow($_.MainWindowHandle) })
        if ($stillStuck.Count -eq 0) {
            Write-Log "$name answered the close request and was left running"
            return
        }
    }
    foreach ($s in $stuck) { try { $s.Kill() } catch {} }
    Start-Sleep -Milliseconds 800
    $after = @(Get-Process -Name $name -ErrorAction SilentlyContinue)
    if ($after.Count -ge $before.Count) {
        # It refused to close, which happens when the program runs with more
        # rights than the guardian (Task Manager opened as administrator).
        # Do not start a second copy on top of it: that leaves two windows and
        # rescues nothing.
        Write-Log "$name has stopped responding and could not be closed (it runs with higher rights); you have been asked to close it"
        Write-Journal 'hang-blocked' "$name unresponsive; the guardian was not allowed to close it"
        Show-Notice "$name is not responding" "It is running with more rights than PotatoGuard, so it cannot be closed for you. End it from its own window, or restart the PC."
        return
    }
    try {
        if ($path -and (Test-Path $path)) { Start-Process -FilePath $path }
        else { Start-Process -FilePath $name }
        Write-Log "$name had stopped responding: closed it and started it again"
        Write-Journal 'hang-restart' "$name did not respond for 60 s; restarted it"
        Show-Notice "$name was restarted" "$name had stopped responding, so PotatoGuard closed it and opened it again."
    } catch {
        Write-Log "$name has stopped responding and could not be started again (try closing it yourself)"
    }
}

function Offer-Restart($name, $path) {
    # Put the rescue where it can be used in one click, and say so once.
    try {
        Initialize-Tray
        if (-not $script:miRestart) { return }
        $script:restartTarget = @{ name = $name; path = $path }
        $script:miRestart.Text = "Restart $name (not responding)"
        $script:miRestart.Visible = $true
        Set-TrayText "PotatoGuard: $name is not responding`nRight-click for Restart"
    } catch {}
}

function Clear-Eco($pidValue, $procs) {
    if (-not $ecoSet.ContainsKey($pidValue)) { return }
    $p = $null
    if ($procs.ContainsKey($pidValue)) { $p = $procs[$pidValue] } else { try { $p = Get-Process -Id $pidValue -ErrorAction Stop } catch {} }
    if ($p) { try { [void][PCG]::Eco($p.Handle, $false) } catch {} }
    $ecoSet.Remove($pidValue)
}

$hungHelped = @{}    # pid -> the rescue below already ran for this hang
$hungWhy = @{}       # pid -> what it was found to be waiting for
$script:hangCalm = [datetime]::MinValue   # until 30 s after this, background CPU is calmed early
$script:lastCpu = 0

function Help-Stuck($p, $tid, $procs) {
    # A rescue that closes nothing. A program stops answering for a reason, and
    # the reason decides what helps: it is waiting for another program, it is
    # busy, it is waiting for its memory or a disk, or it has deadlocked. So
    # find the reason first, then remove whatever stands in its way. Returns
    # @(reason, what was done).
    $did = New-Object System.Collections.ArrayList
    $names = @($p.Name)
    # 1. Nothing the guardian did may be holding it back.
    if ((Release-Program $p.Name $procs) -gt 0) { [void]$did.Add("lifted the guardian's own limits on it") }
    # 2. What is its window thread doing?
    $dead = $false; $st = 0; $blocker = 0
    try { $blocker = [PCG]::WaitsOn($tid, $p.Id, [ref]$dead, [ref]$st) } catch {}
    $state = ''; $reason = ''
    try {
        foreach ($t in $p.Threads) {
            if ($t.Id -ne $tid) { continue }
            $state = "$($t.ThreadState)"
            if ($state -eq 'Wait') { $reason = "$($t.WaitReason)" }
            break
        }
    } catch {}
    $why = 'cause not visible from outside'
    $busy = $false
    if ($dead) { $why = 'its own threads are waiting on each other (deadlock)' }
    elseif ($blocker -and $procs.ContainsKey($blocker)) {
        # 3. It waits for another program: that one is the real patient.
        $b = $procs[$blocker]
        $why = "waiting for $($b.Name)"
        $names += $b.Name
        if ((Release-Program $b.Name $procs) -gt 0) { [void]$did.Add("lifted limits on $($b.Name)") }
    }
    elseif ($state -eq 'Running' -or $state -eq 'Ready' -or $state -eq 'Standby' -or $st -eq 2) { $why = 'busy working, not stuck'; $busy = $true }
    elseif ($reason -match 'PageIn|PageOut|FreePage|VirtualMemory') { $why = 'waiting for its memory to be read back from disk' }
    elseif ($state -eq 'Wait') { $why = "waiting on a disk, network, device or its own worker ($reason)" }

    # 4. While it is in trouble, neither it nor what it waits for is trimmed or
    # throttled: emptying a stuck program's memory makes its recovery slower.
    $script:troubled[$p.Id] = $names
    Update-Spare
    try {
        if ('Normal', 'BelowNormal', 'Idle' -contains "$($p.PriorityClass)") {
            if (-not $boosted.ContainsKey($p.Id)) { $boosted[$p.Id] = "$($p.PriorityClass)" }
            $p.PriorityClass = 'AboveNormal'
            [void]$did.Add('gave it priority')
        }
    } catch {}
    try { [void][PCG]::MemPriority($p.Handle, 5); [void][PCG]::IoPriority($p.Handle, 2); [void][PCG]::Eco($p.Handle, $false) } catch {}
    # 5. Make room only where room is the problem.
    if (($busy -or $script:lastCpu -ge 50) -and -not $dead) {
        $script:hangCalm = Get-Date
        $c = @(Calm-Background $procs)
        if ($c.Count -gt 0) { [void]$did.Add("stepped down $($c -join ', ')") }
    }
    if ($script:lastFree -lt $TIGHT_FREE) {
        $r = Trim-Background $procs 60
        if ($r[1] -gt 0) { [void]$did.Add("released $($r[1]) MB from other programs") }
    }
    if ($did.Count -eq 0) { [void]$did.Add('nothing was holding it back from outside; left alone') }
    return @($why, ($did -join ', '))
}

function Check-Hung($procs, $now) {
    $seen = @{}
    # One EnumWindows pass (Library: PCG.HungPairs) instead of reading
    # MainWindowHandle for every process, which cost seconds per tick.
    $pairs = [PCG]::HungPairs()
    for ($i = 0; ($i + 1) -lt $pairs.Count; $i += 2) {
        $hungPid = $pairs[$i]; $hungTid = $pairs[$i + 1]
        if ($hungPid -eq $PID) { continue }
        if (-not $procs.ContainsKey($hungPid)) { continue }
        $p = $procs[$hungPid]
        # dwm is the compositor: it must never be restarted (that would drop the
        # whole desktop), and its own windows are not a sign that it is stuck.
        if ($p.Name -eq 'dwm') { continue }
        # Windows pauses Store apps in the background; a paused app answers
        # nothing but is not frozen. Every one of its threads is suspended.
        $awake = @($p.Threads | Where-Object { -not ($_.ThreadState -eq 'Wait' -and $_.WaitReason -eq 'Suspended') }).Count
        if ($awake -eq 0) { continue }
        if ('SystemSettings','ApplicationFrameHost','TextInputHost','LockApp','SearchHost' -contains $p.Name) { continue }
        $seen[$p.Id] = $true
        if (-not $hungSince.ContainsKey($p.Id)) { $hungSince[$p.Id] = $now; continue }
        $secs = ($now - $hungSince[$p.Id]).TotalSeconds
        # A program that cannot be closed keeps re-announcing itself on every
        # tick (its placeholder window comes and goes); log it once per 5 min.
        $loggedBefore = $script:hangLogged.ContainsKey($p.Id) -and ($now - $script:hangLogged[$p.Id]).TotalMinutes -lt 5
        # IsHungAppWindow already means 5 s of silence, so the second sighting
        # is acted on. The rescue only removes obstacles, so acting early is safe.
        if ($secs -ge 3 -and -not $hungHelped.ContainsKey($p.Id) -and -not $loggedBefore) {
            $script:hangLogged[$p.Id] = $now
            $hungHelped[$p.Id] = $true
            # Only what actually happened is claimed (Help-Stuck reports it).
            $h = Help-Stuck $p $hungTid $procs
            $hungWhy[$p.Id] = $h[0]
            # If other programs are stuck at the same moment, that is the
            # useful fact, and one we can establish without kernel privileges.
            $others = @($hungSince.Keys | Where-Object { $_ -ne $p.Id })
            $also = if ($others.Count -gt 0) { "; $($others.Count) other program(s) are stuck at the same time" } else { '' }
            Write-Log "$($p.Name) stopped responding ($($h[0])): $($h[1]); free $script:lastFree MB, commit $script:lastCommit%$also"
            Write-Journal 'hang' "$($p.Name): $($h[0]); $($h[1])"
        }
        if ($secs -ge 30 -and -not $hungTold.ContainsKey($p.Id)) {
            $hungTold[$p.Id] = $true
            $path = ''
            try { $path = $p.Path } catch {}
            # Look again: what it waits for can change, and the notice should
            # say what is true now.
            $h = Help-Stuck $p $hungTid $procs
            $hungWhy[$p.Id] = $h[0]
            Write-Log "$($p.Name) still not responding after 30 s ($($h[0])): $($h[1]); nothing is closed automatically"
            Offer-Restart $p.Name $path
            Show-Notice "$($p.Name) is not responding" "It is $($h[0]). It is left open in case it has unsaved work. If it does not recover, right-click the PotatoGuard tray icon and choose Restart."
        }
        if ($secs -ge 60 -and -not $hungRestarted.ContainsKey($p.Id)) {
            # No program is ever closed without the user asking: a restart can
            # lose unsaved work, so the offer stays one click away instead.
            $hungRestarted[$p.Id] = $true
            Offer-Restart $p.Name ''
            Write-Log "$($p.Name) has not responded for a minute: restart offered in the tray, nothing closed without your click"
        }
    }
    foreach ($id in @($hungSince.Keys)) {
        if ($seen.ContainsKey($id)) { $hungMiss.Remove($id); continue }
        # Windows swaps a hung window for a placeholder and back, so one missed
        # tick is not a recovery. Without this the notice and the restart offer
        # were repeated every 20 s instead of once per hang.
        $hungMiss[$id] = 1 + [int]$hungMiss[$id]
        if ($hungMiss[$id] -lt 3) { continue }
        $hungMiss.Remove($id)
        if ($boosted.ContainsKey($id)) {
            # EcoQoS may have been cleared while it was frozen; the priority
            # record belongs to this function only.
            try { (Get-Process -Id $id -ErrorAction Stop).PriorityClass = $boosted[$id] } catch {}
            $boosted.Remove($id)
            Write-Log 'a frozen program recovered (or closed): its priority is back to normal'
        }
        $hungSince.Remove($id); $hungTold.Remove($id); $hungRestarted.Remove($id); $script:hangLogged.Remove($id)
        $hungHelped.Remove($id); $hungWhy.Remove($id)
        if ($script:troubled.ContainsKey($id)) { $script:troubled.Remove($id); Update-Spare }
        # The tray offer belongs to a hang; once nothing is stuck it goes away.
        if ($hungSince.Count -eq 0 -and $script:miRestart -and $script:miRestart.Visible) {
            $script:miRestart.Visible = $false; $script:restartTarget = $null
        }
    }
}

# ---- the Windows desktop itself (FR-10) -----------------------------------
$script:shellHungSince = $null
$script:shellTold = $false

function Check-Shell($procs, $now, $force = $false) {
    # A frozen taskbar/desktop is the most common "PC is frozen" experience.
    # Windows starts a fresh explorer.exe by itself once the hung one is gone.
    $ex = $null
    foreach ($p in $procs.Values) { if ($p.Name -eq 'explorer') { $ex = $p; break } }
    if (-not $ex) {
        if ($force) {
            Start-Process explorer.exe
            Write-Log 'the Windows desktop was not running: started it'
            Write-Journal 'shell-start' 'explorer.exe was missing and has been started'
        }
        return $false
    }
    # Ask the taskbar's own window, instantly: explorer's MainWindowHandle is
    # often 0, and Process.Responding can block for seconds.
    $tray = [PCG]::FindWindow('Shell_TrayWnd', $null)
    $hung = $false
    if ($tray -ne [IntPtr]::Zero) { $hung = [PCG]::IsHungAppWindow($tray) }
    if (-not $hung) { $script:shellHungSince = $null; $script:shellTold = $false; return $false }
    if ($null -eq $script:shellHungSince) { $script:shellHungSince = $now; return $false }
    if (($now - $script:shellHungSince).TotalSeconds -lt 20) { return $false }

    Write-Log 'the Windows desktop stopped responding for 20 s: restarting it'
    Write-Journal 'shell-restart' 'explorer.exe stopped responding for 20 s; shell restarted'
    Stop-Process -Name explorer -Force
    Start-Sleep -Seconds 2
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
    $script:shellHungSince = $null
    if (-not $script:shellTold) {
        $script:shellTold = $true
        Show-Notice 'Desktop recovered' 'The Windows desktop had stopped responding, so PotatoGuard restarted it. You do not need to restart the PC.'
    }
    return $true
}

# ---- the program in front gets the processor first ------------------------
function Unboost-Front($id, $procs) {
    $p = $null
    if ($procs.ContainsKey($id)) { $p = $procs[$id] } else { try { $p = Get-Process -Id $id -ErrorAction Stop } catch {} }
    if ($p) { try { $p.PriorityClass = $script:frontBoost[$id] } catch {} }
    $script:frontBoost.Remove($id)
}

function Boost-Front($procs) {
    $f = Front-Name $procs; $front = [int]$f[0]; $name = $f[1]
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
$script:calmAt = [datetime]::MinValue
$script:runAt = [datetime]::MinValue

function Check-Runaways($procs) {
    # Same cost problem as Calm-Background: sample the largest background
    # programs only, time-bounded, and check throttled ones explicitly below.
    $stop = [System.Diagnostics.Stopwatch]::StartNew()
    $f = Front-Name $procs; $front = $f[0]; $frontName = $f[1]
    $cand = New-Object System.Collections.ArrayList
    foreach ($p in $procs.Values) {
        if ($p.Id -eq $PID) { continue }
        if ($p.Id -eq $front -or ($frontName -and $p.Name -eq $frontName)) { continue }
        if ($spare.Contains($p.Name)) { continue }
        [void]$cand.Add($p)
    }
    $cand = @($cand | Sort-Object WorkingSet64 -Descending | Select-Object -First 40)
    foreach ($p in $cand) {
        if ($stop.ElapsedMilliseconds -ge 400) { break }
        $cur = $p.TotalProcessorTime.TotalSeconds
        $prev = $runCpu[$p.Id]; $runCpu[$p.Id] = $cur
        if ($null -eq $prev -or $null -eq $cur) { continue }
        $used = $cur - $prev
        $mine = ($p.Id -eq $PID) -or ($spare.Contains($p.Name))
        $inFront = ($p.Id -eq $front) -or ($frontName -and $p.Name -eq $frontName)
        if ($used -ge 30 -and -not $mine -and -not $inFront) {        # about half a core for the minute
            $runCount[$p.Id] = 1 + [int]$runCount[$p.Id]
            if ($runCount[$p.Id] -ge 4 -and -not $throttled.ContainsKey($p.Id)) {
                try {
                    $throttled[$p.Id] = "$($p.PriorityClass)"
                    $p.PriorityClass = 'BelowNormal'                     # FR-42: never Idle
                    if (-not (Test-Gentle $p.Name)) { [void][PCG]::Eco($p.Handle, $true) }
                    Write-Log "$($p.Name) kept a processor core busy for 4 minutes in the background: throttled to below-normal priority"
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
    # A throttled program that is no longer sampled must still be released.
    foreach ($id in @($throttled.Keys)) {
        if (-not $procs.ContainsKey($id)) { $throttled.Remove($id); $cpuHist.Remove($id); continue }
        $p = $procs[$id]
        $cur = $p.TotalProcessorTime.TotalSeconds
        $prev = $runCpu[$id]
        if ($null -ne $prev -and ($cur - $prev) -lt 15) {
            try { $p.PriorityClass = $throttled[$id]; [void][PCG]::Eco($p.Handle, $false) } catch {}
            $throttled.Remove($id); $runCount.Remove($id)
            Write-Log "$($p.Name) calmed down: priority restored"
        }
        $runCpu[$id] = $cur
    }
    # forget programs that closed, so the maps cannot grow
    foreach ($id in @($runCpu.Keys)) {
        if (-not $procs.ContainsKey($id)) { $runCpu.Remove($id); $runCount.Remove($id); $throttled.Remove($id) }
    }
    foreach ($id in @($cpuHist.Keys)) { if (-not $procs.ContainsKey($id)) { $cpuHist.Remove($id) } }
    foreach ($id in @($lastTrimmed.Keys)) { if (-not $procs.ContainsKey($id)) { $lastTrimmed.Remove($id) } }
    foreach ($id in @($ecoSet.Keys)) { if (-not $procs.ContainsKey($id)) { $ecoSet.Remove($id) } }
    foreach ($id in @($bgMode.Keys)) { if (-not $procs.ContainsKey($id)) { $bgMode.Remove($id) } }
    foreach ($id in @($memLow.Keys)) { if (-not $procs.ContainsKey($id)) { $memLow.Remove($id) } }
    foreach ($id in @($affSet.Keys)) { if (-not $procs.ContainsKey($id)) { $affSet.Remove($id) } }
    foreach ($id in @($trimCpu.Keys)) { if (-not $procs.ContainsKey($id)) { $trimCpu.Remove($id) } }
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

# ---- update check (FR-31) ------------------------------------------------
function Get-NewestRelease {
    # The newest published release, or $null. This is the only request the
    # guardian ever makes, it carries nothing but the version below, and every
    # failure (offline, rate limit, a strange answer) is silence: an update
    # check that complains about itself is worse than one that tries tomorrow.
    try {
        $ProgressPreference = 'SilentlyContinue'
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $r = Invoke-RestMethod -Uri 'https://api.github.com/repos/sirbits/PotatoGuard/releases/latest' `
            -Headers @{ 'User-Agent' = "PotatoGuard/$VERSION" } -TimeoutSec 10 -UseBasicParsing
        $tag = [string]$r.tag_name
        $url = [string]$r.html_url
        if (-not $tag -or -not $url) { return $null }
        # Only our own release page and our own release asset are ever used.
        if (-not $url.StartsWith('https://github.com/sirbits/PotatoGuard/releases/')) { return $null }
        $assetUrl = ''; $digest = ''; $size = [int64]0
        foreach ($a in @($r.assets)) {
            if ($a.name -eq 'PotatoGuard-Setup.exe') {
                $assetUrl = [string]$a.browser_download_url; $digest = [string]$a.digest; $size = [int64]$a.size
                break
            }
        }
        if ($assetUrl -and -not $assetUrl.StartsWith('https://github.com/sirbits/PotatoGuard/releases/download/')) { $assetUrl = '' }
        return [pscustomobject]@{ Tag = $tag; Url = $url; AssetUrl = $assetUrl; Digest = $digest; Size = $size }
    } catch { return $null }
}

function Test-UpdateNewer($tag) {
    # 'v1.2.0' -> 1.2.0. A tag that cannot be read is never an update, so a
    # renamed or malformed release can never produce a notice.
    try { $new = [version](($tag -replace '^[vV]', '').Trim()) } catch { return $false }
    try { $cur = [version]$VERSION } catch { return $false }
    return ($new -gt $cur)
}

function Get-UpdatePackage($rel) {
    # Download the release's setup and prove it is the file GitHub says it is:
    # same size, same SHA-256. Returns the path, or $null when anything at all
    # is off. Nothing in this function runs the file.
    if (-not $rel -or -not $rel.AssetUrl) { return $null }
    $dirU = Join-Path $dir 'update'     # FR-58: inside the protected folder
    $file = Join-Path $dirU 'PotatoGuard-Setup.exe'
    try {
        New-Item -ItemType Directory -Force -Path $dirU | Out-Null
        $ProgressPreference = 'SilentlyContinue'     # PS 5.1 draws progress per chunk: many times slower
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        Invoke-WebRequest -Uri $rel.AssetUrl -OutFile $file -UseBasicParsing -TimeoutSec 120
    } catch {
        Write-Log "update $($rel.Tag): download failed: $($_.Exception.Message)"
        return $null
    }
    $got = (Get-Item $file).Length
    $ok = ($rel.Size -le 0 -or $got -eq $rel.Size)
    if ($ok -and $rel.Digest -like 'sha256:*') {
        $want = ($rel.Digest -replace '^sha256:', '').ToLowerInvariant()
        $have = (Get-FileHash -Path $file -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($have -ne $want) { $ok = $false }
    }
    # A signature, where one is pinned, is the independent answer: the digest
    # and the file both come from the same account (FR-33).
    if ($ok -and -not (Test-PackageTrust $file $PINNED_THUMBPRINT)) {
        $ok = $false
        Write-Log "update $($rel.Tag): the setup is not signed by the pinned certificate; nothing was installed"
    }
    if (-not $ok) {
        Write-Log "update $($rel.Tag): rejected the download ($got bytes, expected $($rel.Size)); nothing was installed"
        Remove-Item $file -Force -ErrorAction SilentlyContinue
        return $null
    }
    Unblock-File -Path $file -ErrorAction SilentlyContinue
    return $file
}

function Invoke-Update($quiet = $false) {
    # FR-31: fetch the release again, download it, and only then run the setup
    # silently. -NoAdminPart keeps the service changes this PC already has
    # instead of asking for administrator approval on every update. When any
    # step fails, the release page opens and the user decides; nothing is
    # installed from an unverified file.
    $rel = Get-NewestRelease
    if (-not $rel -or (($rel.Tag -replace '^[vV]', '').Trim()) -ne $script:updateTag) {
        Write-Log "update $($script:updateTag): the release could not be read back; opening the release page"
        if ($quiet) { $script:updateNoticeDue = $true; return $false }      # BL-1: fall back to the click notice
        if ($script:updateUrl) { Start-Process $script:updateUrl }
        return $false
    }
    if (-not $quiet) { Show-Notice "Updating PotatoGuard to $($script:updateTag)" 'Downloading the new version. It installs itself in a moment.' }
    $file = Get-UpdatePackage $rel
    if (-not $file) {
        if ($quiet) { Write-Log "update $($script:updateTag): automatic install skipped, the file did not check out"; $script:updateNoticeDue = $true; return $false }
        Show-Notice 'Update not installed' "PotatoGuard $($script:updateTag) could not be downloaded and checked exactly, so nothing was installed. The release page will open instead."
        if ($script:updateUrl) { Start-Process $script:updateUrl }
        return $false
    }
    Write-Log "update $($script:updateTag): downloaded and verified; installing silently"
    Write-Journal 'update' "installing $($script:updateTag)"
    if ($quiet) { try { Set-Content -Path $updatedFromFile -Value $VERSION } catch {} }
    else { Show-Notice "Installing PotatoGuard $($script:updateTag)" 'The guardian restarts by itself on the new version.' }
    try {
        Start-Process -FilePath $file -ArgumentList '/S', '-NoAdminPart' -ErrorAction Stop
    } catch {
        Write-Log "update $($script:updateTag): could not start the installer: $($_.Exception.Message)"
        Remove-Item -LiteralPath $updatedFromFile -Force -ErrorAction SilentlyContinue
        if ($quiet) { $script:updateNoticeDue = $true; return $false }
        if ($script:updateUrl) { Start-Process $script:updateUrl }
        return $false
    }
    return $true
}

# ---- the two things only an administrator can do (FR-21, FR-32) -----------
# Both are click-only. The guardian itself never asks for approval: a consent
# prompt appearing on its own is indistinguishable from malware, and that is a
# line this program does not cross.
function Start-SystemRelief {
    # Release what the programs Windows runs as SYSTEM hold. Nothing is closed:
    # only their working sets are emptied, which Windows refills on demand.
    $file = Join-Path $PSScriptRoot 'system-relief.ps1'
    if (-not (Test-Path $file)) {
        Write-Log 'system relief: system-relief.ps1 is missing; nothing was run'
        return $false
    }
    try {
        Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ErrorAction Stop -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$file`"")
        Write-Log "system relief: started with your approval ($($script:sysMB) MB was held by Windows)"
        return $true
    } catch {
        Write-Log 'system relief: administrator approval was not given; nothing was changed'
        return $false
    }
}

function Start-AdminRefresh {
    # A release can carry service changes the updater deliberately skipped
    # (-NoAdminPart). The installer then leaves admin-pending.txt beside the
    # log, and this item applies them on your click.
    $file = Join-Path $PSScriptRoot 'install-admin.ps1'   # FR-58: the protected copy only
    if (-not (Test-Path $file)) {
        Write-Log 'admin settings: install-admin.ps1 is missing; nothing was applied'
        return $false
    }
    try {
        Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ErrorAction Stop -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$file`"")
        Remove-Item -LiteralPath $adminPending -Force -ErrorAction SilentlyContinue
        if ($script:miAdmin) { $script:miAdmin.Visible = $false }
        Write-Log 'admin settings: applied with your approval'
        return $true
    } catch {
        Write-Log 'admin settings: administrator approval was not given; nothing was changed'
        return $false
    }
}

# ---- rescue ladder and one-shot rescue (FR-11, FR-12) --------------------
$script:lastRescueNotice = [datetime]::MinValue

# FR-11: what a rescue may release. Memory is released only when memory is
# short: a stall with memory to spare is a processor or disk stall, and
# emptying a program then makes it read everything back from the disk, which
# turned an 8 s stall into a 24 s one on this PC. The deep pass, which treats
# the program in front as background, runs only while the user is away.
function Test-UiSlow($lagMs) { return ($lagMs -lt 0 -or $lagMs -ge 100) }

# FR-41: a temp file may go when it is old and not a link out of the folder.
function Test-TempDeletable($ageDays, $isLink) { return (-not $isLink) -and ($ageDays -ge 3) }

$tempCleanFile = Join-Path $dir 'temp-clean.txt'
# FR-41: the user's temp folder only. Links are never followed, files in use
# fail to delete and are skipped, and the pass stops at its time budget.
function Clean-Temp($budgetMs) {
    $root = [IO.Path]::GetTempPath().TrimEnd('\')
    if (-not $root -or $root.Length -lt 4) { return @(0, 0) }
    $sw = [Diagnostics.Stopwatch]::StartNew(); $n = 0; [long]$bytes = 0
    $now = Get-Date; $dirs = New-Object System.Collections.Generic.Stack[string]; $seen = New-Object System.Collections.Generic.List[string]
    $dirs.Push($root)
    while ($dirs.Count -gt 0 -and $sw.ElapsedMilliseconds -lt $budgetMs) {
        $d = $dirs.Pop()
        try { $items = [IO.DirectoryInfo]::new($d).GetFileSystemInfos() } catch { continue }
        foreach ($it in $items) {
            if ($sw.ElapsedMilliseconds -ge $budgetMs) { break }
            $link = [bool]($it.Attributes -band [IO.FileAttributes]::ReparsePoint)
            if ($it -is [IO.DirectoryInfo]) { if (-not $link) { $dirs.Push($it.FullName); $seen.Add($it.FullName) }; continue }
            if (-not (Test-TempDeletable ($now - $it.LastWriteTime).TotalDays $link)) { continue }
            try { $len = $it.Length; $it.Delete(); $n++; $bytes += $len } catch {}
        }
    }
    for ($i = $seen.Count - 1; $i -ge 0; $i--) {
        try { $di = [IO.DirectoryInfo]::new($seen[$i])
              if (($now - $di.LastWriteTime).TotalDays -ge 3 -and -not $di.EnumerateFileSystemInfos().GetEnumerator().MoveNext()) { $di.Delete() } } catch {}
    }
    return @($n, [int]($bytes / 1MB))
}

function Get-RescuePlan($level, $memShort, $idleSeconds) {
    return [pscustomobject]@{
        trim = [bool]$memShort
        deep = ($level -ge 3) -and [bool]$memShort -and ($idleSeconds -ge 60)
    }
}

function Invoke-RescueLevel($level, $procs, $now, $avail, $commit, $reason, $memShort = $true) {
    # L1 is the periodic release in the main loop. L2 adds processor relief,
    # L3 adds a hard deep release and shell rescue. Deep trims are deliberately
    # rare so reclamation never becomes the stutter.
    # Naming the top consumers costs ~100 ms, so it is only done for the L3
    # notice and journal -- not on every pass (PB-4).
    $freed = 0; $calmed = 0
    $floor = if ($level -ge 2) { 40 } else { 80 }
    $cool  = if ($level -ge 2) { 8 } else { 20 }
    # FR-35: while the disk is saturated a release only queues behind it, so it
    # waits. A hard emergency still acts: memory fails faster than a disk clears.
    $r = @(0, 0, '')
    $plan = Get-RescuePlan $level $memShort ([PCG]::IdleSeconds())
    # FR-54: in a real shortage a release while you work is only churn.
    if ($plan.trim -and $script:shortage -and -not $plan.deep) { $plan.trim = $false }
    if ($plan.trim -and ($level -ge 3 -or -not $script:ioStorm)) { $r = Trim-Background $procs $floor $plan.deep $cool }
    $freed += $r[1]
    if ($level -ge 2) {
        $calmed = @(Calm-Background $procs).Count
        Boost-Front $procs
    }
    if ($level -ge 3) {
        [void](Check-Shell $procs $now $true)
        $top = (Top-Users $procs | ForEach-Object { "$($_.Name) $($_.MB) MB" }) -join ', '
        if (($now - $script:lastRescueNotice).TotalMinutes -ge 10) {
            $script:lastRescueNotice = $now
            Show-Notice 'PotatoGuard rescued the PC' "Released $freed MB and calmed $calmed background programs, so you do not have to restart. Biggest: $top"
        }
        Write-Journal "rescue-L$level" "$reason; freed ${freed}MB; calmed $calmed; top: $top"
    }
    Write-Log "rescue level $level ($reason): freed $freed MB, calmed $calmed background programs"
    return $freed
}

function Invoke-Rescue {
    # One immediate, bounded pass for a PC that is lagging right now.
    $t0 = Get-Date
    $avail = 0; $total = 0; $commit = 0
    [PCG]::Mem([ref]$avail, [ref]$total, [ref]$commit)
    $procs = Get-ProcessList
    # Never deep here: a one-shot rescue is run while you are working, so the
    # program in front keeps its memory (FR-4). Deep trims belong to idle time.
    $r1 = Trim-Background $procs 40 $false 0 1200
    # Two processor samples, two seconds apart, so real hogs stand out.
    foreach ($p in $procs.Values) {
        $cpuHist[$p.Id] = @{ sec = $p.TotalProcessorTime.TotalSeconds; at = $t0 }
    }
    Start-Sleep -Seconds 2
    $procs = Get-ProcessList
    $names = @(Calm-Background $procs)
    Boost-Front $procs
    Check-Hung $procs (Get-Date)
    [void](Check-Shell $procs (Get-Date) $true)
    # Hold the relief long enough for the foreground to breathe, then put every
    # priority back: a rescue leaves no lasting state behind.
    Start-Sleep -Seconds 5
    $procs = Get-ProcessList
    [void](Restore-Priorities $procs)
    foreach ($id in @($script:frontBoost.Keys)) { Unboost-Front $id $procs }
    foreach ($id in @($boosted.Keys)) {
        try { (Get-Process -Id $id -ErrorAction Stop).PriorityClass = $boosted[$id] } catch {}
        $boosted.Remove($id)
    }
    $hungSince.Clear(); $hungTold.Clear(); $hungHelped.Clear(); $hungWhy.Clear()
    $script:troubled.Clear(); Update-Spare
    $r2 = Trim-Background $procs 40 $false 0 1200
    $freed = $r1[1] + $r2[1]
    $after = 0; $t2 = 0; $c2 = 0
    [PCG]::Mem([ref]$after, [ref]$t2, [ref]$c2)
    $secs = [int]((Get-Date) - $t0).TotalSeconds
    Write-Log "one-shot rescue: freed $freed MB, calmed $($names.Count) programs in ${secs} s; free now $after MB, commit $c2%"
    Write-Journal 'rescue-now' "freed ${freed}MB; calmed $($names.Count); free $after MB; commit $c2%"
    if ($freed -lt 20 -and $names.Count -eq 0) {
        Show-Notice 'PotatoGuard rescue finished' "Nothing heavy was holding memory back. Free memory is $after MB. If it still lags, a program is stuck: close it."
    } else {
        Show-Notice 'PotatoGuard rescued the PC' "Released $freed MB and calmed $($names.Count) background programs. Free memory is now $after MB."
    }
    return $freed
}

# -Rescue: run one rescue pass and exit (used by rescue.vbs).
if ($Rescue) {
    [void](Invoke-Rescue)
    Start-Sleep -Seconds 3      # leave the balloon on screen before exiting
    exit 0
}

# ---- daily and weekly summaries ------------------------------------------
function Roll-Day($now) {
    if ($now.Date -eq $stats.day) { return }
    Write-Log ("summary for " + $stats.day.ToString('yyyy-MM-dd') + ": $($stats.trims) memory releases ($($stats.freedMB) MB in total), $($stats.calms) times background programs were stepped down")
    # Forgive one re-take per day: a program that was busy yesterday is not
    # treated as a repeat offender today.
    foreach ($k in @($retake.Keys)) {
        $v = [int]$retake[$k]
        if ($v -le 1) { $retake.Remove($k) } else { $retake[$k] = $v - 1 }
    }
    $stats.trims = 0; $stats.freedMB = 0; $stats.calms = 0; $stats.day = $now.Date
}

function Roll-Week($now) {
    # FR-34: once a week the counters become a few plain sentences, in the log
    # and in report.txt, so the guardian can be examined instead of believed.
    if (($now - $stats.since).TotalDays -lt 7) { return }
    $text = Format-Report $stats $script:tickMs
    try { $text += "`n" + ((Get-BrainSummary | ForEach-Object { "Learned: $_" }) -join "`n") } catch {}   # FR-49
    try { Add-Content -Path $reportFile -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $text) } catch {}
    foreach ($line in @($text -split "`n" | Where-Object { $_ })) { Write-Log ('weekly report: ' + $line) }
    $stats.trims = 0; $stats.freedMB = 0; $stats.calms = 0; $stats.skips = 0
    $stats.since = $now
    $script:tickMs.Clear()
}

# Deferred from startup: the runaway sweep and the growth baseline both need
# a minute of samples, and firing them on the first tick made logon heavier.
$lastRun = Get-Date
$lastAuto = Get-Date
$lastHung = [datetime]::MinValue
$lastHouse = Get-Date      # do not GC/trim ourselves on the first tick
$lastBeat = [datetime]::MinValue
$lastShell = [datetime]::MinValue
$lastSlow = [datetime]::MinValue
$script:lastRescue = [datetime]::MinValue
$script:dryPasses = 0        # release passes in a row that freed nothing
$script:emergencySince = Get-Date
$script:pressureSince = $null    # FR-54: when memory became critical (null: it is not)
$script:roomSince = Get-Date     # when free memory last rose above the critical floor
$script:passes = New-Object System.Collections.Generic.List[object]
$script:shortage = $false
$script:lastShortNotice = [datetime]::MinValue
$script:stalls = New-Object System.Collections.Generic.List[object]
$idleDone = $false
$script:slowFront = 0        # ticks in a row the window in front did not answer in time
$script:lastEarly = [datetime]::MinValue
$script:lastLift = [datetime]::MinValue
$script:selfPri = 'BelowNormal'
$script:stallBoostUntil = [datetime]::MinValue
$script:uiBoost = @{}        # pid -> priority before a slow window under the pointer was raised
$script:lastUiLog = [datetime]::MinValue
$script:lastTempClean = [datetime]::MinValue
if (Test-Path $tempCleanFile) { try { $script:lastTempClean = [datetime]::Parse((Get-Content $tempCleanFile -First 1)) } catch {} }
$lastPressure = [datetime]::MinValue
$script:lastUpdate = [datetime]::MinValue
$script:lastIo = [datetime]::MinValue      # last disk sample
$script:lastIoLog = [datetime]::MinValue   # last "the disk is saturated" line
$script:ioRun = 0                          # consecutive samples with the disk saturated
$script:ioStorm = $false
$script:diskOk = $false                        # the disk counter has reported at least once
$script:lastSys = [datetime]::MinValue     # last measurement of what Windows holds
$script:sysMB = 0
$script:sysTop = ''
$script:updateSeen = ''      # version already announced (kept across restarts)
$script:autoTried = $false; $script:autoUpdating = $false; $script:updatedNoticeDue = $false; $script:updatedFrom = ''
if (Test-Path $updatedFromFile) {
    try { $script:updatedFrom = "$(Get-Content $updatedFromFile -First 1)".Trim() } catch {}
    if ($script:updatedFrom -and $script:updatedFrom -ne $VERSION) { $script:updatedNoticeDue = $true }
    else { Remove-Item -LiteralPath $updatedFromFile -Force -ErrorAction SilentlyContinue }
}
$script:updateNoticeDue = $false   # found while you were away; told when you are back
if (Test-Path $updateSeenFile) {
    try { $script:updateSeen = ((Get-Content $updateSeenFile -First 1) -replace '^[vV]', '').Trim() } catch {}
}
$procs = $null

Write-Log "started $VERSION (self-healing, aggressive)"
[void][PCG]::Cpu()
$lastTrim = [datetime]::MinValue
$lastWarn = [datetime]::MinValue
$lastDisk = Get-Date
$lastStall = [datetime]::MinValue
$script:resumedAt = [datetime]::MinValue

# FR-11: a late tick inside 2 minutes of waking from sleep is Windows settling.
function Test-WakeSettling($secondsSinceResume) { return $secondsSinceResume -ge 0 -and $secondsSinceResume -lt 120 }
$hist = New-Object System.Collections.Generic.List[object]   # recent (time, free MB)
$busyRuns = 0; $calmRuns = 0
$sleep = 10

# Foresight state (FR-37, FR-38). Unreadable files start empty.
Load-Footprints
Load-Rhythm
$prevProcs = $null
$script:lastFootSample = Get-Date      # first sample after a minute, not at logon
$script:lastFootSave = Get-Date
$script:foreseeUntil = [datetime]::MinValue
$script:foreseeWhy = ''
$script:foreseenAt = @{}               # name -> when a shortage was last foreseen for it
$script:prevFront = ''
$script:rhySlot = Get-RhythmSlot (Get-Date)
$script:rhyMinute = (Get-Date).ToString('yyyyMMddHHmm')
$script:rhyPressed = $false
$script:rhyMinutes = 0
$script:rhyHits = 0
$script:expect = $false
$script:lastExpectCheck = [datetime]::MinValue
$script:lastTick = $null
Initialize-Tray

# An unexpected error in one tick is logged (three in a row, then once a minute)
# and the next tick runs normally: a guardian that stops at the first bad pass
# is no guardian. Only the process itself ending hands over to the watchdog.
$script:errRun = 0
$script:errAt = [datetime]::MinValue

while ($true) {
    try {
        $tickStart = Get-Date
        $avail = 0; $total = 0; $commit = 0
        [PCG]::Mem([ref]$avail, [ref]$total, [ref]$commit)
        $cpu = [PCG]::Cpu()
        $now = Get-Date
        $script:lastFree = $avail; $script:lastCommit = $commit

        # FR-55: an installer asked this copy to hand over.
        if ((Test-Path $stopFile) -and (Get-Item $stopFile).LastWriteTime -gt $script:startedAt) {
            Remove-Item -LiteralPath $stopFile -Force -ErrorAction SilentlyContinue
            Write-Log 'stop requested by the installer: handing over to the new version'
            try { $script:tray.Visible = $false; $script:tray.Dispose() } catch {}
            exit 0
        }

        # Tray "Update now": download, verify and run the setup, then stand
        # aside. The installer stops this process and starts the task again, so
        # the new version takes over without a reboot.
        if ($script:updateRequested) {
            $script:updateRequested = $false
            $q = $script:autoUpdating; $script:autoUpdating = $false
            if (Invoke-Update $q) {
                # Leave no ghost icon in the tray for the installer's few seconds.
                try { $script:tray.Visible = $false; $script:tray.Dispose() } catch {}
                exit 0
            }
        }

        # Tray menu rescue: run it now, and do not mistake its own pause for a stall.
        if ($script:rescueRequested) {
            $script:rescueRequested = $false
            [void](Invoke-Rescue)
            $script:lastTick = Get-Date
            $lastTrim = Get-Date
        }

        # Tray items that need an administrator: each one ends in a Windows
        # consent prompt you can refuse, and nothing is changed if you do.
        if ($script:reliefRequested) {
            $script:reliefRequested = $false
            [void](Start-SystemRelief)
        }
        if ($script:adminRequested) {
            $script:adminRequested = $false
            [void](Start-AdminRefresh)
        }

        # Phase timing, so a slow tick says where the time went (PB-4).
        $phaseScan = 0; $phaseHung = 0; $phaseShell = 0; $phaseCpu = 0; $phaseMem = 0; $phaseExtra = 0
        $swPh = [System.Diagnostics.Stopwatch]::StartNew()

        # One process enumeration per tick; every check below reuses it.
        $prevProcs = $procs     # keys stay readable after its values are disposed
        $procs = Get-ProcessList $procs
        # Cache Front-Name once per tick (avoids 10+ native calls per tick)
        $script:tickFront = Front-Name $procs
        # Cache Top-Users once per tick (avoids repeated sorting of all processes)
        $script:tickTopUsers = Top-Users $procs
        $phaseScan = $swPh.ElapsedMilliseconds
        # A snapshot that already took a while means the PC is paged out and slow.
        # Adding the optional sweeps on top of it made one measured tick 3 s, which
        # is the guardian itself becoming the stutter (PB-4).
        $squeezed = $phaseScan -gt 250
        $script:lastCpu = $cpu

        # ---- disk (FR-35): a saturated disk makes every release queue behind
        # it, so releases pause while it is busy. Sampled every 10 s, and never
        # on a tick that has already run long.
        if (-not $squeezed -and ($now - $script:lastIo).TotalSeconds -ge 10) {
            $script:lastIo = $now
            $busy = Get-DiskBusy
            if ($busy -ge 0 -and -not $script:diskOk) {
                # Once per session, so the log says whether this PC offers it.
                $script:diskOk = $true
                Write-Log "disk measurement ready: $busy% busy"
            }
            if ($busy -ge 0) {
                if ($busy -ge 90) { $script:ioRun++ } else { $script:ioRun = 0 }
                $script:ioStorm = ($script:ioRun -ge 2)     # ~20 s of a saturated disk
                if ($script:ioStorm -and ($now - $script:lastIoLog).TotalMinutes -ge 10) {
                    $script:lastIoLog = $now
                    $who = ''
                    if ([PCG]::IdleSeconds() -ge 60) { $who = Get-TopIo }
                    $tail = if ($who) { "; busiest: $who" } else { '' }
                    Write-Log "disk ${busy}% busy: memory releases paused so they do not queue behind it$tail"
                    Write-Journal 'io' "disk ${busy}% busy$tail"
                }
            }
        }

        # ---- what Windows itself holds (FR-32). Measured from this tick's
        # snapshot and offered as a tray item; never touched on its own.
        if (($now - $script:lastSys).TotalSeconds -ge 60) {
            $script:lastSys = $now
            $sl = Get-SystemLoad $procs
            $script:sysMB = $sl.MB; $script:sysTop = $sl.Top
            if ($script:miRelief) {
                $script:miRelief.Visible = ($sl.MB -ge 350)
                $script:miRelief.Text = "Free $($sl.MB) MB held by Windows (admin)"
            }
        }
        $phaseExtra = $swPh.ElapsedMilliseconds
        $swPh.Restart()

        # ---- the program in front is never under one of the guardian's limits.
        # A program stepped down while it was in the background used to stay
        # stepped down after you switched to it, until the processor got busy.
        $fr = $script:tickFront
        if ($fr[1] -and (Release-Program $fr[1] $procs) -gt 0 -and ($now - $script:lastLift).TotalSeconds -ge 60) {
            $script:lastLift = $now       # at most one line a minute: switching windows is not news
            Write-Log "$($fr[1]) came to the front: its limits were lifted"
        }

        # ---- foresight (FR-37): learn what each program grows to, once a minute.
        if (-not $squeezed -and ($now - $script:lastFootSample).TotalSeconds -ge 60) {
            $script:lastFootSample = $now
            $sum = @{}
            foreach ($p in $procs.Values) {
                if ($p.Id -eq $PID) { continue }
                try { if ($p.SessionId -eq 0) { continue }; $sum[$p.Name] = [long]$sum[$p.Name] + $p.WorkingSet64 } catch {}
            }
            foreach ($kv in $sum.GetEnumerator()) {
                $mb = [int]($kv.Value / 1MB)
                $old = if ($script:foot.ContainsKey($kv.Key)) { [int]$script:foot[$kv.Key] } else { 0 }
                if ($old -eq 0 -and $mb -lt 150) { continue }
                $new = Get-Footprint $old $mb
                if ($new -ne $old) { $script:foot[$kv.Key] = $new; $script:footDirty = $true }
            }
            if ($script:footDirty -and ($now - $script:lastFootSave).TotalMinutes -ge 10) {
                $script:lastFootSave = $now
                Save-Footprints
            }
            foreach ($k in @($script:foreseenAt.Keys)) {
                if (($now - $script:foreseenAt[$k]).TotalMinutes -ge 10) { $script:foreseenAt.Remove($k) }
            }
        }

        # ---- foresight (FR-37): a known program that starts a process or comes
        # to the front will take its usual memory. Room is made before it asks.
        if ($script:foot.Count -gt 0) {
            $cands = @{}
            if ($prevProcs) {
                foreach ($id in $procs.Keys) {
                    if (-not $prevProcs.ContainsKey($id)) {
                        $nm = $procs[$id].Name
                        if ($script:foot.ContainsKey($nm)) { $cands[$nm] = $true }
                    }
                }
            }
            if ($fr[1] -and $fr[1] -ne $script:prevFront -and $script:foot.ContainsKey($fr[1])) { $cands[$fr[1]] = $true }
            foreach ($nm in @($cands.Keys)) {
                if ($script:foreseenAt.ContainsKey($nm) -and ($now - $script:foreseenAt[$nm]).TotalSeconds -lt 120) { continue }
                $holds = [long]0
                foreach ($p in $procs.Values) { if ($p.Name -eq $nm) { try { $holds += $p.WorkingSet64 } catch {} } }
                $holds = [int]($holds / 1MB)
                $need = Get-ForeseenNeed $script:foot[$nm] $holds
                if ($need -ge 100 -and ($avail - $need) -lt $TIGHT_FREE) {
                    $script:foreseenAt[$nm] = $now
                    $script:foreseeUntil = $now.AddSeconds(60)
                    $script:foreseeWhy = "$nm usually grows to $($script:foot[$nm]) MB (holds $holds)"
                    $lastTrim = [datetime]::MinValue        # release on this tick, not the next
                    Write-Log "foreseen: $($script:foreseeWhy), free $avail MB; making room before it asks"
                    Write-Journal 'foresight' "$($script:foreseeWhy); free ${avail}MB"
                }
            }
        }
        if ($fr[1]) { $script:prevFront = $fr[1] }

        # ---- early warning (FR-24): is the window in front answering right now?
        # A freeze starts as a hesitation. Seen twice in a row, the same harmless
        # relief a hang would get is given now, seconds before Windows would call
        # it "not responding".
        # FR-40: a lagging window, not only a frozen one. The window in front and
        # the one under the pointer are both timed; 100 ms is visible lag.
        $cPid = [uint32]0; $cLag = 0
        $fLag = [PCG]::UiProbe(100, [ref]$cPid, [ref]$cLag)
        if (Test-UiSlow $fLag) { $script:slowFront++ } else { $script:slowFront = 0 }
        if ($cPid -and $cPid -ne $fr[0] -and $procs.ContainsKey([int]$cPid)) {
            $cName = $procs[[int]$cPid].Name
            if ((Test-UiSlow $cLag) -and $never -notcontains $cName) {
                [void](Release-Program $cName $procs)
                if (-not $script:uiBoost.ContainsKey([int]$cPid)) {
                    try { $cp = $procs[[int]$cPid]
                          if ($cp.PriorityClass -eq 'Normal' -or $cp.PriorityClass -eq 'BelowNormal') { $script:uiBoost[[int]$cPid] = "$($cp.PriorityClass)"; $cp.PriorityClass = 'AboveNormal' } } catch {}
                }
                if (($now - $script:lastUiLog).TotalSeconds -ge 60) {
                    $script:lastUiLog = $now
                    Write-Log "$cName under the pointer is slow to answer ($(if ($cLag -lt 0) { 'over 100' } else { $cLag }) ms): its limits lifted and priority raised"
                }
            }
        }
        if ($script:uiBoost.Count -gt 0 -and -not (Test-UiSlow $cLag)) {
            foreach ($id in @($script:uiBoost.Keys)) {
                if ($id -ne $fr[0] -and $procs.ContainsKey($id)) { try { $procs[$id].PriorityClass = $script:uiBoost[$id] } catch {} }
                $script:uiBoost.Remove($id)
            }
        }
        if ($script:slowFront -ge 1 -and $fr[1]) {
            Boost-Front $procs
            $calmed = @()
            if ($cpu -ge 50 -and ($now - $script:calmAt).TotalSeconds -ge 3) {
                $script:calmAt = $now
                $calmed = @(Calm-Background $procs)
                if ($calmed.Count -gt 0) { $stats.calms++ }
            }
            if (($now - $script:lastEarly).TotalSeconds -ge 60) {
                $script:lastEarly = $now
                $what = if ($calmed.Count -gt 0) { "stepped down $($calmed -join ', ')" } else { 'gave it priority' }
                Write-Log "$($fr[1]) is slow to answer (processor $cpu%, free $avail MB): $what before it freezes"
            }
        }

        # ---- heartbeat for the watchdog (FR-14)
        if (($now - $lastBeat).TotalSeconds -ge 15) {
            $lastBeat = $now
            try { Set-Content -Path $hbFile -Value $now.ToString('o') -NoNewline } catch {}
        }

        # ---- memory trend: MB lost per second over the last minute
        $hist.Add(@($now, $avail, $commit))
        while ($hist.Count -gt 0 -and ($now - $hist[0][0]).TotalSeconds -gt 60) { $hist.RemoveAt(0) }
        $fall = 0.0
        if ($hist.Count -ge 2) {
            $span = ($now - $hist[0][0]).TotalSeconds
            if ($span -gt 6) { $fall = ($hist[0][1] - $avail) / $span }
        }
        # Prediction (FR-2): the least-squares trend of free memory AND commit says
        # when the PC would run out, so relief starts while it can still keep up.
        # FR-39: the worse of the minute trend and the 15 s trend, so a sudden
        # fall is not averaged away by a calm minute before it.
        $slope = [Math]::Min((Get-Trend $hist 1), (Get-Trend $hist 1 15))
        $commitSlope = [Math]::Max((Get-Trend $hist 2), (Get-Trend $hist 2 15))
        if ($slope -lt 0) { $fall = [Math]::Max($fall, -$slope) }
        $leftFree   = if ($slope -lt -0.5) { ($avail - $EMERG_FREE) / (-$slope) } else { 99999 }
        $leftCommit = if ($commitSlope -gt 0.02) { (97 - $commit) / $commitSlope } else { 99999 }
        $secondsLeft = [Math]::Min($leftFree, $leftCommit)

        # Commit alone is not pressure: Windows runs at 80-85% commit in normal use
        # (cache, standby, pagefile headroom) while plenty of memory is free. On
        # this PC the old test fired every 20 s and freed 0 MB each time. A commit
        # percentage only counts when real free memory is also getting short.
        $commitThin = $avail -lt ($TIGHT_FREE * 1.6)
        $pf = Get-PressureState $avail $commit $commitThin @{
            emerg = $EMERG_FREE; crit = $CRIT_FREE; tight = $TIGHT_FREE
            emergCommit = $EMERG_COMMIT; critCommit = $CRIT_COMMIT; tightCommit = $TIGHT_COMMIT
        }
        $emergency = $pf.emergency; $critical = $pf.critical; $tight = $pf.tight
        # On course to run out within 2 min (4 min, with more room, in an hour
        # that usually brings pressure: FR-38), or a shortage foreseen (FR-37).
        $lookS = if ($script:expect) { 240 } else { 120 }
        $roomX = if ($script:expect) { 2.8 } else { 2.2 }
        $heading = ($secondsLeft -lt $lookS) -and ($avail -lt ($TIGHT_FREE * $roomX))
        $foreseen = $now -lt $script:foreseeUntil
        if ($foreseen) { $heading = $true }
        # FR-48: a state that usually comes before lag: make room now.
        $predicted = $now -lt $script:predictUntil
        if ($predicted -and $avail -lt ($TIGHT_FREE * 1.5)) { $heading = $true }
        # ---- hover text: what the guardian sees and is doing, at a glance
        if ($script:tray) {
            $state = 'all calm'
            if ($hungSince.Count -gt 0) {
                $hn = ''
                foreach ($id in $hungSince.Keys) { if ($procs.ContainsKey($id)) { $hn = $procs[$id].Name; break } }
                $state = if ($hn) { "helping $hn" } else { 'helping a stuck program' }
            }
            elseif ($emergency) { $state = 'memory emergency' }
            elseif ($critical) { $state = 'memory critical' }
            elseif ($script:slowFront -ge 1) { $state = 'easing a slow window' }
            elseif ($foreseen) { $state = 'making room ahead of time' }
            elseif ($tight -or $heading) { $state = 'memory tight' }
            elseif ($script:expect) { $state = 'calm, expecting a busy hour' }
            elseif ($cpu -ge $CPU_LOWER_AT) { $state = 'processor busy' }
            $held = @{}
            foreach ($m in $lowered, $throttled, $ecoSet, $bgMode, $affSet) { foreach ($k in $m.Keys) { $held[$k] = $true } }
            $heldText = if ($held.Count -eq 0) { 'nothing' } elseif ($held.Count -eq 1) { '1 program' } else { "$($held.Count) programs" }
            $tip = "PotatoGuard: $state`nMemory: $avail MB free, commit $commit%`nProcessor: $cpu%`nHeld back: $heldText"
            $big = $script:tickTopUsers
            if ($big.Count -gt 0) { $tip += "`nBiggest: $($big[0].Name) $($big[0].MB) MB" }
            Set-TrayText $tip
        }

        # Did Windows stop scheduling us? That means the PC stalled under pressure.
        $stallNow = $false
        if ($script:lastTick) {
            $late = ($tickStart - $script:lastTick).TotalMilliseconds - ($sleep * 1000)
            if ($late -gt 120000) {
                # The machine slept or hibernated: the clock ran while the guardian
                # did not. That used to be logged as "the PC stalled" and ran a full
                # rescue after every wake-up.
                Write-Log ("resumed after $([int]($late / 60000)) minutes asleep; nothing was done about it")
                $script:resumedAt = $now
            }
            elseif ($late -gt 6000 -and -not (Test-WakeSettling (($now - $script:resumedAt).TotalSeconds))) {
                # 1.8.1: the first minutes after sleep are Windows waking up (disk,
                # drivers, network), not a stall: one tick took 30 s and ran a
                # level-3 rescue that freed nothing. Only noted.
                if (($now - $lastStall).TotalSeconds -ge 15) { Write-Log ("woke $([int]$late) ms late while Windows was still waking from sleep; nothing was done about it") }
                $lastStall = $now
            }
            elseif ($late -gt 6000 -and ($now - $lastStall).TotalSeconds -ge 15) {
                $lastStall = $now
                $stallNow = $true
                Write-Log ("guardian woke $([int]$late) ms late: the PC was stalled; acting now")
                Write-Journal 'stall' "woke $([int]$late) ms late; free ${avail}MB; commit ${commit}%"
                $script:stalls.Add($now)
                $script:stallBoostUntil = $now.AddMinutes(10)    # FR-29
            }
        }
        while ($script:stalls.Count -gt 0 -and ($now - $script:stalls[0]).TotalMinutes -gt 10) { $script:stalls.RemoveAt(0) }
        # FR-42: someone is using the pointer while the PC strains: free it first.
        $ptrLate = 0
        if ($script:lastTick) { $ptrLate = ($tickStart - $script:lastTick).TotalMilliseconds - ($sleep * 1000) }
        if ($ptrLate -gt 120000 -or (Test-WakeSettling (($tickStart - $script:resumedAt).TotalSeconds))) { $ptrLate = 0 }
        if (Test-PointerAtRisk ([PCG]::IdleSeconds()) $ptrLate $cpu $script:cpuTrigger) {
            Rescue-Pointer $procs ("{0}% processor, tick {1} ms late" -f $cpu, [int][math]::Max(0, $ptrLate))
        }
        # FR-43: the pointer's own measured wait. First lag: lift efficiency
        # mode and core limits. Still lagging next tick: lift every limit.
        if ($script:touchWatch) { try { Step-Touchpad $now } catch {} }    # FR-57
        $pv = 'none'
        if ($script:ptrWatch) {
            $pw = [PointerWatch]::Take()
            $pv = Get-PointerVerdict $pw[0] $pw[1] $pw[2]
            if ($pv -eq 'lag') {
                $script:ptrLagRun++
                $why = "pointer measured lagging: $($pw[1]) of $($pw[0]) moves 100 ms+ late, worst $($pw[2]) ms"
                Rescue-Pointer $procs $why
                # FR-45: go straight to the stronger fix once it has proved itself.
                # Use ContainsKey to avoid auto-vivifying empty entries in brain.fix
                $ptrFix = if ($script:brain.fix.ContainsKey('pointer rescue')) { $script:brain.fix['pointer rescue'] } else { @{} }
                $allFix = if ($script:brain.fix.ContainsKey('lift every limit')) { $script:brain.fix['lift every limit'] } else { @{} }
                if ($script:ptrLagRun -eq 1 -and (Test-PreferLiftAll $ptrFix $allFix)) { $script:ptrLagRun = 2 }
                if ($script:ptrLagRun -eq 1) { Register-Fix 'pointer rescue' }
                if ($script:ptrLagRun -eq 2) { Register-Fix 'lift every limit' }
                if ($script:ptrLagRun -ge 2) {
                    $n = Restore-Priorities $procs
                    foreach ($id in @($throttled.Keys)) {
                        if ($procs.ContainsKey($id)) { try { $procs[$id].PriorityClass = $throttled[$id] } catch {} }
                        $throttled.Remove($id)
                    }
                    if ($script:ptrLagRun -eq 2) { Write-Log "pointer still lagging ($why): every background limit lifted ($n programs)" }
                }
            } elseif ($pv -eq 'ok') { $script:ptrLagRun = 0 }
        }
        # BL-2..BL-6: learn from what was felt this tick.
        $tickSec = 0
        if ($script:lastTick) { $tickSec = [math]::Min(30, [math]::Max(0, ($tickStart - $script:lastTick).TotalSeconds)) }
        $lagW = 0
        if (($pv -eq 'lag') -or (Test-UiSlow $fLag)) { $lagW = 1 }
        if ($stallNow -or ($pv -eq 'lag' -and $pw[2] -ge 500)) { $lagW = 2 }
        $fnNow = $script:tickFront[1]
        try { Update-Brain $procs ([PCG]::IdleSeconds()) $lagW ($pv -eq 'lag') $cpu $avail $commit $total $fnNow $tickSec } catch {}
        $script:lastTick = Get-Date

        # ---- rhythm (FR-38): which hours of the week usually bring pressure.
        # "heading" is left out on purpose: expectation widens it, and counting
        # it would keep an hour expected for ever.
        if ($tight -or $critical -or $emergency -or $stallNow) { $script:rhyPressed = $true }
        $mk = $now.ToString('yyyyMMddHHmm')
        if ($mk -ne $script:rhyMinute) {
            $script:rhyMinute = $mk
            $script:rhyMinutes++
            if ($script:rhyPressed) { $script:rhyHits++ }
            $script:rhyPressed = $false
            $slotNow = Get-RhythmSlot $now
            if ($slotNow -ne $script:rhySlot) {
                if ($script:rhyMinutes -ge 20) {
                    $script:rhythm[$script:rhySlot] = Get-RhythmValue $script:rhythm[$script:rhySlot] ($script:rhyHits / $script:rhyMinutes)
                    $inv = [Globalization.CultureInfo]::InvariantCulture
                    Save-Atomic $rhythmFile @($script:rhythm | ForEach-Object { $_.ToString($inv) })
                }
                $script:rhySlot = $slotNow; $script:rhyMinutes = 0; $script:rhyHits = 0
            }
            $was = $script:expect
            $script:expect = Test-RhythmBusy $script:rhythm $now
            if ($script:expect -and -not $was) { Write-Log 'this hour usually brings memory pressure: looking further ahead' }
            elseif ($was -and -not $script:expect) { Write-Log 'the usual busy hour has passed: normal look-ahead again' }
        }

        # ---- memory: release what background programs hold but do not need
        $gap = if ($emergency) { $GAP_EMERG } elseif ($critical) { $GAP_CRIT } elseif ($heading) { 10 } else { $GAP_NORMAL }
        # Back off while releases find nothing: repeating a pass that frees 0 MB
        # every 20 s only churns the disk, which makes programs answer slowly and
        # looks exactly like the freeze this program exists to prevent.
        $gap = $gap * (1 + [Math]::Min($script:dryPasses, 4))

        # FR-54: know when the cure has stopped working.
        if ($critical -or $emergency) {
            if ($null -eq $script:pressureSince) { $script:pressureSince = $now }
            $script:roomSince = $null
        } else {
            $script:pressureSince = $null
            if ($null -eq $script:roomSince) { $script:roomSince = $now }
            if ($script:shortage -and ($now - $script:roomSince).TotalSeconds -ge 120) {
                $script:shortage = $false; $script:passes.Clear()
                Write-Log 'memory shortage over: normal release again'
            }
        }
        if (-not $script:shortage -and (Get-ShortageVerdict $script:passes $now $script:pressureSince)) {
            $script:shortage = $true
            $top = ($script:tickTopUsers | ForEach-Object { "$($_.Name) $($_.MB) MB" }) -join ', '
            Write-Journal 'shortage' "programs need more memory than this PC has; releasing more would only churn the disk; top: $top"
            Write-Log "memory shortage: releases are futile, holding back; top: $top"
            $c = Close-IdleHelpers $procs
            if ($c) { Write-Log ("closed helpers of programs not in use: " + ($c -join ', ')) }
        }
        if ($script:shortage) {
            $gap = $gap * 4
            if (($now - $script:lastShortNotice).TotalMinutes -ge 15) {
                $script:lastShortNotice = $now
                $front = $script:tickFront[1]
                $big = @($script:tickTopUsers | Where-Object { $_.Name -ne $front } | Select-Object -First 2)
                $what = ($big | ForEach-Object { "$($_.Name) (gives back about $($_.MB) MB)" }) -join ' or '
                Show-Notice 'This PC needs more memory than it has' "Releasing more would only make it slower. To stop the lag, close $what, or close tabs and windows you are not using."
                $lastWarn = $now
            }
        }
        if (($tight -or $heading -or $critical -or $emergency) -and ($now - $lastTrim).TotalSeconds -ge $gap -and
            (-not $script:ioStorm -or $emergency)) {
            $floor = if ($critical -or $emergency) { $FLOOR_CRIT } else { $FLOOR_TIGHT }
            $cool = if ($emergency -or $critical) { 8 } else { $TRIM_COOLDOWN }
            $swPh.Restart()
            # First the gentle lever (Windows reuses background memory first),
            # then the release. While memory is only tight, only programs that are
            # doing nothing are emptied; a working one would read it all back.
            [void](Lower-MemPriority $procs ($critical -or $emergency))
            $r = Trim-Background $procs $floor $false $cool 150 ($script:shortage -or -not ($critical -or $emergency))
            if ($critical -or $emergency) {
                $script:passes.Add(@{ at = $now; freed = $r[1]; avail = $avail })
                while ($script:passes.Count -gt 0 -and ($now - $script:passes[0].at).TotalSeconds -gt 300) { $script:passes.RemoveAt(0) }
            }
            $phaseMem = $swPh.ElapsedMilliseconds
            if ($r[1] -lt 8) { $script:dryPasses++ } else { $script:dryPasses = 0 }
            $stats.trims++; $stats.freedMB += $r[1]
            $lastTrim = $now
            $after = 0; $t2 = 0; $c2 = 0
            [PCG]::Mem([ref]$after, [ref]$t2, [ref]$c2)
            $why = if ($emergency) { 'emergency' } elseif ($critical) { 'critical' } elseif ($foreseen -and -not $tight) { "foreseen: $($script:foreseeWhy)" } elseif ($heading -and -not $tight) { "falling $([int]$fall) MB/s, about $([int]$secondsLeft) s left" } else { 'tight' }
            Write-Log ("memory $why (free $avail MB, commit $commit%): released $($r[1]) MB from $($r[0]) background programs; free now $after MB; in front: $($r[2])")
            if ($critical -or $emergency) {
                Write-Journal 'memory' "$why; released $($r[1])MB from $($r[0]) programs; free $after MB; in front: $($r[2])"
            }
            $hist.Clear()
        }

        # Memory priorities go back to normal after two minutes with room to spare.
        if ($tight -or $heading -or $critical -or $emergency) { $lastPressure = $now }
        elseif ($memLow.Count -gt 0 -and ($now - $lastPressure).TotalSeconds -ge 120) { Restore-MemPriority $procs }

        if (($critical -or $emergency) -and ($now - $lastWarn).TotalMinutes -ge 8) {
            $top = ($script:tickTopUsers | ForEach-Object { "$($_.Name) $($_.MB) MB" }) -join ', '
            Show-Notice 'Memory is almost full' "Close something you are not using to avoid a freeze. Biggest: $top"
            Write-Log "memory critical: notice shown; biggest: $top"
            $lastWarn = $now
        }

        # ---- rescue ladder (FR-11): L1 is the periodic release above; escalate when
        # the PC is critical, out of memory, or has just stalled.
        $level = 0; $ladderWhy = ''
        if ($stallNow) { $level = 3; $ladderWhy = 'the PC stalled' }
        elseif ($emergency) {
            if (($now - $script:emergencySince).TotalSeconds -ge 60) {
                $level = 3; $ladderWhy = "emergency for over a minute ($avail MB free, $commit% commit)"
            } else {
                $level = 2; $ladderWhy = "emergency ($avail MB free, $commit% commit)"
            }
        }
        elseif ($critical) { $level = 2; $ladderWhy = "critical ($avail MB free, $commit% commit)" }
        if (-not $emergency) { $script:emergencySince = $now }
        $ladderGap = if ($level -ge 3) { 30 } else { 15 }
        if ($level -gt 0 -and ($now - $script:lastRescue).TotalSeconds -ge $ladderGap) {
            $script:lastRescue = $now
            $freed = Invoke-RescueLevel $level $procs $now $avail $commit $ladderWhy ($tight -or $heading -or $critical -or $emergency)
            $lastTrim = $now
            $stats.freedMB += $freed
        }

        # ---- processor: act after it has stayed saturated, undo after it has stayed calm
        $swPh.Restart()
        if ($cpu -ge $CPU_LOWER_AT) { $busyRuns++; $calmRuns = 0 }
        elseif ($cpu -le ($CPU_LOWER_AT - 22)) { $calmRuns++; $busyRuns = 0 }
        else { $busyRuns = 0; $calmRuns = 0 }
        # A stuck program that needs the processor gets background calmed at 50%.
        $forHang = ($cpu -ge 50) -and (($now - $script:hangCalm).TotalSeconds -lt 30)
        $saturated = ($busyRuns -ge 2) -or ($cpu -ge 92 -and $busyRuns -ge 1)
        # Learned repeat offenders are stepped down from 70%, before saturation.
        $forHog = ($hogs.Count -gt 0) -and ($cpu -ge 60)
        $forLag = $predicted -and ($cpu -ge 50)          # FR-48
        if ($forLag -and -not ($saturated -or $forHang)) { $saturated = $true }
        if (-not $squeezed -and ($saturated -or $forHang -or $forHog) -and ($now - $script:calmAt).TotalSeconds -ge 10) {
            $script:calmAt = $now
            $only = if ($saturated -or $forHang) { $null } else { $hogs }
            $names = Calm-Background $procs $only
            if ($names) { $stats.calms++; Write-Log ("processor at $cpu%: lowered background: " + ($names -join ', ')) }
        } elseif ($calmRuns -ge 4 -and ($lowered.Count -gt 0 -or $ecoSet.Count -gt 0)) {
            $n = Restore-Priorities $procs
            Write-Log "processor calm ($cpu%): priority restored for $n programs"
            $cpuHist.Clear()
        }
        if ($cpu -ge $CPU_BOOST_AT -or $emergency) { Boost-Front $procs }
        elseif ($calmRuns -ge 4) { foreach ($id in @($script:frontBoost.Keys)) { Unboost-Front $id $procs } }
        Step-KeptYield $procs $cpu $now
        $phaseCpu = $swPh.ElapsedMilliseconds

        # ---- frozen windows (the thing you would notice first)
        if (($now - $lastHung).TotalSeconds -ge 3) {
            $lastHung = $now
            $swPh.Restart(); Check-Hung $procs $now; $phaseHung = $swPh.ElapsedMilliseconds
        }

        # ---- runaways (once a minute) and start-up entries (every 10 minutes)
        if (-not $squeezed -and ($now - $lastRun).TotalSeconds -ge 60) {
            $lastRun = $now
            Check-Runaways $procs
            Check-Growth $procs $now $total      # FR-5 compares 60 s baselines
        }
        if (($now - $lastAuto).TotalMinutes -ge 10) { $lastAuto = $now; Check-Autostart; Update-Spare $true; Load-Helpers }

        # ---- you stepped away: one thorough release per absence
        $idle = [PCG]::IdleSeconds()
        if ($idle -ge 480 -and -not $idleDone -and $commit -ge 55 -and -not $script:ioStorm) {
            $r = Trim-Background $procs 40 $true 0
            $stats.trims++; $stats.freedMB += $r[1]
            $idleDone = $true
            Write-Log "you have been away 8 minutes: thorough release, $($r[1]) MB from $($r[0]) programs"
        } elseif ($idle -lt 60) { $idleDone = $false }

        Roll-Day $now
        Roll-Week $now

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

        # ---- Bluetooth (every 5 minutes, only while you are away: the WinRT radio
        # query can wait on the driver for seconds, which must never hit a busy tick)
        if (($now - $lastBt).TotalMinutes -ge 5 -and $idle -ge 60 -and -not ($tight -or $critical -or $emergency)) {
            $lastBt = $now
            $bs = Bluetooth-State
            if ($bs -eq 'idle') {
                if (-not $btIdleSince) { $btIdleSince = $now }
                elseif (($now - $btIdleSince).TotalMinutes -ge $BT_IDLE_MINUTES) {
                    if (Bluetooth-Off) {
                        try { Set-Content -Path $btMarker -Value "PotatoGuard switched Bluetooth off on $((Get-Date).ToString('o')) because nothing was connected for $BT_IDLE_MINUTES minutes." } catch {}
                        Write-Log "Bluetooth switched off: nothing connected for $BT_IDLE_MINUTES minutes"
                    }
                    $btIdleSince = $null
                }
            } else {
                $btIdleSince = $null
                # The radio is on again: it is yours again, so uninstall must not
                # switch it on a second time.
                if ($bs -ne 'unknown') { Remove-Item -LiteralPath $btMarker -Force -ErrorAction SilentlyContinue }
            }
        }

        # ---- is there a newer version? (FR-31) Only while you are away and the PC
        # is calm, so the request can never compete with your work, and at most
        # every six hours. One find is enough for the whole session.
        if (-not $script:updateTag -and -not $squeezed -and $idle -ge 60 -and -not $script:ioStorm -and
            -not ($critical -or $emergency) -and ($now - $script:lastUpdate).TotalHours -ge 6) {
            $script:lastUpdate = $now
            $rel = Get-NewestRelease
            if ($rel -and (Test-UpdateNewer $rel.Tag)) {
                $script:updateTag = ($rel.Tag -replace '^[vV]', '').Trim()
                $script:updateUrl = $rel.Url
                if ($script:miUpdate) {
                    $script:miUpdate.Text = "Update to $($script:updateTag) now"
                    $script:miUpdate.Visible = $true
                }
                Write-Log "update $($script:updateTag) is available (running ${VERSION}): $($rel.Url)"
                if ($script:updateTag -ne $script:updateSeen -and (Test-Path $manualFile)) {
                    $script:updateNoticeDue = $true
                    Write-Journal 'update' "available $($script:updateTag); running $VERSION"
                }
            }
        }
        # BL-1: automatic updates install while you are away and the PC is calm.
        # One try per session; a failure falls back to the click notice.
        if ($script:updateTag -and -not $script:autoTried -and -not (Test-Path $manualFile) -and $idle -ge 300 -and
            -not $squeezed -and -not ($critical -or $emergency) -and $hungSince.Count -eq 0) {
            $script:autoTried = $true
            $script:autoUpdating = $true
            $script:updateRequested = $true
            Write-Log "update $($script:updateTag): installing automatically while the PC is idle"
        }
        if ($script:updatedNoticeDue -and $idle -lt 30) {
            $script:updatedNoticeDue = $false
            Remove-Item -LiteralPath $updatedFromFile -Force -ErrorAction SilentlyContinue
            Show-Notice "PotatoGuard updated to $VERSION" "It installed itself while you were away (was $($script:updatedFrom)). Nothing else changed."
        }
        # The check runs while you are away; the notice waits until you are back,
        # and only then is the version recorded as announced (FR-31).
        if ($script:updateNoticeDue -and $idle -lt 30) {
            $script:updateNoticeDue = $false
            $script:updateSeen = $script:updateTag
            try { Set-Content -Path $updateSeenFile -Value $script:updateTag } catch {}
            Show-Notice "PotatoGuard $($script:updateTag) is ready - click to update" "You are running ${VERSION}. Click here and it downloads, checks and installs the new version by itself. (Or later: right-click the tray icon, Update to $($script:updateTag) now.)" $true
        }

        # ---- temp files (FR-41): once a day, while you are away and the disk is calm.
        if (-not $squeezed -and -not $script:ioStorm -and $idle -ge 300 -and ($now - $script:lastTempClean).TotalHours -ge 24) {
            $script:lastTempClean = $now
            try { Set-Content -Path $tempCleanFile -Value $now.ToString('o') } catch {}
            $tc = Clean-Temp 2000
            if ($tc[0] -gt 0) { Write-Log "temp files: removed $($tc[0]) files older than 3 days ($($tc[1]) MB)" }
        }

        # ---- the Windows desktop itself (FR-10)
        if (($now - $lastShell).TotalSeconds -ge 20) {
            $lastShell = $now
            $swPh.Restart(); [void](Check-Shell $procs $now); $phaseShell = $swPh.ElapsedMilliseconds
        }

        # ---- housekeeping every 5 minutes: keep our own footprint tiny
        if (($now - $lastHouse).TotalMinutes -ge 5) {
            $lastHouse = $now
            try {
                $selfProc = [System.Diagnostics.Process]::GetCurrentProcess()
                [void][PCG]::EmptyWorkingSet($selfProc.Handle)
                if ($script:ptrWatch) { [PointerWatch]::Warm() }    # FR-43: hook code back in memory
            } catch {}
            try {                                                       # BL-2..BL-7
                if ($script:brain.day -ne $now.Date.ToString('yyyy-MM-dd')) { Fade-Brain }
                Apply-Brain
                Save-Brain
            } catch {}
            [GC]::Collect()
            if ($skipUntil.Count -gt 0) {
                # A record for a process that no longer exists has no meaning:
                # its id can be reused. Expired records go too.
                foreach ($k in @($skipUntil.Keys)) {
                    if ($skipUntil[$k] -lt $now -or -not $procs.ContainsKey($k)) { $skipUntil.Remove($k) }
                }
                foreach ($k in @($retake.Keys)) { if (-not $procs.ContainsKey($k)) { $retake.Remove($k) } }
                foreach ($k in @($lastTrimmed.Keys)) { if (-not $procs.ContainsKey($k)) { $lastTrimmed.Remove($k) } }
            }
            foreach ($id in @($wsBase.Keys)) { if (-not $procs.ContainsKey($id)) { $wsBase.Remove($id) } }
        }

        # ---- self-cost guard (PB-4): a tick that took too long is logged once an hour
        $costMs = ((Get-Date) - $tickStart).TotalMilliseconds
        if ($script:tickMs.Count -ge 240) { $script:tickMs.RemoveAt(0) }
        $script:tickMs.Add([int]$costMs)      # the weekly report's own evidence
        if ($costMs -gt 250 -and ($now - $lastSlow).TotalMinutes -ge 60) {
            $lastSlow = $now
            Write-Log "a guardian tick took $([int]$costMs) ms with $($procs.Count) processes (scan $phaseScan, disk+windows $phaseExtra, hung $phaseHung, shell $phaseShell, cpu $phaseCpu, mem $phaseMem)"
        }

        # ---- the guard must be able to run exactly when the PC is in trouble. At
        # BelowNormal it was starved by the very programs it had to calm (it woke
        # seconds late at 100% processor). It steps up while there is work to do,
        # and back down the moment there is not: level with other programs while
        # the processor is busy, ahead of them only while something is wrong.
        # 1.5.1: BelowNormal left it starved for 8-24 s when the processor
        # jumped to 100% between two ticks, so a stall was only seen after it.
        $wantPri = if ($critical -or $emergency -or $script:slowFront -gt 0 -or $hungSince.Count -gt 0 -or
                       $cpu -ge 75 -or $now -lt $script:stallBoostUntil) { 'AboveNormal' } else { 'Normal' }
        if ($wantPri -ne $script:selfPri) {
            try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = $wantPri; $script:selfPri = $wantPri } catch {}
        }

        # ---- pace: quick under pressure, slow when there is plenty of room
        $sleep = 8
        if ($emergency -or $script:slowFront -gt 0) { $sleep = 1 }
        elseif ($critical -or $heading -or $cpu -ge 90 -or $hungSince.Count -gt 0) { $sleep = 2 }
        elseif ($tight -or $cpu -ge 75) { $sleep = 4 }
        elseif ($idle -ge 300) { $sleep = 20 }
        if ($script:expect -and $sleep -gt 4) { $sleep = if ($idle -ge 300) { 8 } else { 4 } }   # FR-38
        # Sleep in small steps, pumping the tray's message queue so its menu and
        # balloon tips stay responsive without a second process or a busy loop.
        $wake = (Get-Date).AddSeconds($sleep)
        $nap = 0
        while ((Get-Date) -lt $wake) {
            if ((++$nap % 5) -eq 0 -and (Test-Path $stopFile)) { break }   # FR-55: hand over within a second
            if ($script:ptrWatch -and [PointerWatch]::SlowSoFar() -ge 3) { break }   # FR-43: act now
            [System.Windows.Forms.Application]::DoEvents()
            Start-Sleep -Milliseconds 200
        }
        $script:errRun = 0      # a tick that finished resets the error run
    } catch {
        $script:errRun++
        if ($script:errRun -le 3 -or ((Get-Date) - $script:errAt).TotalMinutes -ge 1) {
            $script:errAt = Get-Date
            Write-Log ("unexpected error #$($script:errRun) at line $($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message); carrying on")
        }
        Start-Sleep -Seconds 5      # a failing tick must not spin
    }
}
