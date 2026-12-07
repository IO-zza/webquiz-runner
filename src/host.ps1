<#
  host.ps1 —— 常驻宿主：一张卷子只起一次进程、只编译一次 P/Invoke。

  这是「快 100 倍」的主结构变化：
    旧结构 每题 = Start-Process(344ms) + Add-Type(319ms) + 固定睡眠(1.2-2s)
    新结构 整卷 = 一次进程 + 一次编译 + 事件/条件等待

  两种数据源：
    -Source live    真实浏览器（UIA 快照 + 鼠标点击 + 像素采样）
    -Source replay  录制夹具（同一套 engine/Page 代码，点击用状态机模拟）
  replay 的存在不是为了好看：它让「整卷流程」可以离线跑基准与回归。
#>
param(
    [ValidateSet('run', 'paper', 'state', 'apply')][string]$Mode = 'run',
    [string]$Job = '',
    [ValidateSet('auto', 'list', 'type')][string]$SelectMode = 'auto',
    [string]$Q = '',
    [string]$Types = '',
    [ValidateSet('on', 'off')][string]$Review = 'on',
    [ValidateSet('searched', 'ai', 'safest')][string]$OnUncertain = 'safest',
    [int]$Retry = 1,
    [int]$TimeoutSec = 45,
    [switch]$DryRun,
    [switch]$IncludeAnswered,
    [ValidateSet('live', 'replay')][string]$Source = 'live',
    [string]$Fixture = '',
    [string]$Answers = 'A',
    [string]$AnswersFile = '',
    [string]$TabMatch = '',
    [int]$Hwnd = 0,
    [string]$SessionDir = '',
    [string]$FlagPath = (Join-Path $env:TEMP 'xhs_stop.flag'),
    [string]$CachePath = (Join-Path $PSScriptRoot '..\runs\paper.cache.json'),
    [string]$Hint = '请输入你想问的',
    [switch]$LegacyCopy,
    [switch]$Json
)

$ErrorActionPreference = 'Continue'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$engineDir = Join-Path $PSScriptRoot 'engine'
$ioDir = Join-Path $PSScriptRoot 'io'
Import-Module (Join-Path $engineDir 'Paper.psm1') -Force
Import-Module (Join-Path $engineDir 'Answer.psm1') -Force
Import-Module (Join-Path $engineDir 'Plan.psm1') -Force
Import-Module (Join-Path $engineDir 'Page.psm1') -Force
Import-Module (Join-Path $engineDir 'Probe.psm1') -Force
Import-Module (Join-Path $engineDir 'Ledger.psm1') -Force
Import-Module (Join-Path $engineDir 'Select.psm1') -Force
Import-Module (Join-Path $ioDir 'Control.psm1') -Force

# ---- job 文件覆盖参数 ----
if ($Job) {
    if (-not (Test-Path -LiteralPath $Job)) { throw "找不到 job 文件: $Job" }
    $j = Get-Content -LiteralPath $Job -Raw -Encoding utf8 | ConvertFrom-Json
    if ($j.mode) { $SelectMode = $j.mode }
    if ($j.questions) { $Q = (@($j.questions) -join ',') }
    if ($j.types) { $Types = (@($j.types) -join ',') }
    if ($j.review) {
        if ($null -ne $j.review.enabled) { $Review = if ($j.review.enabled) { 'on' } else { 'off' } }
        if ($j.review.onUncertain) { $OnUncertain = $j.review.onUncertain }
    }
    if ($null -ne $j.retry) { $Retry = [int]$j.retry }
    if ($null -ne $j.timeoutSec) { $TimeoutSec = [int]$j.timeoutSec }
    if ($null -ne $j.dryRun) { $DryRun = [bool]$j.dryRun }
}

if (-not $SessionDir) { $SessionDir = Join-Path $PSScriptRoot "..\runs\session_$(Get-Date -Format 'yyyyMMdd_HHmmss')" }
if (-not (Test-Path -LiteralPath $SessionDir)) { New-Item -ItemType Directory -Force -Path $SessionDir | Out-Null }
$StatusFile = Join-Path $SessionDir 'status.json'
$LedgerFile = Join-Path $SessionDir 'ledger.jsonl'
$LedgerMd = Join-Path $SessionDir 'ledger.md'
$PendingFile = Join-Path $SessionDir 'pending.json'

# ---- 页面上下文 ----
$script:Doc = $null
$script:Root = $null
$script:Handle = [IntPtr]::Zero
$script:ScreenW = 0
$script:ScreenH = 0
$script:FakeState = @{}
$script:AnswerMap = @{}

