<#
.SYNOPSIS
    学习通统一答题驱动：同时支持「整卷预览」考试页 与「作业作答」作业页。
    - 自动识别页面类型：出现 RadioButton/CheckBox 控件 => 考试页（整卷预览）；否则 => 作业页（委托 xhs.ps1）
    - 考试页：真实鼠标点击选项 + 像素采样复核（UIA 的 Select/Toggle 在考试页是空操作）
    - 作业页：直接复用同目录 xhs.ps1 的 paper/state/run

.EXAMPLE
    .\exam.ps1 -Mode report                  # 只报告：题号、题型、已选状态
    .\exam.ps1 -Mode solve                   # 全部未答：问答案 → 点击 → 校验
    .\exam.ps1 -Mode solve -Only 3,5,7       # 指定题号
    .\exam.ps1 -Mode verify                  # 只校验当前已选
    .\exam.ps1 -Mode solve -DryRun           # 只取答案不落选项
    .\exam.ps1 -Page work                   # 强制作业模式；-Page exam 强制考试模式
#>
param(
    [ValidateSet('report', 'solve', 'verify')][string]$Mode = 'report',
    [string]$Only = '',
    [ValidateSet('auto', 'exam', 'work')][string]$Page = 'auto',
    [string]$TabMatch = '',
    [switch]$DryRun,
    [int]$TimeoutSec = 45,
    [string]$Xhs = ''
)

$ErrorActionPreference = 'Continue'
if (-not $Xhs) { $Xhs = Join-Path $PSScriptRoot 'quiz.ps1' }
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -AssemblyName System.Drawing
if (-not ('W32' -as [type])) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
public class W32 {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
  public static void Click(int x, int y) {
    SetCursorPos(x, y); System.Threading.Thread.Sleep(40);
    mouse_event(0x0002, 0, 0, 0, IntPtr.Zero); System.Threading.Thread.Sleep(40);
    mouse_event(0x0004, 0, 0, 0, IntPtr.Zero);
  }
}
"@
}
$AE = [System.Windows.Automation.AutomationElement]
$CT = [System.Windows.Automation.ControlType]

# 屏幕尺寸只算一次，替代写死的 2450x1470（E4：换台机器/改缩放就静默失效）
Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
$script:ScreenW = [int][System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width
$script:ScreenH = [int][System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Height

# ---------- 窗口/文档 ----------
function Get-Browser {
    $procs = @(Get-Process msedge, chrome -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 })
    if ($procs.Count -eq 0) { throw '未找到 Edge/Chrome 窗口' }
    $best = $procs | Sort-Object { $_.MainWindowHandle } | Select-Object -First 1
    $area = 0
    foreach ($p in $procs) {
        $r = $AE::FromHandle($p.MainWindowHandle).Current.BoundingRectangle
        if (($r.Width * $r.Height) -gt $area) { $area = $r.Width * $r.Height; $best = $p }
    }
    return $best
}

function Switch-Tab($root, $match) {
    if (-not $match) { return }
    $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::TabItem)
    $tabs = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond)
    foreach ($t in $tabs) {
        if ($t.Current.Name -like "*$match*") {
            $sp = $null
            if ($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sp)) {
                if (-not $sp.Current.IsSelected) { $sp.Select(); Start-Sleep -Milliseconds 900 }
            }
            return $t.Current.Name
        }
    }
    return $null
}

$proc = Get-Browser
$root = $AE::FromHandle($proc.MainWindowHandle)
$doc = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::Document)))
if (-not $doc) { throw '未找到页面文档' }

if ($TabMatch) {
    $sw = Switch-Tab $root $TabMatch
    if ($sw) {
        $doc = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::Document)))
        Write-Host "[tab] $sw"
    }
    else { Write-Host "[tab] 未找到含 '$TabMatch' 的标签，沿用当前标签" }
}

# ---------- 页面识别 ----------
function Get-Opts([string]$kind) {
    $els = $doc.FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, $CT::$kind)))
    $o = @()
    foreach ($e in $els) {
        $r = $e.Current.BoundingRectangle
        $o += [pscustomobject]@{ El = $e; Y = [int]$r.Y; X = [int]$r.X; Name = ($e.Current.Name -replace "\s+", ' ').Trim() }
    }
    return @($o | Sort-Object Y, X)
}
$radios = Get-Opts 'RadioButton'
$checks = Get-Opts 'CheckBox'
$pageKind = $Page
if ($pageKind -eq 'auto') { $pageKind = if (($radios.Count + $checks.Count) -ge 4) { 'exam' } else { 'work' } }
Write-Host "[page] $pageKind  (radio=$($radios.Count) check=$($checks.Count) doc=$($doc.Current.Name))"

