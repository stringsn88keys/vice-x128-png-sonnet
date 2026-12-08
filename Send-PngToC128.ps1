<#
.SYNOPSIS
  Draws a PNG on an emulated C128 (VICE x128) in GRAPHIC 3 multicolor using BASIC 7.0 DRAW,
  streamed over the user-port RS232 (VICE maps it to a TCP socket this script listens on).
.EXAMPLE
  pwsh .\Send-PngToC128.ps1 -Png .\baboon.png
  pwsh .\Send-PngToC128.ps1 -Png .\baboon.png -PreviewOnly   # just writes baboon.c128.png
#>
param(
    [Parameter(Mandatory)][string]$Png,
    [string]$ViceRoot = 'E:\Emu\GTK3VICE-3.10-win64',
    [int]$Port = 25232,
    [int]$Baud = 1200,       # ponytail: kernal 2400 baud corrupts bytes in VICE; 1200 is reliable
    [switch]$NoWarp,
    [switch]$NoLaunch,      # x128 already running with matching RS232 settings + receiver
    [switch]$PreviewOnly
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

# Colodore VIC-II palette, index 0..15 (BASIC colour number = index+1)
$palette = 0x000000,0xFFFFFF,0x813338,0x75CEC8,0x8E3C97,0x56AC4D,0x2E2C9B,0xEDF171,
           0x8E5029,0x553800,0xC46C71,0x4A4A4A,0x7B7B7B,0xA9FF9F,0x706DEB,0xB2B2B2

Add-Type -TypeDefinition @'
using System;
public static class C128Fit {
    static double[] Lab(int rgb) {
        double[] c = new double[3];
        for (int i = 0; i < 3; i++) {
            double v = ((rgb >> (16 - 8 * i)) & 255) / 255.0;
            c[i] = v <= 0.04045 ? v / 12.92 : Math.Pow((v + 0.055) / 1.055, 2.4);
        }
        double x = (0.4124 * c[0] + 0.3576 * c[1] + 0.1805 * c[2]) / 0.95047;
        double y =  0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
        double z = (0.0193 * c[0] + 0.1192 * c[1] + 0.9505 * c[2]) / 1.08883;
        Func<double, double> f = t => t > 0.008856 ? Math.Pow(t, 1.0 / 3) : 7.787 * t + 16.0 / 116;
        return new[] { 116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)) };
    }
    // rgb: 160*200 packed 0xRRGGBB. Fills cells[1000*4] = {bg, src1, src2, src3} palette indices,
    // idx[32000] = source 0..3 per pixel. Returns background index.
    public static int Fit(int[] rgb, int[] pal, int[] cells, byte[] idx) {
        const int W = 160, H = 200, N = W * H;
        double[][] pl = new double[16][];
        for (int c = 0; c < 16; c++) pl[c] = Lab(pal[c]);
        float[] d = new float[N * 16];
        for (int p = 0; p < N; p++) {
            double[] l = Lab(rgb[p]);
            for (int c = 0; c < 16; c++) {
                double a = l[0] - pl[c][0], b = l[1] - pl[c][1], e = l[2] - pl[c][2];
                d[p * 16 + c] = (float)(a * a + b * b + e * e);
            }
        }
        int[] px = new int[32];
        int bestBg = 0; double bestTotal = double.MaxValue;
        int[] tmp = new int[1000 * 4];
        for (int bg = 0; bg < 16; bg++) {
            double total = 0;
            for (int cell = 0; cell < 1000; cell++) {
                int cx = cell % 40, cy = cell / 40, k = 0;
                for (int y = 0; y < 8; y++) for (int x = 0; x < 4; x++) px[k++] = ((cy * 8 + y) * W + cx * 4 + x) * 16;
                double best = double.MaxValue; int ba = 0, bb = 0, bc = 0;
                // ponytail: brute force C(15,3)=455 triples per cell, ~1s total in C#
                for (int a = 0; a < 16; a++) { if (a == bg) continue;
                for (int b = a + 1; b < 16; b++) { if (b == bg) continue;
                for (int c = b + 1; c < 16; c++) { if (c == bg) continue;
                    double err = 0;
                    for (int i = 0; i < 32 && err < best; i++) {
                        int o = px[i];
                        float m = Math.Min(Math.Min(d[o + bg], d[o + a]), Math.Min(d[o + b], d[o + c]));
                        err += m;
                    }
                    if (err < best) { best = err; ba = a; bb = b; bc = c; }
                }}}
                total += best;
                tmp[cell * 4] = bg; tmp[cell * 4 + 1] = ba; tmp[cell * 4 + 2] = bb; tmp[cell * 4 + 3] = bc;
            }
            if (total < bestTotal) { bestTotal = total; bestBg = bg; Array.Copy(tmp, cells, tmp.Length); }
        }
        for (int p = 0; p < N; p++) {
            int cell = (p / W / 8) * 40 + (p % W) / 4, bi = 0;
            for (int s = 1; s < 4; s++) if (d[p * 16 + cells[cell * 4 + s]] < d[p * 16 + cells[cell * 4 + bi]]) bi = s;
            idx[p] = (byte)bi;
        }
        return bestBg;
    }
}
'@

# --- load + scale: fit into a 320x200 screen (letterboxed), sampled at 160x200 (2:1 pixels)
$src = [System.Drawing.Bitmap]::new((Resolve-Path $Png).Path)
$bmp = [System.Drawing.Bitmap]::new(160, 200)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.Clear([System.Drawing.Color]::Black)
$g.InterpolationMode = 'HighQualityBicubic'
$s = [Math]::Min(320 / $src.Width, 200 / $src.Height)
$w = $src.Width * $s / 2; $h = $src.Height * $s
$g.DrawImage($src, [single]((160 - $w) / 2), [single]((200 - $h) / 2), [single]$w, [single]$h)
$g.Dispose(); $src.Dispose()

