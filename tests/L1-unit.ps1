<#
  L1 纯函数单测：给具体输入，要具体输出。零浏览器、零磁盘以外依赖。
#>
param([string]$Root = (Split-Path $PSScriptRoot -Parent))

. (Join-Path $PSScriptRoot 'lib\harness.ps1')

$engine = Join-Path $Root 'src\engine'
Import-Module (Join-Path $engine 'Paper.psm1') -Force
Import-Module (Join-Path $engine 'Answer.psm1') -Force
Import-Module (Join-Path $engine 'Plan.psm1') -Force
Import-Module (Join-Path $engine 'Page.psm1') -Force
Import-Module (Join-Path $engine 'Probe.psm1') -Force
Import-Module (Join-Path $engine 'Ledger.psm1') -Force

Write-Host '== L1 纯函数单测 ==' -ForegroundColor Cyan

# ============ Paper ============
$legacy = @"
1. (单选题) 一国货币升值对其进出口收支产生何种影响( )
A. 出口增加,进口减少
B. 出口减少,进口增加
C. 出口增加,进口增加
D. 出口减少,进口减少

2. (多选题) 汇率不稳的影响表现为
A. 阻碍国际贸易的正常发展
B. 加剧国际金融市场的动荡
C. 促进国际储备货币的统一
D. 促进国际金融业务的不断创新
"@
$q = @(Parse-Paper -Raw $legacy)
Assert-Equal $q.Count 2 'L1/paper/legacy-count'
Assert-Equal $q[0].No 1 'L1/paper/legacy-no'
Assert-Equal $q[0].Type '单选题' 'L1/paper/legacy-type'
Assert-Equal $q[0].A '出口增加,进口减少' 'L1/paper/legacy-optA'
Assert-Equal $q[0].OptionCount 4 'L1/paper/legacy-optcount'
Assert-Equal $q[1].Type '多选题' 'L1/paper/legacy-type2'

# 考试页格式：带分值（旧实现 0 题，BUG-16）
$exam = @"
1. (单选题, 2 分) 一国货币升值的影响( )
A. 出口增加,进口减少
B. 出口减少,进口增加
2. (判断题, 1 分) 外币现钞属于狭义外汇。
A. 对
B. 错
"@
$qe = @(Parse-Paper -Raw $exam)
Assert-Equal $qe.Count 2 'L1/paper/exam-count'
Assert-Equal $qe[0].Type '单选题' 'L1/paper/exam-type'
Assert-Equal $qe[0].A '出口增加,进口减少' 'L1/paper/exam-optA'
Assert-Equal $qe[1].Type '判断题' 'L1/paper/exam-judge'

# 全角括号 + 章节标题中断
$full = @"
一、单项选择题
1. （单选题）题干甲
A. 一
B. 二
二、多项选择题
2. （多选题）题干乙
A. 三
"@
$qf = @(Parse-Paper -Raw $full)
Assert-Equal $qf.Count 2 'L1/paper/fullwidth-count'
Assert-Equal $qf[0].Stem '题干甲' 'L1/paper/fullwidth-stem'
Assert-Equal $qf[1].No 2 'L1/paper/section-break'

# 选项字母单独一行，正文在下一行
$split = "1. (单选题) 题干`nA`n选项正文`nB`n选项乙`n"
$qs = @(Parse-Paper -Raw $split)
Assert-Equal $qs[0].A '选项正文' 'L1/paper/bare-letter-A'
Assert-Equal $qs[0].B '选项乙' 'L1/paper/bare-letter-B'

# 归一化
Assert-Equal (Normalize-OptionText 'A 出口增加,进口减少选择') '出口增加,进口减少' 'L1/normalize/strip-suffix'
Assert-Equal (Normalize-OptionText 'B. 选项内容') '选项内容' 'L1/normalize/strip-dot'
Assert-Equal (Normalize-OptionText 'A') '' 'L1/normalize/bare-letter'
Assert-Equal (Normalize-OptionText '') '' 'L1/normalize/empty'
# 钉住单遍语义的已知边界（不是 bug，是设计选择）：正文本身以「A+空格」开头时，第二遍会再剥一层
Assert-Equal (Normalize-OptionText (Normalize-OptionText 'A A B C选择项')) 'B C' 'L1/normalize/single-pass-boundary'

