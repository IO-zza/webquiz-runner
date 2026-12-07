<#
.SYNOPSIS
    作业答题 —— 批量调度器。
    选题（全部未答 / 指定题号 / 按题型）→ 逐题执行 → 复核 → 台账 → 进度 → 停止响应。

.EXAMPLE
    .\runner.ps1 -Mode auto
    .\runner.ps1 -Mode list -Q 12,13 -Review on -OnUncertain safest
    .\runner.ps1 -Mode type -Types 判断题 -DryRun
    .\runner.ps1 -Job job.json
#>
param(
    [string]$Job = '',
    [ValidateSet('auto', 'list', 'type')][string]$Mode = 'auto',
    [string]$Q = '',
    [string]$Types = '',
    [ValidateSet('on', 'off')][string]$Review = 'on',
    [ValidateSet('searched', 'ai', 'safest')][string]$OnUncertain = 'safest',
    [int]$Retry = 1,
    [switch]$DryRun,
    [switch]$NoGuard,
    [switch]$Resume,
    [switch]$IncludeAnswered,
    [string]$FlagPath = (Join-Path $env:TEMP 'xhs_stop.flag'),
    [string]$SessionDir = '',
    [string]$Xhs = (Join-Path $PSScriptRoot 'quiz.ps1'),
    [string]$Guard = (Join-Path $PSScriptRoot 'hud.ps1'),
    [int]$Port = 9876,
    [int]$TimeoutSec = 45
)

$ErrorActionPreference = 'Continue'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

# ---- job 文件覆盖参数 ----
if ($Job) {
    if (-not (Test-Path $Job)) { throw "找不到 job 文件: $Job" }
    $j = Get-Content $Job -Raw -Encoding utf8 | ConvertFrom-Json
    if ($j.mode) { $Mode = $j.mode }
    if ($j.questions) { $Q = (@($j.questions) -join ',') }
    if ($j.types) { $Types = (@($j.types) -join ',') }
    if ($j.review) {
        if ($null -ne $j.review.enabled) { $Review = if ($j.review.enabled) { 'on' } else { 'off' } }
        if ($j.review.onUncertain) { $OnUncertain = $j.review.onUncertain }
    }
    if ($null -ne $j.retry) { $Retry = [int]$j.retry }
    if ($null -ne $j.timeoutSec) { $TimeoutSec = [int]$j.timeoutSec }
    if ($j.guard -and $null -ne $j.guard.glow) { $NoGuard = -not [bool]$j.guard.glow }
}

if (-not $SessionDir) { $SessionDir = Join-Path $PSScriptRoot "..\runs\session_$(Get-Date -Format 'yyyyMMdd_HHmmss')" }
if (-not (Test-Path $SessionDir)) { New-Item -ItemType Directory -Force -Path $SessionDir | Out-Null }
$StatusFile = Join-Path $SessionDir 'status.json'
$LedgerFile = Join-Path $SessionDir 'ledger.jsonl'
$LedgerMd = Join-Path $SessionDir 'ledger.md'
$PendingFile = Join-Path $SessionDir 'pending.json'
$ProgressFile = Join-Path $SessionDir 'progress.txt'

if (Test-Path $FlagPath) { Remove-Item $FlagPath -Force -ErrorAction SilentlyContinue }

function Save-Status($obj) {
    $obj | ConvertTo-Json -Depth 4 | Out-File -Encoding utf8 $StatusFile
}

function Add-Ledger($row) {
    ($row | ConvertTo-Json -Depth 6 -Compress) | Add-Content -Path $LedgerFile -Encoding utf8
}

$script:started = Get-Date
$script:rows = @()

# ---- 选题 ----
$stateRaw = & $Xhs state -Json 2>&1
try { $state = @($stateRaw | ConvertFrom-Json) }
catch { throw ("读取答题卡失败：" + (($stateRaw | Out-String) -replace "`r?`n", ' ')) }