$rgb = [int[]]::new(32000)
for ($y = 0; $y -lt 200; $y++) { for ($x = 0; $x -lt 160; $x++) { $rgb[$y * 160 + $x] = $bmp.GetPixel($x, $y).ToArgb() -band 0xFFFFFF } }
$bmp.Dispose()

$cells = [int[]]::new(4000); $idx = [byte[]]::new(32000)
$bg = [C128Fit]::Fit($rgb, [int[]]$palette, $cells, $idx)
Write-Host "Background colour index $bg"

# --- preview at 320x200 so the approximation can be eyeballed
$prev = [System.Drawing.Bitmap]::new(320, 200)
for ($p = 0; $p -lt 32000; $p++) {
    $x = $p % 160; $y = [Math]::Floor($p / 160)
    $c = [System.Drawing.Color]::FromArgb(0xFF000000 -bor $palette[$cells[([Math]::Floor($y / 8) * 40 + [Math]::Floor($x / 4)) * 4 + $idx[$p]]])
    $prev.SetPixel(2 * $x, $y, $c); $prev.SetPixel(2 * $x + 1, $y, $c)
}
$prevPath = [IO.Path]::ChangeExtension((Resolve-Path $Png).Path, '.c128.png')
$prev.Save($prevPath); $prev.Dispose()
Write-Host "Preview: $prevPath"
if ($PreviewOnly) { return }

# --- C128 receiver: 5-byte binary records (each value+1 so no CHR$(0), which GET# reads as "")
#     op 1: set colours fg,mc1,mc2   op 2: DRAW src,x1,y TO x2,y (x in 0..159)   op 3: bg   op 0: done
#     each record acked with "K" = flow control for the 256-byte RS232 buffer.
$tmp = Join-Path ([IO.Path]::GetTempPath()) 'c128png'
New-Item -ItemType Directory -Force $tmp | Out-Null
$baudCode = @{ 300 = 6; 600 = 7; 1200 = 8; 2400 = 10 }[$Baud]
if (-not $baudCode) { throw "Baud must be 300, 600, 1200 or 2400" }
@"
10 graphic 3,1:open 2,2,0,chr`$($baudCode):print#2,"k";
20 gosub 100:o=v:gosub 100:a=v:gosub 100:b=v:gosub 100:c=v:gosub 100:d=v
30 if o=1 then color 1,a:color 2,b:color 3,c
40 if o=2 then draw a,b,c to d,c
50 if o=3 then color 0,a:color 4,a
60 print#2,"k";:if o=0 then getkey k`$:end
70 goto 20
100 get#2,v`$:if v`$="" then 100
110 v=asc(v`$)-1:return
"@ | Set-Content -Encoding ascii "$tmp\recv.bas"
& "$ViceRoot\bin\petcat.exe" -w70 -o "$tmp\recv.prg" -- "$tmp\recv.bas"
if ($LASTEXITCODE) { throw "petcat failed" }

$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
$listener.Start()
try {
    if (-not $NoLaunch) {
        $xargs = @('-userportdevice', '2', '-rsuserdev', '0', '-rsdev1', "127.0.0.1:$Port", '+rsdev1ip232',
                  '-rsuserbaud', "$Baud", '-autostart', "$tmp\recv.prg")
        if (-not $NoWarp) { $xargs += '-warp' }
        Start-Process "$ViceRoot\bin\x128.exe" -ArgumentList $xargs | Out-Null
    }
    Write-Host "Waiting for x128 on port $Port..."
    $accept = $listener.AcceptTcpClientAsync()
    if (-not $accept.Wait(60000)) { throw "x128 did not connect within 60s" }
    $client = $accept.Result
    $net = $client.GetStream(); $net.ReadTimeout = 60000
    if ($net.ReadByte() -lt 0) { throw "connection closed" }   # receiver ready (sent after OPEN)

    function Send-Rec([int[]]$r) {
        $buf = [byte[]]($r[0..4] | ForEach-Object { $_ + 1 })
        $net.Write($buf, 0, 5)
        if ($net.ReadByte() -lt 0) { throw "connection closed" }   # ack 'K'
    }

    Send-Rec @(9, 0, 0, 0, 0)   # ponytail: no-op sacrificial record; the first byte after OPEN arrives corrupted
    Send-Rec @(3, ($bg + 1), 0, 0, 0)
    for ($cell = 0; $cell -lt 1000; $cell++) {
        $cx = $cell % 40; $cy = [Math]::Floor($cell / 40)
        Send-Rec @(1, ($cells[$cell * 4 + 1] + 1), ($cells[$cell * 4 + 2] + 1), ($cells[$cell * 4 + 3] + 1), 0)
        for ($y = $cy * 8; $y -lt $cy * 8 + 8; $y++) {
            $x = $cx * 4
            while ($x -lt $cx * 4 + 4) {
                $v = $idx[$y * 160 + $x]; $x2 = $x
                while ($x2 + 1 -lt $cx * 4 + 4 -and $idx[$y * 160 + $x2 + 1] -eq $v) { $x2++ }
                if ($v) { Send-Rec @(2, $v, $x, $y, $x2) }   # bg pixels already clear
                $x = $x2 + 1
            }
        }
        if ($cx -eq 39) { Write-Host "row $($cy + 1)/25" }
    }
    Send-Rec @(0, 0, 0, 0, 0)
    Write-Host "Done. Press a key in x128 to exit the receiver."
    $client.Dispose()
} finally { $listener.Stop() }
