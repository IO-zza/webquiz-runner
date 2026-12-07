<#
.SYNOPSIS
    操作指示器：屏幕流光（EdgeGlow）+「停止」按钮 + 全局热键 + 实时进度。

.PARAMETER StatusFile runner 写出的 status.json；存在时显示进度
.PARAMETER Hotkey     全局热键，默认 Ctrl+Alt+X；传 '' 关闭
#>
param(
    [string]$FlagPath = (Join-Path $env:TEMP 'xhs_stop.flag'),
    [int]$Port = 9876,
    [string]$GlowExe = (Join-Path $PSScriptRoot 'EdgeGlow\app\EdgeGlow-1.0.0\EdgeGlow.exe'),
    [string]$StatusFile = '',
    [string]$Hotkey = 'Ctrl+Alt+X',
    [switch]$NoGlow
)

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public class GW {
  [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr h, int i);
  [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr h, int i, int v);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr h, int id, uint mod, uint vk);
  [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr h, int id);
  public static void Tool(IntPtr h) {
    int ex = GetWindowLong(h, -20);
    SetWindowLong(h, -20, ex | 0x00000080 | 0x08000000);
  }
  public static void Raise(IntPtr h) {
    SetWindowPos(h, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);
  }
}
public class HkForm : Form {
  public event Action Hot;
  protected override void WndProc(ref Message m) {
    if (m.Msg == 0x0312) { var h = Hot; if (h != null) h(); }
    base.WndProc(ref m);
  }
  public bool Reg(uint mod, uint vk) { return GW.RegisterHotKey(this.Handle, 1, mod, vk); }
  public void Unreg() { GW.UnregisterHotKey(this.Handle, 1); }
}
"@


if (Test-Path $FlagPath) { Remove-Item $FlagPath -Force -ErrorAction SilentlyContinue }

$base = "http://127.0.0.1:$Port"
$script:glowOn = $false

if (-not $NoGlow) {
    if (-not (Get-Process EdgeGlow -ErrorAction SilentlyContinue)) {
        if (Test-Path $GlowExe) { Start-Process $GlowExe | Out-Null }
    }
    for ($i = 0; $i -lt 20; $i++) {
        try { Invoke-RestMethod -Uri "$base/status" -TimeoutSec 1 | Out-Null; break } catch { Start-Sleep -Milliseconds 400 }
    }
    try { Invoke-RestMethod -Uri "$base/start?pid=$PID" -TimeoutSec 3 | Out-Null; $script:glowOn = $true } catch { }
}

function Stop-Everything {
    try { Set-Content -Path $FlagPath -Value (Get-Date -Format 'o') -Encoding utf8 } catch { }
    if ($script:glowOn) { try { Invoke-RestMethod -Uri "$($base)/stop?pid=$PID" -TimeoutSec 2 | Out-Null } catch { } }
    if ($script:form) { $script:form.Close() }
}

[System.Windows.Forms.Application]::EnableVisualStyles()
$scr = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds

$form = New-Object HkForm
$script:form = $form
$form.FormBorderStyle = 'None'
$form.StartPosition = 'Manual'
$form.Size = New-Object System.Drawing.Size(330, 62)
$form.Location = New-Object System.Drawing.Point(($scr.Width - 354), ($scr.Height - 110))
$form.TopMost = $true
$form.ShowInTaskbar = $false
$form.BackColor = [System.Drawing.Color]::FromArgb(22, 22, 26)
$form.Add_Shown({
        [GW]::Tool($this.Handle)
        if ($Hotkey) {
            $mod = 0; $vk = 0
            foreach ($part in $Hotkey.Split('+')) {
                switch ($part.Trim().ToLower()) {
                    'ctrl' { $mod = $mod -bor 0x2 }
                    'alt' { $mod = $mod -bor 0x1 }
                    'shift' { $mod = $mod -bor 0x4 }
                    'win' { $mod = $mod -bor 0x8 }
                    default { $vk = [int][char]([string]$part.Trim().ToUpper()[0]) }
                }
            }
            if ($vk -gt 0) { [void]$this.Reg($mod, $vk) }
        }
    })

$dot = New-Object System.Windows.Forms.Label
$dot.Text = '●'
$dot.Font = New-Object System.Drawing.Font('Segoe UI', 13)
$dot.ForeColor = [System.Drawing.Color]::FromArgb(0, 220, 120)
$dot.AutoSize = $true
$dot.Location = New-Object System.Drawing.Point(10, 16)

$lbl = New-Object System.Windows.Forms.Label
$lbl.Text = 'AI 正在操作'
$lbl.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10)
$lbl.ForeColor = [System.Drawing.Color]::FromArgb(235, 235, 235)
$lbl.AutoSize = $true
$lbl.Location = New-Object System.Drawing.Point(34, 8)

$prog = New-Object System.Windows.Forms.Label
$prog.Text = ''
$prog.Font = New-Object System.Drawing.Font('Consolas', 9)
$prog.ForeColor = [System.Drawing.Color]::FromArgb(150, 200, 255)
$prog.AutoSize = $true
$prog.Location = New-Object System.Drawing.Point(34, 32)

$btn = New-Object System.Windows.Forms.Button
$btn.Text = '停止'
$btn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$btn.ForeColor = [System.Drawing.Color]::White
$btn.BackColor = [System.Drawing.Color]::FromArgb(190, 40, 40)
$btn.FlatStyle = 'Flat'
$btn.FlatAppearance.BorderSize = 0
$btn.Size = New-Object System.Drawing.Size(76, 40)
$btn.Location = New-Object System.Drawing.Point(242, 11)
$btn.Cursor = [System.Windows.Forms.Cursors]::Hand
$btn.Add_Click({ Stop-Everything })

$form.Controls.AddRange(@($dot, $lbl, $prog, $btn))
$form.Add_Shown({ $form.Hot = { Stop-Everything } }.GetNewClosure())

$watch = New-Object System.Windows.Forms.Timer
$watch.Interval = 300
$watch.Add_Tick({ if (Test-Path $FlagPath) { $watch.Stop(); Stop-Everything } })

$keepTop = New-Object System.Windows.Forms.Timer
$keepTop.Interval = 1000
$keepTop.Add_Tick({ [GW]::Raise($form.Handle) })

$tick = New-Object System.Windows.Forms.Timer
$tick.Interval = 500
$tick.Add_Tick({
        if (-not $StatusFile -or -not (Test-Path $StatusFile)) { return }
        try { $s = Get-Content $StatusFile -Raw -Encoding utf8 | ConvertFrom-Json } catch { return }
        $mm = [int]($s.elapsed / 60); $ss = [int]($s.elapsed % 60)
        $prog.Text = "{0}/{1} · 第{2}题 · {3:00}:{4:00}" -f $s.done, $s.total, $s.current, $mm, $ss
    })

$form.Add_Shown({ $watch.Start(); $keepTop.Start(); $tick.Start(); [GW]::Raise($form.Handle) })
$form.ShowDialog()

if ($script:glowOn) { try { Invoke-RestMethod -Uri "$($base)/stop?pid=$PID" -TimeoutSec 2 | Out-Null } catch { } }