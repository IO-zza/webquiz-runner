<#
.SYNOPSIS
    目标作业页 —— 全代码化答题驱动（零依赖：Windows 自带 PowerShell + UI Automation）

.DESCRIPTION
    取全卷 -> 向"侧边栏问答助手"提问 -> 读答案（支持多选）-> 选中选项 -> 校验。
    不截图、不 OCR、不依赖 Python。

.PARAMETER Cmd
    doctor | paper | state | ask | select | run

.EXAMPLE
    .\xhs.ps1 doctor
    .\xhs.ps1 state
    .\xhs.ps1 run -Q 11
    .\xhs.ps1 select -Q 11 -Option AB
#>
param(
    [Parameter(Position = 0)][string]$Cmd = 'help',
    [int]$Hwnd = 0,
    [int]$Q = 0,
    [string]$Option = '',
    [string]$File = '',
    [string]$Text = '',
    [string]$Out = '',
    [int]$TimeoutSec = 45,
    [string]$TabMatch = '',
    [switch]$Json,
    [switch]$DryRun,
    [ValidateSet('on', 'off')][string]$Review = 'off',
    [ValidateSet('searched', 'ai', 'safest')][string]$OnUncertain = 'safest',
    [string]$CachePath = (Join-Path $PSScriptRoot '..\runs\paper.cache.json'),
    [switch]$Refresh
)

$ErrorActionPreference = 'Stop'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

# ==================== 平台适配层 ====================
# 只改这里就能适配别的作业平台；其余代码与平台无关。
$ADAPTER = @{
    GroupNamePattern        = '^题目\s*(\d+)\s*\.'                       # 题目分组元素的命名规则
    QuestionTypesPattern    = '单选题|多选题|判断题|填空题|简答题'          # 题干里题型标记
    SidebarInputHint        = '请输入你想问的'                            # 问答侧边栏输入框占位文字
    ExtensionButtonPattern  = '问答|提问|助手|解题|搜索'                            # 工具栏扩展按钮的命名关键字
    AnswerMarkers           = '正确答案是|答案是|答案[：:]'                # 回答里的答案标记
}

Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class Kb {
  [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  public static void Down(byte vk){ keybd_event(vk,0,0,UIntPtr.Zero); }
  public static void Up(byte vk){ keybd_event(vk,0,2,UIntPtr.Zero); }
  public static void Tap(byte vk){ Down(vk); System.Threading.Thread.Sleep(25); Up(vk); }
  public static void Combo(byte mod, byte key){ Down(mod); System.Threading.Thread.Sleep(30); Tap(key); System.Threading.Thread.Sleep(30); Up(mod); }
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEIN { public int dx; public int dy; public uint data; public uint flags; public uint time; public IntPtr extra; }
  [StructLayout(LayoutKind.Explicit)] public struct INP { [FieldOffset(0)] public uint type; [FieldOffset(8)] public MOUSEIN mi; }
  [DllImport("user32.dll", SetLastError=true)] public static extern uint SendInput(uint n, INP[] p, int cb);
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
  public static void ClickAt(int x, int y) {
    int w = GetSystemMetrics(0), h = GetSystemMetrics(1);
    int nx = (int)Math.Round(x * 65535.0 / Math.Max(1, w - 1));
    int ny = (int)Math.Round(y * 65535.0 / Math.Max(1, h - 1));
    var a = new INP { type = 0 }; a.mi.dx = nx; a.mi.dy = ny; a.mi.flags = 0x0001 | 0x8000;
    var b = new INP { type = 0 }; b.mi.flags = 0x0002;
    var c2 = new INP { type = 0 }; c2.mi.flags = 0x0004;
    SendInput(1, new[] { a }, Marshal.SizeOf(typeof(INP)));
    System.Threading.Thread.Sleep(60);
    SendInput(1, new[] { b }, Marshal.SizeOf(typeof(INP)));
    System.Threading.Thread.Sleep(50);
    SendInput(1, new[] { c2 }, Marshal.SizeOf(typeof(INP)));
  }
  public static void Activate(IntPtr h) {
    if (IsIconic(h)) ShowWindow(h, 9);
    IntPtr fg = GetForegroundWindow();
    uint t1 = GetWindowThreadProcessId(fg, IntPtr.Zero);
    uint t2 = GetWindowThreadProcessId(h, IntPtr.Zero);
    if (t1 != t2 && t1 != 0 && t2 != 0) {
      AttachThreadInput(t1, t2, true);
      SetForegroundWindow(h);
      AttachThreadInput(t1, t2, false);
    } else { SetForegroundWindow(h); }
  }
}
"@ -ErrorAction SilentlyContinue

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$VK_CTRL = 0x11; $VK_A = 0x41; $VK_C = 0x43; $VK_V = 0x56; $VK_RETURN = 0x0D

# ---------------- 窗口 / 文档 ----------------

function Get-BrowserWindow {
    if ($Hwnd -ne 0) { return [IntPtr]$Hwnd }
    $script:best = [IntPtr]::Zero
    $script:bestArea = 0
    $desk = $AE::RootElement
    $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ClassNameProperty, "Chrome_WidgetWin_1")
    $wins = $desk.FindAll($TS::Children, $cond)
    $browserProcs = '^(msedge|chrome|brave|chromium|360se|360ChromeX|QQBrowser|SogouExplorer)$'
    foreach ($w in $wins) {
        $procId = $w.Current.ProcessId
        $proc = Get-Process -Id $procId -ErrorAction SilentlyContinue
        if (-not $proc -or $proc.ProcessName -notmatch $browserProcs) { continue }
        $rect = $w.Current.BoundingRectangle
        if ([double]::IsInfinity($rect.Width) -or [double]::IsNaN($rect.Width)) { continue }
        $area = $rect.Width * $rect.Height
        if ($area -gt $script:bestArea) { $script:bestArea = $area; $script:best = [IntPtr]$w.Current.NativeWindowHandle }
    }
    if ($script:best -eq [IntPtr]::Zero) { throw "未找到 Edge/Chrome 窗口，请先用浏览器打开作业页" }
    return $script:best
}

