<#
  L5 真实冒烟（只读）：在活的浏览器页面上验证
    1. UIA 快照能拿到题组
    2. 容器分组结果与题目数量正确
    3. 像素采样能读出「未答」状态（不点击、不修改任何作答）
  用法：
    .\l5-probe.ps1                       # 自动找窗口
    .\l5-probe.ps1 -TabMatch '作业作答'
#>
param(
    [int]$Hwnd = 0,
    [string]$TabMatch = '',
    [int]$ShowQuestions = 3,
    [string]$Root = (Split-Path $PSScriptRoot -Parent)
)

$ErrorActionPreference = 'Stop'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

Import-Module (Join-Path $Root 'src\engine\Paper.psm1') -Force
Import-Module (Join-Path $Root 'src\engine\Page.psm1') -Force
Import-Module (Join-Path $Root 'src\engine\Probe.psm1') -Force
Import-Module (Join-Path $Root 'src\io\Uia.psm1') -Force
Import-Module (Join-Path $Root 'src\io\Screen.psm1') -Force
Import-Module (Join-Path $Root 'src\io\Input.psm1') -Force

$handle = Get-BrowserHandle -Hwnd $Hwnd
$winRoot = Get-UiaRoot -Handle $handle
if ($TabMatch) { $tab = Select-TargetTab -Root $winRoot -Match $TabMatch; if ($tab) { Write-Host "[tab] $tab" } }
$doc = Get-UiaDocument -Root $winRoot
$vs = Get-VirtualScreenSize

Write-Host ("窗口: {0}" -f $winRoot.Current.Name)
Write-Host ("屏幕: {0}x{1}" -f $vs.Width, $vs.Height)

$sw = [Diagnostics.Stopwatch]::StartNew()
$nodes = @(Get-UiaSnapshot -Document $doc)
$sw.Stop()
Write-Host ("快照: {0} 节点，{1} ms" -f $nodes.Count, [int]$sw.ElapsedMilliseconds)

$page = Get-QuestionFromPage -Nodes $nodes
Write-Host ("页型: {0}   分组方式: {1}   题目数: {2}" -f $page.Kind, $page.Grouping, $page.Questions.Count)
$types = ($page.Questions | Group-Object Type | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ' '
Write-Host ("类型: {0}" -f $types)

# ---- 像素采样（只读）：把前 N 题的每个选项都读一遍 ----
$targets = @($page.Questions | Select-Object -First $ShowQuestions)
if ($targets.Count -eq 0) { Write-Host '页面上没有识别到题目'; exit 1 }

$bad = 0
foreach ($quest in $targets) {
    $rects = @($quest.Group | ForEach-Object { [pscustomobject]@{ X = $_.X; Y = $_.Y; Width = $_.W; Height = $_.H } })
    $sw2 = [Diagnostics.Stopwatch]::StartNew()
    $states = @(Get-OptionStates -Rects $rects)
    $sw2.Stop()
    $desc = for ($i = 0; $i -lt $states.Count; $i++) {
        $f = $states[$i].Fraction
        if ($f -lt 0) { $bad++; "{0}=越界" -f $quest.Group[$i].Letter }
        else { "{0}={1}/{2}" -f $quest.Group[$i].Letter, $f, $states[$i].Hit }
    }
    Write-Host ("Q{0,2} {1,-4} {2,4}ms  {3}" -f $quest.No, $quest.Type, [int]$sw2.ElapsedMilliseconds, ($desc -join '  '))
}

Write-Host ''
if ($bad -gt 0) { Write-Host "采样越界 $bad 处（应先把选项滚动到视口内）" -ForegroundColor Yellow }
else { Write-Host '采样全部落在窗口内，判定三值可用' -ForegroundColor Green }