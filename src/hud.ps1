<#
.SYNOPSIS
    答题指示器：屏幕角落的玻璃质感悬浮卡片（自带绘制，零外部依赖）。

.DESCRIPTION
    视觉：真正的半透明玻璃卡片 —— 圆角、柔和投影、斜向高光、彩虹渐变强调条、
    渐变描边、状态点带光晕、胶囊进度条、立体按钮。窗口使用分层窗口
    （WS_EX_LAYERED + UpdateLayeredWindow）逐像素合成，所以能透明、能圆角、能投影。

    状态映射：
      running      → 绿点「运行中」+ "x/y · 第n题 · mm:ss"
      needs-agent  → 琥珀「等待裁决」
      aborted      → 红点「已停止」
      done         → 蓝点「已完成」
      其他/无文件   → 灰点「空闲」+「等待开始」
    点「停止」或按全局热键（默认 Ctrl+Alt+X）→ 写停止标志文件，按钮变灰「已停止」。

.NOTES
    关键做法与踩过的坑：
      * 不逐帧重绘：只在内容变化时重绘整幅位图，然后一次 UpdateLayeredWindow 原子替换。
        这就是「先擦背景再画」频闪的根治办法：根本不存在中间态。
      * C# 侧只用 P/Invoke（含结构体），不在 Add-Type 里引用 System.Windows.Forms —— PS7 下会 CS0234。
      * 热键用 GetAsyncKeyState 轮询 + 边沿检测，不做 Form 子类化 + WndProc。
      * 文字用 GDI+ DrawString 画进位图（AntiAliasGridFit），因为 ClearType 在透明底上会出彩边。
      * 所有局部变量名与参数名不重（PowerShell 变量名大小写不敏感）。
#>
param(
    [string]$FlagPath = (Join-Path $env:TEMP 'xhs_stop.flag'),
    [int]$Port = 9876,
    [string]$GlowExe = '',
    [string]$StatusFile = '',
    [string]$Hotkey = 'Ctrl+Alt+X',
    [switch]$NoGlow,
    [switch]$CloseOnStop,
    [int]$Width = 340,
    [int]$Height = 104,
    [int]$Radius = 15,
    [int]$Shadow = 14,
    [int]$TickMs = 100
)

$ErrorActionPreference = 'Continue'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

# WinForms 必须在 STA 线程；pwsh 默认 MTA，非 STA 时用 -STA 重新拉起自己
$apartment = [System.Threading.Thread]::CurrentThread.GetApartmentState()
if ($apartment -ne [System.Threading.ApartmentState]::STA) {
    $self = $PSCommandPath
    $childArgs = @('-NoProfile', '-STA', '-File', $self,
        '-FlagPath', $FlagPath, '-Port', [string]$Port, '-GlowExe', $GlowExe,
        '-StatusFile', $StatusFile, '-Hotkey', $Hotkey,
        '-Width', [string]$Width, '-Height', [string]$Height,
        '-Radius', [string]$Radius, '-Shadow', [string]$Shadow, '-TickMs', [string]$TickMs)
    if ($NoGlow) { $childArgs += '-NoGlow' }
    if ($CloseOnStop) { $childArgs += '-CloseOnStop' }
    Start-Process pwsh -ArgumentList $childArgs | Out-Null
    return
}

Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
Add-Type -AssemblyName System.Drawing -ErrorAction Stop