function Get-Doc([IntPtr]$hw) {
    $winRoot = $AE::FromHandle($hw)
    $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Document)
    $docs = $winRoot.FindAll($TS::Descendants, $cond)
    $bestDoc = $null
    $bestArea = 0
    foreach ($d in $docs) {
        $rect = $d.Current.BoundingRectangle
        if ([double]::IsInfinity($rect.Width) -or [double]::IsNaN($rect.Width)) { continue }
        $area = $rect.Width * $rect.Height
        if ($area -gt $bestArea) { $bestArea = $area; $bestDoc = $d }
    }
    if (-not $bestDoc) { throw "页面还没加载完（找不到 Document），稍后重试" }
    return $bestDoc
}

function Select-TargetTab($winRoot, [string]$match) {
    # $match 为空 = 自动识别：逐个标签页试，谁有 >=3 个题目分组就用谁
    $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::TabItem)
    $tabs = $winRoot.FindAll($TS::Descendants, $cond)

    if ([string]::IsNullOrWhiteSpace($match)) {
        foreach ($t in $tabs) {
            $sp = $null
            if (-not $t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sp)) { continue }
            if (-not $sp.Current.IsSelected) { $sp.Select(); Start-Sleep -Milliseconds 350 }
            try {
                $d = Get-Doc (Get-BrowserWindow)
                $n = @(Get-Groups $d).Count
                if ($n -ge 3) { [Console]::Error.WriteLine("[tab] 自动识别到作业页：$($t.Current.Name)（$n 个题目）"); return $true }
            } catch { }
        }
        [Console]::Error.WriteLine("[tab] 没找到含题目分组的标签页，沿用当前页")
        return $false
    }

    foreach ($t in $tabs) {
        if ($t.Current.Name -like "*$match*") {
            $sp = $null
            if ($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sp)) {
                if (-not $sp.Current.IsSelected) {
                    $sp.Select()
                    Start-Sleep -Milliseconds 400
                    [Console]::Error.WriteLine("[tab] 已切回标签页：$($t.Current.Name)")
                }
            }
            return $true
        }
    }
    return $false
}

function Get-DocText($docEl) {
    $tp = $null
    if ($docEl.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$tp)) {
        return $tp.DocumentRange.GetText(400000)
    }
    return ""
}

