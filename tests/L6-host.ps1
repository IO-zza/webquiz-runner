<#
  L6 宿主集成：真的把 host.ps1 跑起来（replay 源），验证「整卷一次进程」这条路径。
  这一层是唯一会起子进程的测试；它证明的不是纯函数对不对，而是**接线**对不对：
  参数透传、选题、台账落盘、状态文件、退出码。
#>
param([string]$Root = (Split-Path $PSScriptRoot -Parent))

. (Join-Path $PSScriptRoot 'lib\harness.ps1')

Write-Host '== L6 宿主集成（replay）==' -ForegroundColor Cyan

function Get-JsonBlock {
    # 子进程输出里混着模块警告与中文说明，按「第一个 [ 或 { 到最后一个 ] 或 }」截取
    param([AllowEmptyString()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $startArr = $Text.IndexOf('[')
    $startObj = $Text.IndexOf('{')
    $start = if ($startArr -ge 0 -and ($startObj -lt 0 -or $startArr -lt $startObj)) { $startArr } else { $startObj }
    if ($start -lt 0) { return '' }
    $endArr = $Text.LastIndexOf(']')
    $endObj = $Text.LastIndexOf('}')
    $end = [Math]::Max($endArr, $endObj)
    if ($end -le $start) { return '' }
    return $Text.Substring($start, $end - $start + 1)
}

$hostScript = Join-Path $Root 'src\host.ps1'
$fixture = Join-Path $Root 'tests\fixtures\uia\exam-page-27q.json'
Assert-True -Condition (Test-Path $hostScript) -Name 'L6/host-exists' -Detail $hostScript
Assert-True -Condition (Test-Path $fixture) -Name 'L6/fixture-exists' -Detail $fixture

$session = Join-Path $env:TEMP ("wqr_l6_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$flag = Join-Path $session 'stop.flag'

# ---- state：27 题全部未答 ----
$sw = [Diagnostics.Stopwatch]::StartNew()
$json = & pwsh -NoProfile -File $hostScript -Mode state -Json -Source replay -Fixture $fixture -SessionDir $session 2>&1 | Out-String
$sw.Stop()
$stateRows = @()
try { $stateRows = @((Get-JsonBlock -Text $json) | ConvertFrom-Json) } catch { }
Assert-Equal $stateRows.Count 27 'L6/state-count'
Assert-Equal (@($stateRows | Where-Object { $_.answered }).Count) 0 'L6/state-fresh-all-unanswered'
Assert-True -Condition ($sw.ElapsedMilliseconds -lt 8000) -Name 'L6/state-latency' -Detail "$($sw.ElapsedMilliseconds)ms"

# ---- run：整卷落答案（replay 用状态机点击）----
$sw.Restart()
$runOut = & pwsh -NoProfile -File $hostScript -Mode run -Source replay -Fixture $fixture `
    -SessionDir $session -SelectMode auto -Review on -Answers 'B' -FlagPath $flag 2>&1 | Out-String
$runCode = $LASTEXITCODE
$sw.Stop()
Assert-Equal $runCode 0 'L6/run-exit-code'
Assert-True -Condition ($runOut -match '完成 27/27') -Name 'L6/run-completed-all' -Detail (($runOut -split "`r?`n" | Select-Object -Last 6) -join ' / ')

$ledger = Join-Path $session 'ledger.jsonl'
Assert-True -Condition (Test-Path $ledger) -Name 'L6/ledger-written'
$rows = @(Get-Content -LiteralPath $ledger -Encoding utf8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
Assert-Equal $rows.Count 27 'L6/ledger-lines'
Assert-Equal (@($rows | Where-Object { $_.final -eq 'B' }).Count) 27 'L6/ledger-all-B'
Assert-Equal (@($rows | Where-Object { $_.exact -eq $true }).Count) 27 'L6/ledger-all-exact'

$status = Get-Content -LiteralPath (Join-Path $session 'status.json') -Raw -Encoding utf8 | ConvertFrom-Json
Assert-Equal $status.state 'done' 'L6/status-final'
Assert-Equal $status.total 27 'L6/status-total'

$md = Get-Content -LiteralPath (Join-Path $session 'ledger.md') -Raw -Encoding utf8
Assert-Equal ([regex]::Matches($md, '(?m)^\| \d+ \|').Count) 27 'L6/markdown-rows'

# ---- 停止信号：写 flag 后必须拿到 3 ----
$flag2 = Join-Path $session 'stop2.flag'
Set-Content -LiteralPath $flag2 -Value 'x'
$stopOut = & pwsh -NoProfile -File $hostScript -Mode run -Source replay -Fixture $fixture `
    -SessionDir (Join-Path $session 'run2') -SelectMode auto -Review off -Answers 'A' -FlagPath $flag2 2>&1 | Out-String
$stopCode = $LASTEXITCODE
Assert-Equal $stopCode 3 'L6/stop-flag-exit-3'

# ---- 指定题号 ----
$oneSession = Join-Path $session 'run3'
$oneOut = & pwsh -NoProfile -File $hostScript -Mode run -Source replay -Fixture $fixture `
    -SessionDir $oneSession -SelectMode list -Q '3,7' -Review off -Answers 'A' -FlagPath (Join-Path $session 'none.flag') 2>&1 | Out-String
Assert-Equal $LASTEXITCODE 0 'L6/list-exit-code'
$oneRows = @(Get-Content -LiteralPath (Join-Path $oneSession 'ledger.jsonl') -Encoding utf8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
Assert-Equal (($oneRows | ForEach-Object { $_.no } | Sort-Object) -join ',') '3,7' 'L6/list-targets'

# ---- DryRun 不得落答案 ----
$drySession = Join-Path $session 'run4'
$null = & pwsh -NoProfile -File $hostScript -Mode run -Source replay -Fixture $fixture `
    -SessionDir $drySession -SelectMode list -Q '1' -Review off -Answers 'A' -DryRun -FlagPath (Join-Path $session 'none2.flag') 2>&1
$dryRow = @(Get-Content -LiteralPath (Join-Path $drySession 'ledger.jsonl') -Encoding utf8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })[0]
Assert-Equal $dryRow.final 'A' 'L6/dry-run-has-answer'
Assert-Equal $dryRow.applied $false 'L6/dry-run-not-applied'

Remove-Item -Recurse -Force $session -ErrorAction SilentlyContinue

Test-Layer 'L6'