if ($AnswersFile -and (Test-Path -LiteralPath $AnswersFile)) {
    $raw = Get-Content -LiteralPath $AnswersFile -Raw -Encoding utf8 | ConvertFrom-Json
    foreach ($p in $raw.PSObject.Properties) { $script:AnswerMap[[string]$p.Name] = [string]$p.Value }
}

function Initialize-ReplayPage {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "找不到回放夹具: $Path" }
    $nodes = @(Get-Content -LiteralPath $Path -Raw -Encoding utf8 | ConvertFrom-Json)
    $page = Get-QuestionFromPage -Nodes $nodes
    return [pscustomobject]@{
        Source    = 'replay'
        Kind      = $page.Kind
        Nodes     = $nodes
        Questions = $page.Questions
        Radios    = $page.Radios
        Checks    = $page.Checks
    }
}

function Initialize-LivePage {
    # io 模块按需加载：replay 模式完全不碰 UIA / GDI，测试才不会依赖浏览器
    foreach ($m in @('Uia', 'Input', 'Screen', 'Assistant')) {
        Import-Module (Join-Path $ioDir "$m.psm1") -Force
    }
    $handle = Get-BrowserHandle -Hwnd $Hwnd
    $root = Get-UiaRoot -Handle $handle
    if ($TabMatch) {
        $matched = Select-TargetTab -Root $root -Match $TabMatch
        if (-not $matched) {
            # 绝不「猜」当前页：指定了标签却没匹配上，就在错误的页面上乱点的风险太高
            $curDoc = try { (Get-UiaDocument -Root $root).Current.Name } catch { '未知' }
            throw ("找不到标题含 '$TabMatch' 的标签页（当前活动页：$curDoc）。请确认页面已打开，或换一个能唯一匹配的标题关键字。")
        }
        Write-Host ("[tab] 已锁定：{0}" -f $matched)
    }
    $doc = Get-UiaDocument -Root $root
    $nodes = @(Get-UiaSnapshot -Document $doc)
    $page = Get-QuestionFromPage -Nodes $nodes
    $script:Doc = $doc
    $script:Root = $root
    $script:Handle = $handle
    $vs = Get-VirtualScreenSize
    $script:ScreenW = $vs.Width
    $script:ScreenH = $vs.Height
    return [pscustomobject]@{
        Source    = 'live'
        Kind      = $page.Kind
        Nodes     = $nodes
        Questions = $page.Questions
        Radios    = $page.Radios
        Checks    = $page.Checks
    }
}

function Get-PageContext {
    if ($Source -eq 'replay') {
        if (-not $Fixture) { throw '-Source replay 需要 -Fixture <录制文件>' }
        return Initialize-ReplayPage -Path $Fixture
    }
    return Initialize-LivePage
}

function Get-PaperTextLive {
    param([switch]$ForceClipboard)
    if (-not $ForceClipboard) {
        $t = Get-DocumentText -Document $script:Doc
        if ($t -and $t.Length -gt 40) { return [pscustomobject]@{ Text = $t; Via = 'textpattern' } }
    }
    Invoke-Activate -Handle $script:Handle
    Start-Sleep -Milliseconds 120
    $script:Doc.SetFocus()
    Start-Sleep -Milliseconds 100
    Invoke-KeyCombo -Combo 'select-all'
    Start-Sleep -Milliseconds 90
    Invoke-KeyCombo -Combo 'copy'
    Start-Sleep -Milliseconds 220
    $t = Get-Clipboard -Raw
    # 清掉 Ctrl+A 的高亮，否则像素采样会把整页误判为「已选中」（BUG-02）
    Invoke-KeyTap -Key 'right'
    Start-Sleep -Milliseconds 120
    return [pscustomobject]@{ Text = $t; Via = 'clipboard' }
}

function Get-ReplayAnswer {
    param([Parameter(Mandatory)][int]$No)
    if ($script:AnswerMap.ContainsKey([string]$No)) { return [string]$script:AnswerMap[[string]$No] }
    return [string]$Answers
}

function Get-RowRect($Row) {
    [pscustomobject]@{ X = [int]$Row.X; Y = [int]$Row.Y; Width = [int]$Row.W; Height = [int]$Row.H }
}

