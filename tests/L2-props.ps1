<#
  L2 属性测试：不对单个输入断言，而对「所有输入」断言。
  生成器 + 固定种子（可复现），失败即收缩到最小反例。
  这一层是「把修过的每一个 bug 变成一个属性」的物理落点。
#>
param([string]$Root = (Split-Path $PSScriptRoot -Parent), [int]$Seeds = 60)

. (Join-Path $PSScriptRoot 'lib\harness.ps1')

$engine = Join-Path $Root 'src\engine'
Import-Module (Join-Path $engine 'Paper.psm1') -Force
Import-Module (Join-Path $engine 'Answer.psm1') -Force
Import-Module (Join-Path $engine 'Plan.psm1') -Force
Import-Module (Join-Path $engine 'Page.psm1') -Force
Import-Module (Join-Path $engine 'Probe.psm1') -Force
Import-Module (Join-Path $engine 'Ledger.psm1') -Force
Import-Module (Join-Path $engine 'Select.psm1') -Force

Write-Host '== L2 属性测试 ==' -ForegroundColor Cyan

function New-RandomLetters {
    param([System.Random]$Rnd, [int]$Max = 4, [int]$Min = 0)
    $pool = @('A', 'B', 'C', 'D')
    $pick = @($pool | Where-Object { $Rnd.Next(0, 2) -eq 1 })
    if ($pick.Count -lt $Min) {
        foreach ($c in $pool) {
            if ($pick.Count -ge $Min) { break }
            if ($pick -notcontains $c) { $pick += $c }
        }
    }
    if ($pick.Count -gt $Max) { $pick = @($pick | Select-Object -First $Max) }
    return ($pick -join '')
}

function Invoke-Property {
    param([string]$Name, [int]$Seeds, [scriptblock]$Body)
    for ($s = 1; $s -le $Seeds; $s++) {
        $rnd = [System.Random]::new($s)
        $ok = $true; $detail = ''
        try { $res = & $Body $rnd; $ok = [bool]$res.Ok; $detail = $res.Detail }
        catch { $ok = $false; $detail = "异常：$($_.Exception.Message)" }
        if (-not $ok) {
            Assert-True -Condition $false -Name "L2/$Name" -Detail "seed=$s $detail"
            return
        }
    }
    Assert-True -Condition $true -Name "L2/$Name" -Detail "seeds=1..$Seeds"
}

# ---------------- plan-convergence（BUG-06 / I1）----------------
Invoke-Property -Name 'plan-convergence' -Seeds $Seeds -Body {
    param($rnd)
    $kind = if ($rnd.Next(2) -eq 0) { 'radio' } else { 'checkbox' }
    $cur = New-RandomLetters -Rnd $rnd
    # want 必须非空：无答案属于「跳过」流程，由 L1/plan/no-answer 单独钉住
    $want = New-RandomLetters -Rnd $rnd -Min 1
    $p1 = New-SelectionPlan -Kind $kind -Current $cur -Want $want
    $after = Invoke-FakeClicks -Kind $kind -State $cur -Clicks $p1.Clicks
    $p2 = New-SelectionPlan -Kind $kind -Current $after -Want $want
    $done = Test-PlanDone -Kind $kind -State $after -Want $want
    $clickBound = if ($kind -eq 'checkbox') { $p1.Clicks.Count -le 4 } else { $p1.Clicks.Count -le 1 }
    [pscustomobject]@{
        Ok     = ($done -and $p2.Clicks.Count -eq 0 -and $clickBound)
        Detail = "kind=$kind cur=$cur want=$want after=$after p1=$($p1.Clicks -join '') p2=$($p2.Clicks.Count) done=$done"
    }
}

# ---------------- answer-closure（I2）----------------
Invoke-Property -Name 'answer-closure' -Seeds $Seeds -Body {
    param($rnd)
    $noise = @('解析', '故选', '下一题', '……', '答案可能', 'A', 'ABCD')[ $rnd.Next(7) ]
    $scope = "$noise`n答案：$((New-RandomLetters -Rnd $rnd))`n$noise"
    $letters = @(Parse-AnswerLetters -Scope $scope)
    $sorted = (($letters -join '') -eq ((@($letters | Sort-Object -Unique)) -join ''))
    $subset = (@($letters | Where-Object { $_ -notin @('A', 'B', 'C', 'D') }).Count -eq 0)
    [pscustomobject]@{
        Ok     = ($sorted -and $subset)
        Detail = "scope=<$scope> letters=$($letters -join '') sorted=$sorted subset=$subset"
    }
}

