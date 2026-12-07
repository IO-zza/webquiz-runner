<#
  Answer —— 纯函数层：从助手回答文本里取答案、双取样裁决。
  约束：零 IO、零 UIA、零 sleep（tests/L0-static.ps1 强制）。
#>

$script:AnsRe = '(?:这道题的)?(?:正确)?答案(?:是|为)?\s*[：:]?\s*([A-D][A-D、,，和\s]*)'
$script:MarkPosRe = '(?:这道题的)?(?:正确)?答案(?:是|为)?\s*[：:]?'

function ConvertTo-LetterSet {
    param([AllowEmptyCollection()][AllowNull()][string[]]$Letters)
    if (-not $Letters) { return @() }
    return @($Letters | Where-Object { $_ } | ForEach-Object { $_.ToUpper() } |
            Where-Object { $_ -match '^[A-D]$' } | Sort-Object -Unique)
}

function Select-AnswerScope {
    # 只认本次提问之后的回答，避免抓到上一题的历史答案
    param(
        [AllowEmptyString()][AllowNull()][string]$Text,
        [AllowEmptyString()][AllowNull()][string]$Key,
        [int]$KeyLen = 16,
        [int]$FuzzyLen = 8
    )
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $k = (($Key -split "`r?`n")[0])
    if ($null -eq $k) { return $Text }
    $k = $k.Trim()
    if ($k.Length -gt $KeyLen) { $k = $k.Substring(0, $KeyLen) }
    if ($k.Length -eq 0) { return $Text }
    $pos = $Text.LastIndexOf($k)
    if ($pos -lt 0 -and $k.Length -gt $FuzzyLen) { $pos = $Text.LastIndexOf($k.Substring(0, $FuzzyLen)) }
    if ($pos -ge 0) { return $Text.Substring($pos) }
    return $Text
}

function Parse-AnswerLetters {
    # 取作用域内**最后一条**答案标记后面的字母串
    param(
        [AllowEmptyString()][AllowNull()][string]$Scope,
        [string]$Pattern = $script:AnsRe
    )
    if ([string]::IsNullOrEmpty($Scope)) { return @() }
    $hits = [regex]::Matches($Scope, $Pattern)
    if ($hits.Count -eq 0) { return @() }
    $raw = $hits[$hits.Count - 1].Groups[1].Value
    return @(ConvertTo-LetterSet -Letters @([regex]::Matches($raw, '[A-D]') | ForEach-Object { $_.Value }))
}

function Get-AnswerBlock {
    param(
        [AllowEmptyString()][AllowNull()][string]$Scope,
        [int]$MaxLen = 1200,
        [string]$Pattern = $script:MarkPosRe
    )
    if ([string]::IsNullOrEmpty($Scope)) { return '' }
    $m = [regex]::Match($Scope, $Pattern)
    if (-not $m.Success) { return '' }
    $len = [Math]::Min($MaxLen, $Scope.Length - $m.Index)
    if ($len -le 0) { return '' }
    return $Scope.Substring($m.Index, $len)
}

function Resolve-Answer {
    <#
      双取样裁决。律（tests/L2-props.ps1 穷举验证）：
        - 第二取样为空 => 单样本，不算冲突
        - safest 的结果必须 ⊆ 第一取样
        - 冲突判定对称
        - ai 策略永不落盘（Note = needs-agent）
    #>
    param(
        [AllowEmptyCollection()][AllowNull()][string[]]$First,
        [AllowEmptyCollection()][AllowNull()][string[]]$Second,
        [ValidateSet('searched', 'ai', 'safest')][string]$Policy = 'safest'
    )
    $s1 = @(ConvertTo-LetterSet -Letters $First)
    $s2 = @(ConvertTo-LetterSet -Letters $Second)
    $i1 = ($s1 -join '')
    $i2 = ($s2 -join '')

    if ($i2 -eq '') {
        return [pscustomobject]@{ Letters = $s1; Confidence = 'single'; Note = '' }
    }
    if ($i1 -ne '' -and $i1 -eq $i2) {
        return [pscustomobject]@{ Letters = $s1; Confidence = 'high'; Note = '' }
    }
    switch ($Policy) {
        'searched' { return [pscustomobject]@{ Letters = $s1; Confidence = 'split'; Note = 'conflict-searched' } }
        'safest' {
            $inter = @(ConvertTo-LetterSet -Letters @($s1 | Where-Object { $s2 -contains $_ }))
            if ($inter.Count -eq 0) { $inter = $s1 }
            return [pscustomobject]@{ Letters = $inter; Confidence = 'split'; Note = 'conflict-flagged' }
        }
        'ai' { return [pscustomobject]@{ Letters = $s1; Confidence = 'split'; Note = 'needs-agent' } }
    }
}

