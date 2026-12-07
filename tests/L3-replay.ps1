<#
  L3 录制回放：完全不碰浏览器，用真实录下的无障碍树（324 节点）驱动引擎。
  夹具来自 runs/shots/uia_all.json —— 这是 2026-12-07 真实考试页的整棵树，
  对应的题库缓存是 runs/paper.cache.json（27 题）。两者必须严格对上。
#>
param([string]$Root = (Split-Path $PSScriptRoot -Parent))

. (Join-Path $PSScriptRoot 'lib\harness.ps1')

$engine = Join-Path $Root 'src\engine'
Import-Module (Join-Path $engine 'Paper.psm1') -Force
Import-Module (Join-Path $engine 'Plan.psm1') -Force
Import-Module (Join-Path $engine 'Page.psm1') -Force
Import-Module (Join-Path $engine 'Probe.psm1') -Force
Import-Module (Join-Path $engine 'Ledger.psm1') -Force

Write-Host '== L3 录制回放 ==' -ForegroundColor Cyan

$fxPath = Join-Path $Root 'tests\fixtures\uia\exam-page-27q.json'
$cachePath = Join-Path $Root 'tests\fixtures\paper\paper-27q.cache.json'
Assert-True -Condition (Test-Path $fxPath) -Name 'L3/fixture-exists' -Detail $fxPath
Assert-True -Condition (Test-Path $cachePath) -Name 'L3/cache-exists' -Detail $cachePath

$nodes = @(Get-Content -LiteralPath $fxPath -Raw -Encoding utf8 | ConvertFrom-Json)
$cache = Get-Content -LiteralPath $cachePath -Raw -Encoding utf8 | ConvertFrom-Json
$cacheQs = @($cache.questions | Sort-Object { [int]$_.No })
$page = Get-QuestionFromPage -Nodes $nodes

Write-Host ("  夹具节点 {0} 个，题库 {1} 题" -f $nodes.Count, $cacheQs.Count) -ForegroundColor DarkGray

# ---------- 分组必须走容器（BUG-19）----------
Assert-Equal $page.Grouping 'container' 'L3/group-by-container/exam-page'

# ---------- 页型与分组 ----------
Assert-Equal $page.Kind 'exam' 'L3/page-kind'
Assert-Equal $page.RadioGroups.Count 22 'L3/radio-groups'
Assert-Equal $page.CheckGroups.Count 5 'L3/check-groups'
Assert-Equal $page.Questions.Count 27 'L3/question-count'
Assert-Equal $page.Questions.Count $cacheQs.Count 'L3/count-matches-cache'

$nSingle = @($page.Questions | Where-Object { $_.Type -eq '单选题' }).Count
$nMulti = @($page.Questions | Where-Object { $_.Type -eq '多选题' }).Count
$nJudge = @($page.Questions | Where-Object { $_.Type -eq '判断题' }).Count
Assert-Equal "$nSingle/$nMulti/$nJudge" '10/5/12' 'L3/type-counts'

# 顺序：单选 -> 多选 -> 判断
$order = @($page.Questions | ForEach-Object { $_.Type } | Select-Object -Unique) -join '>'
Assert-Equal $order '单选题>多选题>判断题' 'L3/order-by-type'

# ---------- 与题库缓存逐字段对拍 ----------
$stemMismatch = @()
$optMismatch = @()
for ($i = 0; $i -lt $page.Questions.Count; $i++) {
    $q = $page.Questions[$i]
    $c = $cacheQs[$i]
    if ($q.Type -ne $c.Type) { $stemMismatch += "Q$($q.No) type $($q.Type) vs $($c.Type)" }
    foreach ($o in $q.Group) {
        $expect = [string]$c.($o.Letter)
        if ($o.Body -ne $expect) { $optMismatch += "Q$($q.No)$($o.Letter) <$($o.Body)> vs <$expect>" }
    }
}
Assert-True -Condition ($stemMismatch.Count -eq 0) -Name 'L3/type-match-cache' -Detail ($stemMismatch -join '; ')
Assert-True -Condition ($optMismatch.Count -eq 0) -Name 'L3/option-bodies-match-cache' -Detail (($optMismatch | Select-Object -First 4) -join '; ')