function Get-Groups($docEl) {
    $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Group)
    $all = $docEl.FindAll($TS::Descendants, $cond)
    $rows = @()
    foreach ($el in $all) {
        $m = [regex]::Match($el.Current.Name, $ADAPTER.GroupNamePattern)
        if (-not $m.Success) { continue }
        $rect = $el.Current.BoundingRectangle
        if ([double]::IsInfinity($rect.Y) -or [double]::IsNaN($rect.Y)) { continue }
        $rows += [pscustomobject]@{
            No = [int]$m.Groups[1].Value; Top = $rect.Y; Bottom = $rect.Y + $rect.Height
            Left = $rect.X; Right = $rect.X + $rect.Width
        }
    }
    return $rows | Sort-Object No
}

function Get-Options($docEl) {
    $cond = New-Object System.Windows.Automation.OrCondition(
        (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::RadioButton)),
        (New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::CheckBox)))
    $all = $docEl.FindAll($TS::Descendants, $cond)
    $rows = @()
    foreach ($el in $all) {
        $rect = $el.Current.BoundingRectangle
        if ([double]::IsInfinity($rect.Y) -or [double]::IsNaN($rect.Y)) { continue }
        $nm = [regex]::Match($el.Current.Name, '^([A-Z])\s*(.*)$')
        $optText = $nm.Groups[2].Value -replace '选择$', ''
        $rows += [pscustomobject]@{
            Letter = $nm.Groups[1].Value; Text = $optText
            Top = $rect.Y; Bottom = $rect.Y + $rect.Height; Element = $el
        }
    }
    return $rows
}

# ---------------- 取卷 ----------------

function Get-PageText($docEl) {
    [Kb]::Activate((Get-BrowserWindow))
    Start-Sleep -Milliseconds 180
    $docEl.SetFocus()
    Start-Sleep -Milliseconds 120
    [Kb]::Combo($VK_CTRL, $VK_A)
    Start-Sleep -Milliseconds 120
    [Kb]::Combo($VK_CTRL, $VK_C)
    Start-Sleep -Milliseconds 350
    return (Get-Clipboard -Raw)
}

function Parse-Paper([string]$raw) {
    $lines = $raw -split "`r?`n"
    $list = New-Object System.Collections.ArrayList
    $cur = $null
    $pending = $null
    foreach ($rawLine in $lines) {
        $ln = $rawLine.Trim()
        if ($ln -eq '') { continue }
        $head = [regex]::Match($ln, ('^\s*(\d{1,2})\s*[\.、]\s*[\(（]\s*(' + $ADAPTER.QuestionTypesPattern + ')\s*[\)）]\s*(.*)$'))
        if ($head.Success) {
            $cur = [pscustomobject]@{
                No = [int]$head.Groups[1].Value; Type = $head.Groups[2].Value
                Stem = $head.Groups[3].Value.Trim(); A = ''; B = ''; C = ''; D = ''
            }
            [void]$list.Add($cur); $pending = $null; continue
        }
        if (-not $cur) { continue }
        if ($ln -match '^\s*[一二三四五六七八九十]+\s*[\.、]') { $cur = $null; continue }
        if ($ln -match '^[A-D]$') { $pending = $ln; continue }
        $opt = [regex]::Match($ln, '^([A-D])\s*[\.、]?\s*(.+)$')
        if ($opt.Success) { $cur.($opt.Groups[1].Value) = $opt.Groups[2].Value.Trim(); $pending = $null; continue }
        if ($pending) { $cur.$pending = $ln; $pending = $null; continue }
        if (-not $cur.Stem) { $cur.Stem = $ln }
    }
    return $list.ToArray()
}

# ---------------- 侧边栏 ----------------

function Get-InputBox($winRoot) {
    $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Edit)
    for ($i = 0; $i -lt 15; $i++) {
        $edits = $winRoot.FindAll($TS::Descendants, $cond)
        foreach ($el in $edits) {
            if ($el.Current.Name -like ('*' + $ADAPTER.SidebarInputHint + '*')) { return $el }
        }
        Start-Sleep -Milliseconds 200
    }
    return $null
}