# ---------------- conflict-laws（I3）----------------
Invoke-Property -Name 'conflict-laws' -Seeds $Seeds -Body {
    param($rnd)
    $s1 = New-RandomLetters -Rnd $rnd
    $s2 = New-RandomLetters -Rnd $rnd
    $bad = @()
    foreach ($pol in @('safest', 'searched', 'ai')) {
        $r = Resolve-Answer -First @($s1.ToCharArray()) -Second @($s2.ToCharArray()) -Policy $pol
        $got = ($r.Letters -join '')
        # safest ⊆ 第一取样（无论是否冲突）
        if ($pol -eq 'safest' -and @($got.ToCharArray() | Where-Object { $s1 -notlike "*$_*" }).Count -gt 0) { $bad += 'safest-not-subset' }
        # 第二取样为空 => 一律 single，与策略无关
        if ($s2 -eq '' -and $r.Confidence -ne 'single') { $bad += 'empty-second-not-single' }
        # 两次一致且非空 => high
        if ($s1 -ne '' -and $s1 -eq $s2 -and $r.Confidence -ne 'high') { $bad += 'equal-not-high' }
        # ai 策略只在「真的冲突」时交回上层
        if ($pol -eq 'ai' -and $s1 -ne '' -and $s2 -ne '' -and $s1 -ne $s2 -and $r.Note -ne 'needs-agent') { $bad += 'ai-should-defer' }
        if ($pol -eq 'ai' -and $s1 -ne '' -and $s1 -eq $s2 -and $r.Note -ne '') { $bad += 'ai-should-not-defer-on-agree' }
    }
    # 冲突对称：两边都有内容时，对调后 Note 必须一致
    if ($s1 -ne '' -and $s2 -ne '') {
        $a = Resolve-Answer -First @($s1.ToCharArray()) -Second @($s2.ToCharArray()) -Policy 'safest'
        $b = Resolve-Answer -First @($s2.ToCharArray()) -Second @($s1.ToCharArray()) -Policy 'safest'
        if ($a.Note -ne $b.Note) { $bad += 'asymmetric' }
    }
    [pscustomobject]@{ Ok = ($bad.Count -eq 0); Detail = "s1=$s1 s2=$s2 bad=$($bad -join ',')" }
}

# ---------------- marker-contains-clickpoint（BUG-01 / I6）----------------
Invoke-Property -Name 'marker-contains-clickpoint' -Seeds 31 -Body {
    param($rnd)
    $h = $rnd.Next(60, 91)
    $rect = [pscustomobject]@{ X = $rnd.Next(0, 500); Y = $rnd.Next(0, 900); Width = $rnd.Next(600, 1400); Height = $h }
    $cp = Get-ClickPoint -Rect $rect
    $mb = Get-MarkerBounds -Rect $rect
    [pscustomobject]@{
        Ok     = (Test-PointInRect -Point $cp -Rect $mb)
        Detail = "h=$h click=($($cp.X),$($cp.Y)) marker=($($mb.X),$($mb.Y),$($mb.Width)x$($mb.Height))"
    }
}

# ---------------- option-text-normalization（BUG-07）----------------
Invoke-Property -Name 'option-text-normalization' -Seeds $Seeds -Body {
    param($rnd)
    $body = @('出口增加,进口减少', '对', '错', '选项内容', 'A B C', '含 选择 中间')[$rnd.Next(6)]
    $suffix = @('选择', '选择项', '')[ $rnd.Next(3) ]
    $raw = "ABCD"[ $rnd.Next(4) ] + ' ' + $body + $suffix
    $once = Normalize-OptionText $raw
    $again = Normalize-OptionText $raw
    # 定性要求：确定性、无 UI 后缀、无首尾空白、长度不增加
    # 注意：**不**要求幂等——正文本身以「A 空格」开头时，第二遍会把正文首个字母也当选项前缀剥掉，
    # 这是单遍语义的已知边界，已在 tests/L1-unit.ps1 用固定用例钉住，而不是假装它不存在。
    $deterministic = ($once -ceq $again)
    $noTail = ($once -notmatch '(选择|选择项)$')
    $trimmed = ($once -eq $once.Trim())
    $noGrow = ($once.Length -le $raw.Length)
    [pscustomobject]@{
        Ok     = ($deterministic -and $noTail -and $trimmed -and $noGrow)
        Detail = "raw=<$raw> once=<$once> det=$deterministic tail=$noTail trim=$trimmed grow=$noGrow"
    }
}