# ---------- fresh-page-state-zero（BUG-02 / BUG-03 回归）----------
# 录制树里没有任何"已选中"字段：选中态只能来自像素采样，不能来自 IsSelected。
# 空心标记（0.05）必须判 off；未答页面读出来的状态必须是空串，而不是全选。
$withSelected = @($nodes | Where-Object { $_.PSObject.Properties.Name -contains 'selected' })
Assert-Equal $withSelected.Count 0 'L3/fresh-page-state-zero/tree-has-no-selected'
$initial = @()
foreach ($q in $page.Questions) {
    $state = ''
    foreach ($o in $q.Group) {
        if ((Test-MarkerHit -Fraction 0.05) -eq 'on') { $state += $o.Letter }
    }
    $initial += $state
}
Assert-Equal (@($initial | Where-Object { $_ -ne '' }).Count) 0 'L3/fresh-page-state-zero/no-false-positive'

# ---------- 落答案收敛（I1 在真实几何上）----------
$bad = @()
foreach ($q in $page.Questions) {
    $kind = if ($q.IsCheck) { 'checkbox' } else { 'radio' }
    $want = if ($q.IsCheck) { 'AC' } else { 'B' }
    $plan = New-SelectionPlan -Kind $kind -Current '' -Want $want
    $after = Invoke-FakeClicks -Kind $kind -State '' -Clicks $plan.Clicks
    $again = New-SelectionPlan -Kind $kind -Current $after -Want $want
    if (-not (Test-PlanDone -Kind $kind -State $after -Want $want)) { $bad += "Q$($q.No)-not-done" }
    if ($again.Clicks.Count -ne 0) { $bad += "Q$($q.No)-not-idempotent" }
    if ($q.IsCheck -and $plan.Clicks.Count -gt $want.Length) { $bad += "Q$($q.No)-too-many-clicks" }
    if ((-not $q.IsCheck) -and $plan.Clicks.Count -gt 1) { $bad += "Q$($q.No)-radio-multi-click" }
}
Assert-True -Condition ($bad.Count -eq 0) -Name 'L3/solve-convergence' -Detail ($bad -join ', ')

# ---------- geometry-inside-window（BUG-09 / E4 回归）----------
$win = $nodes | Where-Object { $_.type -eq 'Window' } | Select-Object -First 1
Assert-True -Condition ($null -ne $win) -Name 'L3/window-node' -Detail '夹具里没有 Window 节点'
$sw = [int]$win.w; $sh = [int]$win.h
$onScreen = @()
$offScreen = @()
foreach ($q in $page.Questions) {
    foreach ($o in $q.Group) {
        if ($o.Y -ge 0 -and ($o.Y + $o.H) -le $sh) { $onScreen += $o } else { $offScreen += $o }
    }
}
Assert-True -Condition ($onScreen.Count -gt 0) -Name 'L3/geometry-inside-window/has-onscreen' -Detail "on=$($onScreen.Count) off=$($offScreen.Count)"
$okOn = @()
foreach ($o in $onScreen) {
    try { $null = Get-SampleRect -Rect ([pscustomobject]@{ X = $o.X; Y = $o.Y; Width = $o.W; Height = $o.H }) -ScreenWidth $sw -ScreenHeight $sh }
    catch { $okOn += "Q?$($o.Name): $($_.Exception.Message)" }
}
Assert-True -Condition ($okOn.Count -eq 0) -Name 'L3/geometry-inside-window/onscreen-ok' -Detail ($okOn -join '; ')

$threwOff = 0
foreach ($o in $offScreen) {
    try { $null = Get-SampleRect -Rect ([pscustomobject]@{ X = $o.X; Y = $o.Y; Width = $o.W; Height = $o.H }) -ScreenWidth $sw -ScreenHeight $sh }
    catch { $threwOff++ }
}
Assert-Equal $threwOff $offScreen.Count 'L3/geometry-inside-window/offscreen-throws'

