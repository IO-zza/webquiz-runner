<#
.SYNOPSIS
    答题指示器：屏幕角落的悬浮卡片（自带 WinForms，不依赖任何外部程序）。

.DESCRIPTION
    四行内容：顶部强调色条 / 状态点 + 标题 + 停止按钮 / 进度文字 / 进度条。
      running      → 绿点「运行中」+ "x/y · 第n题 · mm:ss"
      needs-agent  → 琥珀「等待裁决」
      aborted      → 红点「已停止」
      done         → 蓝点「已完成」
      其他/无文件   → 灰点「空闲」+「等待开始」
    点「停止」或按全局热键（默认 Ctrl+Alt+X）→ 写停止标志文件，按钮变灰显示「已停止」。
    窗口置顶、不进任务栏、点击不抢焦点、可按住卡片任意位置拖动。

.PARAMETER FlagPath   停止标志文件；写入内容为 ISO 时间戳
.PARAMETER StatusFile runner 写出的 status.json；不存在时静默显示空闲
.PARAMETER Hotkey     全局热键，默认 Ctrl+Alt+X；传 '' 关闭
.PARAMETER Port       兼容旧参数，已忽略
.PARAMETER GlowExe    兼容旧参数，已忽略（不再启动任何外部程序）
.PARAMETER NoGlow     兼容旧参数，已忽略

.NOTES
    实现要点（都是踩过的坑）：
      * C# 侧只用 P/Invoke，不在 Add-Type 里引用 System.Windows.Forms —— PS7 下会 CS0234/CS0246
      * 热键用 GetAsyncKeyState 轮询 + 边沿检测，不做 Form 子类化 + WndProc
      * 只改 Label.Text / Panel.Width，不重绘背景，避免频闪
      * 所有局部变量名与参数名不重（PowerShell 变量名大小写不敏感）
#>
param(
    [string]$FlagPath = (Join-Path $env:TEMP 'xhs_stop.flag'),
    [int]$Port = 9876,
    [string]$GlowExe = '',
    [string]$StatusFile = '',
    [string]$Hotkey = 'Ctrl+Alt+X',
    [switch]$NoGlow,
    [switch]$CloseOnStop,
    [int]$Width = 324,
    [int]$TickMs = 100
)

$ErrorActionPreference = 'Continue'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

# WinForms 必须在 STA 线程上跑；pwsh 默认 MTA，直接跑会出各种诡异问题。
# 检测到非 STA 就用 -STA 重新拉起自己（batch.ps1 已经传了 -STA，这里是给手动运行兜底）。
$apartment = [System.Threading.Thread]::CurrentThread.GetApartmentState()
if ($apartment -ne [System.Threading.ApartmentState]::STA) {
    $self = $PSCommandPath
    $childArgs = @('-NoProfile', '-STA', '-File', $self,
        '-FlagPath', $FlagPath,
        '-Port', [string]$Port,
        '-GlowExe', $GlowExe,
        '-StatusFile', $StatusFile,
        '-Hotkey', $Hotkey,
        '-Width', [string]$Width,
        '-TickMs', [string]$TickMs)
    if ($NoGlow) { $childArgs += '-NoGlow' }
    if ($CloseOnStop) { $childArgs += '-CloseOnStop' }
    Start-Process pwsh -ArgumentList $childArgs | Out-Null
    return
}

Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
Add-Type -AssemblyName System.Drawing -ErrorAction Stop

if (-not ('WqrHud' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class WqrHud {
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);

  // 工具窗口(0x80) + 不激活(0x08000000)：不进任务栏、点击不抢焦点
  public static void ToolNoActivate(IntPtr h) {
    int ex = GetWindowLong(h, -20);
    SetWindowLong(h, -20, ex | 0x00000080 | 0x08000000);
  }
  // 保持在最上层，但不移动/不改变大小/不激活
  public static void KeepTop(IntPtr h) {
    SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
  }
  public static bool Down(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }
}
'@ -ErrorAction Stop
}