# ---------- 作业页：委托 xhs.ps1 ----------
if ($pageKind -eq 'work') {
    $common = @('-NoProfile', '-File', $Xhs)
    switch ($Mode) {
        'report' {
            & pwsh @common 'state'
        }
        'verify' {
            & pwsh @common 'state' -Json | ForEach-Object { $_ }
        }
        'solve' {
            $args2 = @('run')
            if ($Only) { foreach ($q in ($Only -split '[,\s]+' | Where-Object { $_ })) { & pwsh @common 'run' '-Q' $q; "" } }
            else { & pwsh (Join-Path $PSScriptRoot 'batch.ps1') -Mode auto -Review on -OnUncertain safest }
        }
    }
    return
}

# ---------- 考试页 ----------
function Opt-Letter($n) { if ($n -match '^\s*([A-D])') { return $Matches[1] } return '' }
function Group-Opts($l) {
    $gs = @(); $cur = @()
    foreach ($o in $l) { if ((Opt-Letter $o.Name) -eq 'A' -and $cur.Count -gt 0) { $gs += , $cur; $cur = @() }; $cur += $o }
    if ($cur.Count -gt 0) { $gs += , $cur }
    return $gs
}
$radioGroups = Group-Opts $radios
$checkGroups = Group-Opts $checks

# 题号顺序：单选组 → 复选组 → 判断题组（判断题选项为 A 对 / B 错）
function Is-Judge($g) { return ($g.Count -eq 2 -and $g[0].Name -match '对') }
$mcGroups = @($radioGroups | Where-Object { -not (Is-Judge $_) })
$tfGroups = @($radioGroups | Where-Object { Is-Judge $_ })

$questions = @()
$no = 0
foreach ($g in $mcGroups) { $no++; $questions += [pscustomobject]@{ No = $no; Type = '单选题'; Group = $g; IsCheck = $false } }
foreach ($g in $checkGroups) { $no++; $questions += [pscustomobject]@{ No = $no; Type = '多选题'; Group = $g; IsCheck = $true } }
foreach ($g in $tfGroups) { $no++; $questions += [pscustomobject]@{ No = $no; Type = '判断题'; Group = $g; IsCheck = $false } }
$totalQ = $questions.Count
Write-Host "[exam] 识别 $totalQ 题：单选 $($mcGroups.Count) / 多选 $($checkGroups.Count) / 判断 $($tfGroups.Count)"

function Settle($el, $ms = 340) {
    $sc = $null
    if ($el.TryGetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern, [ref]$sc)) { try { $sc.ScrollIntoView() } catch {} }
    Start-Sleep -Milliseconds $ms
}
function BlueRatio($r) {
    # 标记（圆形/方形）中心区域：rect.X+38 起 36x30 窗口；选中=实心填充(>=0.5)，未选=空心(<0.15)
    # 越界必须显式报错：旧实现返回 -1，调用方 break 掉，于是「没点上」被伪装成「不需要点」
    $x = [int]$r.X + 38; $y = [int]($r.Y + $r.Height / 2) - 14
    if ($x -lt 0 -or $y -lt 0 -or ($x + 36) -gt $script:ScreenW -or ($y + 30) -gt $script:ScreenH) {
        throw ("probe-out-of-screen: 采样窗口($x,$y) 超出屏幕 $($script:ScreenW)x$($script:ScreenH)；该选项需先 ScrollIntoView")
    }
    $bmp = New-Object System.Drawing.Bitmap 36, 30
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($x, $y, 0, 0, (New-Object System.Drawing.Size 36, 30))
    $g.Dispose()
    $b = 0; $n = 0
    for ($i = 0; $i -lt 36; $i += 2) { for ($j = 0; $j -lt 30; $j += 2) { $c = $bmp.GetPixel($i, $j); $n++; if ($c.B -gt 145 -and ($c.B - $c.R) -gt 35) { $b++ } } }
    $bmp.Dispose()
    return [Math]::Round($b / [double]$n, 2)
}
function Get-Selected($q) {
    $on = @()
    foreach ($o in $q.Group) {
        try {
            Settle $o.El 520
            $b = BlueRatio ($o.El.Current.BoundingRectangle)
        } catch {
            Write-Host ("[跳过] Q{0} 选项{1} 读状态失败：{2}" -f $q.No, (Opt-Letter $o.Name), $_.Exception.Message)
            continue
        }
        if ($b -gt 0.5) { $on += (Opt-Letter $o.Name) }
    }
    return (($on | Sort-Object) -join '')
}
function Set-Answer($q, [string]$want) {
    $changed = 0
    foreach ($o in $q.Group) {
        $lt = Opt-Letter $o.Name
        $need = $want.ToUpper().Contains($lt)
        for ($t = 0; $t -lt 3; $t++) {
            try {
                Settle $o.El 520
                $r = $o.El.Current.BoundingRectangle
                $b = BlueRatio $r
            } catch {
                Write-Host ("[跳过] Q{0} 选项{1} 采样失败：{2}" -f $q.No, $lt, $_.Exception.Message)
                break
            }
            $isOn = ($b -gt 0.5)
            if ($isOn -eq $need) { break }
            [W32]::Click([int]$r.X + 54, [int]($r.Y + $r.Height / 2))
            $changed++; Start-Sleep -Milliseconds 300
        }
    }
    return $changed
}