function Ask-Sidebar($winRoot, $docEl, [string]$question, [int]$waitSec = 45) {
    $box = Get-InputBox $winRoot
    if (-not $box) { throw "找不到侧边栏输入框：先在浏览器工具栏点开问答助手图标" }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $vp = $null
    if ($box.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) {
        $vp.SetValue($question)
    } else {
        Set-Clipboard -Value $question
        $box.SetFocus(); Start-Sleep -Milliseconds 120
        [Kb]::Combo($VK_CTRL, $VK_V)
    }
    $box.SetFocus()
    Start-Sleep -Milliseconds 80

    $markRe = $ADAPTER.AnswerMarkers
    $beforeText = Get-DocText $docEl
    $markBefore = ([regex]::Matches($beforeText, $markRe)).Count
    [Kb]::Tap($VK_RETURN)

    $stable = 0
    $lastLen = -1
    while ($sw.ElapsedMilliseconds -lt ($waitSec * 1000)) {
        Start-Sleep -Milliseconds 300
        $liveText = Get-DocText (Get-Doc (Get-BrowserWindow))
        $mark = ([regex]::Matches($liveText, $markRe)).Count
        if ($liveText.Length -eq $lastLen) { $stable++ } else { $stable = 0; $lastLen = $liveText.Length }
        if ($mark -gt $markBefore -and $stable -ge 2) { break }
    }

    $finalText = Get-DocText (Get-Doc (Get-BrowserWindow))
    # 只认本次提问之后的回答，避免抓到上一题的历史答案
    $key = (($question -split "`r?`n")[0]).Trim()
    if ($key.Length -gt 16) { $key = $key.Substring(0, 16) }
    $qPos = $finalText.LastIndexOf($key)
    if ($qPos -lt 0 -and $key.Length -gt 8) { $qPos = $finalText.LastIndexOf($key.Substring(0, 8)) }
    $scope = if ($qPos -ge 0) { $finalText.Substring($qPos) } else { $finalText }

    $ansRe = '(?:这道题的)?(?:正确)?答案(?:是|为)?\s*[：:]?\s*([A-D][A-D、,，和\s]*)'
    $letters = @()
    $hits = [regex]::Matches($scope, $ansRe)
    if ($hits.Count -gt 0) {
        $rawLetters = $hits[$hits.Count - 1].Groups[1].Value
        $letters = @([regex]::Matches($rawLetters, '[A-D]') | ForEach-Object { $_.Value } | Select-Object -Unique | Sort-Object)
    }
    $block = ''
    $mBlock = [regex]::Match($scope, '(?:这道题的)?(?:正确)?答案(?:是|为)?\s*[：:]?')
    if ($mBlock.Success) { $block = $scope.Substring($mBlock.Index, [Math]::Min(1200, $scope.Length - $mBlock.Index)) }

    return [pscustomobject]@{
        Letters = $letters
        Letter = if ($letters.Count -gt 0) { $letters[0] } else { '' }
        Block = $block
        Ms = $sw.ElapsedMilliseconds
    }
}

# ---------------- 选中 ----------------

function Test-OptionOn($el) {
    # 单选=SelectionItem，多选=Toggle，两种都兼容
    $sp = $null
    if ($el.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sp)) { return [bool]$sp.Current.IsSelected }
    $tp = $null
    if ($el.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$tp)) { return ($tp.Current.ToggleState -eq [System.Windows.Automation.ToggleState]::On) }
    return $false
}

function Set-OptionOn($el) {
    $sp = $null
    if ($el.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sp)) {
        $sp.Select(); return 'select'
    }
    $tp = $null
    if ($el.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$tp)) {
        if ($tp.Current.ToggleState -ne [System.Windows.Automation.ToggleState]::On) { $tp.Toggle() }
        return 'toggle'
    }
    throw "该选项既不支持 SelectionItem 也不支持 Toggle，无法程序化选中"
}

