#requires -version 5.1
<#
  GIF Studio —— 便携版动图剪辑器
  预览 / 逐帧选点 / 框选裁剪 / 两遍调色板导出 GIF

  依赖：同目录 ffmpeg\ffmpeg.exe（没有就退回 PATH 里的 ffmpeg）
  自检：-Shot out.png  把窗口渲染成图片后退出
        -EncTest out.gif  不开界面，直接按当前默认参数导一次
#>
[CmdletBinding()]
param(
  [string]$Open,
  [string]$Shot,
  [int]$ShotFrame = -1,
  [string]$EncTest,
  [string]$ExportTo,
  [int]$TargetKB = 0,
  [switch]$SelfTest,
  [string]$CropArg,
  [int]$InFrameArg = -1,
  [int]$OutFrameArg = -1
)

$ErrorActionPreference = "Continue"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# 高 DPI 下保持清晰（.NET Framework 不会自动做）
try {
  Add-Type -Namespace Dpi -Name Api -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetProcessDPIAware();' -ErrorAction Stop
  [void][Dpi.Api]::SetProcessDPIAware()
} catch { }

$script:Version = "1.5"
$script:Root = $PSScriptRoot
if (-not $script:Root) { $script:Root = (Get-Location).Path }

function Resolve-Tool([string]$name) {
  $local = Join-Path $script:Root ("ffmpeg\" + $name + ".exe")
  if (Test-Path -LiteralPath $local) { return $local }
  $c = Get-Command $name -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  return $null
}
$script:FF = Resolve-Tool "ffmpeg"
$script:FP = Resolve-Tool "ffprobe"

# ---------------- 主题 ----------------
$C = @{
  Bg      = [Drawing.Color]::FromArgb(30, 30, 46)
  Panel   = [Drawing.Color]::FromArgb(24, 24, 37)
  Btn     = [Drawing.Color]::FromArgb(49, 50, 68)
  BtnHot  = [Drawing.Color]::FromArgb(69, 71, 90)
  Text    = [Drawing.Color]::FromArgb(205, 214, 244)
  Dim     = [Drawing.Color]::FromArgb(127, 132, 156)
  Accent  = [Drawing.Color]::FromArgb(137, 180, 250)
  Warn    = [Drawing.Color]::FromArgb(243, 139, 168)
  Ok      = [Drawing.Color]::FromArgb(166, 227, 161)
}

# ---- 界面字体：优先用随包携带的字体（私有加载，不需要安装到系统）----
$script:FontPfc = $null
$script:UiFamily = $null
try {
  $fontFile = Join-Path $script:Root "fonts\UI.ttf"
  if (Test-Path -LiteralPath $fontFile) {
    $script:FontPfc = New-Object Drawing.Text.PrivateFontCollection
    $script:FontPfc.AddFontFile($fontFile)
    if ($script:FontPfc.Families.Count -gt 0) { $script:UiFamily = $script:FontPfc.Families[0] }
  }
} catch { $script:UiFamily = $null }
if (-not $script:UiFamily) { $script:UiFamily = New-Object Drawing.FontFamily("Microsoft YaHei UI") }

$script:F1 = New-Object Drawing.Font($script:UiFamily, 9)
$script:F2 = New-Object Drawing.Font($script:UiFamily, 9, [Drawing.FontStyle]::Bold)
$script:F3 = New-Object Drawing.Font("Consolas", 9)
$script:FBig = New-Object Drawing.Font($script:UiFamily, 15, [Drawing.FontStyle]::Bold)

# ---------------- 状态 ----------------
$script:Src = $null
$script:Info = $null
$script:Prev = @()          # 预览帧文件
$script:PrevW = 0
$script:PrevH = 0
$script:Fps = 25.0          # 预览/时间轴帧率
$script:Total = 0           # 总帧数
$script:Cur = 0
$script:InFrame = 0
$script:OutFrame = 0
$script:Crop = @{ X = 0; Y = 0; W = 100; H = 100 }
$script:Bmp = $null
$script:Cache = @{}
$script:CropSrc = $null     # 正在拖动谁
$script:DragFrom = $null
$script:DragRect = $null
$script:OutSpeed = 1.0
$script:SpeedSync = $false
$script:Playing = $false
$script:Syncing = $false

# ---------------- 媒体信息 ----------------
function Get-MediaInfo([string]$path) {
  $ff = $script:FF
  if ($script:FP) {
    $json = & $script:FP -v error -select_streams v:0 -show_entries "stream=width,height,avg_frame_rate,r_frame_rate,nb_frames:format=duration" -of json -- $path 2>$null
    if ($LASTEXITCODE -eq 0 -and $json) {
      $o = $json | ConvertFrom-Json
      $st = $o.streams | Select-Object -First 1
      if ($st) {
        $fps = 0.0
        foreach ($src in @($st.avg_frame_rate, $st.r_frame_rate)) {
          if ($fps -le 0 -and $src -and ($src -match '^(\d+)/(\d+)$') -and [double]$Matches[2] -gt 0) {
            $fps = [double]$Matches[1] / [double]$Matches[2]
          }
        }
        if ($fps -le 0) { $fps = 25.0 }
        $dur = 0.0
        if ($o.format.duration) { $dur = [double]$o.format.duration }
        $nf = 0
        if ($st.nb_frames -and ("$($st.nb_frames)" -match '^\d+$')) { $nf = [int]$st.nb_frames }
        return [pscustomobject]@{ Width = [int]$st.width; Height = [int]$st.height; Fps = $fps; Duration = $dur; Frames = $nf }
      }
    }
  }
  # 回退：解析 ffmpeg -i 的 stderr
  $txt = (& $ff -hide_banner -i $path 2>&1 | Out-String)
  $w = 0; $h = 0; $fps = 25.0; $dur = 0.0
  if ($txt -match 'Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)') {
    $dur = [double]$Matches[1] * 3600 + [double]$Matches[2] * 60 + [double]$Matches[3]
  }
  foreach ($line in ($txt -split "`n")) {
    if ($line -match 'Stream #\d+:\d+.*?: Video:' -and $line -match '(\d{2,5})x(\d{2,5})') {
      $w = [int]$Matches[1]; $h = [int]$Matches[2]
      if ($line -match '([\d.]+) fps') { $fps = [double]$Matches[1] }
      if ($fps -le 0 -and $line -match '([\d.]+) tbr') { $fps = [double]$Matches[1] }
      break
    }
  }
  if ($w -le 0) { return $null }
  return [pscustomobject]@{ Width = $w; Height = $h; Fps = $fps; Duration = $dur; Frames = 0 }
}

function Clear-Cache {
  foreach ($k in @($script:Cache.Keys)) {
    try { $script:Cache[$k].Dispose() } catch { }
  }
  $script:Cache = @{}
}

# 当前播放窗口里如果已经有这一帧，直接用文件
function Get-WindowFile([int]$idx) {
  if (-not $script:Win) { return $null }
  if ($idx -lt $script:Win.Start -or $idx -ge ($script:Win.Start + $script:Win.Count)) { return $null }
  $f = Join-Path $script:Win.Dir ("w_{0:D5}.jpg" -f ($idx - $script:Win.Start))
  if (Test-Path -LiteralPath $f) { return $f }
  return $null
}

# 按需取帧：先查缓存，再查窗口，最后单帧 seek。长视频不再整片预解码。
function Get-FrameBitmap([int]$idx, [switch]$NoThrottle) {
  if ($script:Total -le 0) { return $null }
  if ($idx -lt 0) { $idx = 0 }
  if ($idx -ge $script:Total) { $idx = $script:Total - 1 }
  if ($script:Cache.ContainsKey($idx)) { return $script:Cache[$idx] }

  if (-not $NoThrottle -and $script:Cache.Count -gt 0 -and $script:SeekWatch -and $script:SeekWatch.ElapsedMilliseconds -lt 90) {
    return $null   # 拖动太快，这一帧先不取，避免界面卡死
  }
  $script:SeekWatch = [Diagnostics.Stopwatch]::StartNew()

  $file = Get-WindowFile $idx
  if (-not $file) {
    $file = Join-Path $script:TempDir ("s_{0:D6}.jpg" -f $idx)
    if (-not (Test-Path -LiteralPath $file)) {
      $t = $idx / $script:SrcFps
      & $script:FF -hide_banner -loglevel error -y -ss ("{0:F4}" -f $t) -i $script:Src -frames:v 1 `
        -vf ("scale={0}:{1}:flags=lanczos" -f $script:PrevW, $script:PrevH) -q:v 4 $file 2>$null
    }
    if (-not (Test-Path -LiteralPath $file)) { return $null }
  }

  try {
    $fs = New-Object IO.FileStream($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $tmp = [Drawing.Image]::FromStream($fs)
    $fs.Dispose()
    # JPEG 解码可能带 32bppArgb 且 alpha=0，直接 DrawImage 会整张透明
    $b = New-Object Drawing.Bitmap $tmp.Width, $tmp.Height, ([Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $gg = [Drawing.Graphics]::FromImage($b)
    $gg.DrawImage($tmp, 0, 0, $tmp.Width, $tmp.Height)
    $gg.Dispose()
    $tmp.Dispose()
    if ($script:Cache.Count -gt 120) { Clear-Cache }
    $script:Cache[$idx] = $b
    return $b
  } catch { return $null }
}

# 从 start 开始解一小段到临时目录，播放时逐帧读文件
function Start-Window([int]$start) {
  if ($script:Total -le 0) { return }
  if ($start -lt 0) { $start = 0 }
  if ($start -ge $script:Total) { $start = [math]::Max(0, $script:Total - 1) }
  if ($script:Win) { Remove-Item -LiteralPath $script:Win.Dir -Recurse -Force -ErrorAction SilentlyContinue }
  $dir = Join-Path $script:TempDir ("win_" + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force -Path $dir | Out-Null
  $count = [math]::Min($script:WinFrames, $script:Total - $start)
  $t = $start / $script:SrcFps
  & $script:FF -hide_banner -loglevel error -y -ss ("{0:F4}" -f $t) -i $script:Src -frames:v $count `
    -vf ("fps={0},scale={1}:{2}:flags=lanczos" -f $script:SrcFps, $script:PrevW, $script:PrevH) `
    -q:v 4 -start_number 0 (Join-Path $dir "w_%05d.jpg") 2>$null
  $made = @(Get-ChildItem -LiteralPath $dir -Filter "w_*.jpg" -ErrorAction SilentlyContinue)
  $script:Win = [pscustomobject]@{ Dir = $dir; Start = $start; Count = [math]::Max(1, $made.Count) }
}

function Load-Media([string]$path) {
  if (-not $script:FF) { [System.Windows.Forms.MessageBox]::Show("找不到 ffmpeg。请把 ffmpeg.exe 放到本程序的 ffmpeg 子目录里。", "GIF Studio"); return }
  $info = Get-MediaInfo $path
  if (-not $info -or $info.Width -le 0) {
    [System.Windows.Forms.MessageBox]::Show("读不出这个文件的视频流：`n$path", "GIF Studio"); return
  }
  $script:Status.Text = "正在读取…"
  $script:Status.ForeColor = $C.Accent
  [System.Windows.Forms.Application]::DoEvents()

  Clear-Cache
  if ($script:TempDir -and (Test-Path -LiteralPath $script:TempDir)) {
    Remove-Item -LiteralPath $script:TempDir -Recurse -Force -ErrorAction SilentlyContinue
  }
  $script:TempDir = Join-Path ([IO.Path]::GetTempPath()) ("GIFStudio_" + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force -Path $script:TempDir | Out-Null
  $script:Win = $null

  $srcFps = $info.Fps
  if ($srcFps -le 0 -or $srcFps -gt 240) { $srcFps = 25 }
  # 真帧数：优先用容器里的 nb_frames，没有就用 时长 × 帧率
  $total = $info.Frames
  if ($total -le 0) { $total = [int][math]::Round([math]::Max(0.1, $info.Duration) * $srcFps) }
  if ($total -lt 1) { $total = 1 }

  $pw = [math]::Min(960, $info.Width)
  $pw = $pw - ($pw % 2)
  $ph = [int][math]::Round($pw * $info.Height / $info.Width)
  $ph = $ph - ($ph % 2)
  if ($ph -lt 2) { $ph = 2 }

  $script:Src = $path
  $script:Info = $info
  $script:SrcFps = $srcFps
  $script:Fps = $srcFps
  $script:PrevW = $pw
  $script:PrevH = $ph
  $script:Total = $total
  $script:WinFrames = [int][math]::Max(24, [math]::Min(240, [math]::Round($srcFps * 5)))
  $script:Cur = 0
  $script:InFrame = 0
  $script:OutFrame = $total - 1
  $script:Crop = @{ X = 0; Y = 0; W = $info.Width; H = $info.Height }

  $script:Track.Minimum = 0
  $script:Track.Maximum = [math]::Max(1, $total - 1)
  $script:Track.Value = 0
  $script:Track.LargeChange = [math]::Max(1, [int]($total / 20))
  $script:Track.SmallChange = 1

  Start-Window 0
  Set-CropUi
  Set-NumUi
  Set-Cur 0 -NoThrottle
  Update-Title
  $script:Status.Text = ("就绪 · {0}x{1} · {2:N2}fps · {3} 帧 · {4:N1}s" -f $info.Width, $info.Height, $srcFps, $total, $info.Duration)
  $script:Status.ForeColor = $C.Ok

  # 命令行/自检用
  if ($CropArg -and $CropArg -match '^\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*$') {
    $cx = [int]$Matches[1]; $cy = [int]$Matches[2]; $cw = [int]$Matches[3]; $chh = [int]$Matches[4]
    if ($cw -lt 2) { $cw = 2 }
    if ($chh -lt 2) { $chh = 2 }
    if ($cx + $cw -gt $info.Width) { $cw = $info.Width - $cx }
    if ($cy + $chh -gt $info.Height) { $chh = $info.Height - $cy }
    $script:Crop = @{ X = $cx; Y = $cy; W = $cw; H = $chh }
    Set-CropUi; Set-NumUi
  }
  if ($InFrameArg -ge 0) { $script:InFrame = [math]::Min($InFrameArg, $script:Total - 1) }
  if ($OutFrameArg -ge 0) { $script:OutFrame = [math]::Min($OutFrameArg, $script:Total - 1) }
  if ($script:OutFrame -lt $script:InFrame) { $script:OutFrame = $script:InFrame }
  if ($InFrameArg -ge 0 -or $OutFrameArg -ge 0) { Set-Cur $script:InFrame -NoThrottle; Set-NumUi; $script:Preview.Invalidate() }
}

function Update-Title {
  if (-not $script:Src) { $script:Form.Text = ("GIF Studio {0}" -f $script:Version); return }
  $script:Form.Text = ("GIF Studio {0} — {1}" -f $script:Version, [IO.Path]::GetFileName($script:Src))
}

# ---------------- 裁剪 / 数值同步 ----------------
function Set-CropUi {
  if (-not $script:Info) { return }
  $script:Syncing = $true
  $script:Nx.Maximum = $script:Info.Width
  $script:Ny.Maximum = $script:Info.Height
  $script:Nw.Maximum = $script:Info.Width
  $script:Nh.Maximum = $script:Info.Height
  $script:Nx.Value = [decimal]$script:Crop.X
  $script:Ny.Value = [decimal]$script:Crop.Y
  $script:Nw.Value = [decimal]$script:Crop.W
  $script:Nh.Value = [decimal]$script:Crop.H
  $script:Syncing = $false
}

function Set-NumUi {
  if (-not $script:Info) { return }
  $script:CropInfo.Text = ("裁剪 {0}×{1}   @{2},{3}" -f $script:Crop.W, $script:Crop.H, $script:Crop.X, $script:Crop.Y)
  $script:Ow.Maximum = [math]::Max(2, $script:Crop.W)
  if ($script:Ow.Value -le 0 -or $script:Ow.Value -gt $script:Crop.W) { $script:Ow.Value = [decimal]($script:Crop.W - ($script:Crop.W % 2)) }
  $spanSec = ($script:OutFrame - $script:InFrame + 1) / [math]::Max(0.001, $script:Fps)
  $outSec = $spanSec / [math]::Max(0.01, $script:OutSpeed)
  $script:InLabel.Text = ("入 {0}   出 {1}   共 {2} 帧 / {3:N2}s" -f $script:InFrame, $script:OutFrame, ($script:OutFrame - $script:InFrame + 1), $spanSec)
  if ([math]::Abs($script:OutSpeed - 1.0) -gt 0.001) { $script:InLabel.Text += ("  · 输出 {0:N2}s" -f $outSec) }
  $script:InOutBar.Invalidate()
}

function Set-Cur([int]$i, [switch]$NoThrottle) {
  if ($script:Total -le 0) { return }
  if ($i -lt 0) { $i = 0 }
  if ($i -ge $script:Total) { $i = $script:Total - 1 }
  $script:Cur = $i
  $script:Syncing = $true
  if ($script:Track.Value -ne $i) { $script:Track.Value = $i }
  $script:Syncing = $false
  $script:FrameLabel.Text = ("{0} / {1}" -f $i, ($script:Total - 1))
  $nb = Get-FrameBitmap $i -NoThrottle:$NoThrottle
  if ($nb) { $script:Bmp = $nb }   # 取不到就保留上一帧，避免拖动时画面闪白
  $script:Preview.Invalidate()
}

# ---------------- 预览绘制 ----------------
function Get-DstRect {
  $pw = $script:Preview.ClientSize.Width
  $ph = $script:Preview.ClientSize.Height
  if ($script:PrevW -le 0 -or $script:PrevH -le 0 -or $pw -le 8 -or $ph -le 8) { return $null }
  $s = [math]::Min(($pw - 16.0) / $script:PrevW, ($ph - 16.0) / $script:PrevH)
  if ($s -le 0) { return $null }
  $w = [int]($script:PrevW * $s)
  $h = [int]($script:PrevH * $s)
  $x = [int](($pw - $w) / 2)
  $y = [int](($ph - $h) / 2)
  return New-Object Drawing.Rectangle $x, $y, $w, $h
}

function Get-CropClient {
  $dst = Get-DstRect
  if (-not $dst -or -not $script:Info) { return $null }
  $sx = $dst.Width / [double]$script:Info.Width
  $sy = $dst.Height / [double]$script:Info.Height
  $x = [int]($dst.X + $script:Crop.X * $sx)
  $y = [int]($dst.Y + $script:Crop.Y * $sy)
  $w = [int]($script:Crop.W * $sx)
  $h = [int]($script:Crop.H * $sy)
  if ($w -lt 1) { $w = 1 }
  if ($h -lt 1) { $h = 1 }
  return New-Object Drawing.Rectangle $x, $y, $w, $h
}

function Get-HandleRects([Drawing.Rectangle]$r) {
  $s = 4
  $pts = @(
    @($r.X, $r.Y), @(($r.X + $r.Width / 2), $r.Y), @(($r.X + $r.Width), $r.Y),
    @(($r.X + $r.Width), ($r.Y + $r.Height / 2)), @(($r.X + $r.Width), ($r.Y + $r.Height)),
    @(($r.X + $r.Width / 2), ($r.Y + $r.Height)), @($r.X, ($r.Y + $r.Height)),
    @($r.X, ($r.Y + $r.Height / 2))
  )
  $out = @()
  foreach ($p in $pts) {
    $out += (New-Object Drawing.Rectangle ([int]$p[0] - $s), ([int]$p[1] - $s), (2 * $s), (2 * $s))
  }
  return $out
}

function Draw-Preview([Drawing.Graphics]$g) {
  $g.Clear($C.Bg)
  if (-not $script:Bmp) {
    $b0 = New-Object Drawing.SolidBrush $C.Dim
    $g.DrawString("把视频拖进来，或点左上角「打开视频」", $script:F1, $b0, 24, 24)
    $b0.Dispose()
    return
  }
  $dst = Get-DstRect
  if (-not $dst) { return }
  $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  $g.DrawImage($script:Bmp, $dst)

  $cr = Get-CropClient
  if (-not $cr) { return }

  # 框外压暗
  $path = New-Object Drawing.Drawing2D.GraphicsPath
  $path.FillMode = [Drawing.Drawing2D.FillMode]::Alternate
  $path.AddRectangle($dst)
  $path.AddRectangle($cr)
  $dim = New-Object Drawing.SolidBrush ([Drawing.Color]::FromArgb(150, 10, 10, 16))
  $g.FillPath($dim, $path)
  $dim.Dispose(); $path.Dispose()

  $pen = New-Object Drawing.Pen $C.Accent, 1
  $g.DrawRectangle($pen, $cr)
  $pen.Dispose()

  $thin = New-Object Drawing.Pen ([Drawing.Color]::FromArgb(60, 137, 180, 250)), 1
  $g.DrawLine($thin, [int]($cr.X + $cr.Width / 3), $cr.Y, [int]($cr.X + $cr.Width / 3), ($cr.Y + $cr.Height))
  $g.DrawLine($thin, [int]($cr.X + 2 * $cr.Width / 3), $cr.Y, [int]($cr.X + 2 * $cr.Width / 3), ($cr.Y + $cr.Height))
  $g.DrawLine($thin, $cr.X, [int]($cr.Y + $cr.Height / 3), ($cr.X + $cr.Width), [int]($cr.Y + $cr.Height / 3))
  $g.DrawLine($thin, $cr.X, [int]($cr.Y + 2 * $cr.Height / 3), ($cr.X + $cr.Width), [int]($cr.Y + 2 * $cr.Height / 3))
  $thin.Dispose()

  $hb = New-Object Drawing.SolidBrush $C.Accent
  foreach ($h in (Get-HandleRects $cr)) { $g.FillRectangle($hb, $h) }
  $hb.Dispose()
}

$script:Preview_Add_Paint = {
  param($s, $e)
  Draw-Preview $e.Graphics
}

# ---------------- 鼠标：拖动 / 缩放裁剪框 ----------------
function Hit-Crop([Drawing.Point]$pt) {
  $cr = Get-CropClient
  if (-not $cr) { return $null }
  $hs = Get-HandleRects $cr
  $names = @("nw", "n", "ne", "e", "se", "s", "sw", "w")
  for ($i = 0; $i -lt $hs.Count; $i++) {
    $r = $hs[$i]
    $r2 = New-Object Drawing.Rectangle ($r.X - 2), ($r.Y - 2), ($r.Width + 4), ($r.Height + 4)
    if ($r2.Contains($pt)) { return $names[$i] }
  }
  if ($cr.Contains($pt)) { return "move" }
  return $null
}

function Client-ToSrc([Drawing.Point]$pt) {
  $dst = Get-DstRect
  if (-not $dst) { return $null }
  $sx = [double]$script:Info.Width / $dst.Width
  $sy = [double]$script:Info.Height / $dst.Height
  $x = [int][math]::Round(($pt.X - $dst.X) * $sx)
  $y = [int][math]::Round(($pt.Y - $dst.Y) * $sy)
  if ($x -lt 0) { $x = 0 }
  if ($y -lt 0) { $y = 0 }
  if ($x -gt $script:Info.Width) { $x = $script:Info.Width }
  if ($y -gt $script:Info.Height) { $y = $script:Info.Height }
  return @($x, $y)
}

$script:Preview_Add_MouseDown = {
  param($s, $e)
  if (-not $script:Bmp -or -not $script:Info) { return }
  $hit = Hit-Crop $e.Location
  if ($hit) {
    $script:CropSrc = $hit
    $script:DragFrom = Client-ToSrc $e.Location
    $script:DragRect = @{ X = $script:Crop.X; Y = $script:Crop.Y; W = $script:Crop.W; H = $script:Crop.H }
    $script:Preview.Capture = $true
  }
}

$script:Preview_Add_MouseMove = {
  param($s, $e)
  if (-not $script:Bmp) { return }
  if (-not $script:CropSrc) {
    $hit = Hit-Crop $e.Location
    switch ($hit) {
      "nw" { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::SizeNWSE }
      "se" { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::SizeNWSE }
      "ne" { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::SizeNESW }
      "sw" { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::SizeNESW }
      "n" { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::SizeNS }
      "s" { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::SizeNS }
      "e" { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::SizeWE }
      "w" { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::SizeWE }
      "move" { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::SizeAll }
      default { $script:Preview.Cursor = [System.Windows.Forms.Cursors]::Default }
    }
    return
  }
  $pt = Client-ToSrc $e.Location
  if (-not $pt) { return }
  $deltaX = $pt[0] - $script:DragFrom[0]
  $deltaY = $pt[1] - $script:DragFrom[1]
  $base = $script:DragRect
  $maxW = $script:Info.Width
  $maxH = $script:Info.Height
  $cropX = $base.X; $cropY = $base.Y; $cropW = $base.W; $cropH = $base.H
  $min = 8
  switch ($script:CropSrc) {
    "move" {
      $cropX = $base.X + $deltaX
      $cropY = $base.Y + $deltaY
      if ($cropX -lt 0) { $cropX = 0 }
      if ($cropY -lt 0) { $cropY = 0 }
      if ($cropX + $cropW -gt $maxW) { $cropX = $maxW - $cropW }
      if ($cropY + $cropH -gt $maxH) { $cropY = $maxH - $cropH }
    }
    "nw" { $cropX = $base.X + $deltaX; $cropY = $base.Y + $deltaY; $cropW = $base.W - $deltaX; $cropH = $base.H - $deltaY }
    "ne" { $cropY = $base.Y + $deltaY; $cropW = $base.W + $deltaX; $cropH = $base.H - $deltaY }
    "sw" { $cropX = $base.X + $deltaX; $cropW = $base.W - $deltaX; $cropH = $base.H + $deltaY }
    "se" { $cropW = $base.W + $deltaX; $cropH = $base.H + $deltaY }
    "n" { $cropY = $base.Y + $deltaY; $cropH = $base.H - $deltaY }
    "s" { $cropH = $base.H + $deltaY }
    "e" { $cropW = $base.W + $deltaX }
    "w" { $cropX = $base.X + $deltaX; $cropW = $base.W - $deltaX }
  }
  if ($cropW -lt $min) { $cropW = $min }
  if ($cropH -lt $min) { $cropH = $min }
  if ($cropX -lt 0) { $cropX = 0 }
  if ($cropY -lt 0) { $cropY = 0 }
  if ($cropX + $cropW -gt $maxW) { $cropW = $maxW - $cropX }
  if ($cropY + $cropH -gt $maxH) { $cropH = $maxH - $cropY }
  if ($cropW -lt $min) { $cropW = $min }
  if ($cropH -lt $min) { $cropH = $min }
  $script:Crop = @{ X = [int]$cropX; Y = [int]$cropY; W = [int]$cropW; H = [int]$cropH }
  Set-CropUi
  Set-NumUi
  $script:Preview.Invalidate()
}

$script:Preview_Add_MouseUp = {
  param($s, $e)
  $script:CropSrc = $null
  $script:Preview.Capture = $false
}

# ---------------- 编码 ----------------
function New-Params {
  $ow = [int]$script:Ow.Value
  $cw = [int]$script:Crop.W
  $ch = [int]$script:Crop.H
  if ($ow -le 0 -or $ow -gt $cw) { $ow = $cw }
  $ow = $ow - ($ow % 2)
  if ($ow -lt 2) { $ow = 2 }
  $ofps = [int]$script:FpsBox.Value
  if ($ofps -le 0) { $ofps = [math]::Round($script:Fps) }
  [pscustomobject]@{
    CropX = [int]$script:Crop.X
    CropY = [int]$script:Crop.Y
    CropW = $cw - ($cw % 2)
    CropH = $ch - ($ch % 2)
    OutW  = $ow
    Fps   = $ofps
    Colors = [int]$script:Colors.Value
    Dither = $script:Dither.Text
    Speed  = [double]$script:OutSpeed
  }
}

function Set-Progress([double]$pct, [string]$text) {
  if ($pct -lt 0) { $pct = 0 }
  if ($pct -gt 100) { $pct = 100 }
  if ($script:ProgBg -and $script:ProgFill) {
    $script:ProgFill.Width = [int]($script:ProgBg.Width * $pct / 100)
  }
  if ($script:ProgText) { $script:ProgText.Text = $text }
  [System.Windows.Forms.Application]::DoEvents()
}

function Invoke-Encode([string]$outPath, [string]$srcPath, $p, [double]$t0, [double]$dur, [string]$palPath, [double]$pctFrom = 0, [double]$pctTo = 100) {
  $crop = "crop={0}:{1}:{2}:{3}" -f $p.CropW, $p.CropH, $p.CropX, $p.CropY
  $shape = "{0},fps={1},scale={2}:-2:flags=lanczos" -f $crop, (Inv $p.Fps), $p.OutW

  $common = @("-hide_banner", "-loglevel", "error", "-nostats", "-progress", "pipe:1", "-y")
  if ($t0 -gt 0) { $common += @("-ss", ("{0:F3}" -f $t0)) }
  $common += @("-t", ("{0:F3}" -f $dur))

  $span = ($pctTo - $pctFrom) / 2.0
  $mid = $pctFrom + $span

  # 第一遍：统计最优调色板
  $err1 = @()
  & $script:FF @common -i $srcPath -vf ("{0},palettegen=max_colors={1}:stats_mode=diff" -f $shape, $p.Colors) -frames:v 1 -update 1 $palPath 2>&1 |
    ForEach-Object {
      if ($_ -is [System.Management.Automation.ErrorRecord]) { $err1 += $_.ToString(); return }
      if ("$_" -match '^out_time_us=(\d+)') {
        $done = [double]$Matches[1] / 1000000.0
        $pc = $pctFrom + $span * [math]::Min(1.0, $done / [math]::Max(0.05, $dur))
        Set-Progress $pc ("分析颜色 {0:N0}%" -f $pc)
      }
    }
  $script:LastFfmpegLog = $err1
  if ($LASTEXITCODE -ne 0) { return $false }

  # 第二遍：量化 + 帧间差分
  $err2 = @()
  & $script:FF @common -i $srcPath -i $palPath -lavfi ("{0}[x];[x][1:v]paletteuse=dither={1}:diff_mode=rectangle" -f $shape, $p.Dither) -loop 0 $outPath 2>&1 |
    ForEach-Object {
      if ($_ -is [System.Management.Automation.ErrorRecord]) { $err2 += $_.ToString(); return }
      if ("$_" -match '^out_time_us=(\d+)') {
        $done = [double]$Matches[1] / 1000000.0
        $pc = $mid + $span * [math]::Min(1.0, $done / [math]::Max(0.05, $dur))
        Set-Progress $pc ("编码 {0:N0}%" -f $pc)
      }
    }
  $script:LastFfmpegLog = $err2
  return ($LASTEXITCODE -eq 0)
}

function Export-Gif([string]$forcePath) {
  if (-not $script:Src) { [System.Windows.Forms.MessageBox]::Show("先打开一个视频。", "GIF Studio"); return }

  if ($forcePath) {
    $out = $forcePath
  } elseif ($script:ChkSameDir.Checked) {
    # 直接存到视频所在文件夹，自动避开重名
    $dir = Split-Path -Parent $script:Src
    $base = "输出"   # 命名规则：输出 + 格式后缀
    $out = Join-Path $dir ($base + ".gif")
    $n = 1
    while ((Test-Path -LiteralPath $out) -or (Test-Path -LiteralPath ([IO.Path]::ChangeExtension($out, ".webp")))) {
      $out = Join-Path $dir ("{0}_{1}.gif" -f $base, $n)
      $n++
      if ($n -gt 99) { break }
    }
  } else {
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Filter = "GIF 动图 (*.gif)|*.gif"
    $dlg.InitialDirectory = Split-Path -Parent $script:Src
    $dlg.FileName = "输出.gif"
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $out = $dlg.FileName
  }

  $p = New-Params
  $t0 = $script:InFrame / $script:Fps
  $t1 = ($script:OutFrame + 1) / $script:Fps
  $dur = $t1 - $t0
  if ($dur -le 0.02) { [System.Windows.Forms.MessageBox]::Show("入点和出点太近。", "GIF Studio"); return }

  $pal = Join-Path $script:TempDir ("pal_" + [guid]::NewGuid().ToString('N') + ".png")
  $target = [int]$script:Target.Value
  $script:BtnGo.Enabled = $false
  $sw = [Diagnostics.Stopwatch]::StartNew()
  Set-Progress 0 "准备中…"

  $tryW = $p.OutW
  $finalTmp = $null
  $attempts = 0
  for ($i = 0; $i -lt 3; $i++) {
    $attempts = $i + 1
    $pp = $p.PSObject.Copy()
    $pp.OutW = $tryW
    $script:Status.Text = ("编码中 · {0}px · {1}fps" -f $tryW, $p.Fps)
    $script:Status.ForeColor = $C.Accent
    [System.Windows.Forms.Application]::DoEvents()

    $tmpOut = Join-Path $script:TempDir ("out_" + [guid]::NewGuid().ToString('N') + ".gif")
    if (-not (Invoke-Encode $tmpOut $script:Src $pp $t0 $dur $pal 0 100)) {
      $script:Status.Text = "编码失败（源文件或参数有问题）"
      $script:Status.ForeColor = $C.Warn
      Set-Progress 0 "编码失败"
      $script:BtnGo.Enabled = $true
      return
    }
    if ($finalTmp -and (Test-Path -LiteralPath $finalTmp)) { Remove-Item -LiteralPath $finalTmp -ErrorAction SilentlyContinue }
    $finalTmp = $tmpOut
    $kb = [math]::Round((Get-Item -LiteralPath $tmpOut).Length / 1KB, 1)
    if ($target -le 0 -or $kb -le $target -or $tryW -le 64) { break }
    # GIF 体积大致和像素面积成正比，按 sqrt(目标/当前) 直接估下一次宽度，比固定 0.8 收敛快
    $f = [math]::Sqrt($target / [math]::Max(1.0, $kb))
    if ($f -gt 0.85) { $f = 0.85 }
    if ($f -lt 0.35) { $f = 0.35 }
    $tryW = [int]($tryW * $f)
    $tryW = $tryW - ($tryW % 2)
    if ($tryW -lt 64) { $tryW = 64 }
    Set-Progress 0 ("{0} KB 超预算，缩到 {1}px 重来" -f $kb, $tryW)
  }

  if ($script:ChkWebp.Checked) {
    Set-Progress 100 "生成 WebP…"
    $webp = [IO.Path]::ChangeExtension($out, ".webp")
    $pp = $p.PSObject.Copy(); $pp.OutW = $tryW
    $crop = "crop={0}:{1}:{2}:{3}" -f $p.CropW, $p.CropH, $p.CropX, $p.CropY
    $shape = "{0},fps={1},scale={2}:-2:flags=lanczos" -f $crop, (Inv $p.Fps), $pp.OutW

    $a = @("-hide_banner", "-loglevel", "error", "-y")
    if ($t0 -gt 0) { $a += @("-ss", ("{0:F3}" -f $t0)) }
    $a += @("-t", ("{0:F3}" -f $dur), "-i", $script:Src, "-vf", $shape, "-c:v", "libwebp_anim", "-lossless", "0", "-q:v", "75", "-loop", "0", $webp)
    & $script:FF @a 2>$null | Out-Null
    if (Test-Path -LiteralPath $webp) { Set-WebpTiming $webp $p.Fps $p.Speed | Out-Null }
  }

  if ($finalTmp) { Move-Item -LiteralPath $finalTmp -Destination $out -Force }
  # 按速度改写每帧延时（GIF 厘秒 / WebP 毫秒）
  if (Test-Path -LiteralPath $out) { Set-GifTiming $out $p.Fps $p.Speed | Out-Null }
  $sw.Stop()
  $kb = [math]::Round((Get-Item -LiteralPath $out).Length / 1KB, 1)
  $note = ""
  if ($target -gt 0 -and $kb -gt $target) { $note = " · 未达 {0} KB 目标" -f $target }
  $delayCs = 100.0 / ([math]::Max(1, $p.Fps) * [math]::Max(0.01, $p.Speed))
  if ($delayCs -lt 2) { $note += (" · 每帧 {0:N0}ms，浏览器可能按 100ms 播放" -f ($delayCs * 10)) }
  $script:Status.Text = ("完成 · GIF {0} KB · {1}px · {2:N2}s" -f $kb, $tryW, ($dur / [math]::Max(0.01, $p.Speed)))
  $script:Status.ForeColor = $C.Ok
  Set-Progress 100 ("完成 · {0} KB{1}" -f $kb, $note)
  $script:BtnGo.Enabled = $true

  if ($script:ChkOpen.Checked) { Start-Process explorer.exe ("/select,`"" + $out + "`"") }
}

# ---------------- 播放 ----------------
$script:Player_Add_Tick = {
  param($s, $e)
  if (-not $script:Playing) { return }
  $n = $script:Cur + 1
  if ($n -gt $script:OutFrame) { $n = $script:InFrame }
  # 下一帧不在已解码的窗口里就先补一段，避免逐帧 seek
  if (-not ($script:Win -and $n -ge $script:Win.Start -and $n -lt ($script:Win.Start + $script:Win.Count))) {
    Start-Window $n
  }
  Set-Cur $n -NoThrottle
}

function Toggle-Play {
  if (-not $script:Src) { return }
  $script:Playing = -not $script:Playing
  if ($script:Playing) {
    $script:BtnPlay.Text = "暂停"
    $script:Player.Interval = (Get-PlayInterval)
    if ($script:Cur -ge $script:OutFrame -or $script:Cur -lt $script:InFrame) { Set-Cur $script:InFrame }
    $script:Player.Start()
  } else {
    $script:BtnPlay.Text = "播放"
    $script:Player.Stop()
  }
}

# ---------------- 设置持久化（写在程序目录，便携不碰注册表）----------------
$script:IniPath = Join-Path $script:Root "GIFStudio.ini"

function Load-Settings {
  $h = @{}
  if (-not (Test-Path -LiteralPath $script:IniPath)) { return $h }
  try {
    foreach ($line in [IO.File]::ReadAllLines($script:IniPath, [Text.Encoding]::UTF8)) {
      if ($line -match '^\s*([^#;=\s][^=]*?)\s*=\s*(.*?)\s*$') { $h[$Matches[1]] = $Matches[2] }
    }
  } catch { }
  return $h
}

function Save-Settings {
  if (-not ($script:ChkWebp -and $script:ChkOpen -and $script:ChkSameDir)) { return }
  try {
    $pairs = [ordered]@{
      webp       = $(if ($script:ChkWebp.Checked) { 1 } else { 0 })
      openfolder = $(if ($script:ChkOpen.Checked) { 1 } else { 0 })
      samedir    = $(if ($script:ChkSameDir.Checked) { 1 } else { 0 })
      fps        = [int]$script:FpsBox.Value
      colors     = [int]$script:Colors.Value
      dither     = $script:Dither.Text
      targetkb   = [int]$script:Target.Value
      speed      = [int][math]::Round([double]$script:SpeedNum.Value * 100)
    }
    $out = @(("# GIF Studio " + $script:Version))
    foreach ($k in $pairs.Keys) { $out = $out + ("{0}={1}" -f $k, $pairs[$k]) }
    [IO.File]::WriteAllLines($script:IniPath, [string[]]$out, (New-Object Text.UTF8Encoding($false)))
  } catch { }
}

function Apply-Settings {
  $s = Load-Settings
  if ($s.Count -eq 0) { return }
  if ($s.ContainsKey("webp")) { $script:ChkWebp.Checked = ($s["webp"] -eq "1") }
  if ($s.ContainsKey("openfolder")) { $script:ChkOpen.Checked = ($s["openfolder"] -eq "1") }
  if ($s.ContainsKey("samedir")) { $script:ChkSameDir.Checked = ($s["samedir"] -eq "1") }
  if ($s["fps"] -match '^\d+$') { $v = [int]$s["fps"]; if ($v -ge 0 -and $v -le 60) { $script:FpsBox.Value = $v } }
  if ($s["colors"] -match '^\d+$') { $v = [int]$s["colors"]; if ($v -ge 2 -and $v -le 256) { $script:Colors.Value = $v } }
  if ($s["targetkb"] -match '^\d+$') { $v = [int]$s["targetkb"]; if ($v -ge 0 -and $v -le 100000) { $script:Target.Value = $v } }
  if ($s.ContainsKey("dither")) { $k = $script:Dither.Items.IndexOf($s["dither"]); if ($k -ge 0) { $script:Dither.SelectedIndex = $k } }
  if ($s["speed"] -match '^\d+$') { $v = [int]$s["speed"]; if ($v -ge 25 -and $v -le 300) { $script:SpeedNum.Value = [decimal]($v / 100.0) } }
}


# ---------------- 界面 ----------------
$form = New-Object System.Windows.Forms.Form
$form.Text = ("GIF Studio {0}" -f $script:Version)
$form.ClientSize = New-Object Drawing.Size(1140, 720)
$form.MinimumSize = New-Object Drawing.Size(900, 600)
$form.BackColor = $C.Bg
$form.ForeColor = $C.Text
$form.Font = $script:F1
$form.StartPosition = "CenterScreen"
$form.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::None
$form.AllowDrop = $true
$form.KeyPreview = $true
$script:Form = $form

function New-Btn([string]$text, [int]$x, [int]$y, [int]$w, [int]$h, [scriptblock]$onClick) {
  $b = New-Object System.Windows.Forms.Button
  $b.Text = $text
  $b.Location = New-Object Drawing.Point $x, $y
  $b.Size = New-Object Drawing.Size $w, $h
  $b.FlatStyle = "Flat"
  $b.FlatAppearance.BorderSize = 0
  $b.BackColor = $C.Btn
  $b.ForeColor = $C.Text
  $b.FlatAppearance.MouseOverBackColor = $C.BtnHot
  $b.FlatAppearance.MouseDownBackColor = $C.Accent
  $b.Cursor = [System.Windows.Forms.Cursors]::Hand
  if ($onClick) { $b.Add_Click($onClick) }
  return $b
}

function New-Label([string]$text, [int]$x, [int]$y, [int]$w, [int]$h, $color) {
  $l = New-Object System.Windows.Forms.Label
  $l.Text = $text
  $l.Location = New-Object Drawing.Point $x, $y
  $l.Size = New-Object Drawing.Size $w, $h
  $l.ForeColor = $color
  $l.BackColor = [Drawing.Color]::Transparent
  return $l
}

# 顶部工具条
$top = New-Object System.Windows.Forms.Panel
$top.Location = New-Object Drawing.Point 0, 0
$top.Size = New-Object Drawing.Size 1140, 50
$top.BackColor = $C.Panel
$form.Controls.Add($top)

$btnOpen = New-Btn "打开视频" 12 10 96 30 {
  $d = New-Object System.Windows.Forms.OpenFileDialog
  $d.Filter = "视频 / 动图|*.mp4;*.mov;*.mkv;*.avi;*.webm;*.m4v;*.wmv;*.gif;*.webp|所有文件|*.*"
  if ($d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { Load-Media $d.FileName }
}
$top.Controls.Add($btnOpen)

$script:BtnPlay = New-Btn "播放" 118 10 74 30 { Toggle-Play }
$top.Controls.Add($script:BtnPlay)

$btnPrev = New-Btn "◀" 200 10 34 30 { Set-Cur ([math]::Max(0, $script:Cur - 1)) }
$top.Controls.Add($btnPrev)
$btnNext = New-Btn "▶" 238 10 34 30 { Set-Cur ([math]::Min($script:Total - 1, $script:Cur + 1)) }
$top.Controls.Add($btnNext)

$btnIn = New-Btn "设为入点" 288 10 84 30 {
  if ($script:Total -le 0) { return }
  $script:InFrame = $script:Cur
  if ($script:OutFrame -lt $script:InFrame) { $script:OutFrame = $script:InFrame }
  Set-NumUi
}
$top.Controls.Add($btnIn)

$btnOut = New-Btn "设为出点" 378 10 84 30 {
  if ($script:Total -le 0) { return }
  $script:OutFrame = $script:Cur
  if ($script:InFrame -gt $script:OutFrame) { $script:InFrame = $script:OutFrame }
  Set-NumUi
}
$top.Controls.Add($btnOut)

$script:Status = New-Label "把视频拖进窗口，或点「打开视频」" 480 16 640 26 $C.Dim
$script:Status.AutoEllipsis = $true
$top.Controls.Add($script:Status)

# 右侧参数面板
$right = New-Object System.Windows.Forms.Panel
$right.Location = New-Object Drawing.Point 840, 50
$right.Size = New-Object Drawing.Size 300, 670
$right.BackColor = $C.Panel
$right.AutoScroll = $true
$form.Controls.Add($right)

$y = 10
$right.Controls.Add((New-Label "裁剪区域" 14 $y 120 20 $C.Accent)); $y += 26

$script:Nx = New-Object System.Windows.Forms.NumericUpDown; $script:Ny = New-Object System.Windows.Forms.NumericUpDown
$script:Nw = New-Object System.Windows.Forms.NumericUpDown; $script:Nh = New-Object System.Windows.Forms.NumericUpDown
$lbls = @("X", "Y", "宽", "高")
$nuds = @($script:Nx, $script:Ny, $script:Nw, $script:Nh)
for ($i = 0; $i -lt 4; $i++) {
  $col = $i % 2
  $row = [math]::Floor($i / 2)
  $colX = 14 + $col * 136
  $rowY = $y + $row * 32
  $lbl = New-Label $lbls[$i] $colX ($rowY + 4) 20 20 $C.Dim
  $right.Controls.Add($lbl)
  $n = $nuds[$i]
  $n.Location = New-Object Drawing.Point ($colX + 22), $rowY
  $n.Size = New-Object Drawing.Size 104, 24
  $n.BorderStyle = "FixedSingle"
  $n.BackColor = $C.Btn
  $n.ForeColor = $C.Text
  $n.Maximum = 100000
  $n.Minimum = 0
  $n.Add_ValueChanged({
    if ($script:Syncing -or -not $script:Info) { return }
    $script:Crop = @{ X = [int]$script:Nx.Value; Y = [int]$script:Ny.Value; W = [int]$script:Nw.Value; H = [int]$script:Nh.Value }
    if ($script:Crop.W -lt 8) { $script:Crop.W = 8 }
    if ($script:Crop.H -lt 8) { $script:Crop.H = 8 }
    Set-NumUi
    $script:Preview.Invalidate()
  })
  $right.Controls.Add($n)
}
$y += 72

$btnAll = New-Btn "全选" 14 $y 76 26 {
  if (-not $script:Info) { return }
  $script:Crop = @{ X = 0; Y = 0; W = $script:Info.Width; H = $script:Info.Height }
  Set-CropUi; Set-NumUi; $script:Preview.Invalidate()
}
$right.Controls.Add($btnAll)
$btnHalf = New-Btn "居中 80%" 100 $y 100 26 {
  if (-not $script:Info) { return }
  $w = [int]($script:Info.Width * 0.8); $h = [int]($script:Info.Height * 0.8)
  $script:Crop = @{ X = [int](($script:Info.Width - $w) / 2); Y = [int](($script:Info.Height - $h) / 2); W = $w; H = $h }
  Set-CropUi; Set-NumUi; $script:Preview.Invalidate()
}
$right.Controls.Add($btnHalf)
$y += 32
$script:CropInfo = New-Label "裁剪 —" 14 $y 274 18 $C.Dim
$right.Controls.Add($script:CropInfo)
$y += 30

$right.Controls.Add((New-Label "输出" 14 $y 120 20 $C.Accent)); $y += 26

function New-Row([string]$text, [int]$ypos, $ctrl) {
  $l = New-Label $text 14 ($ypos + 4) 74 20 $C.Dim
  $right.Controls.Add($l)
  $ctrl.Location = New-Object Drawing.Point 114, $ypos
  $ctrl.Size = New-Object Drawing.Size 170, 24
  if ($ctrl -is [System.Windows.Forms.NumericUpDown]) {
    $ctrl.BorderStyle = "FixedSingle"
    $ctrl.BackColor = $C.Btn
    $ctrl.ForeColor = $C.Text
  }
  $right.Controls.Add($ctrl)
}

$script:Ow = New-Object System.Windows.Forms.NumericUpDown
$script:Ow.Maximum = 4096; $script:Ow.Minimum = 0; $script:Ow.Increment = 20
$script:Ow.Add_ValueChanged({ if (-not $script:Syncing) { Set-NumUi } })
New-Row "宽度(px)" $y $script:Ow; $y += 30

$script:FpsBox = New-Object System.Windows.Forms.NumericUpDown
$script:FpsBox.Maximum = 60; $script:FpsBox.Minimum = 0; $script:FpsBox.Value = 25
New-Row "帧率" $y $script:FpsBox; $y += 30

$script:Colors = New-Object System.Windows.Forms.NumericUpDown
$script:Colors.Maximum = 256; $script:Colors.Minimum = 2; $script:Colors.Value = 128; $script:Colors.Increment = 16
New-Row "色数" $y $script:Colors; $y += 30

$script:Dither = New-Object System.Windows.Forms.ComboBox
$script:Dither.DropDownStyle = "DropDownList"
$script:Dither.BackColor = $C.Btn
$script:Dither.ForeColor = $C.Text
[void]$script:Dither.Items.AddRange(@("none", "bayer:bayer_scale=3", "bayer:bayer_scale=5", "sierra2_4a", "floyd_steinberg"))
$script:Dither.SelectedIndex = 0
New-Row "抖动" $y $script:Dither; $y += 30

$script:Target = New-Object System.Windows.Forms.NumericUpDown
$script:Target.Maximum = 100000; $script:Target.Minimum = 0; $script:Target.Value = 2048; $script:Target.Increment = 256
New-Row "目标 KB" $y $script:Target; $y += 30
$right.Controls.Add((New-Label "速度" 14 ($y + 5) 44 20 $C.Dim))

$script:SpeedNum = New-Object System.Windows.Forms.NumericUpDown
$script:SpeedNum.Location = New-Object Drawing.Point 58, $y
$script:SpeedNum.Size = New-Object Drawing.Size 64, 24
$script:SpeedNum.BorderStyle = "FixedSingle"
$script:SpeedNum.BackColor = $C.Btn
$script:SpeedNum.ForeColor = $C.Text
$script:SpeedNum.DecimalPlaces = 2
$script:SpeedNum.Increment = 0.05
$script:SpeedNum.Minimum = 0.25
$script:SpeedNum.Maximum = 3.00
$script:SpeedNum.Value = 1.00
$script:SpeedNum.Add_ValueChanged({
  if ($script:SpeedSync) { return }
  $script:SpeedSync = $true
  $script:SpeedBar.Value = [int][math]::Round([double]$script:SpeedNum.Value * 100)
  $script:SpeedSync = $false
  Set-Speed
})
$script:SpeedNum.Add_KeyUp({ param($s2, $e2) if ($e2.KeyCode -eq "Enter") { Set-Speed } })
$right.Controls.Add($script:SpeedNum)

$script:SpeedBar = New-Object System.Windows.Forms.TrackBar
$script:SpeedBar.Minimum = 25
$script:SpeedBar.Maximum = 300
$script:SpeedBar.Value = 100
$script:SpeedBar.TickStyle = "None"
$script:SpeedBar.SmallChange = 5
$script:SpeedBar.LargeChange = 25
$script:SpeedBar.Location = New-Object Drawing.Point 126, ($y - 3)
$script:SpeedBar.Size = New-Object Drawing.Size 160, 30
$script:SpeedBar.Add_ValueChanged({
  if ($script:SpeedSync) { return }
  $script:SpeedSync = $true
  $script:SpeedNum.Value = [decimal]([math]::Round($script:SpeedBar.Value / 100.0, 2))
  $script:SpeedSync = $false
  Set-Speed
})
$right.Controls.Add($script:SpeedBar)
$y += 34



$script:ChkWebp = New-Object System.Windows.Forms.CheckBox
$script:ChkWebp.Text = "同时生成 WebP"; $script:ChkWebp.Checked = $true
$script:ChkWebp.ForeColor = $C.Text
$script:ChkWebp.Location = New-Object Drawing.Point 14, $y
$script:ChkWebp.Size = New-Object Drawing.Size 200, 22
$right.Controls.Add($script:ChkWebp)
$y += 26

$script:ChkOpen = New-Object System.Windows.Forms.CheckBox
$script:ChkOpen.Text = "完成后打开文件夹"; $script:ChkOpen.Checked = $true
$script:ChkOpen.ForeColor = $C.Text
$script:ChkOpen.Location = New-Object Drawing.Point 14, $y
$script:ChkOpen.Size = New-Object Drawing.Size 220, 22
$right.Controls.Add($script:ChkOpen)
$y += 34

$script:ChkSameDir = New-Object System.Windows.Forms.CheckBox
$script:ChkSameDir.Text = "直接存到视频所在文件夹"; $script:ChkSameDir.Checked = $true
$script:ChkSameDir.ForeColor = $C.Text
$script:ChkSameDir.Location = New-Object Drawing.Point 14, $y
$script:ChkSameDir.Size = New-Object Drawing.Size 240, 22
$right.Controls.Add($script:ChkSameDir)
$y += 34

$script:BtnGo = New-Btn "导出 GIF" 14 $y 268 40 { Export-Gif }
$script:BtnGo.BackColor = [Drawing.Color]::FromArgb(69, 71, 90)
$script:BtnGo.Font = $script:F2
$right.Controls.Add($script:BtnGo)
$y += 50

# 进度条（自绘，跟主题一致）
$script:ProgBg = New-Object System.Windows.Forms.Panel
$script:ProgBg.Location = New-Object Drawing.Point 14, $y
$script:ProgBg.Size = New-Object Drawing.Size 268, 8
$script:ProgBg.BackColor = $C.Btn
$script:ProgFill = New-Object System.Windows.Forms.Panel
$script:ProgFill.Location = New-Object Drawing.Point 0, 0
$script:ProgFill.Size = New-Object Drawing.Size 0, 8
$script:ProgFill.BackColor = $C.Accent
$script:ProgBg.Controls.Add($script:ProgFill)
$right.Controls.Add($script:ProgBg)
$y += 14

$script:ProgText = New-Label "" 14 $y 268 20 $C.Dim
$right.Controls.Add($script:ProgText)
$y += 26

$hint = New-Label "Alt+Z/C 逐帧   Alt+Q/E 设入出点`nAlt+A/D 跳入出点   空格 播放" 14 $y 272 52 $C.Dim
$right.Controls.Add($hint)
# 底部时间轴
$bottom = New-Object System.Windows.Forms.Panel
$bottom.Location = New-Object Drawing.Point 0, 600
$bottom.Size = New-Object Drawing.Size 840, 120
$bottom.BackColor = $C.Bg
$form.Controls.Add($bottom)

$script:Track = New-Object System.Windows.Forms.TrackBar
$script:Track.Location = New-Object Drawing.Point 14, 4
$script:Track.Size = New-Object Drawing.Size 820, 40
$script:Track.TickStyle = "None"
$script:Track.Minimum = 0
$script:Track.Maximum = 1
$script:Track.Add_ValueChanged({ if (-not $script:Syncing) { Set-Cur $script:Track.Value } })
$script:Track.Add_MouseUp({ Set-Cur $script:Track.Value -NoThrottle })
$bottom.Controls.Add($script:Track)

$script:InOutBar = New-Object System.Windows.Forms.Panel
$script:InOutBar.Location = New-Object Drawing.Point 20, 46
$script:InOutBar.Size = New-Object Drawing.Size 808, 12
$script:InOutBar.BackColor = $C.Panel
$script:InOutBar.Add_Paint({
  param($s, $e)
  $g = $e.Graphics
  $g.Clear($C.Panel)
  if ($script:Total -le 1) { return }
  $w = $script:InOutBar.ClientSize.Width
  $x1 = [int]($script:InFrame / [double]($script:Total - 1) * $w)
  $x2 = [int](($script:OutFrame + 1) / [double]$script:Total * $w)
  if ($x2 -le $x1) { $x2 = $x1 + 2 }
  if ($x2 -gt $w) { $x2 = $w }
  $g.FillRectangle((New-Object Drawing.SolidBrush $C.Accent), $x1, 0, ($x2 - $x1), 12)
})
$bottom.Controls.Add($script:InOutBar)

$script:FrameLabel = New-Label "0 / 0" 20 64 120 18 $C.Dim
$bottom.Controls.Add($script:FrameLabel)

$script:InLabel = New-Label "入 0   出 0   共 0 帧" 150 64 700 18 $C.Dim
$bottom.Controls.Add($script:InLabel)

# 预览区
$script:Preview = New-Object System.Windows.Forms.Panel
$script:Preview.Location = New-Object Drawing.Point 0, 50
$script:Preview.Size = New-Object Drawing.Size 840, 550
$script:Preview.BackColor = $C.Bg
$form.Controls.Add($script:Preview)
try {
  $prop = $script:Preview.GetType().GetProperty("DoubleBuffered", [Reflection.BindingFlags]"Instance,NonPublic")
  $prop.SetValue($script:Preview, $true, $null)
} catch { }

$script:Preview.Add_Paint($script:Preview_Add_Paint)
$script:Preview.Add_MouseDown($script:Preview_Add_MouseDown)
$script:Preview.Add_MouseMove($script:Preview_Add_MouseMove)
$script:Preview.Add_MouseUp($script:Preview_Add_MouseUp)

$script:Player = New-Object System.Windows.Forms.Timer
$script:Player.Interval = 40
$script:Player.Add_Tick($script:Player_Add_Tick)

# ---- 高 DPI：字体随 DPI 变大，但控件尺寸是死的，所以要按比例放大所有控件的尺寸 ----
$script:U = 1.0
# 注意：.NET Framework 的 Form.DeviceDpi 在窗口收到 DPI 变化消息前一直返回 96，不能用来算缩放。
# 改用桌面 DC 的实际 DPI（DPI 感知进程拿到的是真实值，比如 150% 缩放时是 144）。
try {
  $g0 = [Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
  if ($g0 -and $g0.DpiX -gt 0) { $script:U = [double]$g0.DpiX / 96.0 }
  if ($g0) { $g0.Dispose() }
} catch { }
if ($script:U -le 1.0) {
  try { if ($form.DeviceDpi -gt 96) { $script:U = [double]$form.DeviceDpi / 96.0 } } catch { }
}
if ($script:U -gt 4) { $script:U = 4.0 }

function Scale-Ui([System.Windows.Forms.Control]$root, [double]$f) {
  foreach ($c in $root.Controls) {
    $loc = $c.Location
    $sz = $c.Size
    $c.Location = New-Object Drawing.Point ([int][math]::Round($loc.X * $f)), ([int][math]::Round($loc.Y * $f))
    $c.Size = New-Object Drawing.Size ([int][math]::Round($sz.Width * $f)), ([int][math]::Round($sz.Height * $f))
    if ($c.HasChildren) { Scale-Ui $c $f }
  }
}

if ([math]::Abs($script:U - 1.0) -gt 0.01) { Scale-Ui $form $script:U }

$scr = [System.Windows.Forms.Screen]::FromPoint([System.Windows.Forms.Cursor]::Position)
if (-not $scr) { $scr = [System.Windows.Forms.Screen]::PrimaryScreen }
$wa = $scr.WorkingArea

$wantW = [int](1140 * $script:U)
$wantH = [int](720 * $script:U)
$form.ClientSize = New-Object Drawing.Size $wantW, $wantH

# 关键：夹的是窗口整体尺寸（含标题栏和边框），不能只夹客户区
$pad = [int](10 * $script:U)
$maxWinW = $wa.Width - $pad
$maxWinH = $wa.Height - $pad
$winW = [math]::Min($form.Width, $maxWinW)
$winH = [math]::Min($form.Height, $maxWinH)
if ($winW -ne $form.Width -or $winH -ne $form.Height) {
  $form.Size = New-Object Drawing.Size $winW, $winH
}
$form.MinimumSize = New-Object Drawing.Size ([math]::Min([int](900 * $script:U), $form.Width)), ([math]::Min([int](520 * $script:U), $form.Height))
$form.StartPosition = "Manual"
$form.Location = New-Object Drawing.Point ([int]($wa.X + ($wa.Width - $form.Width) / 2)), ([int]($wa.Y + ($wa.Height - $form.Height) / 2))

function U([double]$v) { return [int][math]::Round($v * $script:U) }

# ffmpeg 的小数必须是点号，不能受系统区域设置影响
function Inv([double]$v) { return ([double]$v).ToString([Globalization.CultureInfo]::InvariantCulture) }

# ---- 播放速度：直接改写文件里的每帧延时（GIF 是厘秒，WebP 是毫秒）----
# 不用 setpts 是因为 GIF 编码器的时间基只有 1/100 秒，缩放时间戳会产生抖动和丢帧。
function Get-GifDelayOffsets([byte[]]$b) {
  $offs = New-Object 'System.Collections.Generic.List[int]'
  if ($b.Length -lt 13) { return , $offs }
  $flags = $b[10]
  $i = 13
  if ($flags -band 0x80) { $i += [int](3 * [math]::Pow(2, ($flags -band 7) + 1)) }
  while ($i -lt $b.Length) {
    $blk = $b[$i]
    if ($blk -eq 0x3B) { break }
    elseif ($blk -eq 0x21) {
      if ($i + 1 -ge $b.Length) { break }
      if ($b[$i + 1] -eq 0xF9) { $offs.Add($i + 4) }
      $i += 2
      while ($i -lt $b.Length -and $b[$i] -ne 0) { $i += $b[$i] + 1 }
      $i += 1
    }
    elseif ($blk -eq 0x2C) {
      if ($i + 10 -ge $b.Length) { break }
      $iflags = $b[$i + 9]
      $i += 10
      if ($iflags -band 0x80) { $i += [int](3 * [math]::Pow(2, ($iflags -band 7) + 1)) }
      $i += 1
      while ($i -lt $b.Length -and $b[$i] -ne 0) { $i += $b[$i] + 1 }
      $i += 1
    }
    else { break }
  }
  return , $offs
}

function Set-GifTiming([string]$path, [double]$frameRate, [double]$speed) {
  if ($speed -le 0) { $speed = 1 }
  $b = [IO.File]::ReadAllBytes($path)
  $offs = Get-GifDelayOffsets $b
  if ($offs.Count -eq 0) { return 0 }
  $exact = 100.0 / ($frameRate * $speed)
  $acc = 0.0
  foreach ($o in $offs) {
    $acc += $exact
    $d = [int][math]::Round($acc)
    $acc -= $d
    if ($d -lt 0) { $d = 0 }
    if ($d -gt 65535) { $d = 65535 }
    $b[$o] = [byte]($d -band 0xFF)
    $b[$o + 1] = [byte](($d -shr 8) -band 0xFF)
  }
  [IO.File]::WriteAllBytes($path, $b)
  return $offs.Count
}

function Set-WebpTiming([string]$path, [double]$frameRate, [double]$speed) {
  if ($speed -le 0) { $speed = 1 }
  $b = [IO.File]::ReadAllBytes($path)
  if ($b.Length -lt 12) { return 0 }
  $offs = New-Object 'System.Collections.Generic.List[int]'
  $i = 12
  while ($i + 8 -le $b.Length) {
    $tag = [Text.Encoding]::ASCII.GetString($b, $i, 4)
    $size = [BitConverter]::ToUInt32($b, $i + 4)
    if ($tag -eq "ANMF") { $offs.Add($i + 8 + 12) }
    $i += 8 + $size
    if (($size % 2) -eq 1) { $i += 1 }
  }
  if ($offs.Count -eq 0) { return 0 }
  $exact = 1000.0 / ($frameRate * $speed)
  $acc = 0.0
  foreach ($o in $offs) {
    $acc += $exact
    $d = [int][math]::Round($acc)
    $acc -= $d
    if ($d -lt 0) { $d = 0 }
    if ($d -gt 16777215) { $d = 16777215 }
    $b[$o] = [byte]($d -band 0xFF)
    $b[$o + 1] = [byte](($d -shr 8) -band 0xFF)
    $b[$o + 2] = [byte](($d -shr 16) -band 0xFF)
  }
  [IO.File]::WriteAllBytes($path, $b)
  return $offs.Count
}

function Set-Speed {
  $v = [double]$script:SpeedNum.Value
  if ($v -lt 0.25) { $v = 0.25 }
  if ($v -gt 3.0) { $v = 3.0 }
  $script:OutSpeed = $v
  if ($script:Player -and $script:Playing) { $script:Player.Interval = (Get-PlayInterval) }
  Set-NumUi
}

function Get-PlayInterval {
  $fps = [math]::Max(1.0, $script:Fps)
  $sp = $script:OutSpeed
  if ($sp -le 0) { $sp = 1 }
  $iv = [int](1000.0 / ($fps * $sp))
  if ($iv -lt 15) { $iv = 15 }
  if ($iv -gt 2000) { $iv = 2000 }
  return $iv
}

function Update-Layout {
  $W = $form.ClientSize.Width
  $H = $form.ClientSize.Height
  $topH = U 50
  $rightW = U 300
  $bottomH = U 112
  if ($bottomH -gt [int]($H / 3)) { $bottomH = [int]($H / 3) }
  if ($bottomH -lt (U 78)) { $bottomH = U 78 }

  $top.Width = $W
  $right.Location = New-Object Drawing.Point ($W - $rightW), $topH
  $right.Height = $H - $topH
  $script:Status.Width = [math]::Max(60, ($W - $rightW - (U 486)))

  $bottom.Location = New-Object Drawing.Point 0, ($H - $bottomH)
  $bottom.Size = New-Object Drawing.Size ($W - $rightW), $bottomH
  $script:Preview.Location = New-Object Drawing.Point 0, $topH
  $script:Preview.Size = New-Object Drawing.Size ($W - $rightW), ([math]::Max(60, $H - $topH - $bottomH))

  # 底栏内部从下往上排：帧号行永远贴住面板底部，不会被窗口下沿切掉
  $script:FrameLabel.Location = New-Object Drawing.Point (U 20), ($bottomH - (U 34))
  $script:FrameLabel.Size = New-Object Drawing.Size (U 130), (U 24)
  $script:InLabel.Location = New-Object Drawing.Point (U 150), ($bottomH - (U 34))
  $script:InLabel.Size = New-Object Drawing.Size ([math]::Max(80, $bottom.Width - (U 170))), (U 24)
  $script:InOutBar.Location = New-Object Drawing.Point (U 20), ($bottomH - (U 60))
  $script:InOutBar.Size = New-Object Drawing.Size ([math]::Max(40, $bottom.Width - (U 46))), (U 10)
  $script:Track.Location = New-Object Drawing.Point (U 14), (U 0)
  $script:Track.Size = New-Object Drawing.Size ([math]::Max(60, $bottom.Width - (U 34))), ([math]::Max((U 24), $bottomH - (U 62)))
}

# 窗口真正显示之后：按实际尺寸再夹一次，然后重新排版
$form.Add_Shown({
  $wa2 = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
  $nw = [math]::Min($form.Width, $wa2.Width - 8)
  $nh = [math]::Min($form.Height, $wa2.Height - 8)
  if ($nw -ne $form.Width -or $nh -ne $form.Height) {
    $form.MinimumSize = New-Object Drawing.Size ([math]::Min($form.MinimumSize.Width, $nw)), ([math]::Min($form.MinimumSize.Height, $nh))
    $form.Size = New-Object Drawing.Size $nw, $nh
  }
  $form.Location = New-Object Drawing.Point ([int]($wa2.X + ($wa2.Width - $form.Width) / 2)), ([int]($wa2.Y + ($wa2.Height - $form.Height) / 2))
  Update-Layout
  $script:Preview.Invalidate()
})

$form.Add_Resize({ Update-Layout; $script:Preview.Invalidate() })
Update-Layout

# 拖放
$form.Add_DragEnter({
  param($s, $e)
  if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy }
})
$form.Add_DragDrop({
  param($s, $e)
  $files = $e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
  if ($files -and $files.Count -gt 0) { Load-Media $files[0] }
})

# 键盘
$script:OnKeyDown = {
  param($s, $e)
  if (-not $script:Src) { return }
  if ($e.Alt) {
    switch ($e.KeyCode) {
      "Q" { $script:InFrame = $script:Cur; if ($script:OutFrame -lt $script:InFrame) { $script:OutFrame = $script:InFrame }; Set-NumUi; $e.Handled = $true; $e.SuppressKeyPress = $true }
      "E" { $script:OutFrame = $script:Cur; if ($script:InFrame -gt $script:OutFrame) { $script:InFrame = $script:OutFrame }; Set-NumUi; $e.Handled = $true; $e.SuppressKeyPress = $true }
      "A" { Set-Cur $script:InFrame -NoThrottle; $e.Handled = $true; $e.SuppressKeyPress = $true }
      "D" { Set-Cur $script:OutFrame -NoThrottle; $e.Handled = $true; $e.SuppressKeyPress = $true }
      "Z" { Set-Cur ([math]::Max(0, $script:Cur - 1)); $e.Handled = $true; $e.SuppressKeyPress = $true }
      "C" { Set-Cur ([math]::Min($script:Total - 1, $script:Cur + 1)); $e.Handled = $true; $e.SuppressKeyPress = $true }
    }
    return
  }
  if ($e.KeyCode -eq "Space") { Toggle-Play; $e.Handled = $true; $e.SuppressKeyPress = $true }
}
$form.Add_KeyDown($script:OnKeyDown)

$form.Add_FormClosing({
  Save-Settings
  $script:Player.Stop()
  Clear-Cache
  if ($script:TempDir -and (Test-Path -LiteralPath $script:TempDir)) {
    Remove-Item -LiteralPath $script:TempDir -Recurse -Force -ErrorAction SilentlyContinue
  }
})


Apply-Settings
# ---------------- 启动流程 ----------------
if (-not $script:FF) {
  [System.Windows.Forms.MessageBox]::Show("找不到 ffmpeg。`n`n请把 ffmpeg.exe 放到本程序目录的 ffmpeg 子文件夹里，或让它出现在 PATH 中。", "GIF Studio")
}

if ($Open -and (Test-Path -LiteralPath $Open)) {
  $form.Show()
  [System.Windows.Forms.Application]::DoEvents()
  Load-Media $Open
} elseif ($Shot) {
  # 自检：没有素材时也渲染一次空界面
}

if ($Shot) {
  $form.Show()
  for ($i = 0; $i -lt 12; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 40 }
  if ($Open -and (Test-Path -LiteralPath $Open)) {
    if ($ShotFrame -ge 0) { Set-Cur $ShotFrame }
    $script:Preview.Invalidate()
    for ($i = 0; $i -lt 8; $i++) { [System.Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 40 }
  }
  # 预览区单独渲染，再合成回整窗截图（DrawToBitmap 抓不到双缓冲面板里的图像）
  $pw = $script:Preview.ClientSize.Width
  $ph = $script:Preview.ClientSize.Height
  $pb = $null
  if ($pw -gt 8 -and $ph -gt 8) {
    $pb = New-Object Drawing.Bitmap $pw, $ph
    $pg = [Drawing.Graphics]::FromImage($pb)
    Draw-Preview $pg
    $pg.Dispose()
    $pb.Save(($Shot -replace '\.png$', '_preview.png'), [Drawing.Imaging.ImageFormat]::Png)
  }
  $bmp = New-Object Drawing.Bitmap $form.Width, $form.Height
  $form.DrawToBitmap($bmp, (New-Object Drawing.Rectangle 0, 0, $form.Width, $form.Height))
  if ($pb) {
    $sr = $script:Preview.RectangleToScreen($script:Preview.ClientRectangle)
    $offX = $sr.X - $form.Location.X
    $offY = $sr.Y - $form.Location.Y
    $bg = [Drawing.Graphics]::FromImage($bmp)
    $bg.DrawImage($pb, $offX, $offY)
    $bg.Dispose()
    $pb.Dispose()
  }
  $bmp.Save($Shot, [Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
  $form.Close()
  return
}

if ($EncTest) {
  if (-not $Open) { Write-Host "需要 -Open 指定素材"; return }
  Load-Media $Open
  if (-not $script:Src) { Write-Host "加载失败"; return }
  $p = New-Params
  $t0 = $script:InFrame / $script:Fps
  $t1 = ($script:OutFrame + 1) / $script:Fps
  $pal = Join-Path $script:TempDir "pal.png"
  $ok = Invoke-Encode $EncTest $script:Src $p $t0 ($t1 - $t0) $pal
  if ($ok) { "OK {0} KB" -f [math]::Round((Get-Item -LiteralPath $EncTest).Length / 1KB, 1) } else { "FAILED"; $script:LastFfmpegLog | Where-Object { $_ } | Select-Object -First 8 }
  $form.Close()
  return
}

if ($ExportTo) {
  Load-Media $Open
  if (-not $script:Src) { Write-Host "加载失败"; $form.Close(); return }
  if ($TargetKB -gt 0) { $script:Target.Value = $TargetKB }
  Export-Gif $ExportTo
  "-> {0} KB" -f [math]::Round((Get-Item -LiteralPath $ExportTo).Length / 1KB, 1)
  $form.Close()
  return
}

if ($SelfTest) {
  Load-Media $Open
  if (-not $script:Src) { "LOAD FAILED"; $form.Close(); return }
  "loaded: {0}x{1} {2} frames" -f $script:Info.Width, $script:Info.Height, $script:Total
  $form.Show(); [System.Windows.Forms.Application]::DoEvents()
  function Ev([int]$x, [int]$y, [string]$type) {
    $btn = [System.Windows.Forms.MouseButtons]::Left
    return (New-Object System.Windows.Forms.MouseEventArgs $btn, 1, $x, $y, 0)
  }
  # 从右下角把手往里拖 40px，裁剪框应该缩小
  $cr = Get-CropClient
  $sx = $cr.Right - 2; $sy = $cr.Bottom - 2
  & $script:Preview_Add_MouseDown $null (Ev $sx $sy "down")
  "hit: " + $script:CropSrc
  & $script:Preview_Add_MouseMove $null (Ev ($sx - 40) ($sy - 40) "move")
  & $script:Preview_Add_MouseUp $null (Ev ($sx - 40) ($sy - 40) "up")
  "after se-drag: {0},{1} {2}x{3}" -f $script:Crop.X, $script:Crop.Y, $script:Crop.W, $script:Crop.H
  # 再整体平移
  $cr2 = Get-CropClient
  $mx = [int]($cr2.X + $cr2.Width / 2); $my = [int]($cr2.Y + $cr2.Height / 2)
  & $script:Preview_Add_MouseDown $null (Ev $mx $my "down")
  "hit2: " + $script:CropSrc
  & $script:Preview_Add_MouseMove $null (Ev ($mx - 30) ($my + 15) "move")
  & $script:Preview_Add_MouseUp $null (Ev ($mx - 30) ($my + 15) "up")
  "after move: {0},{1} {2}x{3}" -f $script:Crop.X, $script:Crop.Y, $script:Crop.W, $script:Crop.H
  "numfields: {0},{1},{2},{3}" -f $script:Nx.Value, $script:Ny.Value, $script:Nw.Value, $script:Nh.Value
  # 模拟快捷键
  function K([string]$name) { return (New-Object System.Windows.Forms.KeyEventArgs ([System.Windows.Forms.Keys]$name -bor [System.Windows.Forms.Keys]::Alt)) }
  Set-Cur 30 -NoThrottle
  & $script:OnKeyDown $form (K "Q")   # 设入点
  Set-Cur 60 -NoThrottle
  & $script:OnKeyDown $form (K "E")   # 设出点
  "keys: 入={0} 出={1} 当前={2}" -f $script:InFrame, $script:OutFrame, $script:Cur
  & $script:OnKeyDown $form (K "A")   # 跳到入点
  "keys: 跳入点后 当前={0}" -f $script:Cur
  & $script:OnKeyDown $form (K "D")   # 跳到出点
  "keys: 跳出点后 当前={0}" -f $script:Cur
  & $script:OnKeyDown $form (K "Z")   # 退一帧
  "keys: Alt+Z 后 当前={0}" -f $script:Cur
  & $script:OnKeyDown $form (K "C")   # 进一帧
  "keys: Alt+C 后 当前={0}" -f $script:Cur
  if ($env:GS_TEST_SAMEDIR) {
    $script:ChkSameDir.Checked = $true
    Export-Gif
    "samedir -> " + $script:Status.Text
  }
  $form.Close()
  return
}

[void]$form.ShowDialog()