function Get-QuestionState {
    # 当前已选字母集合。live=像素采样；replay=内存状态机
    param([Parameter(Mandatory)]$Question)
    if ($Source -eq 'replay') {
        $key = [string]$Question.No
        if (-not $script:FakeState.ContainsKey($key)) { return '' }
        return [string]$script:FakeState[$key]
    }
    $rects = @($Question.Group | ForEach-Object { Get-RowRect $_ })
    $states = @(Get-OptionStates -Rects $rects -ScreenWidth $script:ScreenW -ScreenHeight $script:ScreenH)
    $on = @()
    $unknown = 0
    for ($i = 0; $i -lt $rects.Count; $i++) {
        if ($states[$i].Hit -eq 'on') { $on += $Question.Group[$i].Letter }
        elseif ($states[$i].Hit -eq 'unknown') {
            $unknown++
            Write-Host ("[警告] Q{0}{1} 采样不可判定：{2}" -f $Question.No, $Question.Group[$i].Letter, $states[$i].Reason)
        }
    }
    # 任一选项读不出来就整题标 ?：宁可报「不可读」，也不能把「没看到」说成「未选中」（R16）
    if ($unknown -gt 0) { return '?' }
    return (($on | Sort-Object) -join '')
}

function Invoke-ApplyPlan {
    param([Parameter(Mandatory)]$Question, [Parameter(Mandatory)]$Plan)
    $kind = if ($Question.IsCheck) { 'checkbox' } else { 'radio' }
    if ($Source -eq 'replay') {
        $before = ''
        $key = [string]$Question.No
        if ($script:FakeState.ContainsKey($key)) { $before = [string]$script:FakeState[$key] }
        $after = Invoke-FakeClicks -Kind $kind -State $before -Clicks $Plan.Clicks
        $script:FakeState[$key] = $after
        return [pscustomobject]@{ Clicks = $Plan.Clicks.Count; State = $after }
    }
    $points = New-Object System.Collections.Generic.List[object]
    foreach ($letter in $Plan.Clicks) {
        $row = @($Question.Group | Where-Object { $_.Letter -eq $letter }) | Select-Object -First 1
        if (-not $row) { continue }
        if ($row.El) {
            $sc = $null
            if ($row.El.TryGetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern, [ref]$sc)) {
                try { $sc.ScrollIntoView() } catch { }
            }
            Start-Sleep -Milliseconds 180
        }
        $rect = Get-RowRect $row
        $null = Get-SampleRect -Rect $rect -ScreenWidth $script:ScreenW -ScreenHeight $script:ScreenH
        $points.Add((Get-ClickPoint -Rect $rect))
    }
    $n = Invoke-ClickBatch -Points $points.ToArray() -GapMs 60
    Start-Sleep -Milliseconds 120
    return [pscustomobject]@{ Clicks = $n; State = (Get-QuestionState -Question $Question) }
}

# ==================== 主流程 ====================
$page = Get-PageContext
$questions = @($page.Questions)

if ($Mode -eq 'paper') {
    $textInfo = if ($Source -eq 'replay') {
        $cacheFixture = Join-Path $PSScriptRoot '..\tests\fixtures\paper\paper-27q.cache.json'
        if (-not (Test-Path -LiteralPath $cacheFixture)) { throw '回放模式找不到题库夹具' }
        $c = Get-Content -LiteralPath $cacheFixture -Raw -Encoding utf8 | ConvertFrom-Json
        [pscustomobject]@{ Text = (($c.questions | ForEach-Object { "$($_.No). ($($_.Type)) $($_.Stem)" }) -join "`n"); Via = 'fixture' }
    } else { Get-PaperTextLive -ForceClipboard:$LegacyCopy }

    $parsed = @(Parse-Paper -Raw $textInfo.Text)
    $fp = Get-PaperFingerprint -Questions $parsed
    $cache = Read-PaperCache -Path $CachePath
    $hit = Test-PaperCacheHit -Cache $cache -Questions $parsed
    if (-not $hit -and $parsed.Count -gt 0 -and $Source -eq 'live') {
        $null = Write-PaperCache -Path $CachePath -Questions $parsed -Fingerprint $fp
    }
    if ($Json) {
        [pscustomobject]@{ source = $Source; via = $textInfo.Via; cacheHit = $hit; fingerprint = $fp; count = $parsed.Count; questions = $parsed } |
            ConvertTo-Json -Depth 6
        return
    }
    "取题方式: $($textInfo.Via)  指纹: $fp  缓存命中: $hit  题数: $($parsed.Count)"
    foreach ($item in $parsed) {
        "[{0}] ({1}) {2}" -f ([string]$item.No).PadLeft(2), $item.Type, $item.Stem
        foreach ($k in 'A', 'B', 'C', 'D') { if ($item.$k) { "      $k. $($item.$k)" } }
    }
    return
}