Assert-Equal (Get-OptLetter 'A对选择') 'A' 'L1/letter/judge'
Assert-Equal (Get-OptLetter 'B 选项') 'B' 'L1/letter/space'
Assert-Equal (Get-OptLetter '选项A') '' 'L1/letter/no-prefix'

# 指纹
$f1 = Get-PaperFingerprint -Questions $q
$f2 = Get-PaperFingerprint -Questions $q
Assert-Equal $f1 $f2 'L1/fingerprint/stable'
$q2 = @($q | ForEach-Object { $_.PSObject.Copy() })
$q2[0].Stem = '换了题干'
Assert-True -Condition ((Get-PaperFingerprint -Questions $q2) -ne $f1) -Name 'L1/fingerprint/sensitive'

# 题干映射（考试页）
$map = Get-StemMap -Raw $exam
Assert-Equal (@($map.PSObject.Properties).Count) 2 'L1/stemmap/count'
Assert-True -Condition ((Get-StemFor $map 1) -like '一国货币升值的影响*') -Name 'L1/stemmap/q1' -Detail (Get-StemFor $map 1)

# ============ Answer ============
$scope = "历史噪声`n答案：A`n解释……`n1. (单选题) 题干`n答案：BC`n解析"
$letters = @(Parse-AnswerLetters -Scope $scope)
Assert-Equal ($letters -join '') 'BC' 'L1/answer/last-wins'
Assert-Equal ((@(Parse-AnswerLetters -Scope '没有答案') ) -join '') '' 'L1/answer/none'

$sc = Select-AnswerScope -Text "旧题题干`n答案：A`n新题题干`n答案：C" -Key '新题题干'
Assert-True -Condition ($sc -notlike '*旧题题干*') -Name 'L1/scope/after-key' -Detail $sc

$r = Resolve-Answer -First @('A') -Second @('A') -Policy 'safest'
Assert-Equal $r.Confidence 'high' 'L1/resolve/high'
$r = Resolve-Answer -First @('A') -Second @() -Policy 'safest'
Assert-Equal $r.Confidence 'single' 'L1/resolve/single'
$r = Resolve-Answer -First @('A', 'B') -Second @('B', 'C') -Policy 'safest'
Assert-Equal (($r.Letters) -join '') 'B' 'L1/resolve/safest-intersect'
Assert-Equal $r.Note 'conflict-flagged' 'L1/resolve/safest-note'
$r = Resolve-Answer -First @('A') -Second @('B') -Policy 'safest'
Assert-Equal (($r.Letters) -join '') 'A' 'L1/resolve/safest-empty-fallback'
$r = Resolve-Answer -First @('A') -Second @('B') -Policy 'ai'
Assert-Equal $r.Note 'needs-agent' 'L1/resolve/ai-note'
$r = Resolve-Answer -First @('A') -Second @('B') -Policy 'searched'
Assert-Equal $r.Note 'conflict-searched' 'L1/resolve/searched-note'

$item = [pscustomobject]@{ No = 3; Type = '多选题'; Stem = '题干'; A = '甲'; B = '乙'; C = ''; D = '' }
Assert-Equal (Build-QuestionText -Question $item) "3. (多选题) 题干`nA 甲`nB 乙" 'L1/build/full'
Assert-Equal (Build-StemOnly -Question $item) '3. (多选题) 题干' 'L1/build/stem'