# ---------- 台账 exactly-once（27 题 + 模拟重试）----------
$tmp = Join-Path $env:TEMP ("wqr_l3_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$led = Join-Path $tmp 'ledger.jsonl'
$targets = @($page.Questions | ForEach-Object { $_.No })
$retries = 0
foreach ($q in $page.Questions) {
    $kind = if ($q.IsCheck) { 'checkbox' } else { 'radio' }
    $want = if ($q.IsCheck) { 'AC' } else { 'B' }
    $row = New-LedgerRow -No $q.No -Type $q.Type -Final $want -State 'done' -Applied $true -Confidence 'high'
    Add-LedgerRow -Path $led -Row $row | Out-Null
    if ($q.No % 7 -eq 0) { Add-LedgerRow -Path $led -Row $row | Out-Null; $retries++ }
}
$rows = @(Read-Ledger -Path $led)
Assert-Equal $rows.Count (27 + $retries) 'L3/ledger-raw-lines'
Assert-True -Condition (Test-LedgerExactlyOnce -Rows $rows -ExpectedNos $targets) -Name 'L3/ledger-exactly-once'
Assert-Equal ((Get-ResumeTargets -Targets $targets -Rows $rows).Count) 0 'L3/ledger-resume-empty'
$md = ConvertTo-LedgerMarkdown -Rows $rows -Meta @{ stamp = 'x'; mode = 'auto'; review = 'on'; policy = 'safest'; retry = 1; state = '正常结束'; total = 27 }
Assert-Equal ([regex]::Matches($md, '(?m)^\| \d+ \|').Count) 27 'L3/ledger-markdown-rows'
Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue

# ---------- 作业页（今日实时录制）：选项顺序被打乱 ----------
# 这份夹具是 2026-12-07 真实作业页录的：每题选项的 DOM 顺序是 C,B,D,A 而不是 A,B,C,D。
# 它存在的意义就是把「靠字母顺序切题」这条旧思路钉死在案发现场。
$workPath = Join-Path $Root 'tests\fixtures\uia\work-page-26q.json'
Assert-True -Condition (Test-Path $workPath) -Name 'L3/work-fixture-exists' -Detail $workPath
$workNodes = @(Get-Content -LiteralPath $workPath -Raw -Encoding utf8 | ConvertFrom-Json)
$workPage = Get-QuestionFromPage -Nodes $workNodes

Assert-Equal $workPage.Grouping 'container' 'L3/group-by-container/work-page'
Assert-Equal $workPage.Questions.Count 26 'L3/work-question-count'
$workNos = (@($workPage.Questions | ForEach-Object { $_.No }) | Sort-Object) -join ','
Assert-Equal $workNos ((1..26) -join ',') 'L3/work-question-numbers'
$wSingle = @($workPage.Questions | Where-Object { $_.Type -eq '单选题' }).Count
$wMulti = @($workPage.Questions | Where-Object { $_.Type -eq '多选题' }).Count
$wJudge = @($workPage.Questions | Where-Object { $_.Type -eq '判断题' }).Count
Assert-Equal "$wSingle/$wMulti/$wJudge" '10/6/10' 'L3/work-type-counts'

$wBad = @()
foreach ($q in $workPage.Questions) {
    $letters = @($q.Group | ForEach-Object { $_.Letter })
    if (($letters | Sort-Object -Unique).Count -ne $letters.Count) { $wBad += "Q$($q.No)-dup-letter" }
    if ($letters.Count -ne $q.Group.Count) { $wBad += "Q$($q.No)-missing-letter" }
    if ($letters.Count -notin @(2, 4)) { $wBad += "Q$($q.No)-size$($letters.Count)" }
}
Assert-True -Condition ($wBad.Count -eq 0) -Name 'L3/work-option-integrity' -Detail ($wBad -join ', ')

# 打乱顺序的证据：首题字母不是 ABCD
$firstLetters = (@($workPage.Questions[0].Group | ForEach-Object { $_.Letter }) -join '')
Assert-True -Condition ($firstLetters -ne 'ABCD') -Name 'L3/work-options-are-shuffled' -Detail "首题字母=$firstLetters"

# 反例被钉死：用旧的「遇到 A 才开新组」规则跑同一份数据必然错
$legacyGrouping = Get-QuestionFromPage -Nodes $workNodes -ForceLetterOrder
Assert-True -Condition ($legacyGrouping.Grouping -eq 'letter-order') -Name 'L3/legacy-grouping-taken' -Detail $legacyGrouping.Grouping
Assert-True -Condition ($legacyGrouping.Questions.Count -ne 26) -Name 'L3/legacy-grouping-is-wrong-here' `
    -Detail ("字母序分组得到 {0} 题（应为 26），证明旧规则在这类页面上失效" -f $legacyGrouping.Questions.Count)

# 判断题正文必须是 对/错
$wJudgeQ = @($workPage.Questions | Where-Object { $_.Type -eq '判断题' })
Assert-True -Condition ($wJudgeQ.Count -gt 0) -Name 'L3/work-judge-present'
$wJudgeBodies = @($wJudgeQ[0].Group | ForEach-Object { $_.Body })
Assert-True -Condition (($wJudgeBodies -contains '对') -and ($wJudgeBodies -contains '错')) -Name 'L3/work-judge-bodies' `
    -Detail ("实际选项：<" + ($wJudgeBodies -join '|') + ">")

Test-Layer 'L3'