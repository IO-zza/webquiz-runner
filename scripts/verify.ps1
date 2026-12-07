<#
  一条命令跑完离线测试：L0 静态 -> L1 单测 -> L2 属性 -> L3 回放 -> L4 差分。
  目标：<10 秒、零浏览器、退出码即结论。
#>
param(
    [ValidateSet('all', 'L0', 'L1', 'L2', 'L3', 'L4')][string]$Layer = 'all',
    [string]$Root = (Split-Path $PSScriptRoot -Parent)
)

$ErrorActionPreference = 'Continue'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$map = [ordered]@{
    'L0' = @{ Name = '静态属性'; File = 'tests\L0-static.ps1' }
    'L1' = @{ Name = '纯函数单测'; File = 'tests\L1-unit.ps1' }
    'L2' = @{ Name = '属性测试'; File = 'tests\L2-props.ps1' }
    'L3' = @{ Name = '录制回放'; File = 'tests\L3-replay.ps1' }
    'L4' = @{ Name = '差分对拍'; File = 'tests\L4-diff.ps1' }
    'L6' = @{ Name = '宿主集成'; File = 'tests\L6-host.ps1' }
}

$targets = if ($Layer -eq 'all') { @($map.Keys) } else { @($Layer) }
$rows = @()
$totalFail = 0
$swAll = [Diagnostics.Stopwatch]::StartNew()

foreach ($key in $targets) {
    $spec = $map[$key]
    $path = Join-Path $Root $spec.File
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $out = & pwsh -NoProfile -NonInteractive -File $path -Root $Root *>&1 | Out-String
    $code = $LASTEXITCODE
    $sw.Stop()

    $pass = 0; $fail = 0
    if ($out -match 'RESULT\s+(\w+)\s+pass=(\d+)\s+fail=(\d+)') {
        $pass = [int]$Matches[2]; $fail = [int]$Matches[3]
    } else {
        $fail = 1
    }
    if ($fail -gt 0 -or $code -ne 0) {
        Write-Host ''
        Write-Host "----- $key $($spec.Name) 输出 -----" -ForegroundColor Yellow
        Write-Host $out
    }
    $totalFail += $fail
    $rows += [pscustomobject]@{
        Layer = $key; Name = $spec.Name; Pass = $pass; Fail = $fail
        Ms = [int]$sw.ElapsedMilliseconds; Exit = $code
    }
}

$swAll.Stop()
Write-Host ''
Write-Host '================ verify ================' -ForegroundColor Cyan
$rows | Format-Table -AutoSize Layer, Name, Pass, Fail, Ms, Exit | Out-String -Width 120 | Write-Host
$totalPass = ($rows | Measure-Object Pass -Sum).Sum
if ($totalFail -eq 0) {
    Write-Host ("VERIFY PASS  assertions={0} 总耗时={1}ms" -f $totalPass, [int]$swAll.ElapsedMilliseconds) -ForegroundColor Green
    exit 0
}
Write-Host ("VERIFY FAIL  assertions={0} 失败={1} 总耗时={2}ms" -f $totalPass, $totalFail, [int]$swAll.ElapsedMilliseconds) -ForegroundColor Red
exit 1