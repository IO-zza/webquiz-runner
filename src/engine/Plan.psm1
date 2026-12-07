<#
  Plan —— 纯函数层：选择计划（当前态 + 目标 -> 点击序列）与收敛判定。
  这是 BUG-06（多选盲点双触发）的落点：
    - radio：互斥，一次点击即可落到目标；已在目标上就不点
    - checkbox：toggle 语义，只点「需要变化」的项（多选既有该勾的也有该取消的）
  约束：零 IO、零 UIA、零 sleep。
#>

function ConvertTo-LetterSet {
    # 宽容：既接受 @('A','C')，也接受 'AC'（逐字符展开），免得调用方传错形状就静默变空集
    param([AllowEmptyCollection()][AllowNull()][object[]]$Letters)
    $out = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Letters) { return @() }
    foreach ($x in $Letters) {
        if ($null -eq $x) { continue }
        $s = ([string]$x).Trim().ToUpper()
        if ($s.Length -eq 0) { continue }
        foreach ($ch in $s.ToCharArray()) {
            $c = [string]$ch
            if ($c -match '^[A-D]$' -and -not $out.Contains($c)) { $out.Add($c) }
        }
    }
    $arr = $out.ToArray()
    [Array]::Sort($arr)
    return $arr
}

function ConvertFrom-LettersString {
    param([AllowEmptyString()][AllowNull()][string]$Letters)
    if ([string]::IsNullOrEmpty($Letters)) { return @() }
    $raw = @()
    foreach ($ch in $Letters.ToUpper().ToCharArray()) {
        $s = [string]$ch
        if ($s -match '^[A-D]$') { $raw += $s }
    }
    return @(ConvertTo-LetterSet -Letters $raw)
}

function Join-Letters {
    param([AllowEmptyCollection()][AllowNull()][object[]]$Letters)
    $set = @(ConvertTo-LetterSet -Letters $Letters)
    return ($set -join '')
}

function Get-LetterDiff {
    # 目标里缺的（要勾）、当前多余的（要取消）
    # 注意：局部变量绝不能叫 $want/$cur —— PowerShell 变量不区分大小写，会和参数 $Want/$Current 撞成同一个
    # 带类型的变量，于是 @('A','C') 会被静默转成字符串 "A C"（本仓库真实踩过的坑，见 tests/L1-unit.ps1）
    param([AllowEmptyCollection()][AllowNull()][object[]]$Current = @(), [AllowEmptyCollection()][AllowNull()][object[]]$Want = @())
    $curSet = @(ConvertTo-LetterSet -Letters $Current)
    $wantSet = @(ConvertTo-LetterSet -Letters $Want)
    $add = New-Object System.Collections.Generic.List[string]
    $drop = New-Object System.Collections.Generic.List[string]
    $same = New-Object System.Collections.Generic.List[string]
    foreach ($c in $wantSet) { if ($curSet -contains $c) { $same.Add($c) } else { $add.Add($c) } }
    foreach ($c in $curSet) { if ($wantSet -notcontains $c) { $drop.Add($c) } }
    [pscustomobject]@{
        Add   = @($add.ToArray())
        Drop  = @($drop.ToArray())
        Same  = @($same.ToArray())
        Exact = ((Join-Letters $curSet) -eq (Join-Letters $wantSet))
    }
}

function New-SelectionPlan {
    param(
        [Parameter(Mandatory)][ValidateSet('radio', 'checkbox')][string]$Kind,
        [AllowEmptyString()][AllowNull()][string]$Current = '',
        [AllowEmptyString()][AllowNull()][string]$Want = ''
    )
    $curSet = @(ConvertFrom-LettersString -Letters $Current)
    $wantSet = @(ConvertFrom-LettersString -Letters $Want)

    if ($wantSet.Count -eq 0) {
        return [pscustomobject]@{
            Kind = $Kind; Clicks = @(); NeedFix = $false; Target = ''; Reason = 'no-answer'
        }
    }

    if ($Kind -eq 'radio') {
        $targetLetter = [string]$wantSet[0]
        $already = ($curSet.Count -eq 1 -and $curSet[0] -eq $targetLetter)
        return [pscustomobject]@{
            Kind    = 'radio'
            Clicks  = $(if ($already) { @() } else { @($targetLetter) })
            NeedFix = (-not $already)
            Target  = $targetLetter
            Reason  = $(if ($already) { 'already-set' } else { 'switch' })
        }
    }

    $diff = Get-LetterDiff -Current $curSet -Want $wantSet
    $clickList = New-Object System.Collections.Generic.List[string]
    foreach ($c in @($diff.Add)) { $clickList.Add([string]$c) }
    foreach ($c in @($diff.Drop)) { $clickList.Add([string]$c) }
    return [pscustomobject]@{
        Kind    = 'checkbox'
        Clicks  = @($clickList.ToArray())
        NeedFix = ($clickList.Count -gt 0)
        Target  = (Join-Letters $wantSet)
        Reason  = $(if ($clickList.Count -gt 0) { 'toggle' } else { 'already-set' })
    }
}

function Invoke-FakeClicks {
    <#
      点击模拟器：radio 是「替换」，checkbox 是「切换」。
      L2 的收敛性属性就靠它把「点击」这件事从浏览器里剥出来。
      注意 [void]：List.Remove() 返回 bool，不吞掉就会污染返回值。
    #>
    param(
        [ValidateSet('radio', 'checkbox')][string]$Kind = 'radio',
        [AllowEmptyString()][AllowNull()][string]$State = '',
        [AllowEmptyCollection()][AllowNull()][string[]]$Clicks = @()
    )
    $s = New-Object System.Collections.Generic.List[string]
    foreach ($x in @(ConvertFrom-LettersString -Letters $State)) { $s.Add([string]$x) }
    foreach ($c in @($Clicks)) {
        if (-not $c) { continue }
        $letter = ([string]$c).ToUpper()
        if ($Kind -eq 'radio') { $s.Clear(); $s.Add($letter) }
        elseif ($s.Contains($letter)) { [void]$s.Remove($letter) }
        else { $s.Add($letter) }
    }
    return (Join-Letters $s.ToArray())
}

function Test-PlanDone {
    param(
        [ValidateSet('radio', 'checkbox')][string]$Kind = 'radio',
        [AllowEmptyString()][AllowNull()][string]$State = '',
        [AllowEmptyString()][AllowNull()][string]$Want = ''
    )
    $stateSet = @(ConvertFrom-LettersString -Letters $State)
    $wantSet = @(ConvertFrom-LettersString -Letters $Want)
    if ($wantSet.Count -eq 0) { return ($stateSet.Count -eq 0) }
    if ($Kind -eq 'radio') { return ($stateSet.Count -eq 1 -and $stateSet[0] -eq $wantSet[0]) }
    return ((Join-Letters $stateSet) -eq (Join-Letters $wantSet))
}

function Join-SelectionPlan {
    param([Parameter(Mandatory)]$Plan)
    if ($Plan.Clicks.Count -eq 0) { return "$($Plan.Kind): 无需点击（$($Plan.Reason)）" }
    return "$($Plan.Kind): 点击 $(($Plan.Clicks) -join ',')（$($Plan.Reason)）"
}

Export-ModuleMember -Function ConvertTo-LetterSet, ConvertFrom-LettersString, Join-Letters, Get-LetterDiff,
New-SelectionPlan, Invoke-FakeClicks, Test-PlanDone, Join-SelectionPlan