# Draws potatoguard.ico - the PotatoGuard mark, rendered at every tray and
# shortcut size instead of scaling one bitmap down.
#
# The mark is a potato: an organic closed-curve body in warm browns, real
# potato eyes, and a little speckle texture. From 32 px up a small green
# shield badge sits in the lower right, so the icon still says "guard".
# Below 24 px the eyes and texture are dropped, where they would only smear.
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File make-icon.ps1
#   ... -File make-icon.ps1 -Variant badge -Preview C:\Temp\pg-icon
param(
    [string]$Out = (Join-Path (Split-Path $PSScriptRoot -Parent) 'assets\potatoguard.ico'),
    [string]$Preview = '',
    [ValidateSet('plain', 'badge')]
    [string]$Variant = 'badge'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$C_OUTLINE = [System.Drawing.ColorTranslator]::FromHtml('#4A2B10')
$C_TOP     = [System.Drawing.ColorTranslator]::FromHtml('#F6D79B')
$C_BOTTOM  = [System.Drawing.ColorTranslator]::FromHtml('#B87A34')
$C_EYE     = [System.Drawing.ColorTranslator]::FromHtml('#6B4A22')
$C_SPECK   = [System.Drawing.Color]::FromArgb(80, 140, 92, 40)
$C_BADGE   = [System.Drawing.ColorTranslator]::FromHtml('#2F6B36')
$C_BADGE_L = [System.Drawing.ColorTranslator]::FromHtml('#3E8A47')
$C_CHECK   = [System.Drawing.ColorTranslator]::FromHtml('#F3E7C8')

function New-PotatoPath([double]$S) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $pts = @(
        (New-Object System.Drawing.PointF([single]($S * 0.500), [single]($S * 0.145))),
        (New-Object System.Drawing.PointF([single]($S * 0.780), [single]($S * 0.165))),
        (New-Object System.Drawing.PointF([single]($S * 0.935), [single]($S * 0.360))),
        (New-Object System.Drawing.PointF([single]($S * 0.900), [single]($S * 0.620))),
        (New-Object System.Drawing.PointF([single]($S * 0.700), [single]($S * 0.855))),
        (New-Object System.Drawing.PointF([single]($S * 0.430), [single]($S * 0.875))),
        (New-Object System.Drawing.PointF([single]($S * 0.135), [single]($S * 0.700))),
        (New-Object System.Drawing.PointF([single]($S * 0.065), [single]($S * 0.440))),
        (New-Object System.Drawing.PointF([single]($S * 0.210), [single]($S * 0.205)))
    )
    $p.AddClosedCurve([System.Drawing.PointF[]]$pts, 0.42)
    return , $p
}

function New-BadgePath([double]$S, [double]$Scale, [double]$Cx, [double]$Cy) {
    # A small heater shield, centred on (Cx, Cy), $Scale of the canvas tall.
    $h = $S * $Scale
    $w = $h * 0.86
    $l = $Cx - $w / 2
    $r = $Cx + $w / 2
    $t = $Cy - $h / 2
    $b = $Cy + $h / 2
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $p.AddLine([single]$l, [single]$t, [single]$r, [single]$t)
    $p.AddBezier([single]$r, [single]$t, [single]$r, [single]($t + $h * 0.55), [single]($r - $w * 0.18), [single]($b - $h * 0.12), [single]$Cx, [single]$b)
    $p.AddBezier([single]$Cx, [single]$b, [single]($l + $w * 0.18), [single]($b - $h * 0.12), [single]$l, [single]($t + $h * 0.55), [single]$l, [single]$t)
    $p.CloseFigure()
    return , $p
}

