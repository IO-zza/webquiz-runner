<#
  Uia（io 层）—— 无障碍树访问。
  设计的核心取舍：**产出的快照形状与录制夹具完全一致**（type/name/x/y/w/h），
  于是 engine/Page.psm1 的分组与题号还原逻辑，在「真实页面」和「回放夹具」上是同一份代码。
  这样 L3 回放测的就是线上真正跑的那条路径，而不是另一条。
#>

Add-Type -AssemblyName UIAutomationClient -ErrorAction Stop
Add-Type -AssemblyName UIAutomationTypes -ErrorAction Stop

$script:AE = [System.Windows.Automation.AutomationElement]
$script:TS = [System.Windows.Automation.TreeScope]
$script:CT = [System.Windows.Automation.ControlType]

# 滚动就位需要「节点 -> 题目 -> 几何」的能力，复用 engine/Page，不另写一套解析
Import-Module (Join-Path $PSScriptRoot '..\engine\Page.psm1')
Import-Module (Join-Path $PSScriptRoot 'Input.psm1')

function Get-BrowserHandle {
    param([int]$Hwnd = 0)
    if ($Hwnd -ne 0) { return [IntPtr]$Hwnd }
    $best = [IntPtr]::Zero; $bestArea = 0
    $cond = New-Object System.Windows.Automation.PropertyCondition($script:AE::ClassNameProperty, 'Chrome_WidgetWin_1')
    foreach ($w in $script:AE::RootElement.FindAll($script:TS::Children, $cond)) {
        $proc = Get-Process -Id $w.Current.ProcessId -ErrorAction SilentlyContinue
        if (-not $proc) { continue }
        if ($proc.ProcessName -notmatch '^(msedge|chrome|brave|chromium|360se|360ChromeX|QQBrowser|SogouExplorer)$') { continue }
        $r = $w.Current.BoundingRectangle
        if ([double]::IsInfinity($r.Width) -or [double]::IsNaN($r.Width)) { continue }
        $area = $r.Width * $r.Height
        if ($area -gt $bestArea) { $bestArea = $area; $best = [IntPtr]$w.Current.NativeWindowHandle }
    }
    if ($best -eq [IntPtr]::Zero) { throw '未找到 Edge/Chrome 窗口，请先打开目标页面' }
    return $best
}

function Get-UiaRoot {
    param([Parameter(Mandatory)][IntPtr]$Handle)
    return $script:AE::FromHandle($Handle)
}

function Get-UiaDocument {
    param([Parameter(Mandatory)]$Root)
    $cond = New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::Document)
    $best = $null; $bestArea = 0
    foreach ($d in $Root.FindAll($script:TS::Descendants, $cond)) {
        $r = $d.Current.BoundingRectangle
        if ([double]::IsInfinity($r.Width) -or [double]::IsNaN($r.Width)) { continue }
        $area = $r.Width * $r.Height
        if ($area -gt $bestArea) { $bestArea = $area; $best = $d }
    }
    if (-not $best) { throw '页面还没加载完（找不到 Document），稍后再试' }
    return $best
}

function Get-DocumentText {
    # 首选 TextPattern（不抢焦点、不碰剪贴板）；失败返回 $null 让调用方回落到剪贴板路径
    param([Parameter(Mandatory)]$Document, [int]$MaxChars = 400000)
    $tp = $null
    if (-not $Document.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$tp)) { return $null }
    try { return $tp.DocumentRange.GetText($MaxChars) } catch { return $null }
}

function Select-TargetTab {
    param(
        [Parameter(Mandatory)]$Root,
        [AllowEmptyString()][string]$Match = ''
    )
    $cond = New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::TabItem)
    $tabs = $Root.FindAll($script:TS::Descendants, $cond)
    if ([string]::IsNullOrWhiteSpace($Match)) { return $null }
    foreach ($t in $tabs) {
        if ($t.Current.Name -like "*$Match*") {
            $sp = $null
            if ($t.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$sp)) {
                if (-not $sp.Current.IsSelected) { $sp.Select(); Start-Sleep -Milliseconds 400 }
            }
            return $t.Current.Name
        }
    }
    return $null
}