$batch = @(Build-BatchQuestionText -Questions @($item, $item) -ChunkSize 10)
Assert-Equal $batch.Count 1 'L1/batch/chunks'
$parsed = Parse-BatchAnswer -Text "12 ABC`n解析：随便`n13 A`n14" -ExpectedNos @(12, 13, 14)
Assert-Equal (($parsed['12']) -join '') 'ABC' 'L1/batch/parse-12'
Assert-Equal (($parsed['13']) -join '') 'A' 'L1/batch/parse-13'
Assert-True -Condition (-not $parsed.ContainsKey('14')) -Name 'L1/batch/parse-14-empty'

# ============ Plan ============
$p = New-SelectionPlan -Kind 'radio' -Current 'B' -Want 'A'
Assert-Equal (($p.Clicks) -join '') 'A' 'L1/plan/radio-switch'
Assert-True -Condition $p.NeedFix -Name 'L1/plan/radio-needfix'
$p = New-SelectionPlan -Kind 'radio' -Current 'A' -Want 'A'
Assert-Equal $p.Clicks.Count 0 'L1/plan/radio-already'
$p = New-SelectionPlan -Kind 'checkbox' -Current 'AB' -Want 'AC'
Assert-Equal (($p.Clicks | Sort-Object) -join '') 'BC' 'L1/plan/checkbox-diff'
Assert-Equal (($p.Clicks) -join '') 'CB' 'L1/plan/checkbox-click-order'
Assert-Equal (Invoke-FakeClicks -Kind 'checkbox' -State 'AB' -Clicks $p.Clicks) 'AC' 'L1/plan/checkbox-converges'
$p = New-SelectionPlan -Kind 'checkbox' -Current '' -Want 'ABD'
Assert-Equal (($p.Clicks) -join '') 'ABD' 'L1/plan/checkbox-all'
$p = New-SelectionPlan -Kind 'radio' -Current 'A' -Want ''
Assert-Equal $p.Reason 'no-answer' 'L1/plan/no-answer'

Assert-Equal (Invoke-FakeClicks -Kind 'radio' -State 'B' -Clicks @('A')) 'A' 'L1/fake/radio'
Assert-Equal (Invoke-FakeClicks -Kind 'checkbox' -State 'AB' -Clicks @('B')) 'A' 'L1/fake/checkbox-off'
Assert-Equal (Invoke-FakeClicks -Kind 'checkbox' -State 'AB' -Clicks @('C')) 'ABC' 'L1/fake/checkbox-on'

Assert-True -Condition (Test-PlanDone -Kind 'radio' -State 'A' -Want 'A') -Name 'L1/done/radio-true'
Assert-True -Condition (-not (Test-PlanDone -Kind 'checkbox' -State 'A' -Want 'AB')) -Name 'L1/done/checkbox-false'

$d = Get-LetterDiff -Current 'AB' -Want 'AC'
Assert-Equal (($d.Add) -join '') 'C' 'L1/diff/add'
Assert-Equal (($d.Drop) -join '') 'B' 'L1/diff/drop'
Assert-True -Condition (-not $d.Exact) -Name 'L1/diff/not-exact'

# ============ Probe ============
$rect = [pscustomobject]@{ X = 410; Y = 53; Width = 1285; Height = 73 }
$cp = Get-ClickPoint -Rect $rect
Assert-Equal $cp.X 464 'L1/probe/click-x'
Assert-InRange $cp.Y 89 90 'L1/probe/click-y'
$mb = Get-MarkerBounds -Rect $rect
Assert-Equal $mb.X 448 'L1/probe/marker-x'
Assert-Equal $mb.Width 36 'L1/probe/marker-w'
Assert-True -Condition (Test-PointInRect -Point $cp -Rect $mb) -Name 'L1/probe/click-in-marker'

Assert-Throws -Block { Get-ClickPoint -Rect ([pscustomobject]@{ X = [double]::NaN; Y = 0; Width = 10; Height = 10 }) } `
    -Name 'L1/probe/nan-throws' -MessageLike 'probe-invalid-rect'
Assert-Throws -Block { Get-SampleRect -Rect $rect -ScreenWidth 100 -ScreenHeight 100 } `
    -Name 'L1/probe/offscreen-throws' -MessageLike 'probe-out-of-screen'