if ($Mode -eq 'state') {
    $rows = foreach ($quest in $questions) {
        $letters = Get-QuestionState -Question $quest
        $opts = ($quest.Group | ForEach-Object { "$($_.Letter).$($_.Body)" }) -join ' | '
        New-StateRow -No $quest.No -Type $quest.Type -Letters $letters -Options $opts
    }
    $rows = @($rows)
    if ($Json) { $rows | ConvertTo-Json -Depth 4; return }
    foreach ($r in $rows) {
        $mark = if ($r.letters -eq '?') { '[?]' } elseif ($r.answered) { '[' + $r.letters + ']' } else { '[未答]' }
        $line = $r.options
        if ($line.Length -gt 58) { $line = $line.Substring(0, 58) + '…' }
        "{0,2} {1} {2} {3}" -f $r.no, $r.type, $mark, $line
    }
    return
}

if ($Mode -eq 'apply') {
    $want = @([regex]::Matches($Q, '[A-D]') | ForEach-Object { $_.Value.ToUpper() })
    $no = 0
    $m = [regex]::Match($Q, '\d+')
    if ($m.Success) { $no = [int]$m.Value } else { throw '用法: -Mode apply -Q "<题号><字母>"，例如 -Q "3AB"' }
    $target = @($questions | Where-Object { $_.No -eq $no }) | Select-Object -First 1
    if (-not $target) { throw "页面上找不到第 $no 题" }
    if ($Source -eq 'live') {
        $viewTarget = Scroll-QuestionIntoView -Document $script:Doc -No $no -ScreenHeight $script:ScreenH
        if ($viewTarget) { $target = $viewTarget } else { throw "第 $no 题无法滚动到视口内" }
    }
    $kind = if ($target.IsCheck) { 'checkbox' } else { 'radio' }
    $current = Get-QuestionState -Question $target
    $plan = New-SelectionPlan -Kind $kind -Current $current -Want (($want | Sort-Object -Unique) -join '')
    $res = Invoke-ApplyPlan -Question $target -Plan $plan
    "第 $no 题 已选 $($res.State)（点击 $($res.Clicks) 次）  目标 $(($want | Sort-Object -Unique) -join '')"
    return
}

# ---------------- Mode run ----------------
$stateRows = @(foreach ($quest in $questions) {
        New-StateRow -No $quest.No -Type $quest.Type -Letters (Get-QuestionState -Question $quest) -Options ''
    })
$targets = @(Select-Targets -State $stateRows -Mode $SelectMode -Q $Q -Types $Types -IncludeAnswered:$IncludeAnswered)
if ($targets.Count -eq 0) {
    Save-Status -Path $StatusFile -Status ([pscustomobject]@{ phase = 'done'; total = 0; done = 0; current = 0; elapsed = 0; state = 'empty' })
    '没有需要处理的题目。'
    return
}

$started = Get-Date
$rows = New-Object System.Collections.ArrayList
$pending = New-Object System.Collections.ArrayList
$aborted = $false
$needsAgent = $false
$doneCount = 0