# ---------------- 配色 ----------------
$C_BG = [System.Drawing.Color]::FromArgb(22, 22, 26)
$C_TEXT = [System.Drawing.Color]::FromArgb(235, 235, 235)
$C_DIM = [System.Drawing.Color]::FromArgb(150, 150, 160)
$C_TRACK = [System.Drawing.Color]::FromArgb(42, 42, 50)
$C_GREEN = [System.Drawing.Color]::FromArgb(0, 220, 120)
$C_AMBER = [System.Drawing.Color]::FromArgb(240, 180, 0)
$C_RED = [System.Drawing.Color]::FromArgb(220, 40, 48)
$C_BLUE = [System.Drawing.Color]::FromArgb(60, 150, 255)
$C_GRAY = [System.Drawing.Color]::FromArgb(128, 128, 136)

function Get-UiFont {
    param([string]$Family = 'Microsoft YaHei UI', [double]$Size = 10, [System.Drawing.FontStyle]$Style = [System.Drawing.FontStyle]::Regular)
    try { return (New-Object System.Drawing.Font($Family, $Size, $Style)) }
    catch { return (New-Object System.Drawing.Font('Segoe UI', $Size, $Style)) }
}

function ConvertTo-Clock {
    param([double]$Seconds)
    $total = [int][Math]::Floor($Seconds)
    if ($total -lt 0) { $total = 0 }
    $mm = [int][Math]::Floor($total / 60)
    $ss = [int]($total % 60)
    return ('{0:00}:{1:00}' -f $mm, $ss)
}

# ---------------- 停止动作 ----------------
$script:stopped = $false

function Write-StopFlag {
    if ($script:stopped) { return }
    $script:stopped = $true
    try {
        $dir = [System.IO.Path]::GetDirectoryName($FlagPath)
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        Set-Content -LiteralPath $FlagPath -Value (Get-Date -Format 'o') -Encoding utf8
    } catch { }
    try {
        $script:dot.ForeColor = $C_GRAY
        $script:title.Text = '已停止'
        $script:title.ForeColor = $C_RED
        $script:btn.Text = '已停止'
        $script:btn.Enabled = $false
        $script:btn.BackColor = [System.Drawing.Color]::FromArgb(58, 58, 64)
        $script:btn.ForeColor = $C_DIM
        $script:accent.BackColor = $C_GRAY
        $script:fill.BackColor = $C_GRAY
    } catch { }
    if ($CloseOnStop) { try { $script:form.Close() } catch { } }
}

# ---------------- 窗口 ----------------
$screen = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$formHeight = 96
$form = New-Object System.Windows.Forms.Form
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$form.Size = New-Object System.Drawing.Size($Width, $formHeight)
$form.Location = New-Object System.Drawing.Point(($screen.Right - $Width - 28), ($screen.Bottom - $formHeight - 28))
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.BackColor = $C_BG
$form.MinimizeBox = $false
$form.MaximizeBox = $false
$form.Text = '答题指示器'
$script:form = $form

$accent = New-Object System.Windows.Forms.Panel
$accent.Location = New-Object System.Drawing.Point(0, 0)
$accent.Size = New-Object System.Drawing.Size($Width, 3)
$accent.BackColor = $C_GRAY

$dot = New-Object System.Windows.Forms.Label
$dot.Text = '●'
$dot.AutoSize = $true
$dot.Font = (Get-UiFont -Size 12)
$dot.ForeColor = $C_GRAY
$dot.Location = New-Object System.Drawing.Point(10, 8)
$dot.BackColor = $C_BG
$script:dot = $dot

$title = New-Object System.Windows.Forms.Label
$title.Text = '空闲'
$title.AutoSize = $true
$title.Font = (Get-UiFont -Size 10.5 -Style ([System.Drawing.FontStyle]::Bold))
$title.ForeColor = $C_TEXT
$title.Location = New-Object System.Drawing.Point(30, 6)
$title.BackColor = $C_BG
$script:title = $title

$btn = New-Object System.Windows.Forms.Button
$btn.Text = '停止'
$btn.Font = (Get-UiFont -Size 9.5 -Style ([System.Drawing.FontStyle]::Bold))
$btn.ForeColor = [System.Drawing.Color]::White
$btn.BackColor = [System.Drawing.Color]::FromArgb(190, 40, 40)
$btn.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
$btn.FlatAppearance.BorderSize = 0
$btn.Size = New-Object System.Drawing.Size(74, 26)
$btn.Location = New-Object System.Drawing.Point(($Width - 74 - 10), 6)
$btn.Cursor = [System.Windows.Forms.Cursors]::Hand
$btn.Add_Click({ Write-StopFlag })
$script:btn = $btn