# ---------------- option-partition（BUG-08 / I7）----------------
Invoke-Property -Name 'option-partition' -Seeds $Seeds -Body {
    param($rnd)
    # 造 2..4 组，每组 2..4 个选项，几何上依次下排
    $groups = $rnd.Next(2, 5)
    $nodes = New-Object System.Collections.ArrayList
    $y = 50
    $expect = 0
    for ($g = 0; $g -lt $groups; $g++) {
        $size = $rnd.Next(2, 5)
        $expect++
        for ($i = 0; $i -lt $size; $i++) {
            $letter = 'ABCD'[$i]
            [void]$nodes.Add([pscustomobject]@{
                    type = 'RadioButton'; name = "$letter 选项$g$i选择"
                    x = 410; y = $y; w = 1285; h = 73
                })
            $y += 75
        }
        $y += 120
    }
    $rows = @(Get-OptionRows -Nodes $nodes.ToArray())
    $gs = @(Group-OptionRows -Rows $rows)
    $allAssigned = $true
    foreach ($r in $rows) {
        $belong = @($gs | Where-Object { $_.Name -contains $r.Name -or @($_ | Where-Object { $_.Y -eq $r.Y }).Count -gt 0 })
        if ($belong.Count -ne 1) { $allAssigned = $false }
    }
    $startsWithA = (@($gs | Where-Object { $_.GetValue(0).Letter -ne 'A' }).Count -eq 0)
    [pscustomobject]@{
        Ok     = ($gs.Count -eq $expect -and $allAssigned -and $startsWithA)
        Detail = "groups=$($gs.Count)/$expect unique=$allAssigned startWithA=$startsWithA"
    }
}

# ---------------- header-format-parity（BUG-16）----------------
Invoke-Property -Name 'header-format-parity' -Seeds $Seeds -Body {
    param($rnd)
    $n = $rnd.Next(1, 6)
    $sb = New-Object System.Text.StringBuilder
    for ($i = 1; $i -le $n; $i++) {
        $fmt = if ($rnd.Next(2) -eq 0) { "$i. (单选题) 题干$i" } else { "$i. (单选题, 2 分) 题干$i" }
        [void]$sb.AppendLine($fmt)
        [void]$sb.AppendLine("A. 甲$i"); [void]$sb.AppendLine("B. 乙$i"); [void]$sb.AppendLine('')
    }
    $raw = $sb.ToString()
    $parsed = @(Parse-Paper -Raw $raw)
    $map = Get-StemMap -Raw $raw
    $mapNos = @(($map.PSObject.Properties | ForEach-Object { [int]$_.Name }) | Sort-Object)
    $parseNos = @(($parsed | ForEach-Object { [int]$_.No }) | Sort-Object)
    [pscustomobject]@{
        Ok     = (($mapNos -join ',') -eq ($parseNos -join ','))
        Detail = "parse=<$($parseNos -join ',')> stemmap=<$($mapNos -join ',')>"
    }
}

