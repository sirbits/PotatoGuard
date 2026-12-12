# Builds dist\PotatoGuard-Setup.exe: a small setup program with every script
# embedded, compiled by the C# compiler that ships with Windows (.NET Framework
# 4.x). No runtime to install beyond what Windows already has.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File make-icon.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File make-installer.ps1
#
# What the EXE does:
#   PotatoGuard-Setup.exe              small setup window, then live progress
#   PotatoGuard-Setup.exe /S [args]    silent: no window, runs install.ps1, exits with its code
#   PotatoGuard-Setup.exe /verify      unpack only, leave a manifest, install nothing
#
# Antivirus friendliness, on purpose:
#   * scripts are embedded as readable text, not base64 blobs, so the EXE
#     contains the same code a reviewer can read in the repository;
#   * the payload is unpacked to %LOCALAPPDATA%\PotatoGuard\setup and kept
#     there (it is where uninstall.ps1 lives), not to %TEMP% and deleted;
#   * only the icon and the picture are stored as bytes.
#   It is still an unsigned binary: SmartScreen can ask for confirmation, and
#   signing it with a real certificate is the only way to remove that.
param(
    [string]$Version = '1.8.1',
    [string]$OutDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'dist'),
    # Sign the setup with a certificate from this account's stores. The matching
    # thumbprint must then be pinned in src\guardian.ps1 ($PINNED_THUMBPRINT),
    # or every client refuses the update it downloads.
    [string]$CertThumbprint = ''
)

$ErrorActionPreference = 'Stop'
$here = Split-Path $PSScriptRoot -Parent      # the repository root
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw 'The .NET Framework C# compiler (csc.exe) was not found; it ships with Windows 10 and 11.' }
if (-not (Test-Path (Join-Path $here 'assets\potatoguard.png'))) { throw 'assets\potatoguard.png is missing; run tools\make-icon.ps1 first.' }

# Repository paths. The setup package itself is flat: every file is unpacked
# side by side under its own name, which is where install.ps1 looks first.
$payload = @(
    'install\install.ps1', 'install\install-admin.ps1', 'install\uninstall.ps1',
    'src\guardian.ps1', 'src\guardian-admin.ps1',
    'src\start.vbs', 'src\rescue.vbs', 'src\watchdog.ps1', 'src\watchdog.vbs', 'src\system-relief.ps1',
    'assets\potatoguard.ico', 'assets\potatoguard.png', 'README.md', 'CHANGELOG.md', 'docs\SPEC.md', 'LICENSE'
)
$textExt = @('.ps1', '.vbs', '.md', '.txt', '.lic')
$textNames = @(); $textBody = @()
$binNames = @(); $binBody = @()
$count = 0

foreach ($f in $payload) {
    $p = Join-Path $here $f
    if (-not (Test-Path $p)) { throw "$f is missing: the setup would be incomplete" }
    $f = Split-Path $f -Leaf
    $count++
    $ext = [System.IO.Path]::GetExtension($f).ToLowerInvariant()
    if ($textExt -contains $ext) {
        $text = [System.IO.File]::ReadAllText($p)
        $text = $text -replace "`r`n", "`n"
        $textNames += '"' + $f + '"'
        # C# verbatim string: opens with @" and closes with a single quote.
        $textBody += '@"' + ($text -replace '"', '""') + '"'
    } else {
        $bytes = [System.IO.File]::ReadAllBytes($p)
        $binNames += '"' + $f + '"'
        $binBody += '"' + [Convert]::ToBase64String($bytes) + '"'
    }
}

$template = @'
using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

[assembly: AssemblyTitle("PotatoGuard Setup")]
[assembly: AssemblyProduct("PotatoGuard")]
[assembly: AssemblyDescription("Installs PotatoGuard on this PC.")]
[assembly: AssemblyCompany("")]
[assembly: AssemblyVersion("__VER__.0")]
[assembly: AssemblyFileVersion("__VER__.0")]

static class Program
{
    public const string Version = "__VER__";

