<#
  batch.ps1 —— 批量调度器的**薄壳**。
  真正的调度逻辑搬进了 host.ps1（常驻宿主）：一张卷子只起一次进程。
  这里只负责：参数兼容、指示器启停、断点续跑的目标计算、退出码透传。

  与旧版的关键差别：
    旧：每题 Start-Process pwsh + Add-Type  => 实测 1007ms/题的仪式费
    新：整卷一次进程                        => 663ms/卷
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
    [string]$TabMatch = '',
    [int]$Hwnd = 0,
    [string]$FlagPath = (Join-Path $env:TEMP 'xhs_stop.flag'),
    [string]$SessionDir = '',
    [string]$HostScript = (Join-Path $PSScriptRoot 'host.ps1'),
    [string]$Guard = (Join-Path $PSScriptRoot 'hud.ps1'),
    [string]$CachePath = (Join-Path $PSScriptRoot '..\runs\paper.cache.json'),
    [int]$Port = 9876,
    [int]$TimeoutSec = 45,
    [switch]$Replay,
    [string]$Fixture = '',
    [string]$Answers = 'A'
)

$ErrorActionPreference = 'Continue'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

if (-not (Test-Path -LiteralPath $HostScript)) { throw "找不到宿主脚本: $HostScript" }

# ---- job 文件里的会话目录优先 ----
$jobDir = ''
if ($Job -and (Test-Path -LiteralPath $Job)) {
    try {
        $j = Get-Content -LiteralPath $Job -Raw -Encoding utf8 | ConvertFrom-Json
        if ($j.sessionDir) { $jobDir = [string]$j.sessionDir }
    } catch { }
}
if (-not $SessionDir) {
    if ($jobDir) { $SessionDir = $jobDir }
    else { $SessionDir = Join-Path $PSScriptRoot "..\runs\session_$(Get-Date -Format 'yyyyMMdd_HHmmss')" }
}
if (-not (Test-Path -LiteralPath $SessionDir)) { New-Item -ItemType Directory -Force -Path $SessionDir | Out-Null }

$StatusFile = Join-Path $SessionDir 'status.json'
$LedgerFile = Join-Path $SessionDir 'ledger.jsonl'
$PendingFile = Join-Path $SessionDir 'pending.json'

Remove-Item -LiteralPath $FlagPath -Force -ErrorAction SilentlyContinue

# ---- 断点续跑：读台账算出还没完成的题 ----
if ($Resume) {
    Import-Module (Join-Path $PSScriptRoot 'engine\Ledger.psm1') -Force
    $rows = @(Read-Ledger -Path $LedgerFile)
    if ($rows.Count -eq 0) {
        '没有可续跑的台账，按全新一轮执行。'
    } else {
        $finished = @($rows | Where-Object { $_.state -in @('done', 'conflict-flagged') } | ForEach-Object { [int]$_.no } | Sort-Object -Unique)
        Import-Module (Join-Path $PSScriptRoot 'engine\Page.psm1') -Force
        $stateRaw = & $HostScript -Mode state -Json -SessionDir $SessionDir -Source $(if ($Replay) { 'replay' } else { 'live' }) -Fixture $Fixture -CachePath $CachePath 2>&1
        $allNos = @()
        try {
            $allNos = @(($stateRaw | Where-Object { $_ -match '^\s*[\{\[]' } | Out-String | ConvertFrom-Json) | ForEach-Object { [int]$_.no })
        } catch { }
        if ($allNos.Count -gt 0) {
            $Mode = 'list'
            $Q = (@($allNos | Where-Object { $finished -notcontains $_ }) -join ',')
            "续跑：已完成 $($finished.Count) 题，本轮 $Q"
        }
    }
}

# ---- 指示器 ----
$guardProc = $null
if (-not $NoGuard -and (Test-Path -LiteralPath $Guard)) {
    $guardArgs = @('-NoProfile', '-STA', '-File', $Guard, '-FlagPath', $FlagPath, '-Port', $Port, '-StatusFile', $StatusFile)
    try { $guardProc = Start-Process pwsh -ArgumentList $guardArgs -PassThru } catch { }
    Start-Sleep -Milliseconds 1200
}

$hostArgs = @(
    '-Mode', 'run',
    '-Source', $(if ($Replay) { 'replay' } else { 'live' }),
    '-SelectMode', $Mode,
    '-Q', $Q,
    '-Types', $Types,
    '-Review', $Review,
    '-OnUncertain', $OnUncertain,
    '-Retry', $Retry,
    '-TimeoutSec', $TimeoutSec,
    '-SessionDir', $SessionDir,
    '-FlagPath', $FlagPath,
    '-CachePath', $CachePath,
    '-Answers', $Answers
)
if ($Job) { $hostArgs += @('-Job', $Job) }
if ($DryRun) { $hostArgs += '-DryRun' }
if ($IncludeAnswered) { $hostArgs += '-IncludeAnswered' }
if ($Fixture) { $hostArgs += @('-Fixture', $Fixture) }
if ($TabMatch) { $hostArgs += @('-TabMatch', $TabMatch) }
if ($Hwnd -ne 0) { $hostArgs += @('-Hwnd', [string]$Hwnd) }

$code = 0
try {
    & pwsh -NoProfile -File $HostScript @hostArgs
    $code = $LASTEXITCODE
} finally {
    try { Invoke-RestMethod -Uri "http://127.0.0.1:$Port/stop" -TimeoutSec 2 | Out-Null } catch { }
    if ($guardProc -and -not $guardProc.HasExited) {
        Start-Sleep -Milliseconds 500
        try { $guardProc.Kill() } catch { }
    }
    Remove-Item -LiteralPath $FlagPath -Force -ErrorAction SilentlyContinue
}

""
"台账：$(Join-Path $SessionDir 'ledger.md')"
if (Test-Path -LiteralPath $PendingFile) { "待裁决：$PendingFile" }
exit $code