$blue = @(1..10 | ForEach-Object { [pscustomobject]@{ R = 20; B = 200 } })
$white = @(1..10 | ForEach-Object { [pscustomobject]@{ R = 250; B = 250 } })
Assert-Equal (Get-BlueFraction -Samples $blue) 1.0 'L1/probe/blue-all'
Assert-Equal (Get-BlueFraction -Samples $white) 0.0 'L1/probe/blue-none'
Assert-Equal (Test-MarkerHit -Fraction 0.77) 'on' 'L1/probe/hit-on'
Assert-Equal (Test-MarkerHit -Fraction 0.05) 'off' 'L1/probe/hit-off'
Assert-Equal (Test-MarkerHit -Fraction 0.30) 'unknown' 'L1/probe/hit-unknown'

# ============ Page ============
Assert-Equal (Get-PageKind -RadioCount 4 -CheckCount 0) 'exam' 'L1/page/kind-exam'
Assert-Equal (Get-PageKind -RadioCount 1 -CheckCount 1) 'work' 'L1/page/kind-work'
Assert-Equal (Get-PageKind -RadioCount 2 -CheckCount 2 -Threshold 4) 'exam' 'L1/page/kind-threshold'

$nodes = @(
    [pscustomobject]@{ type = 'RadioButton'; name = 'A 选项一选择'; x = 410; y = 100; w = 1285; h = 73 }
    [pscustomobject]@{ type = 'RadioButton'; name = 'B 选项二选择'; x = 410; y = 175; w = 1285; h = 73 }
    [pscustomobject]@{ type = 'RadioButton'; name = 'A对选择'; x = 410; y = 400; w = 1285; h = 73 }
    [pscustomobject]@{ type = 'RadioButton'; name = 'B错选择'; x = 410; y = 475; w = 1285; h = 73 }
    [pscustomobject]@{ type = 'CheckBox'; name = 'A 多选一选择'; x = 410; y = 700; w = 1285; h = 73 }
    [pscustomobject]@{ type = 'CheckBox'; name = 'B 多选二选择'; x = 410; y = 775; w = 1285; h = 73 }
    [pscustomobject]@{ type = 'Text'; name = '无关文本'; x = 0; y = 0; w = 10; h = 10 }
)
$rows = @(Get-OptionRows -Nodes $nodes)
Assert-Equal $rows.Count 6 'L1/page/rows'
$rg = @(Group-OptionRows -Rows @($rows | Where-Object { $_.Type -eq 'RadioButton' }))
Assert-Equal $rg.Count 2 'L1/page/radio-groups'
Assert-True -Condition (Test-JudgeGroup -Group $rg[1]) -Name 'L1/page/judge-detect'
Assert-True -Condition (-not (Test-JudgeGroup -Group $rg[0])) -Name 'L1/page/judge-reject'

$page = Get-QuestionFromPage -Nodes $nodes
Assert-Equal $page.Kind 'exam' 'L1/page/whole-kind'
Assert-Equal $page.Questions.Count 3 'L1/page/whole-count'
Assert-Equal ((@($page.Questions) | ForEach-Object { $_.Type }) -join ',') '单选题,多选题,判断题' 'L1/page/order'
Assert-Equal $page.Questions[2].Type '判断题' 'L1/page/order-judge-last'