$line = New-Object System.Windows.Forms.Label
$line.Text = '等待开始'
$line.AutoSize = $true
$line.Font = (New-Object System.Drawing.Font('Consolas', 10))
$line.ForeColor = $C_DIM
$line.Location = New-Object System.Drawing.Point(12, 39)
$line.BackColor = $C_BG
$script:line = $line

$track = New-Object System.Windows.Forms.Panel
$track.Location = New-Object System.Drawing.Point(12, 66)
$track.Size = New-Object System.Drawing.Size(($Width - 24), 8)
$track.BackColor = $C_TRACK

$fill = New-Object System.Windows.Forms.Panel
$fill.Location = New-Object System.Drawing.Point(0, 0)
$fill.Size = New-Object System.Drawing.Size(0, 8)
$fill.BackColor = $C_GRAY
$track.Controls.Add($fill)
$script:fill = $fill
$script:trackWidth = $Width - 24

$form.Controls.AddRange(@($accent, $dot, $title, $btn, $line, $track))

# ---------------- 拖动（按住卡片任意位置） ----------------
$script:dragOn = $false
$script:dragDX = 0
$script:dragDY = 0
$dragHandlers = {
    param($sender, $e)
}
function Set-DragStart {
    param($sender, $e)
    $script:dragOn = $true
    $cursor = [System.Windows.Forms.Cursor]::Position
    $script:dragDX = $cursor.X - $script:form.Location.X
    $script:dragDY = $cursor.Y - $script:form.Location.Y
}
function Set-DragMove {
    param($sender, $e)
    if (-not $script:dragOn) { return }
    $cursor = [System.Windows.Forms.Cursor]::Position
    $script:form.Location = New-Object System.Drawing.Point(($cursor.X - $script:dragDX), ($cursor.Y - $script:dragDY))
}
function Set-DragEnd {
    param($sender, $e)
    $script:dragOn = $false
}
foreach ($ctl in @($form, $accent, $dot, $title, $line, $track)) {
    $ctl.Add_MouseDown({ Set-DragStart $this $_ })
    $ctl.Add_MouseMove({ Set-DragMove $this $_ })
    $ctl.Add_MouseUp({ Set-DragEnd $this $_ })
}

# ---------------- 热键：GetAsyncKeyState 轮询 + 边沿检测 ----------------
$hotMods = New-Object System.Collections.Generic.List[int]
$hotVk = 0
if ($Hotkey) {
    foreach ($partRaw in $Hotkey.Split('+')) {
        $part = $partRaw.Trim().ToLower()
        switch ($part) {
            'ctrl' { $hotMods.Add(0x11) }
            'alt' { $hotMods.Add(0x12) }
            'shift' { $hotMods.Add(0x10) }
            'win' { $hotMods.Add(0x5B) }
            default {
                if ($part.Length -ge 1) { $hotVk = [int][char]($part.Substring(0, 1).ToUpper()) }
            }
        }
    }
}
$script:hotWasDown = $false
$script:hotVk = $hotVk
$script:hotMods = $hotMods.ToArray()

function Test-HotkeyPressed {
    if ($script:hotVk -le 0) { return $false }
    $all = $true
    foreach ($m in $script:hotMods) { if (-not [WqrHud]::Down($m)) { $all = $false; break } }
    if ($all -and [WqrHud]::Down($script:hotVk)) { return $true }
    return $false
}

# ---------------- 状态映射 ----------------
function Apply-Idle {
    $script:dot.ForeColor = $C_GRAY
    $script:title.Text = '空闲'
    $script:title.ForeColor = $C_TEXT
    $script:line.Text = '等待开始'
    $script:line.ForeColor = $C_DIM
    $accent.BackColor = $C_GRAY
    $script:fill.BackColor = $C_GRAY
    $script:fill.Width = 0
}

