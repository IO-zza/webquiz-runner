<#
  Select —— 纯函数层：从答题卡状态里选目标题号。
  原来这段逻辑埋在 batch.ps1 的 switch 里，夹在子进程调度中间，无法单测（D6 一侧的债）。
#>

function ConvertTo-QuestionNumberList {
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return @() }
    $nums = New-Object System.Collections.Generic.List[int]
    foreach ($m in [regex]::Matches($Text, '\d+')) {
        $n = [int]$m.Value
        if (-not $nums.Contains($n)) { $nums.Add($n) }
    }
    $arr = $nums.ToArray()
    [Array]::Sort($arr)
    return $arr
}

function Select-Targets {
    <#
      三种选题模式：auto（全部未答）/ list（指定题号）/ type（按题型）。
      律（tests/L2-props.ps1）：
        - 结果 ⊆ 卷面题号（不会去问不存在的题）
        - list 模式结果 == 请求 ∩ 卷面
        - 结果去重升序
    #>
    param(
        [AllowEmptyCollection()][AllowNull()][object[]]$State = @(),
        [ValidateSet('auto', 'list', 'type')][string]$Mode = 'auto',
        [AllowEmptyString()][string]$Q = '',
        [AllowEmptyString()][string]$Types = '',
        [switch]$IncludeAnswered
    )
    $universe = @($State | ForEach-Object { [int]$_.no })
    $picked = @()
    switch ($Mode) {
        'auto' {
            $picked = @($State | Where-Object { -not $_.answered } | ForEach-Object { [int]$_.no })
        }
        'list' {
            $picked = @(ConvertTo-QuestionNumberList -Text $Q)
        }
        'type' {
            $wantTypes = @($Types -split '[,\s]+' | Where-Object { $_ })
            $picked = @($State | Where-Object {
                    $_.type -and ($wantTypes -contains $_.type) -and ($IncludeAnswered -or -not $_.answered)
                } | ForEach-Object { [int]$_.no })
        }
    }
    $picked = @($picked | Where-Object { $universe -contains $_ })
    return @($picked | Sort-Object -Unique)
}

function New-StateRow {
    # 答题卡的一行（quiz.ps1 state 的输出形状）
    param(
        [int]$No,
        [string]$Type = '',
        [string]$Stem = '',
        [string]$Letters = '',
        [string]$Options = ''
    )
    [pscustomobject]@{
        no       = $No
        type     = $Type
        stem     = $Stem
        answered = ($Letters -ne '' -and $Letters -ne '?')
        letters  = $Letters
        options  = $Options
    }
}

Export-ModuleMember -Function ConvertTo-QuestionNumberList, Select-Targets, New-StateRow