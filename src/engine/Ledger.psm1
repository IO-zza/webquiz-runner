<#
  Ledger —— 纯函数层（+ 最小文件写入）：台账、状态、断点续跑。
  这是 I4「exactly-once」的落点：无论重试、中断、人工裁决追加了多少行，
  读出来每题恰好一条（last-write-wins），目标集合与台账题号集合是单射。
  约束：只允许对传入路径做读写；不得碰 UIA / 进程 / 屏幕。
#>

function Get-DirectoryOrEmpty {
    # Split-Path 不接受 -LiteralPath；这里统一走 .NET，避免路径里带 [ ] 之类字符时炸掉
    param([Parameter(Mandatory)][string]$Path)
    try { return [System.IO.Path]::GetDirectoryName($Path) } catch { return '' }
}

function New-LedgerRow {
    param(
        [int]$No,
        [string]$Type = '',
        [string]$Stem = '',
        [string]$Searched = '',
        [string]$Second = '',
        [string]$Final = '',
        [string]$Confidence = '',
        [string]$Note = '',
        [bool]$Applied = $false,
        $Exact = $null,
        [int]$Ms = 0,
        [string]$State = 'done',
        [string]$ErrorText = '',
        [string]$Ts = ''
    )
    if (-not $Ts) { $Ts = (Get-Date -Format 'o') }
    [pscustomobject]@{
        ts = $Ts; no = $No; type = $Type; stem = $Stem
        searched = $Searched; second = $Second; final = $Final
        confidence = $Confidence; note = $Note
        applied = $Applied; exact = $Exact; ms = $Ms
        state = $State; error = $ErrorText
    }
}

function Add-LedgerRow {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Row)
    $dir = Get-DirectoryOrEmpty -Path $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    ($Row | ConvertTo-Json -Depth 6 -Compress) | Add-Content -LiteralPath $Path -Encoding utf8
    return $Row
}

function Read-Ledger {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    $rows = New-Object System.Collections.ArrayList
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding utf8)) {
        if (-not $line -or -not $line.Trim()) { continue }
        try { [void]$rows.Add(($line | ConvertFrom-Json)) } catch { }
    }
    return $rows.ToArray()
}

function Merge-LedgerRows {
    # last-write-wins：同一个 no 只留最后一条；输出按 no 升序
    param([AllowEmptyCollection()][object[]]$Rows = @())
    $byNo = @{}
    foreach ($r in $Rows) {
        if ($null -eq $r.no) { continue }
        $byNo[[string]$r.no] = $r
    }
    $keys = @($byNo.Keys | Sort-Object { [int]$_ })
    return @($keys | ForEach-Object { $byNo[$_] })
}

function Test-LedgerExactlyOnce {
    # 观察层面的单射：合并后题号无重复，且 == 目标题号集合（若有给定）
    param(
        [AllowEmptyCollection()][object[]]$Rows = @(),
        [AllowEmptyCollection()][int[]]$ExpectedNos = @()
    )
    $merged = @(Merge-LedgerRows -Rows $Rows)
    $nos = @($merged | ForEach-Object { [int]$_.no })
    if (($nos | Sort-Object -Unique).Count -ne $nos.Count) { return $false }
    if ($ExpectedNos.Count -gt 0) {
        $a = ($nos | Sort-Object -Unique) -join ','
        $b = (@($ExpectedNos | Sort-Object -Unique)) -join ','
        if ($a -ne $b) { return $false }
    }
    return $true
}

function Get-ResumeTargets {
    param(
        [AllowEmptyCollection()][int[]]$Targets = @(),
        [AllowEmptyCollection()][object[]]$Rows = @(),
        [switch]$IncludeFailed
    )
    $done = @{}
    foreach ($r in (Merge-LedgerRows -Rows $Rows)) {
        $ok = ($r.state -in @('done', 'conflict-flagged'))
        if ($IncludeFailed) { $ok = $ok -or ($r.state -eq 'failed') }
        if ($ok) { $done[[string]$r.no] = $true }
    }
    return @($Targets | Where-Object { -not $done.ContainsKey([string]$_) })
}

function Save-Status {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Status)
    $dir = Get-DirectoryOrEmpty -Path $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $Status | ConvertTo-Json -Depth 5 | Out-File -LiteralPath $Path -Encoding utf8
}

function Read-Status {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return (Get-Content -LiteralPath $Path -Raw -Encoding utf8 | ConvertFrom-Json) } catch { return $null }
}

function Get-ProgressText {
    param($Status)
    if (-not $Status) { return '空闲' }
    $mm = [int][Math]::Floor([double]$Status.elapsed / 60.0); $ss = [int][Math]::Floor([double]$Status.elapsed % 60)
    return ("{0}/{1} · 第{2}题 · {3:00}:{4:00}" -f $Status.done, $Status.total, $Status.current, $mm, $ss)
}

function ConvertTo-LedgerMarkdown {
    param(
        [AllowEmptyCollection()][object[]]$Rows = @(),
        [hashtable]$Meta = @{}
    )
    $merged = @(Merge-LedgerRows -Rows $Rows)
    $ok = @($merged | Where-Object { $_.state -in @('done', 'conflict-flagged') })
    $fail = @($merged | Where-Object { $_.state -eq 'failed' })
    $conf = @($merged | Where-Object { $_.state -eq 'conflict-flagged' })
    $total = if ($Meta.total) { $Meta.total } else { $merged.Count }

    $md = New-Object System.Collections.ArrayList
    [void]$md.Add("# 答题台账 $($Meta.stamp)")
    [void]$md.Add('')
    [void]$md.Add("模式：$($Meta.mode) ｜ 复核：$($Meta.review) ｜ 冲突策略：$($Meta.policy) ｜ 重试：$($Meta.retry)")
    [void]$md.Add("完成：$($ok.Count)/$total ｜ 失败：$($fail.Count) ｜ 待确认：$($conf.Count) ｜ 状态：$($Meta.state)")
    [void]$md.Add('')
    [void]$md.Add('| 题号 | 题型 | 助手 | 二次 | 最终 | 置信 | 状态 | 耗时 |')
    [void]$md.Add('|---|---|---|---|---|---|---|---|')
    foreach ($r in $merged) {
        [void]$md.Add(("| {0} | {1} | {2} | {3} | {4} | {5} | {6} | {7}ms |" -f `
                    $r.no, $r.type, $r.searched, $r.second, $r.final, $r.confidence, $r.state, $r.ms))
    }
    if ($conf.Count -gt 0) {
        [void]$md.Add('')
        [void]$md.Add('## 待确认（冲突）')
        foreach ($r in $conf) {
            [void]$md.Add("- 第 $($r.no) 题：助手 $($r.searched) / 二次 $($r.second) → 已按 $($r.final) 落，建议复核")
        }
    }
    return ($md -join "`n")
}

Export-ModuleMember -Function New-LedgerRow, Add-LedgerRow, Read-Ledger, Merge-LedgerRows,
Test-LedgerExactlyOnce, Get-ResumeTargets, Save-Status, Read-Status, Get-ProgressText, ConvertTo-LedgerMarkdown