# 抓题干：从文档全文按 "N. (题型, x 分)" 切块
function Get-PaperText {
    Add-Type -AssemblyName System.Windows.Forms
    $doc.SetFocus(); Start-Sleep -Milliseconds 150
    [System.Windows.Forms.SendKeys]::SendWait('^{HOME}'); Start-Sleep -Milliseconds 150
    [System.Windows.Forms.SendKeys]::SendWait('^a'); Start-Sleep -Milliseconds 250
    [System.Windows.Forms.SendKeys]::SendWait('^c'); Start-Sleep -Milliseconds 500
    $t = ''
    for ($i = 0; $i -lt 15; $i++) { try { $t = [System.Windows.Forms.Clipboard]::GetText(); if ($t) { break } } catch {} ; Start-Sleep -Milliseconds 150 }
    # 清掉 Ctrl+A 的蓝色高亮，否则像素采样会把整页文字误判成“已选中”
    [System.Windows.Forms.SendKeys]::SendWait('{RIGHT}'); Start-Sleep -Milliseconds 250
    return $t
}
$script:paperText = $null
function Stem-Of($n) {
    if (-not $script:paperText) { $script:paperText = Get-PaperText }
    $m = [regex]::Match($script:paperText, "(?m)^\s*$n\.\s*\((单选题|多选题|判断题)[^\)]*\)\s*\n?(.+?)(?=\n\s*\d+\.\s*\(|\z)", 'Singleline')
    if ($m.Success) {
        $body = ($m.Groups[2].Value -replace '\s*\n\s*', ' ').Trim()
        $body = $body -replace '\s*标记\s*', ' '
        return $body
    }
    return ''
}
function Txt([string]$t) { if (-not $t) { return '' }; $t = $t -replace '[\r\n]+', ' '; return $t.Trim() }

function Ask-Answer($q, [string]$stem) {
    $opts = @()
    foreach ($o in $q.Group) {
        $lt = Opt-Letter $o.Name
        $body = $o.Name -replace '^\s*[A-D]\s*', ''
        $opts += ("{0}.{1}" -f $lt, $body)
    }
    $text = "题干：$stem`n选项：$($opts -join ' ')"
    $raw = & pwsh -NoProfile -File $Xhs ask -Text $text 2>&1 | Out-String
    $head = ($raw -split "`n" | Select-Object -First 1)
    $m = [regex]::Match($raw, '答案[:：]\s*([A-D]+)')
    $letters = if ($m.Success) { $m.Groups[1].Value } else { '' }
    return [pscustomobject]@{ Letters = $letters; Head = $head }
}

$targets = @()
if ($Only) {
    $keep = @($Only -split '[,\s]+' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
    $targets = @($questions | Where-Object { $keep -contains $_.No })
}
else { $targets = $questions }

switch ($Mode) {
    'report' {
        foreach ($q in $questions) { "Q{0,2} {1}  [{2}]  {3}" -f $q.No, $q.Type, (Get-Selected $q), (Txt (Stem-Of $q.No)).Substring(0, [Math]::Min(38, (Txt (Stem-Of $q.No)).Length)) }
    }
    'verify' {
        $bad = 0
        foreach ($q in $targets) {
            $s = Get-Selected $q
            if (-not $s) { $bad++ }
            "Q{0,2} {1} [{2}]" -f $q.No, $q.Type, $s
        }
        "未作答: $bad / $($targets.Count)"
    }
    'solve' {
        foreach ($q in $targets) {
          try {
            $cur = Get-Selected $q
            if ($cur -and -not $Only) { "Q$($q.No) 已有作答 [$cur]，跳过"; continue }
            $stem = Txt (Stem-Of $q.No)
            $ans = Ask-Answer $q $stem
            if (-not $ans.Letters) { "[跳过] Q$($q.No) 未取到答案：$($ans.Head)"; continue }
            if ($q.Type -eq '单选题' -or $q.Type -eq '判断题') { $ans.Letters = $ans.Letters.Substring(0, 1) }
            if ($DryRun) { "Q{0,2} {1} 答案={2} (dry)" -f $q.No, $q.Type, $ans.Letters; continue }
            $clicks = Set-Answer $q $ans.Letters
            $got = Get-Selected $q
            $ok = if ($got -eq (($ans.Letters.ToCharArray() | Sort-Object) -join '')) { 'OK' } else { 'MISMATCH' }
            "Q{0,2} {1} 答案={2} 落定=[{3}] {4} clicks={5}" -f $q.No, $q.Type, $ans.Letters, $got, $ok, $clicks
          } catch {
            "[失败] Q$($q.No)：$($_.Exception.Message)"
          }
        }
    }
}