    // Readable text first, then the two binary files.
    static readonly string[] TextNames = new string[] { __TEXT_NAMES__ };
    static readonly string[] TextBody  = new string[] { __TEXT_BODY__ };
    static readonly string[] BinNames  = new string[] { __BIN_NAMES__ };
    static readonly string[] BinBody   = new string[] { __BIN_BODY__ };

    public static string SetupDir()
    {
        string baseDir = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PotatoGuard");
        return Path.Combine(baseDir, "setup");
    }

    public static string Unpack()
    {
        string dir = SetupDir();
        Directory.CreateDirectory(dir);
        UTF8Encoding utf8 = new UTF8Encoding(false);
        for (int i = 0; i < TextNames.Length; i++)
            File.WriteAllText(Path.Combine(dir, TextNames[i]), TextBody[i], utf8);
        for (int i = 0; i < BinNames.Length; i++)
            File.WriteAllBytes(Path.Combine(dir, BinNames[i]), Convert.FromBase64String(BinBody[i]));
        return dir;
    }

    public static byte[] Raw(string name)
    {
        for (int i = 0; i < BinNames.Length; i++)
            if (BinNames[i] == name) return Convert.FromBase64String(BinBody[i]);
        return null;
    }

    public static ProcessStartInfo InstallInfo(string dir, string extra)
    {
        ProcessStartInfo psi = new ProcessStartInfo("powershell.exe",
            "-NoProfile -ExecutionPolicy Bypass -File \"" + Path.Combine(dir, "install.ps1") + "\"" + extra);
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        psi.WorkingDirectory = dir;
        psi.RedirectStandardOutput = true;
        psi.RedirectStandardError = true;
        psi.StandardOutputEncoding = Encoding.UTF8;
        psi.StandardErrorEncoding = Encoding.UTF8;
        return psi;
    }

    [STAThread]
    static int Main(string[] args)
    {
        bool silent = false, verify = false;
        StringBuilder extra = new StringBuilder();
        foreach (string a in args)
        {
            if (a.Equals("/S", StringComparison.OrdinalIgnoreCase) || a.Equals("--silent", StringComparison.OrdinalIgnoreCase)) silent = true;
            else if (a.Equals("/verify", StringComparison.OrdinalIgnoreCase)) verify = true;
            else extra.Append(' ').Append(a);
        }

        string dir = Unpack();

        if (verify)
        {
            File.WriteAllText(Path.Combine(dir, "manifest.txt"), Version + Environment.NewLine + string.Join(Environment.NewLine, TextNames) + Environment.NewLine + string.Join(Environment.NewLine, BinNames));
            return 0;
        }

        if (silent)
        {
            using (Process p = new Process())
            {
                p.StartInfo = InstallInfo(dir, extra.ToString());
                // Drain both pipes: reading one to the end while the other fills
                // its buffer would deadlock the child.
                p.OutputDataReceived += delegate { };
                p.ErrorDataReceived += delegate { };
                p.Start();
                p.BeginOutputReadLine();
                p.BeginErrorReadLine();
                // Timeout on purpose: the guardian install.ps1 starts inherits our
                // stdout pipe and outlives the script, so a parameterless
                // WaitForExit would block until that guardian is killed.
                if (!p.WaitForExit(180000)) { try { p.Kill(); } catch { } return 1; }
                return p.ExitCode;
            }
        }

        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        using (SetupForm f = new SetupForm(dir, extra.ToString()))
        {
            Application.Run(f);
        }
        return 0;
    }
}

