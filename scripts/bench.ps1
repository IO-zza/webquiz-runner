<#
  引擎切片吞吐基准。
  口径（见 docs/plans 第 3.1 节）：
    engine_ms = 我们自己的活：解析 + 分组 + 计划 + 台账
    tax_ms    = 每道题都被收一次的仪式费：进程启动 + Add-Type 编译
  这两个量分开记，因为它们能被优化的方式完全不同。
#>
param(
    [ValidateSet('engine', 'tax', 'host', 'all')][string]$Mode = 'all',
    [int]$Iterations = 200,
    [string]$Root = (Split-Path $PSScriptRoot -Parent),
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

Import-Module (Join-Path $Root 'src\engine\Paper.psm1') -Force
Import-Module (Join-Path $Root 'src\engine\Plan.psm1') -Force
Import-Module (Join-Path $Root 'src\engine\Page.psm1') -Force
Import-Module (Join-Path $Root 'src\engine\Ledger.psm1') -Force

$cache = Get-Content -LiteralPath (Join-Path $Root 'tests\fixtures\paper\paper-27q.cache.json') -Raw -Encoding utf8 | ConvertFrom-Json
$qs = @($cache.questions | Sort-Object { [int]$_.No })
$nodes = @(Get-Content -LiteralPath (Join-Path $Root 'tests\fixtures\uia\exam-page-27q.json') -Raw -Encoding utf8 | ConvertFrom-Json)

function Render-PaperText {
    param([object[]]$Questions)
    $sb = New-Object System.Text.StringBuilder
    foreach ($q in $Questions) {
        [void]$sb.AppendLine("$($q.No). ($($q.Type)) $($q.Stem)")
        foreach ($L in 'A', 'B', 'C', 'D') { if ($q.$L) { [void]$sb.AppendLine("$L. $($q.$L)") } }
        [void]$sb.AppendLine('')
    }
    return $sb.ToString()
}

$paperText = Render-PaperText -Questions $qs
$result = [ordered]@{ stamp = (Get-Date -Format 'o'); machine = $env:COMPUTERNAME; ps = $PSVersionTable.PSVersion.ToString() }

# ---------------- tax：进程启动 + Add-Type ----------------
if ($Mode -in @('tax', 'all')) {
    $spawn = @()
    for ($i = 0; $i -lt 5; $i++) {
        $spawn += (Measure-Command { & pwsh -NoProfile -NonInteractive -Command 'exit 0' }).TotalMilliseconds
    }
    $spawnMed = [int](($spawn | Sort-Object)[2])

    $cs = @'
using System; using System.Runtime.InteropServices;
public class BenchKb { [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte s, uint f, UIntPtr e); }
'@
    $addTypeMs = [int](Measure-Command { Add-Type -TypeDefinition $cs -ErrorAction SilentlyContinue }).TotalMilliseconds
    $result.spawn_ms_median = $spawnMed
    $result.addtype_ms = $addTypeMs
    # 旧结构每题一个进程：1 次启动 + 1 次 Add-Type 编译（二次取样在进程内完成，不额外起进程）
    $result.tax_ms_per_question = $spawnMed + $addTypeMs
}

# ---------------- engine：纯函数切片 ----------------
if ($Mode -in @('engine', 'all')) {
    # 解析（27 题整卷）
    $sw = [Diagnostics.Stopwatch]::StartNew()
    for ($i = 0; $i -lt $Iterations; $i++) { $null = Parse-Paper -Raw $paperText }
    $sw.Stop()
    $parseMs = $sw.Elapsed.TotalMilliseconds / $Iterations

    # 分组 + 题意识别（真实 324 节点）
    $sw.Restart()
    for ($i = 0; $i -lt $Iterations; $i++) { $null = Get-QuestionFromPage -Nodes $nodes }
    $page = Get-QuestionFromPage -Nodes $nodes
    $sw.Stop()
    $groupMs = $sw.Elapsed.TotalMilliseconds / $Iterations

    # 计划 + 收敛（27 题）
    $sw.Restart()
    for ($i = 0; $i -lt $Iterations; $i++) {
        foreach ($q in $page.Questions) {
            $kind = if ($q.IsCheck) { 'checkbox' } else { 'radio' }
            $want = if ($q.IsCheck) { 'AC' } else { 'B' }
            $p = New-SelectionPlan -Kind $kind -Current '' -Want $want
            $null = Invoke-FakeClicks -Kind $kind -State '' -Clicks $p.Clicks
        }
    }
    $sw.Stop()
    $planMs = $sw.Elapsed.TotalMilliseconds / $Iterations

    # 台账（27 行写 + 读 + 合并）
    $tmp = Join-Path $env:TEMP ("wqr_bench_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $led = Join-Path $tmp 'ledger.jsonl'
    $sw.Restart()
    for ($i = 0; $i -lt $Iterations; $i++) {
        Remove-Item -LiteralPath $led -Force -ErrorAction SilentlyContinue
        foreach ($q in $qs) { Add-LedgerRow -Path $led -Row (New-LedgerRow -No $q.No -Final 'A' -State 'done') | Out-Null }
        $null = Merge-LedgerRows -Rows @(Read-Ledger -Path $led)
    }
    $sw.Stop()
    $ledgerMs = $sw.Elapsed.TotalMilliseconds / $Iterations
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue

    $perQuestion = ($parseMs + $groupMs + $planMs + $ledgerMs) / [Math]::Max(1, $qs.Count)
    $result.parse_ms = [Math]::Round($parseMs, 3)
    $result.group_ms = [Math]::Round($groupMs, 3)
    $result.plan_ms = [Math]::Round($planMs, 3)
    $result.ledger_ms = [Math]::Round($ledgerMs, 3)
    $result.engine_ms_per_question = [Math]::Round($perQuestion, 4)
    $result.iterations = $Iterations
    $result.paper_questions = $qs.Count
}

# ---------------- host：整卷一次进程（常驻宿主）----------------
if ($Mode -in @('host', 'all')) {
    $fixture = Join-Path $Root 'tests\fixtures\uia\exam-page-27q.json'
    $hostScript = Join-Path $Root 'src\host.ps1'
    if ((Test-Path $fixture) -and (Test-Path $hostScript)) {
        $times = @()
        for ($i = 0; $i -lt 3; $i++) {
            $sess = Join-Path $env:TEMP ("wqr_benchhost_" + $i + "_" + [guid]::NewGuid().ToString('N').Substring(0, 6))
            $flag = Join-Path $env:TEMP ("wqr_benchhost_" + $i + ".flag")
            $swH = [Diagnostics.Stopwatch]::StartNew()
            $null = & pwsh -NoProfile -File $hostScript -Mode run -Source replay -Fixture $fixture `
                -SessionDir $sess -SelectMode auto -Review on -Answers 'A' -FlagPath $flag 2>&1
            $swH.Stop()
            $times += $swH.Elapsed.TotalMilliseconds
            Remove-Item -Recurse -Force $sess -ErrorAction SilentlyContinue
            Remove-Item -Force $flag -ErrorAction SilentlyContinue
        }
        $median = ($times | Sort-Object)[1]
        $result.host_paper_ms = [int]$median
        $result.host_ms_per_question = [Math]::Round($median / [Math]::Max(1, $qs.Count), 2)
        if ($result.Contains('spawn_ms_median')) {
            $result.host_ms_per_question_excl_spawn = [Math]::Round(($median - $result.spawn_ms_median) / [Math]::Max(1, $qs.Count), 2)
        }
        $result.host_runs_ms = @($times | ForEach-Object { [int]$_ })
    }
}

if ($Json) { [pscustomobject]$result | ConvertTo-Json -Depth 4; return }

Write-Host ''
Write-Host '== 基准 ==' -ForegroundColor Cyan
if ($result.Contains('spawn_ms_median')) {
    Write-Host ("  pwsh 进程启动         {0,8} ms" -f $result.spawn_ms_median)
    Write-Host ("  Add-Type 内联 C# 编译  {0,8} ms" -f $result.addtype_ms)
    Write-Host ("  旧结构每题仪式费       {0,8} ms" -f $result.tax_ms_per_question) -ForegroundColor Yellow
}
if ($result.Contains('engine_ms_per_question')) {
    Write-Host ("  Parse-Paper（整卷 27题）{0,8} ms" -f $result.parse_ms)
    Write-Host ("  UIA 树分组（324 节点） {0,8} ms" -f $result.group_ms)
    Write-Host ("  计划+收敛（27 题）     {0,8} ms" -f $result.plan_ms)
    Write-Host ("  台账 写+读+合并（27）  {0,8} ms" -f $result.ledger_ms)
    Write-Host ("  => engine_ms/题        {0,8} ms" -f $result.engine_ms_per_question) -ForegroundColor Green
}
if ($result.Contains('host_paper_ms')) {
    Write-Host ("  宿主整卷（27 题，含一次进程）{0,4} ms   => {1} ms/题" -f $result.host_paper_ms, $result.host_ms_per_question) -ForegroundColor Green
    if ($result.Contains('host_ms_per_question_excl_spawn')) {
        Write-Host ("  宿主整卷（扣除进程启动）        {0,7} ms/题" -f $result.host_ms_per_question_excl_spawn)
    }
    Write-Host ("  三次取样                      " + (($result.host_runs_ms | ForEach-Object { "${_}" }) -join ' / ') + " ms")
}
Write-Host ''

$outDir = Join-Path $Root 'runs\baseline'
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
$out = Join-Path $outDir 'baseline.json'
[pscustomobject]$result | ConvertTo-Json -Depth 4 | Out-File -LiteralPath $out -Encoding utf8
Write-Host "已写入 $out" -ForegroundColor DarkGray