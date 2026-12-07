<#
  Page —— 纯函数层：无障碍树节点 -> 页型 / 题组 / 题目列表。
  输入是「节点数组」（来自 UIA 或录制夹具），因此可以完全离线测试。
  约束：零 IO、零 UIA、零 sleep。
#>

# 选项文本归一化与字母提取的唯一实现就在 Paper.psm1，这里只引用，不复制（D13 去重）
# 注意：不要加 -Force —— 那会把已经导入的 Paper 从全局模块表里摘掉，导致调用方找不到 Parse-Paper
Import-Module (Join-Path $PSScriptRoot 'Paper.psm1')

function Get-PageKind {
    param([int]$RadioCount = 0, [int]$CheckCount = 0, [int]$Threshold = 4)
    if (($RadioCount + $CheckCount) -ge $Threshold) { return 'exam' }
    return 'work'
}

function ConvertTo-OptionRow {
    # 把任意节点（UIA 元素或录制夹具的扁平对象）统一成一行几何 + 文本
    param([Parameter(Mandatory)]$Node)
    $name = ($Node.name -replace '\s+', ' ')
    if ($null -eq $name) { $name = '' }
    [pscustomobject]@{
        Name   = $name.Trim()
        Type   = $Node.type
        X      = [int]$Node.x
        Y      = [int]$Node.y
        W      = [int]$Node.w
        H      = [int]$Node.h
        Letter = (Get-OptLetter $name)
        Body   = (Normalize-OptionText $name)
    }
}

function Get-OptionRows {
    # 从节点数组里筛出选项行，按 上->下、左->右 排序
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Nodes,
        [string[]]$Kinds = @('RadioButton', 'CheckBox')
    )
    $rows = foreach ($n in $Nodes) {
        if ($n.type -notin $Kinds) { continue }
        if ($null -eq $n.y -or $null -eq $n.x) { continue }
        ConvertTo-OptionRow -Node $n
    }
    return @($rows | Sort-Object Y, X)
}

function Group-OptionRows {
    # 选项分组的唯一依据：字母序列里出现新的 'A' 就开新组（与页面视觉一致）
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows)
    $groups = New-Object System.Collections.ArrayList
    $cur = New-Object System.Collections.ArrayList
    foreach ($r in $Rows) {
        if ($r.Letter -eq 'A' -and $cur.Count -gt 0) {
            [void]$groups.Add($cur.ToArray())
            $cur.Clear()
        }
        [void]$cur.Add($r)
    }
    if ($cur.Count -gt 0) { [void]$groups.Add($cur.ToArray()) }
    return $groups.ToArray()
}

function Test-JudgeGroup {
    # 判断题判据：组内 2 项，且首个选项正文以「对」开头
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Group)
    return ($Group.Count -eq 2 -and $Group[0].Body -match '^对')
}

function Get-ContainerGroups {
    <#
      优先分组依据：**题目容器**（Group 节点，名字形如「题目 12. 」）。
      为什么不能用「遇到 A 就开新组」：真实作业页会把选项顺序打乱（今天实测是 C,B,D,A），
      字母序完全不代表题目边界；而容器的 BoundingRectangle 天然把 4 个选项框在一起。
      只有页面上根本没有容器时，才回落到字母重置分组。
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Nodes,
        [string]$Pattern = '^题目\s*(\d+)\s*\.',
        [int]$Tolerance = 2
    )
    $containers = @($Nodes | Where-Object { $_.type -eq 'Group' -and $_.name -match $Pattern })
    if ($containers.Count -eq 0) { return @() }

    $rows = @(Get-OptionRows -Nodes $Nodes)
    $found = foreach ($c in $containers) {
        $no = [int]([regex]::Match($c.name, $Pattern).Groups[1].Value)
        $top = [int]$c.y
        $left = [int]$c.x
        $bottom = $top + [int]$c.h
        $inside = @($rows | Where-Object {
                $_.Y -ge ($top - $Tolerance) -and
                ($_.Y + $_.H) -le ($bottom + $Tolerance) -and
                $_.X -ge ($left - $Tolerance)
            })
        if ($inside.Count -eq 0) { continue }
        [pscustomobject]@{
            No        = $no
            Group     = @($inside | Sort-Object Y, X)
            Container = $c
        }
    }

    # 嵌套容器会给同一个题号出多条，取选项最多的那条
    $byNo = @{}
    foreach ($g in $found) {
        if (-not $byNo.ContainsKey($g.No) -or $byNo[$g.No].Group.Count -lt $g.Group.Count) { $byNo[$g.No] = $g }
    }
    return @(($byNo.Keys | Sort-Object) | ForEach-Object { $byNo[$_] })
}