# ---------------- ledger-exactly-once（I4）----------------
Invoke-Property -Name 'ledger-exactly-once' -Seeds $Seeds -Body {
    param($rnd)
    $tmp = Join-Path $env:TEMP ("wqr_l2_" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $p = Join-Path $tmp 'ledger.jsonl'
    $targets = @(1..$rnd.Next(1, 6))
    $writes = $rnd.Next($targets.Count, $targets.Count * 3 + 1)
    for ($i = 0; $i -lt $writes; $i++) {
        $no = $targets[$rnd.Next($targets.Count)]
        $st = @('done', 'failed', 'conflict-flagged')[ $rnd.Next(3) ]
        Add-LedgerRow -Path $p -Row (New-LedgerRow -No $no -Final 'A' -State $st) | Out-Null
    }
    $rows = @(Read-Ledger -Path $p)
    # 期望：合并后的题号集合 == 真正被写过的题号集合（单射 + 无重复）
    $written = @($targets | Where-Object { $t = $_; @($rows | Where-Object { [int]$_.no -eq $t }).Count -gt 0 })
    $ok = Test-LedgerExactlyOnce -Rows $rows -ExpectedNos $written
    $mergedCount = @(Merge-LedgerRows -Rows $rows).Count
    if ($mergedCount -ne $written.Count) { $ok = $false }
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    [pscustomobject]@{ Ok = $ok; Detail = "targets=$($targets.Count) written=$($written.Count) writes=$writes rows=$($rows.Count) merged=$mergedCount ok=$ok" }
}

# ---------------- batch-answer-noise（BUG-05）----------------
Invoke-Property -Name 'batch-answer-noise' -Seeds $Seeds -Body {
    param($rnd)
    $n = $rnd.Next(1, 7)
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('以下是作答：')
    $want = @{}
    for ($i = 1; $i -le $n; $i++) {
        [void]$sb.AppendLine("[日志] 正在处理第 $i 题 …")
        $letters = New-RandomLetters -Rnd $rnd
        if ($letters -eq '') { $letters = 'A' }
        [void]$sb.AppendLine("$i. $letters")
        $want[[string]$i] = $letters
    }
    [void]$sb.AppendLine('完成。')
    $got = Parse-BatchAnswer -Text $sb.ToString() -ExpectedNos @(1..$n)
    $ok = $true; $bad = ''
    foreach ($k in $want.Keys) {
        if (-not $got.ContainsKey($k)) { $ok = $false; $bad += "missing$k "; continue }
        if ((($got[$k]) -join '') -ne $want[$k]) { $ok = $false; $bad += "mismatch$k "; }
    }
    [pscustomobject]@{ Ok = $ok; Detail = "n=$n bad=$bad" }
}

# ---------------- probe-tristate（I6 单调性）----------------
Invoke-Property -Name 'probe-tristate' -Seeds 40 -Body {
    param($rnd)
    $f = [Math]::Round($rnd.NextDouble(), 2)
    $hit = Test-MarkerHit -Fraction $f
    $status = Test-MarkerTriStateLaw -Fraction $f
    $mono = $true
    if ($f -ge 0.5 -and $hit -ne 'on') { $mono = $false }
    if ($f -le 0.15 -and $hit -ne 'off') { $mono = $false }
    if ($f -gt 0.15 -and $f -lt 0.5 -and $hit -ne 'unknown') { $mono = $false }
    [pscustomobject]@{ Ok = ($status -and $mono); Detail = "f=$f hit=$hit" }
}

# ---------------- unknown-band-explicit（BUG-03）----------------
Assert-Equal (Test-MarkerHit -Fraction 0.16) 'unknown' 'L2/unknown-band-explicit/lower'
Assert-Equal (Test-MarkerHit -Fraction 0.49) 'unknown' 'L2/unknown-band-explicit/upper'
Assert-Equal (Test-MarkerHit -Fraction 0.15) 'off' 'L2/unknown-band-explicit/edge-off'
Assert-Equal (Test-MarkerHit -Fraction 0.50) 'on' 'L2/unknown-band-explicit/edge-on'

# ---------------- select-partition（选题不得越界）----------------
Invoke-Property -Name 'select-partition' -Seeds $Seeds -Body {
    param($rnd)
    $n = $rnd.Next(1, 10)
    $rows = @()
    for ($i = 1; $i -le $n; $i++) {
        $answered = ($rnd.Next(2) -eq 0)
        $type = @('单选题', '多选题', '判断题')[ $rnd.Next(3) ]
        $letters = if ($answered) { 'A' } else { '' }
        $rows += New-StateRow -No $i -Type $type -Letters $letters
    }
    $auto = @(Select-Targets -State $rows -Mode auto)
    $universe = @($rows | ForEach-Object { $_.no })
    $subset = (@($auto | Where-Object { $universe -notcontains $_ }).Count -eq 0)
    $expected = @($rows | Where-Object { -not $_.answered } | ForEach-Object { $_.no })
    $ok = $subset -and (($auto -join ',') -eq ($expected -join ','))
    [pscustomobject]@{ Ok = $ok; Detail = "n=$n auto=$($auto -join ',') expected=$($expected -join ',')" }
}

Test-Layer 'L2'