static class Ui
{
    // Roasted-potato background: warm brown gradient, cream ink, green accents.
    public static readonly Color Bg = ColorTranslator.FromHtml("#3A2C1B");
    public static readonly Color BgTop = ColorTranslator.FromHtml("#4C3A24");
    public static readonly Color BgBottom = ColorTranslator.FromHtml("#2B1F13");
    public static readonly Color Line = ColorTranslator.FromHtml("#4A3A26");
    public static readonly Color Ink = ColorTranslator.FromHtml("#F8EFDC");
    public static readonly Color Body = ColorTranslator.FromHtml("#DCC8A4");
    public static readonly Color Muted = ColorTranslator.FromHtml("#B7A183");
    public static readonly Color Faint = ColorTranslator.FromHtml("#9A8465");
    public static readonly Color Accent = ColorTranslator.FromHtml("#3C8646");
    public static readonly Color AccentHot = ColorTranslator.FromHtml("#489A53");
    public static readonly Color AccentDown = ColorTranslator.FromHtml("#33753C");
    public static readonly Color Track = ColorTranslator.FromHtml("#4B3823");
    public static readonly Color Warn = ColorTranslator.FromHtml("#E8A33D");
    // Secondary buttons (Back, Cancel, the close box): a filled brown box.
    public static readonly Color Btn = ColorTranslator.FromHtml("#6A5234");
    public static readonly Color BtnHot = ColorTranslator.FromHtml("#7D6242");
    public static readonly Color BtnDown = ColorTranslator.FromHtml("#58432A");
    public static readonly Color BtnLine = ColorTranslator.FromHtml("#8A6D4C");

    public static Font Font(float size, FontStyle style)
    {
        return new Font("Segoe UI", size, style, GraphicsUnit.Point);
    }

    public static GraphicsPath Round(Rectangle r, int radius)
    {
        GraphicsPath p = new GraphicsPath();
        int d = radius * 2;
        if (d > r.Height) d = r.Height;
        if (d > r.Width) d = r.Width;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    public static void Draw(Graphics g, string text, Font font, Color color, Rectangle bounds, TextFormatFlags extra)
    {
        TextRenderer.DrawText(g, text, font, bounds, color,
            TextFormatFlags.NoPadding | TextFormatFlags.EndEllipsis | extra);
    }
}

class FlatButton : Control
{
    public bool Primary;
    public bool Hot, Down;

    public FlatButton(string text, bool primary)
    {
        Text = text; Primary = primary;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        // Drawn over the window's own gradient, not on a flat box of its own.
        SetStyle(ControlStyles.SupportsTransparentBackColor, true);
        BackColor = Color.Transparent;
        Cursor = Cursors.Hand;
    }