foreach ($no in $targets) {
    if (Test-StopFlag -Path $FlagPath) { $aborted = $true; break }
    $quest = @($questions | Where-Object { $_.No -eq $no }) | Select-Object -First 1
    if (-not $quest) { continue }

    Save-Status -Path $StatusFile -Status ([pscustomobject]@{
            phase = 'running'; total = $targets.Count; done = $doneCount; current = $no
            elapsed = [int]((Get-Date) - $started).TotalSeconds; state = 'working'
        })

    # 先把这一题滚进视口：之后的几何与采样才是新的（旧实现拿滚动前的矩形采样，采到屏幕外黑像素）
    if ($Source -eq 'live') {
        $viewQuest = Scroll-QuestionIntoView -Document $script:Doc -No $no -ScreenHeight $script:ScreenH
        if ($viewQuest) { $quest = $viewQuest } else { Write-Host ("[警告] 第 $no 题滚动就位失败，按当前几何继续") }
    }

    $attempt = 0
    $row = $null
    $lastError = ''
    while ($attempt -le $Retry) {
        $attempt++
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $first = if ($Source -eq 'replay') {
                [pscustomobject]@{ Letters = @((Get-ReplayAnswer -No $no).ToCharArray() | ForEach-Object { [string]$_ }); Ms = 1 }
            } else {
                Send-QuestionToAssistant -Root $script:Root -Document $script:Doc `
                    -Question (Build-QuestionText -Question $quest) -TimeoutSec $TimeoutSec -Hint $Hint
            }
            $second = @()
            if ($Review -eq 'on') {
                $second = if ($Source -eq 'replay') {
                    @((Get-ReplayAnswer -No $no).ToCharArray() | ForEach-Object { [string]$_ })
                } else {
                    (@(Send-QuestionToAssistant -Root $script:Root -Document $script:Doc `
                                -Question (Build-StemOnly -Question $quest) -TimeoutSec $TimeoutSec -Hint $Hint).Letters)
                }
            }
            $decision = Resolve-Answer -First $first.Letters -Second $second -Policy $OnUncertain

            if ($decision.Note -eq 'needs-agent') {
                $row = New-LedgerRow -No $quest.No -Type $quest.Type -Stem $quest.Stem `
                    -Searched ($decision.Letters -join '') -Second ($second -join '') -Final '' `
                    -Confidence $decision.Confidence -Note $decision.Note -State 'pending' -Ms $sw.ElapsedMilliseconds
                break
            }

            $current = Get-QuestionState -Question $quest
            $kind = if ($quest.IsCheck) { 'checkbox' } else { 'radio' }
            $plan = New-SelectionPlan -Kind $kind -Current $current -Want ($decision.Letters -join '')

            $appliedState = $current
            $clickCount = 0
            if (-not $DryRun -and $plan.Clicks.Count -gt 0) {
                $res = Invoke-ApplyPlan -Question $quest -Plan $plan
                $appliedState = $res.State
                $clickCount = $res.Clicks
            }
            $exact = Test-PlanDone -Kind $kind -State $appliedState -Want ($decision.Letters -join '')

            $row = New-LedgerRow -No $quest.No -Type $quest.Type -Stem $quest.Stem `
                -Searched ($first.Letters -join '') -Second ($second -join '') `
                -Final ($decision.Letters -join '') -Confidence $decision.Confidence -Note $decision.Note `
                -Applied ((-not $DryRun) -and $clickCount -gt 0) -Exact $exact -Ms $sw.ElapsedMilliseconds `
                -State $(if ($decision.Note -eq 'conflict-flagged') { 'conflict-flagged' } else { 'done' })
            break
        } catch {
            $lastError = $_.Exception.Message
            $row = $null
        }
    }

    if (-not $row) {
        $row = New-LedgerRow -No $quest.No -Type $quest.Type -Stem $quest.Stem -Note 'failed' -State 'failed' -ErrorText $lastError
    }
    Add-LedgerRow -Path $LedgerFile -Row $row | Out-Null
    [void]$rows.Add($row)
    $doneCount++

    if ($row.state -eq 'pending') {
        [void]$pending.Add([pscustomobject]@{ no = $quest.No; stem = $quest.Stem; searched = $row.searched; second = $row.second })
        $needsAgent = $true
        break
    }
    $flag = if ($row.state -eq 'conflict-flagged') { ' ⚠冲突' } elseif ($row.state -eq 'failed') { ' ✗失败' } else { '' }
    if (-not $Json) {
        "[{0,2}] {1,-4} {2,-4} {3,-6} {4}{5}" -f $row.no, $row.type, $row.final, $row.confidence, $row.state, $flag
    }
}

$elapsed = [int]((Get-Date) - $started).TotalSeconds
$finalState = if ($aborted) { 'aborted' } elseif ($needsAgent) { 'needs-agent' } else { 'done' }
Save-Status -Path $StatusFile -Status ([pscustomobject]@{
        phase = 'finished'; total = $targets.Count; done = $doneCount
        current = 0; elapsed = $elapsed; state = $finalState
    })
if ($pending.Count -gt 0) { $pending | ConvertTo-Json -Depth 4 | Out-File -LiteralPath $PendingFile -Encoding utf8 }

$md = ConvertTo-LedgerMarkdown -Rows $rows.ToArray() -Meta @{
    stamp = (Get-Date -Format 'yyyy-MM-dd HH:mm'); mode = $SelectMode; review = $Review
    policy = $OnUncertain; retry = $Retry; state = $finalState; total = $targets.Count
}
$md | Out-File -LiteralPath $LedgerMd -Encoding utf8

""
"==== 汇总 ===="
"完成 $($doneCount)/$($targets.Count) ｜ 耗时 ${elapsed}s ｜ 状态 $finalState"
"台账: $LedgerMd"

if ($needsAgent) { exit 2 }
if ($aborted) { exit 3 }
exit 0