function Select-Options($docEl, [int]$no, [string[]]$letters) {
    $group = @(Get-Groups $docEl | Where-Object { $_.No -eq $no }) | Select-Object -First 1
    if (-not $group) { throw "页面上找不到第 $no 题的题目块" }
    $inside = @(Get-Options $docEl | Where-Object { $_.Top -ge ($group.Top - 5) -and $_.Bottom -le ($group.Bottom + 5) })

    $done = @()
    foreach ($L in $letters) {
        $target = @($inside | Where-Object { $_.Letter -eq $L }) | Select-Object -First 1
        if (-not $target) { throw "第 $no 题里找不到选项 $L" }
        $how = Set-OptionOn $target.Element
        Start-Sleep -Milliseconds 320
        $done += [pscustomobject]@{ Letter = $L; Text = $target.Text; Ok = (Test-OptionOn $target.Element); How = $how }
    }

    Start-Sleep -Milliseconds 250
    $got = @(foreach ($o in $inside) { if (Test-OptionOn $o.Element) { $o.Letter } })
    $wantS = (@($letters | Sort-Object -Unique) -join '')
    $gotS = (@($got | Sort-Object -Unique) -join '')
    return [pscustomobject]@{
        Texts = (@($done | ForEach-Object { "$($_.Letter).$($_.Text)" }) -join ' / ')
        Selected = $gotS
        Exact = ($wantS -eq $gotS)
    }
}

function Build-QuestionText($item) {
    $parts = @("$($item.No). ($($item.Type)) $($item.Stem)")
    foreach ($k in 'A', 'B', 'C', 'D') { if ($item.$k) { $parts += "$k $($item.$k)" } }
    return ($parts -join "`n")
}

# ---------------- 主流程 ----------------

$hwnd = Get-BrowserWindow
$root = $AE::FromHandle($hwnd)
Select-TargetTab $root $TabMatch | Out-Null
$doc = Get-Doc $hwnd

function Get-PaperSafe {
    $d = Get-Doc (Get-BrowserWindow)
    $all = Parse-Paper (Get-PageText $d)
    if (@($all).Count -eq 0) {
        Select-TargetTab $root $TabMatch | Out-Null
        $d = Get-Doc (Get-BrowserWindow)
        $all = Parse-Paper (Get-PageText $d)
    }
    return [pscustomobject]@{ Doc = $d; Questions = @($all) }
}

function Get-PaperCached {
    # 题库缓存：题干集合哈希一致则复用，否则重新抓
    $cache = $null
    if (Test-Path $CachePath) {
        try { $cache = Get-Content $CachePath -Raw -Encoding utf8 | ConvertFrom-Json } catch { $cache = $null }
    }
    $fresh = Get-PaperSafe
    if ($fresh.Questions.Count -eq 0) { return $fresh }
    $hashSrc = ($fresh.Questions | ForEach-Object { "$($_.No)|$($_.Stem)" }) -join "`n"
    $md5 = [BitConverter]::ToString([Security.Cryptography.MD5]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($hashSrc))).Replace('-', '')
    if ($cache -and $cache.fingerprint -eq $md5 -and @($cache.questions).Count -gt 0) {
        return [pscustomobject]@{ Doc = $fresh.Doc; Questions = @($cache.questions); CacheHit = $true }
    }
    $dir = Split-Path $CachePath -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [pscustomobject]@{ fingerprint = $md5; savedAt = (Get-Date -Format 'o'); questions = @($fresh.Questions) } |
        ConvertTo-Json -Depth 5 | Out-File -Encoding utf8 $CachePath
    return [pscustomobject]@{ Doc = $fresh.Doc; Questions = @($fresh.Questions); CacheHit = $false }
}

function Get-StemOnly($item) {
    return "$($item.No). ($($item.Type)) $($item.Stem)"
}

function Read-PaperCacheFile {
    if (-not (Test-Path $CachePath)) { return @() }
    try {
        $c = Get-Content $CachePath -Raw -Encoding utf8 | ConvertFrom-Json
        return @($c.questions)
    } catch { return @() }
}

function Resolve-Answer($s1, $s2, [string]$policy) {
    $i1 = ($s1 -join '')
    $i2 = ($s2 -join '')
    # 二次取样为空 = 没有第二意见，不算冲突
    if ($i2 -eq '') {
        return [pscustomobject]@{ Letters = $s1; Confidence = 'single'; Note = '' }
    }
    if ($i1 -ne '' -and $i1 -eq $i2) {
        return [pscustomobject]@{ Letters = $s1; Confidence = 'high'; Note = '' }
    }
    switch ($policy) {
        'searched' { return [pscustomobject]@{ Letters = $s1; Confidence = 'split'; Note = 'conflict-searched' } }
        'safest' {
            $inter = @($s1 | Where-Object { $s2 -contains $_ })
            if ($inter.Count -eq 0) { $inter = $s1 }
            return [pscustomobject]@{ Letters = $inter; Confidence = 'split'; Note = 'conflict-flagged' }
        }
        'ai' { return [pscustomobject]@{ Letters = $s1; Confidence = 'split'; Note = 'needs-agent' } }
    }
}