function New-IconBitmap([int]$S) {
    $bmp = New-Object System.Drawing.Bitmap($S, $S, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)

    $body = New-PotatoPath $S
    $brush = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Point(0, [int]($S * 0.12))),
        (New-Object System.Drawing.Point(0, [int]($S * 0.90))),
        $C_TOP, $C_BOTTOM)
    $g.FillPath($brush, $body)

    # Soft sheen along the top edge, clipped to the potato.
    $g.SetClip($body)
    $sheen = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        (New-Object System.Drawing.Point(0, 0)),
        (New-Object System.Drawing.Point(0, [int]($S * 0.55))),
        [System.Drawing.Color]::FromArgb(80, 255, 255, 255),
        [System.Drawing.Color]::FromArgb(0, 255, 255, 255))
    $g.FillRectangle($sheen, 0, 0, $S, [int]($S * 0.55))
    $g.ResetClip()
    $sheen.Dispose()

    if ($S -ge 24) {
        # Potato eyes: small dimples, each with a lighter lip.
        $eyeBrush = New-Object System.Drawing.SolidBrush($C_EYE)
        $lipBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(80, 250, 226, 178))
        $eyes = @(
            @(0.300, 0.365, 0.095),
            @(0.555, 0.290, 0.105),
            @(0.680, 0.545, 0.085),
            @(0.395, 0.640, 0.070)
        )
        foreach ($e in $eyes) {
            $d = [single]($S * $e[2])
            $x = [single]($S * $e[0]); $y = [single]($S * $e[1])
            $g.FillEllipse($lipBrush, [single]($x - $d * 0.12), [single]($y - $d * 0.12), [single]($d * 1.24), [single]($d * 1.24))
            $g.FillEllipse($eyeBrush, $x, $y, $d, $d)
        }
        $eyeBrush.Dispose(); $lipBrush.Dispose()
    }

    if ($S -ge 32) {
        # Skin speckles, low contrast so they read as texture, not dirt.
        $speck = New-Object System.Drawing.SolidBrush($C_SPECK)
        $spots = @(
            @(0.235, 0.500, 0.030), @(0.470, 0.500, 0.026), @(0.610, 0.720, 0.024),
            @(0.330, 0.760, 0.022), @(0.760, 0.420, 0.028), @(0.520, 0.170, 0.022)
        )
        foreach ($sp in $spots) {
            $d = [single]($S * $sp[2])
            $g.FillEllipse($speck, [single]($S * $sp[0]), [single]($S * $sp[1]), $d, $d)
        }
        $speck.Dispose()
    }

    $penW = [single][Math]::Max(1.0, $S * 0.045)
    $pen = New-Object System.Drawing.Pen($C_OUTLINE, $penW)
    $pen.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
    $g.DrawPath($pen, $body)
    $pen.Dispose()

    # Below 28 px the badge is a green blob, so small sizes are the potato alone.
    if ($Variant -eq 'badge' -and $S -ge 28) {
        $badge = New-BadgePath $S 0.44 ($S * 0.760) ($S * 0.760)
        $bb = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
            (New-Object System.Drawing.Point(0, [int]($S * 0.55))),
            (New-Object System.Drawing.Point(0, [int]($S * 0.98))),
            $C_BADGE_L, $C_BADGE)
        $g.FillPath($bb, $badge)
        $bp = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(170, 255, 255, 255), [single][Math]::Max(0.8, $S * 0.016))
        $g.DrawPath($bp, $badge)
        if ($S -ge 32) {
            $cp = New-Object System.Drawing.Pen($C_CHECK, [single][Math]::Max(1.0, $S * 0.055))
            $cp.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
            $cp.EndCap = [System.Drawing.Drawing2D.LineCap]::Round
            $cp.LineJoin = [System.Drawing.Drawing2D.LineJoin]::Round
            $pts = @(
                (New-Object System.Drawing.PointF([single]($S * 0.700), [single]($S * 0.745))),
                (New-Object System.Drawing.PointF([single]($S * 0.735), [single]($S * 0.790))),
                (New-Object System.Drawing.PointF([single]($S * 0.812), [single]($S * 0.680)))
            )
            $g.DrawLines($cp, [System.Drawing.PointF[]]$pts)
            $cp.Dispose()
        }
        $bp.Dispose(); $bb.Dispose(); $badge.Dispose()
    }

    $g.Dispose(); $body.Dispose(); $brush.Dispose()
    return , $bmp
}

function Get-PngBytes([System.Drawing.Bitmap]$Bmp) {
    $ms = New-Object System.IO.MemoryStream
    $Bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bytes = $ms.ToArray()
    $ms.Dispose()
    return , $bytes
}

$sizes = @(16, 20, 24, 32, 48, 64, 256)
$frames = @()
foreach ($s in $sizes) {
    $bmp = New-IconBitmap $s
    $frames += , @{ Size = $s; Bmp = $bmp; Bytes = [byte[]](Get-PngBytes $bmp) }
}

$fs = New-Object System.IO.MemoryStream
$bw = New-Object System.IO.BinaryWriter($fs)
$bw.Write([UInt16]0)
$bw.Write([UInt16]1)
$bw.Write([UInt16]$frames.Count)
$offset = 6 + 16 * $frames.Count
foreach ($f in $frames) {
    $dim = if ($f.Size -ge 256) { 0 } else { $f.Size }
    $bw.Write([byte]$dim); $bw.Write([byte]$dim)
    $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([UInt16]1); $bw.Write([UInt16]32)
    $bw.Write([UInt32]$f.Bytes.Length); $bw.Write([UInt32]$offset)
    $offset += $f.Bytes.Length
}
foreach ($f in $frames) { $bw.Write($f.Bytes) }
$bw.Flush()
[System.IO.File]::WriteAllBytes($Out, $fs.ToArray())
$bw.Dispose(); $fs.Dispose()

# A 256 px PNG beside the .ico, so the setup window can draw the mark sharp
# instead of upscaling a 32 px icon frame.
$pngPath = Join-Path ([System.IO.Path]::GetDirectoryName($Out)) 'potatoguard.png'
$bigMark = New-IconBitmap 256
$bigMark.Save($pngPath, [System.Drawing.Imaging.ImageFormat]::Png)
$bigMark.Dispose()
"mark written: $pngPath"

if ($Preview) {
    New-Item -ItemType Directory -Force -Path $Preview | Out-Null
    foreach ($f in $frames) {
        $f.Bmp.Save((Join-Path $Preview ("icon-{0}.png" -f $f.Size)), [System.Drawing.Imaging.ImageFormat]::Png)
        if ($f.Size -le 48) {
            $big = New-Object System.Drawing.Bitmap(($f.Size * 8), ($f.Size * 8))
            $bg = [System.Drawing.Graphics]::FromImage($big)
            $bg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
            $bg.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::Half
            $bg.DrawImage($f.Bmp, 0, 0, $big.Width, $big.Height)
            $bg.Dispose()
            $big.Save((Join-Path $Preview ("zoom-{0}.png" -f $f.Size)), [System.Drawing.Imaging.ImageFormat]::Png)
            $big.Dispose()
        }
    }
}
foreach ($f in $frames) { $f.Bmp.Dispose() }

"icon written: $Out ($Variant)"
"frames: $($sizes -join ', ')"
"bytes: $((Get-Item $Out).Length)"