function Get-UiaSnapshot {
    <#
      产出与录制夹具同构的节点数组。depth/El 额外带上，前者便于调试，后者用于点击。
      El 不参与 JSON 序列化（录制时会被丢掉，回放时自然没有）。
    #>
    param(
        [Parameter(Mandatory)]$Document,
        [int]$MaxNodes = 4000
    )
    $nodes = New-Object System.Collections.Generic.List[object]

    function Add-Node($el, [int]$depth) {
        if ($nodes.Count -ge $MaxNodes) { return }
        if (-not $el) { return }
        try {
            $c = $el.Current
            $r = $c.BoundingRectangle
            $x = if ([double]::IsNaN($r.X) -or [double]::IsInfinity($r.X)) { -1 } else { [int]$r.X }
            $y = if ([double]::IsNaN($r.Y) -or [double]::IsInfinity($r.Y)) { -1 } else { [int]$r.Y }
            $w = if ([double]::IsNaN($r.Width) -or [double]::IsInfinity($r.Width)) { 0 } else { [int]$r.Width }
            $h = if ([double]::IsNaN($r.Height) -or [double]::IsInfinity($r.Height)) { 0 } else { [int]$r.Height }
            $nodes.Add([pscustomobject]@{
                    depth = $depth
                    type  = ($c.ControlType.ProgrammaticName -replace '^ControlType\.', '')
                    name  = $c.Name
                    x     = $x; y = $y; w = $w; h = $h
                    El    = $el
                })
        } catch { return }
    }

    $cond = New-Object System.Windows.Automation.OrCondition(
        (New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::RadioButton)),
        (New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::CheckBox)),
        (New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::Group)),
        (New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::Text)),
        (New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::TabItem)),
        (New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::Edit)),
        (New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::Button))
    )
    foreach ($el in $Document.FindAll($script:TS::Descendants, $cond)) { Add-Node $el 0 }

    # Document 自身也放进去：回放夹具里 Window/Document 都参与判型
    try {
        $r = $Document.Current.BoundingRectangle
        $nodes.Insert(0, [pscustomobject]@{
                depth = 0; type = 'Document'; name = $Document.Current.Name
                x = [int]$r.X; y = [int]$r.Y; w = [int]$r.Width; h = [int]$r.Height
                El = $Document
            })
    } catch { }

    return $nodes.ToArray()
}

function Find-InputBox {
    param(
        [Parameter(Mandatory)]$Root,
        [AllowEmptyString()][string]$Hint = '',
        [int]$Tries = 15
    )
    $cond = New-Object System.Windows.Automation.PropertyCondition($script:AE::ControlTypeProperty, $script:CT::Edit)
    for ($i = 0; $i -lt $Tries; $i++) {
        foreach ($el in $Root.FindAll($script:TS::Descendants, $cond)) {
            if ($Hint -and $el.Current.Name -like "*$Hint*") { return $el }
        }
        if (-not $Hint) {
            $first = $Root.FindFirst($script:TS::Descendants, $cond)
            if ($first) { return $first }
        }
        Start-Sleep -Milliseconds 150
    }
    return $null
}

function Scroll-QuestionIntoView {
    <#
      把指定题号滚进视口，然后返回**滚动之后重新测得的**题目对象。
      为什么需要它：ScrollItemPattern 在 Chromium 上对选项元素常常不可用（Q11 实测无效），
      所以退化成「按方向滚一屏 + 重新快照」的闭环，用几何是否落在视口内作为终止条件。
      返回值里的坐标一定是新的——旧实现拿滚动前的矩形去采样，采到的是屏幕外黑像素（R16）。
    #>
    param(
        [Parameter(Mandatory)]$Document,
        [Parameter(Mandatory)][int]$No,
        [int]$ScreenHeight = 0,
        [int]$MaxSteps = 25,
        [int]$SettleMs = 260,
        [string]$GroupPattern = '^题目\s*(\d+)\s*\.'
    )
    if ($ScreenHeight -le 0) {
        $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
        $ScreenHeight = [int]$b.Height
    }
    for ($step = 0; $step -lt $MaxSteps; $step++) {
        $nodes = @(Get-UiaSnapshot -Document $Document)
        $page = Get-QuestionFromPage -Nodes $nodes
        $quest = @($page.Questions | Where-Object { $_.No -eq $No }) | Select-Object -First 1
        if (-not $quest) { return $null }
        $top = [int]((@($quest.Group | ForEach-Object { $_.Y }) | Measure-Object -Minimum).Minimum)
        $bottom = [int]((@($quest.Group | ForEach-Object { $_.Y + $_.H }) | Measure-Object -Maximum).Maximum)
        if ($top -ge 0 -and $bottom -le $ScreenHeight) { return $quest }

        $down = ($bottom -gt $ScreenHeight)
        $sp = $null
        if ($Document.TryGetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern, [ref]$sp)) {
            try {
                if ($down) { $sp.Scroll([System.Windows.Automation.ScrollAmount]::NoAmount, [System.Windows.Automation.ScrollAmount]::LargeIncrement) }
                else { $sp.Scroll([System.Windows.Automation.ScrollAmount]::NoAmount, [System.Windows.Automation.ScrollAmount]::LargeDecrement) }
            } catch { }
        } else {
            try { $Document.SetFocus() } catch { }
            Invoke-KeyTap -Key $(if ($down) { 'pagedown' } else { 'pageup' })
        }
        Start-Sleep -Milliseconds $SettleMs
    }
    return $null
}

Export-ModuleMember -Function Get-BrowserHandle, Get-UiaRoot, Get-UiaDocument, Get-DocumentText,
Select-TargetTab, Get-UiaSnapshot, Find-InputBox, Scroll-QuestionIntoView