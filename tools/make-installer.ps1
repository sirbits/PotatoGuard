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
    [string]$Version = '1.1.1',
    [string]$OutDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'dist')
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
    'src\start.vbs', 'src\rescue.vbs', 'src\watchdog.ps1', 'src\watchdog.vbs',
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
            using (GraphicsPath path = Ui.Round(new Rectangle(0, 0, Width - 1, Height - 1), 3))
            using (LinearGradientBrush br = new LinearGradientBrush(new Rectangle(0, 0, Width, Height), a, b, 90f))
                g.FillPath(br, path);
            Ui.Draw(g, Text, Font, Color.White, r, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
        }
        else
        {
            Ui.Draw(g, Text, Font, Hot ? Ui.Ink : Ui.Muted, r, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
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
    readonly FlatButton _go, _x;
    readonly Timer _tick;
    Process _proc;
    bool _cancelled;
    State _state = State.Ready;
    float _shown, _target;
    string _step = "Ready to install";
    int _code;

    const int W = 360, H = 150, Pad = 20;

    public SetupForm(string dir, string extra)
    {
        _dir = dir; _extra = extra;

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

        // One button: Install, then Cancel while it runs, then Close when done.
        _go = new FlatButton("Install", true);
        _go.SetBounds(W - Pad - 86, H - Pad - 28, 86, 28);
        _go.Font = Ui.Font(9f, FontStyle.Bold);
        _go.Click += InstallClick;
        Controls.Add(_go);

        _x = new FlatButton("x", false);
        _x.SetBounds(W - 28, 4, 20, 20);
        _x.Font = Ui.Font(8.5f, FontStyle.Regular);
        _x.Click += delegate { if (_state != State.Running) Close(); };
        Controls.Add(_x);

        _tick = new Timer();
        _tick.Interval = 16;
        _tick.Tick += delegate
        {
            float delta = _target - _shown;
            if (Math.Abs(delta) > 0.4f) { _shown += delta * 0.2f; Invalidate(new Rectangle(Pad, 60, W - Pad * 2, 32)); }
            else if (_shown != _target) { _shown = _target; Invalidate(new Rectangle(Pad, 60, W - Pad * 2, 32)); }
        };
        _tick.Start();

        MouseDown += delegate(object s, MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Left) { ReleaseCapture(); SendMessage(Handle, 0xA1, 0x2, 0); }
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

        Ui.Draw(g, "PotatoGuard", _titleFont, Ui.Ink, new Rectangle(Pad + 56, Pad - 2, 220, 26), TextFormatFlags.Left | TextFormatFlags.VerticalCenter);
        Ui.Draw(g, Program.Version, _tagFont, Ui.Faint, new Rectangle(Pad + 56, Pad + 22, 60, 16), TextFormatFlags.Left | TextFormatFlags.VerticalCenter);

        Ui.Draw(g, _step, _smallFont, Ui.Body, new Rectangle(Pad, 60, W - Pad * 2 - 40, 18), TextFormatFlags.Left | TextFormatFlags.VerticalCenter);
        Ui.Draw(g, Math.Round(Math.Max(0f, Math.Min(100f, _shown))) + "%", _smallFont, Ui.Faint, new Rectangle(W - Pad - 40, 60, 40, 18), TextFormatFlags.Right | TextFormatFlags.VerticalCenter);

        Rectangle bar = new Rectangle(Pad, 82, W - Pad * 2, 4);
        using (GraphicsPath tp = Ui.Round(bar, 2)) using (SolidBrush tb = new SolidBrush(Ui.Track)) g.FillPath(tb, tp);

        float pct = Math.Max(0f, Math.Min(100f, _shown));
        if (pct > 0.4f)
        {
            int w = (int)Math.Round(bar.Width * pct / 100f);
            if (w < 8) w = 8;
            Rectangle fill = new Rectangle(bar.X, bar.Y, w, bar.Height);
            using (GraphicsPath fp = Ui.Round(fill, 2))
            using (LinearGradientBrush fb = new LinearGradientBrush(fill, Ui.Accent, Ui.AccentHot, 0f))
                g.FillPath(fb, fp);
        }

        base.OnPaint(e);
    }

    void InstallClick(object s, EventArgs e) { Install(); }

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
        Invalidate();

        Process p = new Process();
        _proc = p;
        p.StartInfo = Program.InstallInfo(_dir, _extra);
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
        _go.SetBounds(W - Pad - 86, H - Pad - 28, 86, 28);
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

& $csc /nologo /target:winexe /optimize+ /platform:anycpu "/win32icon:$icon" "/out:$exe" $csPath
if ($LASTEXITCODE -ne 0) { throw "csc failed with exit code $LASTEXITCODE" }
if (-not (Test-Path $exe)) { throw 'csc reported success but produced no EXE' }

$size = (Get-Item $exe).Length
"setup written: $exe"
"payload files: $count ($($textNames.Count) text, $($binNames.Count) binary)"
"size: $size bytes ($([Math]::Round($size / 1KB, 1)) KB)"