if (-not ('WqrGlass' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class WqrGlass {
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X; public int Y; }
  [StructLayout(LayoutKind.Sequential)] public struct SIZE { public int Width; public int Height; }
  [StructLayout(LayoutKind.Sequential, Pack = 1)]
  public struct BLENDFUNCTION { public byte BlendOp; public byte BlendFlags; public byte SourceConstantAlpha; public byte AlphaFormat; }

  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
  [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
  [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
  [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
  [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr dc);
  [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr obj);
  [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr obj);
  [DllImport("user32.dll", SetLastError = true)]
  static extern bool UpdateLayeredWindow(IntPtr hwnd, IntPtr dstDc, ref POINT dst, ref SIZE size,
      IntPtr srcDc, ref POINT src, int key, ref BLENDFUNCTION blend, int flags);

  // 分层 + 工具窗口 + 不激活：可透明、不进任务栏、点击不抢焦点
  public static void MakeLayered(IntPtr h) {
    int ex = GetWindowLong(h, -20);
    SetWindowLong(h, -20, ex | 0x00080000 | 0x00000080 | 0x08000000);
  }
  public static void KeepTop(IntPtr h) {
    SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
  }
  public static bool Down(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }

  public static bool Push(IntPtr hwnd, IntPtr hbmp, int x, int y, int w, int h) {
    IntPtr screen = GetDC(IntPtr.Zero);
    IntPtr mem = CreateCompatibleDC(screen);
    IntPtr old = SelectObject(mem, hbmp);
    POINT dst; dst.X = x; dst.Y = y;
    SIZE sz; sz.Width = w; sz.Height = h;
    POINT src; src.X = 0; src.Y = 0;
    BLENDFUNCTION bf; bf.BlendOp = 0; bf.BlendFlags = 0; bf.SourceConstantAlpha = 255; bf.AlphaFormat = 1;
    bool ok = UpdateLayeredWindow(hwnd, screen, ref dst, ref sz, mem, ref src, 0, ref bf, 2);
    SelectObject(mem, old);
    DeleteDC(mem);
    ReleaseDC(IntPtr.Zero, screen);
    return ok;
  }
}
'@ -ErrorAction Stop
}

# ---------------- 配色 ----------------
function C {
    # 四个参数都必填：少传一个原本会被静默绑定成 (a,r,g,b=0) => 蓝色通道归零变黄，踩过
    param([Parameter(Mandatory)][int]$a, [Parameter(Mandatory)][int]$r, [Parameter(Mandatory)][int]$g, [Parameter(Mandatory)][int]$b)
    return [System.Drawing.Color]::FromArgb($a, $r, $g, $b)
}
$C_GLASS_TOP = C 210 38 38 50
$C_GLASS_BOT = C 188 18 18 26
$C_TEXT = C 255 245 245 250
$C_DIM = C 255 150 150 165
$C_TRACK = C 38 255 255 255
$C_STOP_A = C 255 214 72 84
$C_STOP_B = C 255 150 28 42
$C_STOP_HOVER_A = C 255 236 96 108
$C_STOP_HOVER_B = C 255 172 40 56
$C_DEAD_A = C 255 62 62 72
$C_DEAD_B = C 255 46 46 56
$C_GREEN = C 255 24 220 128
$C_AMBER = C 255 245 184 46
$C_RED = C 255 232 64 72
$C_BLUE = C 255 74 158 255
$C_GRAY = C 255 138 138 150

function Get-UiFont {
    param([string]$Family = 'Microsoft YaHei UI', [double]$Size = 10, [System.Drawing.FontStyle]$Style = [System.Drawing.FontStyle]::Regular)
    try { return (New-Object System.Drawing.Font($Family, $Size, $Style)) }
    catch { return (New-Object System.Drawing.Font('Segoe UI', $Size, $Style)) }
}

function New-RoundPath {
    param([single]$X, [single]$Y, [single]$W, [single]$H, [single]$R)
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $R * 2
    if ($d -gt $W) { $d = $W }
    if ($d -gt $H) { $d = $H }
    $p.AddArc($X, $Y, $d, $d, 180, 90)
    $p.AddArc($X + $W - $d, $Y, $d, $d, 270, 90)
    $p.AddArc($X + $W - $d, $Y + $H - $d, $d, $d, 0, 90)
    $p.AddArc($X, $Y + $H - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

function ConvertTo-Clock {
    param([double]$Seconds)
    $t = [int][Math]::Floor($Seconds)
    if ($t -lt 0) { $t = 0 }
    return ('{0:00}:{1:00}' -f [int][Math]::Floor($t / 60), [int]($t % 60))
}

# ---------------- 状态 ----------------
$script:stopped = $false
$script:dragOn = $false
$script:dragDX = 0
$script:dragDY = 0
$script:hover = $false
$script:pressed = $false
$script:lastSig = ''
$script:lastBmp = $null
$script:cachedDoc = $null
$script:lastStamp = [datetime]::MinValue
$script:lastPoll = [datetime]::MinValue
$script:lastError = ''
$script:renderWarned = $false

$cardW = $Width
$cardH = $Height
$winW = $Width + $Shadow * 2
$winH = $Height + $Shadow * 2
$padX = $Shadow
$padY = $Shadow
$btnW = 72
$btnH = 28
$btnX = $padX + $cardW - $btnW - 14
$btnY = $padY + 12

$fontTitle = Get-UiFont -Size 11 -Style ([System.Drawing.FontStyle]::Bold)
$fontLine = New-Object System.Drawing.Font('Consolas', 10.5)
$fontBtn = Get-UiFont -Size 9.5 -Style ([System.Drawing.FontStyle]::Bold)

function Get-StateView {
    $phase = ''
    $stateText = ''
    $done = 0; $total = 0; $cur = 0; $elapsed = 0
    if ($null -ne $script:cachedDoc) {
        $doc = $script:cachedDoc
        if ($null -ne $doc.phase) { $phase = ([string]$doc.phase).ToLower() }
        if ($null -ne $doc.state) { $stateText = ([string]$doc.state).ToLower() }
        if ($null -ne $doc.total) { $total = [int]$doc.total }
        if ($null -ne $doc.done) { $done = [int]$doc.done }
        if ($null -ne $doc.current) { $cur = [int]$doc.current }
        if ($null -ne $doc.elapsed) { $elapsed = [double]$doc.elapsed }
    }

    $label = '空闲'
    $color = $C_GRAY
    $line = '等待开始'
    $ratio = 0.0

    if ($script:stopped) {
        $label = '已停止'; $color = $C_GRAY
    } elseif ($stateText -eq 'needs-agent' -or $phase -eq 'needs-agent') {
        $label = '等待裁决'; $color = $C_AMBER
    } elseif ($stateText -eq 'aborted' -or $phase -eq 'aborted') {
        $label = '已停止'; $color = $C_RED
    } elseif ($stateText -eq 'done' -or $phase -eq 'done' -or $phase -eq 'finished') {
        $label = '已完成'; $color = $C_BLUE; $ratio = 1.0
    } elseif ($phase -in @('running', 'working') -or $stateText -in @('running', 'working')) {
        $label = '运行中'; $color = $C_GREEN
    }

    if ($label -ne '空闲' -and $label -ne '已停止') {
        $line = ('{0}/{1} · 第{2}题 · {3}' -f $done, $total, $cur, (ConvertTo-Clock -Seconds $elapsed))
        if ($ratio -eq 0.0 -and $total -gt 0) {
            $ratio = [double]$done / [double]$total
            if ($ratio -lt 0) { $ratio = 0 }
            if ($ratio -gt 1) { $ratio = 1 }
        }
    } elseif ($label -eq '已停止' -and $total -gt 0) {
        $line = ('{0}/{1} · 第{2}题 · {3}' -f $done, $total, $cur, (ConvertTo-Clock -Seconds $elapsed))
        if ($total -gt 0) { $ratio = [double]$done / [double]$total }
    }

    # 「炫彩」只在活跃状态出现：停止/空闲时收敛成灰，免得停了还花里胡哨
    $vivid = ($label -eq '运行中' -or $label -eq '等待裁决' -or $label -eq '已完成')

    [pscustomobject]@{
        Label = $label; Color = $color; Line = $line
        Ratio = [Math]::Round([double]$ratio, 4)
        Stopped = $script:stopped; Hover = $script:hover; Vivid = $vivid
    }
}

# ---------------- 绘制 ----------------
function Render-Card {
    param([Parameter(Mandatory)]$View)

    $bmp = [System.Drawing.Bitmap]::new($winW, $winH, [System.Drawing.Imaging.PixelFormat]::Format32bppPArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
    $g.Clear([System.Drawing.Color]::FromArgb(0, 0, 0, 0))

    $cx = $padX; $cy = $padY

    # ---- 柔和投影：多层低不透明圆角叠加，靠累积形成模糊感 ----
    for ($i = 0; $i -lt 11; $i++) {
        $grow = [single](10 - $i)
        $alpha = 5
        $rectX = [single]($cx - $grow)
        $rectY = [single]($cy - $grow + 3)
        $rectW = [single]($cardW + $grow * 2)
        $rectH = [single]($cardH + $grow * 2)
        $path = New-RoundPath -X $rectX -Y $rectY -W $rectW -H $rectH -R ([single]($Radius + $grow))
        $br = New-Object System.Drawing.SolidBrush (C $alpha 0 0 0)
        $g.FillPath($br, $path)
        $br.Dispose(); $path.Dispose()
    }

    $card = New-RoundPath -X ([single]$cx) -Y ([single]$cy) -W ([single]$cardW) -H ([single]$cardH) -R ([single]$Radius)

    # ---- 玻璃主体：竖向渐变 ----
    $gRect = New-Object System.Drawing.RectangleF ([single]$cx), ([single]$cy), ([single]$cardW), ([single]$cardH)
    $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush ($gRect), $C_GLASS_TOP, $C_GLASS_BOT, ([single]90)
    $g.FillPath($grad, $card)
    $grad.Dispose()

    # ---- 斜向高光（模拟玻璃反光）----
    $clipOld = $g.Clip
    $g.SetClip($card)
    $sheenRect = New-Object System.Drawing.RectangleF ([single]$cx), ([single]$cy), ([single]$cardW), ([single]$cardH)
    $sheen = New-Object System.Drawing.Drawing2D.LinearGradientBrush ($sheenRect), (C 30 255 255 255), (C 0 255 255 255), ([single]90)
    $sheenBlend = New-Object System.Drawing.Drawing2D.ColorBlend
    $sheenBlend.Colors = @((C 34 255 255 255), (C 10 255 255 255), (C 0 255 255 255))
    $sheenBlend.Positions = @([single]0, [single]0.30, [single]1)
    $sheen.InterpolationColors = $sheenBlend
    $g.FillPath($sheen, $card)
    $sheen.Dispose()

    # ---- 顶部彩虹渐变强调条 ----
    $barH = 3.5
    $barRect = New-Object System.Drawing.RectangleF ([single]$cx), ([single]$cy), ([single]$cardW), ([single]$barH)
    $bar = New-Object System.Drawing.Drawing2D.LinearGradientBrush ($barRect), $View.Color, (C 255 150 120 255), ([single]0)
    $blend = New-Object System.Drawing.Drawing2D.ColorBlend
    if ($View.Vivid) {
        # 运行/等待/完成：彩虹炫彩条
        $blend.Colors = @($View.Color, (C 255 124 249 208), (C 255 127 178 255), (C 255 196 140 255), $View.Color)
    } else {
        # 已停止/空闲：收敛为灰，避免「停了还花里胡哨」
        $blend.Colors = @($View.Color, $View.Color, $View.Color, $View.Color, $View.Color)
    }
    $blend.Positions = @([single]0, [single]0.28, [single]0.52, [single]0.76, [single]1)
    $bar.InterpolationColors = $blend
    # 注意：这里必须填充「窄条矩形」而不是 card 路径，否则整张卡片都会被彩虹渐变灌满
    $g.FillRectangle($bar, [single]$cx, [single]$cy, [single]$cardW, [single]$barH)
    $bar.Dispose()
    $g.Clip = $clipOld

    # ---- 玻璃边缘：内侧 1px 渐变描边（立体）----
    $edgeRect = New-Object System.Drawing.RectangleF ([single]$cx), ([single]$cy), ([single]$cardW), ([single]$cardH)
    $edge = New-Object System.Drawing.Drawing2D.LinearGradientBrush ($edgeRect), (C 120 255 255 255), (C 26 255 255 255), ([single]60)
    $pen = New-Object System.Drawing.Pen $edge, ([single]1)
    $pen.Alignment = [System.Drawing.Drawing2D.PenAlignment]::Inset
    $g.DrawPath($pen, $card)
    $pen.Dispose(); $edge.Dispose()

    # ---- 顶部一道高光细线 ----
    $hl = New-Object System.Drawing.Pen (C 62 255 255 255), ([single]1)
    $g.DrawLine($hl, [single]($cx + $Radius), [single]($cy + 0.5), [single]($cx + $cardW - $Radius), [single]($cy + 0.5))
    $hl.Dispose()

    # ---- 状态点 + 光晕 ----
    $dotX = [single]($cx + 18)
    $dotY = [single]($cy + 24)
    foreach ($ring in @(@(11, 26), @(7.5, 46), @(4.5, 110))) {
        $gr = New-Object System.Drawing.SolidBrush (C ([int]$ring[1]) $View.Color.R $View.Color.G $View.Color.B)
        $g.FillEllipse($gr, [single]($dotX - $ring[0]), [single]($dotY - $ring[0] / 2), [single]$ring[0], [single]$ring[0])
        $gr.Dispose()
    }

    # ---- 标题 ----
    $titleX = [single]($cx + 38)
    $titleY = [single]($cy + 12)
    $shadowBr = New-Object System.Drawing.SolidBrush (C 110 0 0 0)
    $g.DrawString($View.Label, $fontTitle, $shadowBr, [single]($titleX + 1), [single]($titleY + 1))
    $shadowBr.Dispose()
    $textBr = New-Object System.Drawing.SolidBrush $C_TEXT
    $g.DrawString($View.Label, $fontTitle, $textBr, $titleX, $titleY)
    $textBr.Dispose()

    # ---- 停止按钮 ----
    $btnPath = New-RoundPath -X ([single]$btnX) -Y ([single]$btnY) -W ([single]$btnW) -H ([single]$btnH) -R ([single]8)
    $btnA = $C_STOP_A; $btnB = $C_STOP_B
    if ($View.Stopped) { $btnA = $C_DEAD_A; $btnB = $C_DEAD_B }
    elseif ($View.Hover) { $btnA = $C_STOP_HOVER_A; $btnB = $C_STOP_HOVER_B }
    $btnRect = New-Object System.Drawing.RectangleF ([single]$btnX), ([single]$btnY), ([single]$btnW), ([single]$btnH)
    $btnGrad = New-Object System.Drawing.Drawing2D.LinearGradientBrush ($btnRect), $btnA, $btnB, ([single]90)
    $g.FillPath($btnGrad, $btnPath)
    $btnGrad.Dispose()

    $btnPen = New-Object System.Drawing.Pen (C 70 255 255 255), ([single]1)
    $btnPen.Alignment = [System.Drawing.Drawing2D.PenAlignment]::Inset
    $g.DrawPath($btnPen, $btnPath)
    $btnPen.Dispose()

    $btnText = if ($View.Stopped) { '已停止' } else { '停止' }
    $btnTextColor = if ($View.Stopped) { $C_DIM } else { (C 255 255 255 255) }
    $fmt = New-Object System.Drawing.StringFormat
    $fmt.Alignment = [System.Drawing.StringAlignment]::Center
    $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center
    $btnBr = New-Object System.Drawing.SolidBrush $btnTextColor
    $g.DrawString($btnText, $fontBtn, $btnBr, $btnRect, $fmt)
    $btnBr.Dispose(); $fmt.Dispose(); $btnPath.Dispose()

    # ---- 进度文字 ----
    $lineX = [single]($cx + 14)
    $lineY = [single]($cy + 58)
    $lShadow = New-Object System.Drawing.SolidBrush (C 120 0 0 0)
    $g.DrawString($View.Line, $fontLine, $lShadow, [single]($lineX + 1), [single]($lineY + 1))
    $lShadow.Dispose()
    $lineColor = if ($View.Label -eq '空闲') { $C_DIM } else { $C_TEXT }
    $lineBr = New-Object System.Drawing.SolidBrush $lineColor
    $g.DrawString($View.Line, $fontLine, $lineBr, $lineX, $lineY)
    $lineBr.Dispose()

    # ---- 胶囊进度条 ----
    $trackX = [single]($cx + 14)
    $trackY = [single]($cy + 84)
    $trackW = [single]($cardW - 28)
    $trackH = [single]7
    $trackPath = New-RoundPath -X $trackX -Y $trackY -W $trackW -H $trackH -R ([single]3.5)
    $trackBr = New-Object System.Drawing.SolidBrush $C_TRACK
    $g.FillPath($trackBr, $trackPath)
    $trackBr.Dispose()

    if ($View.Ratio -gt 0) {
        $fillW = [single]($trackW * $View.Ratio)
        if ($fillW -lt 6) { $fillW = 6 }
        $fillPath = New-RoundPath -X $trackX -Y $trackY -W $fillW -H $trackH -R ([single]3.5)
        $fillRect = New-Object System.Drawing.RectangleF $trackX, $trackY, $fillW, $trackH
        $fillGrad = New-Object System.Drawing.Drawing2D.LinearGradientBrush ($fillRect), (C 255 255 255 255), $View.Color, ([single]0)
        $cb = New-Object System.Drawing.Drawing2D.ColorBlend
        $light = [System.Drawing.Color]::FromArgb(255, [Math]::Min(255, $View.Color.R + 90), [Math]::Min(255, $View.Color.G + 90), [Math]::Min(255, $View.Color.B + 90))
        $cb.Colors = @($light, $View.Color, $light)
        $cb.Positions = @([single]0, [single]0.55, [single]1)
        $fillGrad.InterpolationColors = $cb
        $g.FillPath($fillGrad, $fillPath)
        $fillGrad.Dispose(); $fillPath.Dispose()
    }
    $trackPath.Dispose()
    $card.Dispose()
    $g.Dispose()
    return $bmp
}

function Push-Card {
    param([Parameter(Mandatory)]$Bitmap)
    $hbmp = $Bitmap.GetHbitmap([System.Drawing.Color]::FromArgb(0, 0, 0, 0))
    try {
        $loc = $script:form.Location
        [void][WqrGlass]::Push($script:form.Handle, $hbmp, $loc.X, $loc.Y, $winW, $winH)
    } finally {
        [void][WqrGlass]::DeleteObject($hbmp)
    }
}

function New-FallbackBitmap {
    # 渲染失败时的降级：纯色圆角卡片 + 文字，保证窗口「看得见、点得到」
    $bmp = [System.Drawing.Bitmap]::new($winW, $winH, [System.Drawing.Imaging.PixelFormat]::Format32bppPArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::FromArgb(0, 0, 0, 0))
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $path = New-RoundPath -X ([single]$padX) -Y ([single]$padY) -W ([single]$cardW) -H ([single]$cardH) -R ([single]$Radius)
    $br = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(240, 24, 24, 30))
    $g.FillPath($br, $path)
    $br.Dispose(); $path.Dispose()
    $tb = New-Object System.Drawing.SolidBrush $C_TEXT
    $g.DrawString('指示器渲染降级', $fontTitle, $tb, [single]($padX + 16), [single]($padY + 16))
    $g.DrawString($script:lastError, $fontLine, $tb, [single]($padX + 16), [single]($padY + 48))
    $tb.Dispose(); $g.Dispose()
    return $bmp
}

function Update-Card {
    $view = Get-StateView
    $sig = ('{0}|{1}|{2}|{3}|{4}|{5}|{6}' -f $view.Label, $view.Line, $view.Ratio, $view.Stopped, $view.Hover, $view.Color.ToArgb(), $view.Vivid)
    if ($sig -eq $script:lastSig -and $null -ne $script:lastBmp) { return }
    $script:lastSig = $sig
    if ($null -ne $script:lastBmp) { $script:lastBmp.Dispose() }
    try {
        $script:lastBmp = Render-Card -View $view
        $script:lastError = ''
    } catch {
        # 绝不静默：分层窗口没有内容时既不可见也点不到，必须让问题浮出水面
        $script:lastError = [string]$_.Exception.Message
        if (-not $script:renderWarned) {
            $script:renderWarned = $true
            try { [Console]::Error.WriteLine("[hud] 渲染失败: $($script:lastError)") } catch { }
        }
        $script:lastBmp = New-FallbackBitmap
    }
    Push-Card -Bitmap $script:lastBmp
}

# ---------------- 停止 ----------------
function Write-StopFlag {
    if ($script:stopped) { return }
    $script:stopped = $true
    try {
        $dir = [System.IO.Path]::GetDirectoryName($FlagPath)
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        Set-Content -LiteralPath $FlagPath -Value (Get-Date -Format 'o') -Encoding utf8
    } catch { }
    $script:hover = $false
    $script:lastSig = ''
    Update-Card
    if ($CloseOnStop) { try { $script:form.Close() } catch { } }
}

# ---------------- 窗口 ----------------
$work = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.Size = New-Object System.Drawing.Size($winW, $winH)
$form.Location = New-Object System.Drawing.Point(($work.Right - $winW + $Shadow - 14), ($work.Bottom - $winH + $Shadow - 14))
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.MinimizeBox = $false
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::Black
$form.Text = '答题指示器'
$script:form = $form

# 先建句柄再加分层样式，避免创建时闪一下不透明底色
$null = $form.Handle
[WqrGlass]::MakeLayered($form.Handle)

# 任何 WinForms 自身重绘都立刻把我们的位图推回去，杜绝「白底一闪」
$form.Add_Paint({
        if ($null -ne $script:lastBmp) { Push-Card -Bitmap $script:lastBmp }
    })

# ---- 鼠标：拖动 / 按钮命中 ----
function Test-InButton {
    param([System.Drawing.Point]$Point)
    return ($Point.X -ge $btnX -and $Point.X -le ($btnX + $btnW) -and
            $Point.Y -ge $btnY -and $Point.Y -le ($btnY + $btnH))
}

$form.Add_MouseDown({
        param($sender, $e)
        if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
        if ((-not $script:stopped) -and (Test-InButton -Point $e.Location)) {
            $script:pressed = $true
            return
        }
        $script:dragOn = $true
        $cur = [System.Windows.Forms.Cursor]::Position
        $script:dragDX = $cur.X - $script:form.Location.X
        $script:dragDY = $cur.Y - $script:form.Location.Y
    })

$form.Add_MouseMove({
        param($sender, $e)
        if ($script:dragOn) {
            $cur = [System.Windows.Forms.Cursor]::Position
            $script:form.Location = New-Object System.Drawing.Point(($cur.X - $script:dragDX), ($cur.Y - $script:dragDY))
            if ($null -ne $script:lastBmp) { Push-Card -Bitmap $script:lastBmp }
            return
        }
        $inside = (-not $script:stopped) -and (Test-InButton -Point $e.Location)
        if ($inside -ne $script:hover) { $script:hover = $inside; Update-Card }
    })

$form.Add_MouseUp({
        param($sender, $e)
        $wasPressed = $script:pressed
        $script:pressed = $false
        $script:dragOn = $false
        if ($wasPressed -and (Test-InButton -Point $e.Location)) { Write-StopFlag }
    })

$form.Add_MouseLeave({
        param($sender, $e)
        if ($script:hover) { $script:hover = $false; Update-Card }
    })

# ---------------- 热键 ----------------
$hotMods = New-Object System.Collections.Generic.List[int]
$hotVk = 0
if ($Hotkey) {
    foreach ($partRaw in $Hotkey.Split('+')) {
        $p = $partRaw.Trim().ToLower()
        switch ($p) {
            'ctrl' { $hotMods.Add(0x11) }
            'alt' { $hotMods.Add(0x12) }
            'shift' { $hotMods.Add(0x10) }
            'win' { $hotMods.Add(0x5B) }
            default { if ($p.Length -ge 1) { $hotVk = [int][char]($p.Substring(0, 1).ToUpper()) } }
        }
    }
}
$script:hotWasDown = $false
$script:hotVk = $hotVk
$script:hotMods = $hotMods.ToArray()

function Test-HotkeyPressed {
    if ($script:hotVk -le 0) { return $false }
    foreach ($m in $script:hotMods) { if (-not [WqrGlass]::Down($m)) { return $false } }
    return [WqrGlass]::Down($script:hotVk)
}

# ---------------- 状态轮询 ----------------
function Update-FromStatus {
    if (-not $StatusFile) { $script:cachedDoc = $null; return }
    $now = [datetime]::UtcNow
    if (($now - $script:lastPoll).TotalMilliseconds -lt 180) { return }
    $script:lastPoll = $now

    if (-not (Test-Path -LiteralPath $StatusFile)) {
        $script:cachedDoc = $null
        $script:lastStamp = [datetime]::MinValue
        return
    }
    try {
        $info = Get-Item -LiteralPath $StatusFile
        if ($info.LastWriteTimeUtc -ne $script:lastStamp) {
            $script:lastStamp = $info.LastWriteTimeUtc
            $script:cachedDoc = Get-Content -LiteralPath $StatusFile -Raw -Encoding utf8 | ConvertFrom-Json
        }
    } catch { }
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = [Math]::Max(50, $TickMs)
$timer.Add_Tick({
        $down = Test-HotkeyPressed
        if ($down -and -not $script:hotWasDown) { Write-StopFlag }
        $script:hotWasDown = $down

        if (-not $script:stopped -and (Test-Path -LiteralPath $FlagPath)) { Write-StopFlag }

        Update-FromStatus
        Update-Card
    })

$form.Add_Shown({
        try {
            [WqrGlass]::MakeLayered($script:form.Handle)
            [WqrGlass]::KeepTop($script:form.Handle)
        } catch { }
        Update-FromStatus
        $script:lastSig = ''
        Update-Card
        $timer.Start()
    })

# 只有在系统层面真的可能清空分层窗口时才重绘（主题切换、显示设置变化），
# 不做周期性重推：周期性重推会在帧之间制造可见跳变，正是要避免的「闪」。
try {
    [Microsoft.Win32.SystemEvents]::add_UserPreferenceChanged({
            param($s, $e)
            $script:lastSig = ''
            try { Update-Card } catch { }
        })
    [Microsoft.Win32.SystemEvents]::add_DisplaySettingsChanged({
            param($s, $e)
            $script:lastSig = ''
            try { Update-Card } catch { }
        })
} catch { }
if (Test-Path -LiteralPath $FlagPath) { Remove-Item -LiteralPath $FlagPath -Force -ErrorAction SilentlyContinue }

[System.Windows.Forms.Application]::EnableVisualStyles()
$form.Show()
try {
    while ($form.Visible) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 25
    }
} finally {
    $timer.Stop()
    $timer.Dispose()
    if ($null -ne $script:lastBmp) { $script:lastBmp.Dispose() }
}