switch ($Cmd) {
    'sidebar' {
        # 点击工具栏的问答助手按钮，开关侧边栏
        $cond = New-Object System.Windows.Automation.PropertyCondition($AE::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)
        $btns = $root.FindAll($TS::Descendants, $cond)
        $ext = $null
        foreach ($b in $btns) { if ($b.Current.Name -match $ADAPTER.ExtensionButtonPattern) { $ext = $b; break } }
        if (-not $ext) { throw "工具栏里找不到问答助手按钮，请手动点一下扩展图标" }
        $r = $ext.Current.BoundingRectangle
        if ([double]::IsInfinity($r.Width) -or [double]::IsNaN($r.Width)) { throw "扩展按钮位置无效" }
        [Kb]::Activate($hwnd)
        Start-Sleep -Milliseconds 250
        [Kb]::ClickAt([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2))
        Start-Sleep -Milliseconds 1200
        $box = Get-InputBox $root
        if ($box) { "侧边栏: 已打开" } else { "侧边栏: 仍是关闭状态（可能刚把它关掉了，再执行一次）" }
    }
    'doctor' {
        "浏览器窗口 : $($root.Current.Name)"
        "页面文档   : $($doc.Current.Name)"
        $groups = Get-Groups $doc
        "题目块数量 : $($groups.Count)"
        if ($groups.Count -gt 0) { "题号范围   : $($groups[0].No) - $($groups[$groups.Count - 1].No)" }
        $box = Get-InputBox $root
        if ($box) { "侧边栏输入框: 已就绪" } else { "侧边栏输入框: 未找到 —— 请点开浏览器工具栏的问答助手图标" }
        $opts = Get-Options $doc
        "选项总数   : $($opts.Count)"
    }
    'paper' {
        $res = if ($Refresh) { Get-PaperSafe } else { Get-PaperCached }
        $all = $res.Questions
        if ($all.Count -eq 0) { throw "没抓到题目：确认作业页在前台（可用 -TabMatch 指定标签页标题关键字）" }
        if ($Json) {
            [pscustomobject]@{ cacheHit = [bool]$res.CacheHit; count = $all.Count; questions = $all } | ConvertTo-Json -Depth 5
            break
        }
        if ($Out) { $all | ConvertTo-Json -Depth 4 | Out-File -Encoding utf8 $Out; "已保存 $($all.Count) 题 -> $Out" }
        foreach ($item in $all) {
            $noText = ([string]$item.No).PadLeft(2)
            "[$noText] ($($item.Type)) $($item.Stem)"
            foreach ($k in 'A', 'B', 'C', 'D') { if ($item.$k) { "      $k. $($item.$k)" } }
        }
    }
    'state' {
        $groups = Get-Groups $doc
        $opts = Get-Options $doc
        $cache = Read-PaperCacheFile
        $rows = @()
        foreach ($group in $groups) {
            $inside = @($opts | Where-Object { $_.Top -ge ($group.Top - 5) -and $_.Bottom -le ($group.Bottom + 5) })
            if ($inside.Count -eq 0) { continue }
            $picked = @(foreach ($o in $inside) { if (Test-OptionOn $o.Element) { $o.Letter } })
            $meta = $cache | Where-Object { $_.No -eq $group.No } | Select-Object -First 1
            $rows += [pscustomobject]@{
                no       = $group.No
                type     = if ($meta) { $meta.Type } else { '' }
                stem     = if ($meta) { $meta.Stem } else { '' }
                answered = ($picked.Count -gt 0)
                letters  = ($picked -join '')
                options  = ($inside | ForEach-Object { "$($_.Letter).$($_.Text)" }) -join ' | '
            }
        }
        if ($Json) { $rows | ConvertTo-Json -Depth 4; break }
        foreach ($r in $rows) {
            $mark = if ($r.answered) { '[' + $r.letters + ']' } else { '[未答]' }
            $line = $r.options; if ($line.Length -gt 58) { $line = $line.Substring(0, 58) + '…' }
            ("{0,2} {1} {2} {3}" -f $r.no, $r.type, $mark, $line)
        }
    }
    'ask' {
        $questionText = ''
        if ($Text) { $questionText = $Text }
        elseif ($File) { $questionText = [IO.File]::ReadAllText((Resolve-Path $File), [Text.Encoding]::UTF8) }
        elseif ($Q -gt 0) {
            $res = Get-PaperSafe
            $item = $res.Questions | Where-Object { $_.No -eq $Q }
            if (-not $item) { throw "第 $Q 题不在当前页" }
            $questionText = Build-QuestionText $item
        } else { throw "用法: ask -Q 题号 | -Text 文本 | -File 文件" }
        $answer = Ask-Sidebar $root $doc $questionText $TimeoutSec
        "答案: $($answer.Letters -join '')   耗时: $($answer.Ms) ms"
        $answer.Block
    }
    'select' {
        if ($Q -le 0 -or -not $Option) { throw "用法: select -Q 题号 -Option A|AB" }
        $want = @([regex]::Matches($Option, '[A-D]') | ForEach-Object { $_.Value } | Sort-Object -Unique)
        $r = Select-Options $doc $Q $want
        "第 $Q 题 已选 $($r.Selected)  ($($r.Texts))   精确匹配: $($r.Exact)"
    }
    'run' {
        if ($Q -le 0) { throw "用法: run -Q 题号 [-Review on] [-OnUncertain safest] [-DryRun] [-Json]" }
        $res = Get-PaperCached
        $item = $res.Questions | Where-Object { $_.No -eq $Q }
        if (-not $item) { throw "第 $Q 题不在当前页" }

        $sw = [Diagnostics.Stopwatch]::StartNew()
        $s1 = Ask-Sidebar $root $res.Doc (Build-QuestionText $item) $TimeoutSec
        $s2 = $null
        if ($Review -eq 'on') {
            $s2 = Ask-Sidebar $root (Get-Doc (Get-BrowserWindow)) (Get-StemOnly $item) $TimeoutSec
        }
        $decision = Resolve-Answer $s1.Letters ($(if ($s2) { $s2.Letters } else { $s1.Letters })) $OnUncertain

        # 需要 agent 裁决时不落答案，交回上层
        $needAgent = ($decision.Note -eq 'needs-agent')

        $applied = $false
        $exact = $null
        $selected = ''
        $texts = ''
        if (-not $DryRun -and -not $needAgent -and $decision.Letters.Count -gt 0) {
            $sel = Select-Options (Get-Doc (Get-BrowserWindow)) $Q $decision.Letters
            $applied = $true
            $exact = $sel.Exact
            $selected = $sel.Selected
            $texts = $sel.Texts
        }

        $result = [ordered]@{
            no         = $item.No
            type       = $item.Type
            stem       = $item.Stem
            options    = @{ A = $item.A; B = $item.B; C = $item.C; D = $item.D }
            searched   = ($s1.Letters -join '')
            second     = if ($s2) { ($s2.Letters -join '') } else { '' }
            final      = ($decision.Letters -join '')
            confidence = $decision.Confidence
            note       = $decision.Note
            applied    = $applied
            selected   = $selected
            exact      = $exact
            ms         = $sw.ElapsedMilliseconds
            block      = $s1.Block
        }

        if ($Json) { [pscustomobject]$result | ConvertTo-Json -Depth 5; break }

        "== 第 $($item.No) 题 [$($item.Type)] $($item.Stem)"
        "== 助手: $($result.searched)   二次: $($result.second)   => $($result.final)  [$($result.confidence)$(if($result.note){" / $($result.note)"})]"
        if ($needAgent) {
            "!! 冲突需 agent 裁决（-OnUncertain ai）：本题未落答案"
        } elseif ($DryRun) {
            "!! DryRun：未落答案"
        } else {
            "== 已选中 $($result.selected)  ($($result.texts))   精确匹配: $($result.exact)"
            if (-not $result.exact) { "！！选中结果与目标不一致，请人工确认" }
        }
        ""
        "---- 解析（供核对）----"
        ($result.block -split "`r?`n" | Select-Object -First 12) -join "`n"
    }
    default { Get-Help $PSCommandPath -Detailed }
}