function Apply-Status {
    param($Status)
    if ($null -eq $Status) { Apply-Idle; return }

    $phase = ''
    if ($null -ne $Status.phase) { $phase = ([string]$Status.phase).ToLower() }
    $stateText = ''
    if ($null -ne $Status.state) { $stateText = ([string]$Status.state).ToLower() }

    $total = 0; $done = 0; $cur = 0; $elapsed = 0
    if ($null -ne $Status.total) { $total = [int]$Status.total }
    if ($null -ne $Status.done) { $done = [int]$Status.done }
    if ($null -ne $Status.current) { $cur = [int]$Status.current }
    if ($null -ne $Status.elapsed) { $elapsed = [double]$Status.elapsed }

    $label = ''
    $color = $C_GRAY
    $isDone = $false

    if ($stateText -eq 'needs-agent' -or $phase -eq 'needs-agent') {
        $label = '等待裁决'; $color = $C_AMBER
    } elseif ($stateText -eq 'aborted' -or $phase -eq 'aborted') {
        $label = '已停止'; $color = $C_RED
    } elseif ($stateText -eq 'done' -or $phase -eq 'done' -or $phase -eq 'finished') {
        $label = '已完成'; $color = $C_BLUE; $isDone = $true
    } elseif ($phase -in @('running', 'working') -or $stateText -in @('running', 'working')) {
        $label = '运行中'; $color = $C_GREEN
    } elseif ($phase -eq 'empty' -or $stateText -eq 'empty') {
        Apply-Idle; return
    } else {
        $label = '空闲'; $color = $C_GRAY
    }

    if ($script:stopped) { return }   # 已经手动停止，界面保持「已停止」

    $script:dot.ForeColor = $color
    $script:title.Text = $label
    $script:title.ForeColor = $C_TEXT
    $accent.BackColor = $color
    $script:fill.BackColor = $color

    $clock = ConvertTo-Clock -Seconds $elapsed
    if ($label -eq '空闲') {
        $script:line.Text = '等待开始'
        $script:line.ForeColor = $C_DIM
    } else {
        $script:line.Text = ('{0}/{1} · 第{2}题 · {3}' -f $done, $total, $cur, $clock)
        $script:line.ForeColor = $C_TEXT
    }

    $ratio = 0.0
    if ($isDone) { $ratio = 1.0 }
    elseif ($total -gt 0) { $ratio = [double]$done / [double]$total }
    if ($ratio -lt 0) { $ratio = 0 }
    if ($ratio -gt 1) { $ratio = 1 }
    $w = [int][Math]::Round($script:trackWidth * $ratio)
    if ($script:fill.Width -ne $w) { $script:fill.Width = $w }
}

# ---------------- 定时器里的活 ----------------
$script:lastWrite = [datetime]::MinValue
$script:lastPoll = [datetime]::MinValue

function Update-FromStatus {
    if ($script:stopped) { return }
    $now = [datetime]::UtcNow
    if (($now - $script:lastPoll).TotalMilliseconds -lt 200) { return }
    $script:lastPoll = $now

    if (-not $StatusFile) { Apply-Idle; return }
    if (-not (Test-Path -LiteralPath $StatusFile)) {
        $script:lastWrite = [datetime]::MinValue
        Apply-Idle
        return
    }
    try {
        $info = Get-Item -LiteralPath $StatusFile
        if ($info.LastWriteTimeUtc -ne $script:lastWrite) {
            $script:lastWrite = $info.LastWriteTimeUtc
            $doc = Get-Content -LiteralPath $StatusFile -Raw -Encoding utf8 | ConvertFrom-Json
            $script:cachedStatus = $doc
        }
    } catch { }
    if ($null -ne $script:cachedStatus) { Apply-Status -Status $script:cachedStatus }
}

$script:cachedStatus = $null

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = [Math]::Max(50, $TickMs)
$timer.Add_Tick({
        # 热键边沿检测
        $down = Test-HotkeyPressed
        if ($down -and -not $script:hotWasDown) { Write-StopFlag }
        $script:hotWasDown = $down

        # 停止标志被别人写了（runner / 面板）也要反映
        if (-not $script:stopped -and (Test-Path -LiteralPath $FlagPath)) { Write-StopFlag }

        Update-FromStatus
    })

$form.Add_Shown({
        try {
            [WqrHud]::ToolNoActivate($script:form.Handle)
            [WqrHud]::KeepTop($script:form.Handle)
        } catch { }
        Apply-Idle
        $timer.Start()
    })

# 启动时清掉上一轮遗留的停止标志（与旧实现一致）
if (Test-Path -LiteralPath $FlagPath) { Remove-Item -LiteralPath $FlagPath -Force -ErrorAction SilentlyContinue }

[System.Windows.Forms.Application]::EnableVisualStyles()
$form.Show()
try {
    while ($form.Visible) {
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 30
    }
} finally {
    $timer.Stop()
    $timer.Dispose()
}