# ============ Ledger ============
$tmp = Join-Path $env:TEMP ("wqr_l1_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$led = Join-Path $tmp 'ledger.jsonl'
$r1 = New-LedgerRow -No 1 -Type '单选题' -Searched 'A' -Final 'A' -Applied $true -Exact $true -State 'done' -Ms 100
$r2 = New-LedgerRow -No 2 -Type '判断题' -Searched 'B' -Final 'B' -State 'failed'
$r3 = New-LedgerRow -No 1 -Type '单选题' -Searched 'A' -Final 'B' -State 'done' -Note 'manual'
Add-LedgerRow -Path $led -Row $r1 | Out-Null
Add-LedgerRow -Path $led -Row $r2 | Out-Null
Add-LedgerRow -Path $led -Row $r3 | Out-Null
$rows2 = @(Read-Ledger -Path $led)
Assert-Equal $rows2.Count 3 'L1/ledger/append-lines'
$merged = @(Merge-LedgerRows -Rows $rows2)
Assert-Equal $merged.Count 2 'L1/ledger/merge-count'
Assert-Equal $merged[0].final 'B' 'L1/ledger/last-wins'
Assert-True -Condition (Test-LedgerExactlyOnce -Rows $rows2 -ExpectedNos @(1, 2)) -Name 'L1/ledger/exactly-once'
Assert-Equal ((Get-ResumeTargets -Targets @(1, 2, 3) -Rows $rows2) -join ',') '2,3' 'L1/ledger/resume'
$md = ConvertTo-LedgerMarkdown -Rows $rows2 -Meta @{ stamp = '2026-12-07'; mode = 'auto'; review = 'on'; policy = 'safest'; retry = 1; state = '正常结束'; total = 2 }
Assert-True -Condition ($md -match '\| 题号 \|') -Name 'L1/ledger/markdown-header'
Assert-Equal ([regex]::Matches($md, '(?m)^\| \d+ \|').Count) 2 'L1/ledger/markdown-rows'
Assert-Equal ((@(Read-Ledger -Path $led)).Count) ((@(Read-Ledger -Path $led)).Count) 'L1/ledger/idempotent-read'
Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue

# status 往返
$stPath = Join-Path $env:TEMP ("wqr_l1_status_" + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.json')
Save-Status -Path $stPath -Status ([pscustomobject]@{ phase = 'running'; total = 27; done = 12; current = 13; elapsed = 95; state = 'working' })
$st = Read-Status -Path $stPath
Assert-Equal $st.current 13 'L1/status/roundtrip'
Assert-Equal (Get-ProgressText -Status $st) '12/27 · 第13题 · 01:35' 'L1/status/progress-text'
Remove-Item -Force $stPath -ErrorAction SilentlyContinue

# ============ io/Control（BUG-14 停止时延）============
Import-Module (Join-Path $Root 'src\io\Control.psm1') -Force

$flag = Join-Path $env:TEMP ("wqr_stop_" + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.flag')
$sentinel = "$flag.sentinel"
Clear-StopFlag $flag
Set-StopFlag $flag
$flat = Wait-StopFlag -Path $flag -IntervalMs 50 -TimeoutMs 1000
Assert-True -Condition ($flat.Stopped -and $flat.Ms -le 250) -Name 'L1/control/stop-latency' -Detail "already-set 检出 $($flat.Ms)ms"

Clear-StopFlag $flag
$job = Start-Job -ScriptBlock {
    param($f, $s)
    while (-not (Test-Path -LiteralPath $s)) { Start-Sleep -Milliseconds 15 }
    Set-Content -LiteralPath $f -Value (Get-Date -Format 'o')
} -ArgumentList $flag, $sentinel
Start-Sleep -Milliseconds 900
$sw = [Diagnostics.Stopwatch]::StartNew()
New-Item -ItemType File -Path $sentinel -Force | Out-Null
$late = Wait-StopFlag -Path $flag -IntervalMs 50 -TimeoutMs 3000
$elapsed = [int]$sw.ElapsedMilliseconds
Remove-Job -Job $job -Force -ErrorAction SilentlyContinue
Remove-Item -Force $sentinel -ErrorAction SilentlyContinue
Assert-True -Condition ($late.Stopped -and $elapsed -le 300) -Name 'L1/control/stop-latency-live' -Detail "信号到检出 ${elapsed}ms（上限 300ms）"
Clear-StopFlag $flag

# ============ Select（选题）/ 等待判据 ============
Import-Module (Join-Path $Root 'src\engine\Select.psm1') -Force

$bd = @(
    (New-StateRow -No 1 -Type '单选题' -Letters '')
    (New-StateRow -No 2 -Type '单选题' -Letters 'A')
    (New-StateRow -No 3 -Type '判断题' -Letters '')
    (New-StateRow -No 4 -Type '多选题' -Letters 'AB')
)
Assert-Equal ((Select-Targets -State $bd -Mode auto) -join ',') '1,3' 'L1/select/auto'
Assert-Equal ((Select-Targets -State $bd -Mode list -Q '2, 5, x') -join ',') '2' 'L1/select/list-filtered-to-sheet'
Assert-Equal ((Select-Targets -State $bd -Mode type -Types '判断题') -join ',') '3' 'L1/select/type'
Assert-Equal ((Select-Targets -State $bd -Mode type -Types '多选题' -IncludeAnswered) -join ',') '4' 'L1/select/type-include-answered'
Assert-Equal ((Select-Targets -State $bd -Mode list -Q '3,3,1') -join ',') '1,3' 'L1/select/dedup-sorted'
Assert-Equal ((Select-Targets -State @() -Mode auto).Count) 0 'L1/select/empty'

$v = Test-AnswerArrived -PreviousLength 100 -CurrentLength 100 -StableCount 1 -MarkBefore 0 -MarkAfter 1 -ElapsedMs 500 -WaitMs 45000 -MinStable 2
Assert-True -Condition ($v.Done -and -not $v.TimedOut) -Name 'L1/wait/arrived' -Detail ($v | ConvertTo-Json -Compress)
$v = Test-AnswerArrived -PreviousLength 100 -CurrentLength 100 -StableCount 0 -MarkBefore 0 -MarkAfter 1 -ElapsedMs 300 -WaitMs 45000 -MinStable 2
Assert-True -Condition (-not $v.Done) -Name 'L1/wait/not-enough-stable'
$v = Test-AnswerArrived -PreviousLength 1 -CurrentLength 2 -StableCount 5 -MarkBefore 0 -MarkAfter 1 -ElapsedMs 300 -WaitMs 45000 -MinStable 2
Assert-True -Condition ((-not $v.Done) -and $v.Stable -eq 0) -Name 'L1/wait/length-changed-resets'
$v = Test-AnswerArrived -PreviousLength 100 -CurrentLength 100 -StableCount 9 -MarkBefore 3 -MarkAfter 3 -ElapsedMs 300 -WaitMs 45000 -MinStable 2
Assert-True -Condition (-not $v.Done) -Name 'L1/wait/no-new-marker'
$v = Test-AnswerArrived -ElapsedMs 45000 -WaitMs 45000
Assert-True -Condition ($v.TimedOut -and $v.Done) -Name 'L1/wait/timeout'

Assert-Equal (Get-MarkerCount -Text '答案是：A' -Pattern '答案') 1 'L1/marker/count'
Assert-Equal (Get-MarkerCount -Text '' -Pattern '答案') 0 'L1/marker/empty'

# ============ io/Screen：越界必须 unknown（BUG-20 / R16）============
Import-Module (Join-Path $Root 'src\io\Screen.psm1') -Force

$offRects = @([pscustomobject]@{ X = 410; Y = 5346; Width = 1285; Height = 73 })
$offStates = @(Get-OptionStates -Rects $offRects -ScreenWidth 2560 -ScreenHeight 1600)
Assert-Equal $offStates.Count 1 'L1/screen/offscreen-count'
Assert-Equal $offStates[0].Hit 'unknown' 'L1/screen/offscreen-unknown'
Assert-Equal $offStates[0].Fraction -1 'L1/screen/offscreen-fraction'
Assert-Equal $offStates[0].Reason 'offscreen' 'L1/screen/offscreen-reason'

$edgeRects = @([pscustomobject]@{ X = 410; Y = 1750; Width = 1285; Height = 73 })
$edgeStates = @(Get-OptionStates -Rects $edgeRects -ScreenWidth 2560 -ScreenHeight 1600)
Assert-Equal $edgeStates[0].Hit 'unknown' 'L1/screen/below-fold-unknown'

Test-Layer 'L1'