function Build-QuestionText {
    # 完整题（题干 + 选项），用于首次提问
    param([Parameter(Mandatory)]$Question)
    $parts = @("$($Question.No). ($($Question.Type)) $($Question.Stem)")
    foreach ($k in 'A', 'B', 'C', 'D') { if ($Question.$k) { $parts += "$k $($Question.$k)" } }
    return ($parts -join "`n")
}

function Build-StemOnly {
    # 只要题干，用于二次取样
    param([Parameter(Mandatory)]$Question)
    return "$($Question.No). ($($Question.Type)) $($Question.Stem)"
}

function Build-BatchQuestionText {
    # 整卷批问：一次贴 N 题，要求逐行只回 "题号 字母"
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Questions,
        [int]$ChunkSize = 10
    )
    $chunks = New-Object System.Collections.ArrayList
    $buf = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($q in $Questions) {
        [void]$buf.Add((Build-QuestionText -Question $q))
        $i++
        if ($buf.Count -ge $ChunkSize) { [void]$chunks.Add($buf.ToArray()); $buf.Clear() }
    }
    if ($buf.Count -gt 0) { [void]$chunks.Add($buf.ToArray()) }
    $out = foreach ($c in $chunks) {
        "请逐题作答，每题只输出一行，格式为「题号 字母」（多选连写，如 12 ABC），不要解释。`n`n" +
        (($c -join "`n`n")) + "`n`n输出："
    }
    return @($out)
}

function Parse-BatchAnswer {
    # 从批问回答里取 "题号 字母" 行；返回 No -> 字母集合
    param(
        [AllowEmptyString()][AllowNull()][string]$Text,
        [int[]]$ExpectedNos = @()
    )
    $map = @{}
    if ([string]::IsNullOrEmpty($Text)) { return $map }
    foreach ($m in [regex]::Matches($Text, '(?m)^\s*(\d{1,3})\s*[\.、:：\)]?\s*([A-D][A-D\s,，、]*)')) {
        $no = [int]$m.Groups[1].Value
        if ($ExpectedNos.Count -gt 0 -and -not ($ExpectedNos -contains $no)) { continue }
        $letters = @(ConvertTo-LetterSet -Letters @([regex]::Matches($m.Groups[2].Value, '[A-D]') | ForEach-Object { $_.Value }))
        if ($letters.Count -gt 0) { $map[[string]$no] = $letters }
    }
    return $map
}

function Get-MarkerCount {
    param(
        [AllowEmptyString()][AllowNull()][string]$Text,
        [string]$Pattern = $script:MarkPosRe
    )
    if ([string]::IsNullOrEmpty($Text)) { return 0 }
    return ([regex]::Matches($Text, $Pattern)).Count
}

function Test-AnswerArrived {
    <#
      轮询终止判据（纯函数，可单测）：
        - 出现新的答案标记，且文本长度连续 MinStable 次不变 => 完成
        - 超过 WaitMs => 超时（Done=true 但 TimedOut=true，交给上层判空）
      旧实现把这段判据写死在 while 循环里，只能靠「跑一遍悬停日志」验证。
    #>
    param(
        [int]$PreviousLength = -1,
        [int]$CurrentLength = 0,
        [int]$StableCount = 0,
        [int]$MarkBefore = 0,
        [int]$MarkAfter = 0,
        [int]$ElapsedMs = 0,
        [int]$WaitMs = 45000,
        [int]$MinStable = 2
    )
    if ($ElapsedMs -ge $WaitMs) {
        return [pscustomobject]@{ Done = $true; TimedOut = $true; Stable = $StableCount; Reason = 'timeout' }
    }
    $newStable = if ($CurrentLength -eq $PreviousLength) { $StableCount + 1 } else { 0 }
    if ($MarkAfter -gt $MarkBefore -and $newStable -ge $MinStable) {
        return [pscustomobject]@{ Done = $true; TimedOut = $false; Stable = $newStable; Reason = 'arrived' }
    }
    return [pscustomobject]@{ Done = $false; TimedOut = $false; Stable = $newStable; Reason = 'waiting' }
}

Export-ModuleMember -Function ConvertTo-LetterSet, Select-AnswerScope, Parse-AnswerLetters, Get-AnswerBlock,
Resolve-Answer, Build-QuestionText, Build-StemOnly, Build-BatchQuestionText, Parse-BatchAnswer,
Get-MarkerCount, Test-AnswerArrived