    protected override void OnMouseEnter(EventArgs e) { Hot = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { Hot = false; Down = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { Down = true; Invalidate(); base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { Down = false; Invalidate(); base.OnMouseUp(e); }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
        Rectangle r = new Rectangle(0, 0, Width, Height);

        if (Primary)
        {
            Color a = Ui.Accent, b = Ui.AccentHot;
            if (Down) { a = Ui.AccentDown; b = Ui.AccentDown; }
            else if (!Hot) b = Ui.Accent;
            using (GraphicsPath path = Ui.Round(new Rectangle(0, 0, Width - 1, Height - 1), 1))
            using (LinearGradientBrush br = new LinearGradientBrush(new Rectangle(0, 0, Width, Height), a, b, 90f))
                g.FillPath(br, path);
            Ui.Draw(g, Text, Font, Color.White, r, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        }
        else
        {
            using (GraphicsPath path = Ui.Round(new Rectangle(0, 0, Width - 1, Height - 1), 1))
            {
                using (SolidBrush br = new SolidBrush(Down ? Ui.BtnDown : (Hot ? Ui.BtnHot : Ui.Btn))) g.FillPath(br, path);
                using (Pen pen = new Pen(Ui.BtnLine)) g.DrawPath(pen, path);
            }
            Ui.Draw(g, Text, Font, Ui.Ink, r, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        }
        base.OnPaint(e);
    }
}

class SetupForm : Form
{
    [DllImport("user32.dll")] static extern bool ReleaseCapture();
    [DllImport("user32.dll")] static extern IntPtr SendMessage(IntPtr hWnd, int msg, int wParam, int lParam);

    enum State { Ready, Running, Done, Failed }

    readonly string _dir;
    readonly string _extra;
    readonly Image _mark;
    readonly Font _titleFont, _tagFont, _smallFont;
    readonly FlatButton _go, _x, _back;
    readonly Timer _tick;
    int _mode;
    int _page;          // 0 welcome, 1 Windows Update, 2 progress
    int _hot = -1;      // update option under the mouse

    // The Windows Update choice has a page of its own: three options, all
    // visible at once, with what the chosen one means underneath.
    static readonly string[] ModeName = { "Saturday and Sunday only", "Off (paused)", "Leave Windows Update alone" };
    static readonly string[] ModeArg  = { " -WeekendUpdates", "", " -NoUpdatePause" };
    static readonly string[] ModeNote = {
        "Paused Monday to Friday, allowed at the weekend",
        "No security patches will arrive",
        "PotatoGuard does not touch updates" };

    static Rectangle OptRect(int i) { return new Rectangle(Pad, Top0 + i * 20, W - Pad * 2, 20); }
    // BL-1: on the welcome page, one tick box under the description.
    static Rectangle AutoRect() { return new Rectangle(Pad, Top0 + 52, 260, 20); }
    bool _auto = true;
    Process _proc;
    bool _cancelled;
    State _state = State.Ready;
    float _shown, _target;
    string _step = "Ready to install";
    int _code;

    const int W = 420, H = 210, Pad = 20;
    // Top0: first row under the heading. BtnW/BtnH/BtnY: the bottom button row.
    const int Top0 = 78, BtnW = 86, BtnH = 28, BtnY = H - Pad - BtnH;

    public SetupForm(string dir, string extra)
    {
        // A choice given on the command line preselects the control.
        int mode = 0;
        if (extra.IndexOf("-NoUpdatePause", StringComparison.OrdinalIgnoreCase) >= 0) mode = 2;
        if (extra.IndexOf("-ManualUpdates", StringComparison.OrdinalIgnoreCase) >= 0) _auto = false;
        _dir = dir; _extra = extra.Replace(" -NoUpdatePause", "").Replace(" -WeekendUpdates", "").Replace(" -ManualUpdates", "").Replace(" -AutoUpdates", "");

        byte[] png = Program.Raw("potatoguard.png");
        try { _mark = Image.FromStream(new MemoryStream(png)); } catch { }

        _titleFont = Ui.Font(14.5f, FontStyle.Bold);
        _tagFont = Ui.Font(8.5f, FontStyle.Regular);
        _smallFont = Ui.Font(8.75f, FontStyle.Regular);

        Text = "PotatoGuard " + Program.Version;
        FormBorderStyle = FormBorderStyle.None;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new Size(W, H);
        BackColor = Ui.Bg;
        DoubleBuffered = true;
        KeyPreview = true;

        // One button: Next, Install, then Cancel while it runs, then Close when done.
        _go = new FlatButton("Next", true);
        _go.SetBounds(W - Pad - BtnW, BtnY, BtnW, BtnH);
        _go.Font = Ui.Font(9f, FontStyle.Bold);
        _go.Click += InstallClick;
        Controls.Add(_go);

        _back = new FlatButton("Back", false);
        _back.SetBounds(W - Pad - BtnW * 2 - 8, BtnY, BtnW, BtnH);
        _back.Font = _go.Font;
        _back.Visible = false;
        _back.Click += delegate { if (_state == State.Ready) ShowPage(0); };
        Controls.Add(_back);
        _mode = mode;

        _x = new FlatButton("x", false);
        _x.SetBounds(W - Pad - 22, Pad - 2, 22, 22);
        _x.Font = Ui.Font(8.5f, FontStyle.Regular);
        _x.Click += delegate { if (_state != State.Running) Close(); };
        Controls.Add(_x);

        _tick = new Timer();
        _tick.Interval = 16;
        _tick.Tick += delegate
        {
            float delta = _target - _shown;
            if (Math.Abs(delta) > 0.4f) { _shown += delta * 0.2f; Invalidate(new Rectangle(Pad, Top0, W - Pad * 2, 40)); }
            else if (_shown != _target) { _shown = _target; Invalidate(new Rectangle(Pad, Top0, W - Pad * 2, 40)); }
        };
        _tick.Start();

        MouseDown += delegate(object s, MouseEventArgs e)
        {
            if (e.Button != MouseButtons.Left) return;
            if (_page == 1)
                for (int i = 0; i < 3; i++)
                    if (OptRect(i).Contains(e.Location)) { _mode = i; Invalidate(); return; }
            if (_page == 0 && _state == State.Ready && AutoRect().Contains(e.Location)) { _auto = !_auto; Invalidate(); return; }
            ReleaseCapture(); SendMessage(Handle, 0xA1, 0x2, 0);
        };
        MouseMove += delegate(object s, MouseEventArgs e)
        {
            int hot = -1;
            if (_page == 1)
                for (int i = 0; i < 3; i++) if (OptRect(i).Contains(e.Location)) hot = i;
            if (_page == 0 && _state == State.Ready && AutoRect().Contains(e.Location)) hot = 9;
            if (hot != _hot) { _hot = hot; Cursor = hot >= 0 ? Cursors.Hand : Cursors.Default; Invalidate(); }
        };
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
        using (LinearGradientBrush bg = new LinearGradientBrush(new Rectangle(0, 0, W, H), Ui.BgTop, Ui.BgBottom, 90f))
            g.FillRectangle(bg, 0, 0, W, H);
        using (Pen pen = new Pen(Ui.Line)) g.DrawRectangle(pen, 0, 0, W - 1, H - 1);

        if (_mark != null)
        {
            g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.DrawImage(_mark, new Rectangle(Pad, Pad - 2, 44, 44));
        }

        // The heading names the page; the mark stays where it is on all three.
        string title = _page == 1 ? "Windows Update" : "PotatoGuard";
        string tag = _page == 1 ? "Choose when updates may install" : Program.Version;
        Ui.Draw(g, title, _titleFont, Ui.Ink, new Rectangle(Pad + 56, Pad - 2, W - Pad * 2 - 56 - 30, 26), TextFormatFlags.Left | TextFormatFlags.VerticalCenter);
        Ui.Draw(g, tag, _tagFont, Ui.Faint, new Rectangle(Pad + 56, Pad + 24, W - Pad * 2 - 56 - 30, 18), TextFormatFlags.Left | TextFormatFlags.VerticalCenter);

        if (_page == 0)
        {
            Ui.Draw(g, "Keeps this PC responsive: it prevents freezes and rescues a stuck window without closing it.",
                _smallFont, Ui.Body, new Rectangle(Pad, Top0, W - Pad * 2, 40), TextFormatFlags.Left | TextFormatFlags.WordBreak);
            // BL-1 tick box, drawn like the update options' square markers.
            Rectangle a = AutoRect();
            Rectangle box = new Rectangle(a.X, a.Y + 5, 10, 10);
            using (GraphicsPath bp = Ui.Round(box, 1))
            using (Pen ring = new Pen(_auto ? Ui.AccentHot : Ui.Faint, 1.2f)) g.DrawPath(ring, bp);
            if (_auto)
                using (SolidBrush fill = new SolidBrush(Ui.AccentHot)) g.FillRectangle(fill, new Rectangle(box.X + 3, box.Y + 3, 5, 5));
            Ui.Draw(g, "Install PotatoGuard updates automatically", _smallFont, _auto ? Ui.Ink : (_hot == 9 ? Ui.Body : Ui.Muted),
                new Rectangle(a.X + 20, a.Y, a.Width - 20, a.Height), TextFormatFlags.Left | TextFormatFlags.VerticalCenter);
            base.OnPaint(e);
            return;
        }

        if (_page == 1)
        {
            for (int i = 0; i < 3; i++)
            {
                Rectangle o = OptRect(i);
                Rectangle dot = new Rectangle(o.X, o.Y + 5, 10, 10);
                // Square markers with barely rounded corners, like the buttons.
                using (GraphicsPath box = Ui.Round(dot, 1))
                using (Pen ring = new Pen(i == _mode ? Ui.AccentHot : Ui.Faint, 1.2f)) g.DrawPath(ring, box);
                if (i == _mode)
                    using (SolidBrush fill = new SolidBrush(Ui.AccentHot)) g.FillRectangle(fill, new Rectangle(dot.X + 3, dot.Y + 3, 5, 5));
                Color ink = i == _mode ? Ui.Ink : (i == _hot ? Ui.Body : Ui.Muted);
                Ui.Draw(g, ModeName[i], _smallFont, ink, new Rectangle(o.X + 20, o.Y, o.Width - 20, o.Height), TextFormatFlags.Left | TextFormatFlags.VerticalCenter);
            }
            // What the chosen option means. The paused one is a warning.
            Ui.Draw(g, ModeNote[_mode], _tagFont, _mode == 1 ? Ui.Warn : Ui.Faint,
                new Rectangle(Pad, Top0 + 64, W - Pad * 2, 16), TextFormatFlags.Left | TextFormatFlags.VerticalCenter);
            base.OnPaint(e);
            return;
        }

        Ui.Draw(g, _step, _smallFont, Ui.Body, new Rectangle(Pad, Top0, W - Pad * 2 - 44, 18), TextFormatFlags.Left | TextFormatFlags.VerticalCenter);
        Ui.Draw(g, Math.Round(Math.Max(0f, Math.Min(100f, _shown))) + "%", _smallFont, Ui.Faint, new Rectangle(W - Pad - 40, Top0, 40, 18), TextFormatFlags.Right | TextFormatFlags.VerticalCenter);

        Rectangle bar = new Rectangle(Pad, Top0 + 26, W - Pad * 2, 6);
        using (GraphicsPath tp = Ui.Round(bar, 1)) using (SolidBrush tb = new SolidBrush(Ui.Track)) g.FillPath(tb, tp);

        float pct = Math.Max(0f, Math.Min(100f, _shown));
        if (pct > 0.4f)
        {
            int w = (int)Math.Round(bar.Width * pct / 100f);
            if (w < 8) w = 8;
            Rectangle fill = new Rectangle(bar.X, bar.Y, w, bar.Height);
            using (GraphicsPath fp = Ui.Round(fill, 1))
            using (LinearGradientBrush fb = new LinearGradientBrush(fill, Ui.Accent, Ui.AccentHot, 0f))
                g.FillPath(fb, fp);
        }

        base.OnPaint(e);
    }

    void ShowPage(int page)
    {
        _page = page;
        _back.Visible = page == 1;
        _go.Text = page == 0 ? "Next" : "Install";
        _hot = -1; Cursor = Cursors.Default;
        _go.Invalidate();
        Invalidate();
    }

    // Next on the welcome page, Install on the Windows Update page.
    void InstallClick(object s, EventArgs e) { if (_page == 0) ShowPage(1); else Install(); }

    void CancelClick(object s, EventArgs e)
    {
        // Cancel means stop setup and close; the next run starts clean.
        _cancelled = true;
        try { if (_proc != null && !_proc.HasExited) _proc.Kill(); } catch { }
        Close();
    }

    void Install()
    {
        _state = State.Running;
        _go.Text = "Cancel";
        _go.Primary = false;
        _go.Click -= InstallClick;
        _go.Click += CancelClick;
        _target = 4; _step = "Preparing";
        _page = 2; _back.Visible = false; _hot = -1; Cursor = Cursors.Default;
        Invalidate();

        Process p = new Process();
        _proc = p;
        p.StartInfo = Program.InstallInfo(_dir, _extra + ModeArg[_mode] + (_auto ? " -AutoUpdates" : " -ManualUpdates"));
        p.EnableRaisingEvents = true;
        p.OutputDataReceived += delegate(object s, DataReceivedEventArgs a) { if (a.Data != null) Line(a.Data); };
        p.ErrorDataReceived += delegate(object s, DataReceivedEventArgs a) { if (a.Data != null) Line(a.Data); };
        p.Exited += delegate(object s, EventArgs a)
        {
            try
            {
                int code = p.ExitCode;
                if (InvokeRequired) BeginInvoke(new MethodInvoker(delegate { Finish(code); }));
                else Finish(code);
            }
            catch { }
        };
        try
        {
            p.Start();
            p.BeginOutputReadLine();
            p.BeginErrorReadLine();
        }
        catch (Exception ex)
        {
            _step = ex.Message;
            Finish(1);
        }
    }

    void Line(string raw)
    {
        try
        {
            if (InvokeRequired) { BeginInvoke(new MethodInvoker(delegate { Line(raw); })); return; }
            string s = raw.Trim();
            if (s.Length == 0) return;

            if (s.StartsWith(">> ["))
            {
                int close = s.IndexOf(']');
                if (close > 4)
                {
                    string[] parts = s.Substring(4, close - 4).Split('/');
                    int n = 0, total = 5;
                    int.TryParse(parts[0], out n);
                    if (parts.Length > 1) int.TryParse(parts[1], out total);
                    if (total < 1) total = 5;
                    _target = Math.Max(_target, (float)n / total * 100f);
                    _step = s.Substring(close + 1).Trim();
                    Invalidate();
                }
            }
        }
        catch { }
    }

    void Finish(int code)
    {
        _code = code;
        _state = code == 0 ? State.Done : State.Failed;
        _target = 100;
        _step = code == 0 ? "Installed - running in the notification area" : "Stopped (exit code " + code + ")";

        _go.Text = "Close";
        _go.Primary = true;
        _go.Visible = true;
        _go.SetBounds(W - Pad - BtnW, BtnY, BtnW, BtnH);
        _go.Click -= InstallClick;
        _go.Click -= CancelClick;
        _go.Click += CloseClick;

        Invalidate();
    }

    void CloseClick(object s, EventArgs e) { Close(); }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (_state == State.Running && !_cancelled) { e.Cancel = true; return; }
        base.OnFormClosing(e);
    }
}
'@

$cs = $template.
    Replace('__VER__', $Version).
    Replace('__TEXT_NAMES__', ($textNames -join ', ')).
    Replace('__TEXT_BODY__', ($textBody -join ', ')).
    Replace('__BIN_NAMES__', ($binNames -join ', ')).
    Replace('__BIN_BODY__', ($binBody -join ', '))

$work = Join-Path ([IO.Path]::GetTempPath()) 'pg-installer-build'
New-Item -ItemType Directory -Force -Path $work | Out-Null
$csPath = Join-Path $work 'Program.cs'
Set-Content -LiteralPath $csPath -Value $cs -Encoding UTF8

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$exe = Join-Path $OutDir 'PotatoGuard-Setup.exe'
$icon = Join-Path $here 'assets\potatoguard.ico'
# The setup runs as administrator: it has to replace the live files and clear a
# backup folder that an earlier elevated install may own. The manifest makes
# Windows show one UAC prompt instead of failing with "Access denied".
$manifest = Join-Path $here 'tools\setup.manifest'
if (-not (Test-Path $manifest)) { throw 'tools\setup.manifest is missing; the setup would not run as administrator.' }

& $csc /nologo /target:winexe /optimize+ /platform:anycpu "/win32icon:$icon" "/win32manifest:$manifest" "/out:$exe" $csPath
if ($LASTEXITCODE -ne 0) { throw "csc failed with exit code $LASTEXITCODE" }
if (-not (Test-Path $exe)) { throw 'csc reported success but produced no EXE' }

$size = (Get-Item $exe).Length
"setup written: $exe"
"payload files: $count ($($textNames.Count) text, $($binNames.Count) binary)"

# Code signing (FR-33). Unsigned is the current state: SmartScreen may ask, and
# a pinned thumbprint would refuse the update. With a certificate, the same
# certificate has to be pinned in the guardian, or clients reject what they get.
if ($CertThumbprint) {
    $cert = Get-ChildItem Cert:\CurrentUser\My, Cert:\LocalMachine\My -ErrorAction SilentlyContinue |
        Where-Object { $_.Thumbprint -eq $CertThumbprint } | Select-Object -First 1
    if (-not $cert) { throw "no certificate with thumbprint $CertThumbprint is in this account's certificate stores" }
    $sig = Set-AuthenticodeSignature -FilePath $exe -Certificate $cert -HashAlgorithm SHA256 `
        -TimestampServer 'http://timestamp.digicert.com'
    if ($sig.Status -ne 'Valid') { throw "signing failed: $($sig.Status) $($sig.StatusMessage)" }
    "signed with $($cert.Subject) ($CertThumbprint)"
} else {
    'not signed: pass -CertThumbprint <thumbprint> to sign this setup'
}
"size: $size bytes ($([Math]::Round($size / 1KB, 1)) KB)"
