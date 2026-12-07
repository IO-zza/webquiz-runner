<#
  L5 真实点击冒烟：像素 → 点击 → 复核。
  这是整条链里唯一没被真实数据验证过的一段，所以单独做成可重复执行的工具。

  只做三件事：
    1. 读当前状态（像素采样）
    2. 算计划 → 点击 → 再读状态
    3. 打印「目标 / 实际 / 是否精确」

  用法：
    .\l5-apply.ps1 -No 26 -Letters A          # 判断题点「对」
    .\l5-apply.ps1 -No 11 -Letters AC         # 多选补勾 C
    .\l5-apply.ps1 -No 11 -Letters A          # 多选取消 C
    .\l5-apply.ps1 -No 1  -Letters A -DryRun  # 只看计划不点
#>
param(
    [Parameter(Mandatory)][int]$No,
    [Parameter(Mandatory)][string]$Letters,
    [int]$Hwnd = 0,
    [switch]$DryRun,
    [switch]$Verbose2,
    [string]$Root = (Split-Path $PSScriptRoot -Parent)
)

$ErrorActionPreference = 'Stop'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

Import-Module (Join-Path $Root 'src\engine\Paper.psm1') -Force
Import-Module (Join-Path $Root 'src\engine\Page.psm1') -Force
Import-Module (Join-Path $Root 'src\engine\Plan.psm1') -Force
Import-Module (Join-Path $Root 'src\engine\Probe.psm1') -Force
Import-Module (Join-Path $Root 'src\io\Uia.psm1') -Force
Import-Module (Join-Path $Root 'src\io\Screen.psm1') -Force
Import-Module (Join-Path $Root 'src\io\Input.psm1') -Force

$handle = Get-BrowserHandle -Hwnd $Hwnd
$winRoot = Get-UiaRoot -Handle $handle
$doc = Get-UiaDocument -Root $winRoot
$vs = Get-VirtualScreenSize
$nodes = @(Get-UiaSnapshot -Document $doc)
$page = Get-QuestionFromPage -Nodes $nodes
$quest = Scroll-QuestionIntoView -Document $doc -No $No -ScreenHeight $vs.Height
if (-not $quest) { throw "第 $No 题无法滚动到视口内（识别到 $($page.Questions.Count) 题）" }

$kind = if ($quest.IsCheck) { 'checkbox' } else { 'radio' }
$want = ((@([regex]::Matches($Letters.ToUpper(), '[A-D]') | ForEach-Object { $_.Value }) | Sort-Object -Unique) -join '')

function Read-State($q) {
    $rects = @($q.Group | ForEach-Object { [pscustomobject]@{ X = $_.X; Y = $_.Y; Width = $_.W; Height = $_.H } })
    $states = @(Get-OptionStates -Rects $rects -ScreenWidth $vs.Width -ScreenHeight $vs.Height)
    $on = @()
    for ($i = 0; $i -lt $states.Count; $i++) {
        if ($states[$i].Hit -eq 'on') { $on += $q.Group[$i].Letter }
        elseif ($states[$i].Hit -eq 'unknown') { Write-Host ("  [警告] 选项{0} 不可判定：{1} {2}" -f $q.Group[$i].Letter, $states[$i].Fraction, $states[$i].Reason) -ForegroundColor Yellow }
    }
    return ((@($on) | Sort-Object) -join '')
}

Write-Host ("页面: {0} 题  屏幕: {1}x{2}" -f $page.Questions.Count, $vs.Width, $vs.Height)
Write-Host ("Q{0}  {1}  选项: {2}" -f $quest.No, $quest.Type, (($quest.Group | ForEach-Object { "$($_.Letter)=$($_.Body)" }) -join ' | '))

$before = Read-State $quest
Write-Host ("点击前: [{0}]" -f $before)

$plan = New-SelectionPlan -Kind $kind -Current $before -Want $want
Write-Host ("计划  : {0}" -f (Join-SelectionPlan -Plan $plan))

if ($DryRun) { Write-Host '（DryRun，不点击）'; return }

$points = New-Object System.Collections.Generic.List[object]
foreach ($letter in $plan.Clicks) {
    $row = @($quest.Group | Where-Object { $_.Letter -eq $letter }) | Select-Object -First 1
    if (-not $row) { throw "找不到选项 $letter" }
    if ($row.El) {
        $sc = $null
        if ($row.El.TryGetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern, [ref]$sc)) {
            try { $sc.ScrollIntoView() } catch { }
        }
        Start-Sleep -Milliseconds 220
    }
    $rect = [pscustomobject]@{ X = $row.X; Y = $row.Y; Width = $row.W; Height = $row.H }
    $null = Get-SampleRect -Rect $rect -ScreenWidth $vs.Width -ScreenHeight $vs.Height
    $pt = Get-ClickPoint -Rect $rect
    if ($Verbose2) { Write-Host ("  选项{0} rect=({1},{2},{3}x{4}) 点击=({5},{6})" -f $letter, $row.X, $row.Y, $row.W, $row.H, $pt.X, $pt.Y) }
    $points.Add($pt)
}

$sw = [Diagnostics.Stopwatch]::StartNew()
$n = Invoke-ClickBatch -Points $points.ToArray() -GapMs 60
Start-Sleep -Milliseconds 260
$sw.Stop()

$after = Read-State $quest
$exact = ($after -eq ((@($want.ToCharArray()) | Sort-Object) -join ''))
Write-Host ("点击后: [{0}]   点击 {1} 次 / {2} ms   精确匹配: {3}" -f $after, $n, [int]$sw.ElapsedMilliseconds, $exact) `
    -ForegroundColor $(if ($exact) { 'Green' } else { 'Red' })