$targets = @()
switch ($Mode) {
    'auto' { $targets = @($state | Where-Object { -not $_.answered } | ForEach-Object { $_.no }) }
    'list' {
        $targets = @($Q -split "[,\s]+" | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
    }
    'type' {
        $wantTypes = @($Types -split "[,\s]+" | Where-Object { $_ })
        $targets = @($state | Where-Object { $_.type -and ($wantTypes -contains $_.type) -and ($IncludeAnswered -or -not $_.answered) } | ForEach-Object { $_.no })
    }
}
$targets = @($targets | Sort-Object -Unique)
if ($targets.Count -eq 0) {
    "没有需要处理的题目（模式=$Mode）。"
    Save-Status ([pscustomobject]@{ phase = 'done'; total = 0; done = 0; current = 0; state = 'empty' })
    return
}

"模式=$Mode  复核=$Review  冲突策略=$OnUncertain  重试=$Retry  题目: $($targets -join ', ')"
"台账目录: $SessionDir"

# ---- 指示器 ----
$guardProc = $null
if (-not $NoGuard) {
    $guardArgs = @('-NoProfile', '-STA', '-File', $Guard, '-FlagPath', $FlagPath, '-Port', $Port, '-StatusFile', $StatusFile)
    $guardProc = Start-Process pwsh -ArgumentList $guardArgs -PassThru
    Start-Sleep -Milliseconds 1500
}

$total = $targets.Count
$done = 0
$aborted = $false
$stoppedForAgent = $false
$pending = @()

try {
    foreach ($n in $targets) {
        if (Test-Path $FlagPath) { $aborted = $true; break }

        $done++
        $elapsed = [int]((Get-Date) - $script:started).TotalSeconds
        Save-Status ([pscustomobject]@{
                phase = 'running'; total = $total; done = ($done - 1); current = $n
                elapsed = $elapsed; state = 'working'
            })

        $attempt = 0
        $result = $null
        $lastErr = ''
        while ($attempt -le $Retry) {
            $attempt++
            $outFile = Join-Path $env:TEMP "xhs_run_${n}_$attempt.json"
            $procArgs = @('-NoProfile', '-File', $Xhs, 'run', '-Q', $n, '-Json',
                '-Review', $Review, '-OnUncertain', $OnUncertain, '-TimeoutSec', $TimeoutSec)
            if ($DryRun) { $procArgs += '-DryRun' }

            $p = Start-Process pwsh -ArgumentList $procArgs -PassThru -NoNewWindow -RedirectStandardOutput $outFile
            $killed = $false
            while (-not $p.HasExited) {
                if (Test-Path $FlagPath) { try { $p.Kill() } catch { }; $killed = $true; break }
                Start-Sleep -Milliseconds 250
            }
            if ($killed) { $aborted = $true; break }

            $raw = if (Test-Path $outFile) { Get-Content $outFile -Raw -Encoding utf8 } else { '' }
            try {
                $clean = $raw
                $a = $raw.IndexOf('{')
                $b = $raw.LastIndexOf('}')
                if ($a -ge 0 -and $b -gt $a) { $clean = $raw.Substring($a, $b - $a + 1) }
                $result = $clean | ConvertFrom-Json
            } catch {
                $lastErr = '解析输出失败：' + ($raw -replace "`r?`n", ' ' ).Substring(0, [Math]::Min(160, $raw.Length))
                $result = $null
            }
            if ($result -and $result.final) { break }
        }

        if ($aborted) { break }

        if (-not $result -or -not $result.final) {
            $row = [pscustomobject]@{
                ts = (Get-Date -Format 'o'); no = $n; type = ''; stem = ''
                searched = ''; second = ''; final = ''; confidence = ''
                note = 'failed'; applied = $false; exact = $null
                ms = 0; state = 'failed'; error = $lastErr
            }
            Add-Ledger $row; $script:rows += $row
            Write-Host ("[失败] 第 $n 题：$lastErr")
            continue
        }

        $row = [pscustomobject]@{
            ts = (Get-Date -Format 'o'); no = $result.no; type = $result.type; stem = $result.stem
            searched = $result.searched; second = $result.second; final = $result.final
            confidence = $result.confidence; note = $result.note
            applied = $result.applied; exact = $result.exact; ms = $result.ms
            state = if ($result.note -eq 'needs-agent') { 'pending' } elseif ($result.note -eq 'conflict-flagged') { 'conflict-flagged' } else { 'done' }
            error = ''
        }
        Add-Ledger $row
        $script:rows += $row

        if ($row.state -eq 'pending') {
            $pending += [pscustomobject]@{ no = $n; stem = $result.stem; searched = $result.searched; second = $result.second }
            $stoppedForAgent = $true
            break
        }

        $flag = if ($row.state -eq 'conflict-flagged') { ' ⚠冲突已标红' } else { '' }
        Write-Host ("[完成] 第 {0,2} 题 {1,-4} {2,-3} {3}{4}  {5}ms" -f $row.no, $row.type, $row.final, $row.confidence, $flag, $row.ms)
    }
}
finally {
    $elapsed = [int]((Get-Date) - $script:started).TotalSeconds
    $state = if ($aborted) { 'aborted' } elseif ($stoppedForAgent) { 'needs-agent' } else { 'done' }
    Save-Status ([pscustomobject]@{
            phase = 'finished'; total = $total; done = @($script:rows | Where-Object { $_.applied }).Count
            current = 0; elapsed = $elapsed; state = $state
        })
    if ($pending.Count -gt 0) { $pending | ConvertTo-Json -Depth 4 | Out-File -Encoding utf8 $PendingFile }
    try { Invoke-RestMethod -Uri "http://127.0.0.1:$Port/stop" -TimeoutSec 2 | Out-Null } catch { }
    if ($guardProc -and -not $guardProc.HasExited) { Start-Sleep -Milliseconds 600; try { $guardProc.Kill() } catch { } }
    Remove-Item $FlagPath -Force -ErrorAction SilentlyContinue
}

# ---- 汇总 ----
$okRows = @($script:rows | Where-Object { $_.state -eq 'done' -or $_.state -eq 'conflict-flagged' })
$failRows = @($script:rows | Where-Object { $_.state -eq 'failed' })
$confRows = @($script:rows | Where-Object { $_.state -eq 'conflict-flagged' })

$md = @()
$md += "# 答题台账 $(Get-Date -Format 'yyyy-MM-dd HH:mm')"
$md += ""
$md += "模式：$Mode ｜ 复核：$Review ｜ 冲突策略：$OnUncertain ｜ 重试：$Retry"
$md += "完成：$($okRows.Count)/$total ｜ 失败：$($failRows.Count) ｜ 待确认：$($confRows.Count) ｜ 状态：$(if($aborted){'已停止'}elseif($stoppedForAgent){'等待裁决'}else{'正常结束'})"
$md += ""
$md += "| 题号 | 题型 | 助手 | 二次 | 最终 | 置信 | 状态 | 耗时 |"
$md += "|---|---|---|---|---|---|---|---|"
foreach ($r in $script:rows) {
    $md += ("| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7}ms |" -f $r.no, $r.type, $r.searched, $r.second, $r.final, $r.confidence, $r.state, $r.ms)
}
if ($confRows.Count -gt 0) {
    $md += ""
    $md += "## 待确认（冲突）"
    foreach ($r in $confRows) { $md += "- 第 $($r.no) 题：助手 $($r.searched) / 二次 $($r.second) → 已按 $($r.final) 落，建议复核" }
}
$md | Out-File -Encoding utf8 $LedgerMd

""
"==== 汇总 ===="
"完成 $($okRows.Count)/$total ｜ 失败 $($failRows.Count) ｜ 冲突待确认 $($confRows.Count)"
"状态: " + $(if ($aborted) { '已停止' } elseif ($stoppedForAgent) { '等待 agent 裁决（pending.json）' } else { '正常结束' })
"台账: $LedgerMd"

if ($stoppedForAgent) { exit 2 }
if ($aborted) { exit 3 }
exit 0