<#
.SYNOPSIS
    运行指示器 —— 屏幕角落的悬浮窗：状态、进度、计时，外加「停止」按钮与全局热键。

.DESCRIPTION
    纯 WinForms，零外部依赖，不需要任何第三方程序。
    - 置顶、不进任务栏、不抢焦点（点按钮不会把焦点从浏览器抢走）
    - 按住卡片可拖动
    - 只刷新文字与进度条，不做整窗重绘，不会闪
    - 读 runner 写的 status.json 显示实时进度
    - 点「停止」或按全局热键 → 写停止标志，runner 在 250ms 内结束当前题

.PARAMETER FlagPath   停止标志文件，与 batch.ps1 的 -FlagPath 一致
.PARAMETER StatusFile runner 写出的 status.json
.PARAMETER Hotkey     全局热键，默认 Ctrl+Alt+X；传 '' 关闭
.PARAMETER Corner     停靠角：br / bl / tr / tl，默认 br
#>
param(
    [string]$FlagPath = (Join-Path $env:TEMP 'xhs_stop.flag'),
    [string]$StatusFile = '',
    [string]$Hotkey = 'Ctrl+Alt+X',
    [ValidateSet('br', 'bl', 'tr', 'tl')][string]$Corner = 'br',
    [int]$Port = 9876,        # 兼容旧调用，已不使用
    [string]$GlowExe = '',    # 兼容旧调用，已不使用
    [switch]$NoGlow           # 兼容旧调用，已不使用
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class HUD {
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
  public static void Decorate(IntPtr h) {
    int ex = GetWindowLong(h, -20);
    SetWindowLong(h, -20, ex | 0x00000080 | 0x08000000);   // TOOLWINDOW | NOACTIVATE
  }
  public static void Raise(IntPtr h) {
    SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
  }
  public static bool KeyDown(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }
}
"@

if (Test-Path $FlagPath) { Remove-Item $FlagPath -Force -ErrorAction SilentlyContinue }

[System.Windows.Forms.Application]::EnableVisualStyles()
$scr = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea

$W = 300
$H = 92
$margin = 18
$pos = switch ($Corner) {
    'br' { @{ X = $scr.Right - $W - $margin; Y = $scr.Bottom - $H - $margin } }
    'bl' { @{ X = $scr.Left + $margin; Y = $scr.Bottom - $H - $margin } }
    'tr' { @{ X = $scr.Right - $W - $margin; Y = $scr.Top + $margin } }
    'tl' { @{ X = $scr.Left + $margin; Y = $scr.Top + $margin } }
}

$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.Size = New-Object System.Drawing.Size($W, $H)
$form.Location = New-Object System.Drawing.Point($pos.X, $pos.Y)
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.BackColor = [System.Drawing.Color]::FromArgb(20, 22, 28)

$accent = New-Object System.Windows.Forms.Panel
$accent.Size = New-Object System.Drawing.Size($W, 3)
$accent.Location = New-Object System.Drawing.Point(0, 0)
$accent.BackColor = [System.Drawing.Color]::FromArgb(76, 141, 255)

$dot = New-Object System.Windows.Forms.Label
$dot.Text = '●'
$dot.Font = New-Object System.Drawing.Font('Segoe UI', 11)
$dot.ForeColor = [System.Drawing.Color]::FromArgb(120, 128, 148)
$dot.AutoSize = $true
$dot.BackColor = [System.Drawing.Color]::Transparent
$dot.Location = New-Object System.Drawing.Point(14, 12)

$lblState = New-Object System.Windows.Forms.Label
$lblState.Text = '空闲'
$lblState.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$lblState.ForeColor = [System.Drawing.Color]::FromArgb(235, 238, 245)
$lblState.AutoSize = $true
$lblState.BackColor = [System.Drawing.Color]::Transparent
$lblState.Location = New-Object System.Drawing.Point(34, 11)

$lblInfo = New-Object System.Windows.Forms.Label
$lblInfo.Text = '等待开始'
$lblInfo.Font = New-Object System.Drawing.Font('Consolas', 8.5)
$lblInfo.ForeColor = [System.Drawing.Color]::FromArgb(130, 138, 158)
$lblInfo.AutoSize = $true
$lblInfo.BackColor = [System.Drawing.Color]::Transparent
$lblInfo.Location = New-Object System.Drawing.Point(34, 36)

$barBg = New-Object System.Windows.Forms.Panel
$barBg.Size = New-Object System.Drawing.Size(($W - 110), 4)
$barBg.Location = New-Object System.Drawing.Point(34, 62)
$barBg.BackColor = [System.Drawing.Color]::FromArgb(38, 43, 54)

$barFg = New-Object System.Windows.Forms.Panel
$barFg.Size = New-Object System.Drawing.Size(0, 4)
$barFg.Location = New-Object System.Drawing.Point(0, 0)
$barFg.BackColor = [System.Drawing.Color]::FromArgb(76, 141, 255)
$barBg.Controls.Add($barFg)

$btn = New-Object System.Windows.Forms.Button
$btn.Text = '停止'
$btn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
$btn.ForeColor = [System.Drawing.Color]::White
$btn.BackColor = [System.Drawing.Color]::FromArgb(190, 44, 48)
$btn.FlatStyle = 'Flat'
$btn.FlatAppearance.BorderSize = 0
$btn.Size = New-Object System.Drawing.Size(62, 34)
$btn.Location = New-Object System.Drawing.Point(($W - 78), 42)
$btn.Cursor = [System.Windows.Forms.Cursors]::Hand
$btn.Enabled = $false

$form.Controls.AddRange(@($accent, $dot, $lblState, $lblInfo, $barBg, $btn))

# ---- 拖动 ----
$script:dragging = $false
$script:dragStart = $null
$script:formStart = $null
foreach ($c in @($form, $lblState, $lblInfo, $dot, $barBg)) {
    $c.Add_MouseDown({
        $script:dragging = $true
        $script:dragStart = [System.Windows.Forms.Cursor]::Position
        $script:formStart = $form.Location
    })
    $c.Add_MouseMove({
        if (-not $script:dragging) { return }
        $p = [System.Windows.Forms.Cursor]::Position
        $form.Location = New-Object System.Drawing.Point(
            ($script:formStart.X + $p.X - $script:dragStart.X),
            ($script:formStart.Y + $p.Y - $script:dragStart.Y))
    })
    $c.Add_MouseUp({ $script:dragging = $false })
}

function Stop-Run {
    try { Set-Content -Path $FlagPath -Value (Get-Date -Format 'o') -Encoding utf8 } catch { }
    $btn.Text = '已停止'
    $btn.BackColor = [System.Drawing.Color]::FromArgb(80, 84, 96)
    $btn.Enabled = $false
    $lblState.Text = '已请求停止'
    $dot.ForeColor = [System.Drawing.Color]::FromArgb(229, 72, 77)
}
$btn.Add_Click({ Stop-Run })

# 热键：轮询 GetAsyncKeyState，避免为 Form 子类化引入额外编译依赖
$script:hotPrev = $false
$hkCtrl = 0x11; $hkAlt = 0x12
$hkVk = 0
if ($Hotkey) {
    foreach ($part in $Hotkey.Split('+')) {
        $t = $part.Trim().ToUpper()
        if ($t -and $t -notmatch 'CTRL|ALT|SHIFT|WIN') { $hkVk = [int][char]$t[0] }
    }
}
$hotTimer = New-Object System.Windows.Forms.Timer
$hotTimer.Interval = 100
$hotTimer.Add_Tick({
        if (-not $hkVk) { return }
        $down = ([HUD]::KeyDown($hkCtrl) -and [HUD]::KeyDown($hkAlt) -and [HUD]::KeyDown($hkVk))
        if ($down -and -not $script:hotPrev) { Stop-Run }
        $script:hotPrev = $down
    })

$tick = New-Object System.Windows.Forms.Timer
$tick.Interval = 500
$tick.Add_Tick({
        if (-not $StatusFile -or -not (Test-Path $StatusFile)) { return }
        $s = $null
        try { $s = Get-Content $StatusFile -Raw -Encoding utf8 | ConvertFrom-Json } catch { return }
        if (-not $s) { return }

        $running = ($s.phase -eq 'running')
        if (-not $running -and $btn.Text -eq '已停止') { return }
        $btn.Enabled = $running

        $total = [int]$s.total
        $done = [int]$s.done
        $pct = 0
        if ($total -gt 0) { $pct = [Math]::Min(100, [int]($done * 100 / $total)) }
        $barFg.Width = [int]($barBg.Width * $pct / 100)

        $mm = [int]([double]$s.elapsed / 60)
        $ss = [int]([double]$s.elapsed % 60)
        $time = '{0:00}:{1:00}' -f $mm, $ss

        if ($running) {
            $lblState.Text = '运行中'
            $dot.ForeColor = [System.Drawing.Color]::FromArgb(46, 204, 113)
            $lblInfo.Text = ('{0}/{1} · 第{2}题 · {3}' -f $done, $total, $s.current, $time)
        } elseif ($s.state -eq 'needs-agent') {
            $lblState.Text = '等待裁决'
            $dot.ForeColor = [System.Drawing.Color]::FromArgb(230, 162, 60)
            $lblInfo.Text = ('{0}/{1} · {2}' -f $done, $total, $time)
        } elseif ($s.state -eq 'aborted') {
            $lblState.Text = '已停止'
            $dot.ForeColor = [System.Drawing.Color]::FromArgb(229, 72, 77)
            $lblInfo.Text = ('{0}/{1} 完成 · {2}' -f $done, $total, $time)
        } elseif ($s.state -eq 'done') {
            $lblState.Text = '已完成'
            $dot.ForeColor = [System.Drawing.Color]::FromArgb(76, 141, 255)
            $lblInfo.Text = ('{0}/{1} · {2}' -f $done, $total, $time)
        } else {
            $lblState.Text = '空闲'
            $dot.ForeColor = [System.Drawing.Color]::FromArgb(120, 128, 148)
            $lblInfo.Text = '等待开始'
        }
    })

$form.Add_Shown({
        [HUD]::Decorate($this.Handle)
        [HUD]::Raise($this.Handle)
        $tick.Start()
        if ($hkVk) { $hotTimer.Start() }
    })

$form.ShowDialog()