function Get-QuestionTypeFromGroup {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$OptionRows)
    $hasCheck = @($OptionRows | Where-Object { $_.Type -eq 'CheckBox' }).Count -gt 0
    if ($hasCheck) { return '多选题' }
    if ($OptionRows.Count -eq 2) {
        $judgeLike = @($OptionRows | Where-Object { $_.Body -match '^(对|错|正确|错误|√|×|是|否)$' }).Count
        if ($judgeLike -ge 2) { return '判断题' }
        if ($OptionRows[0].Body -match '^对') { return '判断题' }
    }
    return '单选题'
}

function Get-QuestionList {
    <#
      题号顺序固定：单选组 -> 复选组 -> 判断组（考试页的页面顺序）。
      与 paper.cache.json 的 27 题顺序必须一致（tests/L3-replay.ps1 校验）。
    #>
    param(
        [AllowEmptyCollection()][object[]]$RadioGroups = @(),
        [AllowEmptyCollection()][object[]]$CheckGroups = @()
    )
    $out = New-Object System.Collections.ArrayList
    $no = 0

    $judge = @($RadioGroups | Where-Object { Test-JudgeGroup -Group $_ })
    $single = @($RadioGroups | Where-Object { -not (Test-JudgeGroup -Group $_) })

    foreach ($g in $single) {
        $no++
        [void]$out.Add([pscustomobject]@{ No = $no; Type = '单选题'; Group = $g; IsCheck = $false })
    }
    foreach ($g in $CheckGroups) {
        $no++
        [void]$out.Add([pscustomobject]@{ No = $no; Type = '多选题'; Group = $g; IsCheck = $true })
    }
    foreach ($g in $judge) {
        $no++
        [void]$out.Add([pscustomobject]@{ No = $no; Type = '判断题'; Group = $g; IsCheck = $false })
    }
    return $out.ToArray()
}

function Get-QuestionFromPage {
    # 一步到位：节点数组 -> 页型 + 题目列表
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Nodes,
        [int]$Threshold = 4,
        [switch]$ForceLetterOrder
    )
    $radios = @(Get-OptionRows -Nodes $Nodes -Kinds @('RadioButton'))
    $checks = @(Get-OptionRows -Nodes $Nodes -Kinds @('CheckBox'))
    $kind = Get-PageKind -RadioCount $radios.Count -CheckCount $checks.Count -Threshold $Threshold
    $rg = @(Group-OptionRows -Rows $radios)
    $cg = @(Group-OptionRows -Rows $checks)

    $containers = @()
    if (-not $ForceLetterOrder) { $containers = @(Get-ContainerGroups -Nodes $Nodes) }

    if ($containers.Count -gt 0) {
        $questions = foreach ($cg2 in $containers) {
            $type = Get-QuestionTypeFromGroup -OptionRows $cg2.Group
            [pscustomobject]@{
                No        = $cg2.No
                Type      = $type
                Group     = $cg2.Group
                IsCheck   = ($type -eq '多选题')
                Container = $cg2.Container
            }
        }
        return [pscustomobject]@{
            Kind        = $kind
            Radios      = $radios
            Checks      = $checks
            RadioGroups = $rg
            CheckGroups = $cg
            Grouping    = 'container'
            Questions   = @($questions)
        }
    }

    return [pscustomobject]@{
        Kind        = $kind
        Radios      = $radios
        Checks      = $checks
        RadioGroups = $rg
        CheckGroups = $cg
        Grouping    = 'letter-order'
        Questions   = @(Get-QuestionList -RadioGroups $rg -CheckGroups $cg)
    }
}

function Get-QuestionOptionMap {
    # 题目 -> 选项字母到文本（用于和题库缓存对拍）
    param([Parameter(Mandatory)]$Question)
    $map = [ordered]@{}
    foreach ($o in $Question.Group) {
        if ($o.Letter) { $map[$o.Letter] = $o.Body }
    }
    return [pscustomobject]$map
}

Export-ModuleMember -Function Get-PageKind, ConvertTo-OptionRow, Get-OptionRows, Group-OptionRows,
Test-JudgeGroup, Get-ContainerGroups, Get-QuestionTypeFromGroup, Get-QuestionList, Get-QuestionFromPage, Get-QuestionOptionMap