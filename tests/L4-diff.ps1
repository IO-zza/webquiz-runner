<#
  L4 差分对拍：新解析器 vs 冻结的旧解析器（tests/legacy-oracle）。
  两条判据必须同时成立：
    1) 旧格式上：新实现与旧实现逐字段相同（不能把能用的东西改坏）
    2) 新格式上：旧实现 0 题，新实现全对（BUG-16 的反例被转成属性）
#>
param([string]$Root = (Split-Path $PSScriptRoot -Parent))

. (Join-Path $PSScriptRoot 'lib\harness.ps1')
. (Join-Path $PSScriptRoot 'legacy-oracle\parse-paper-legacy.ps1')

Import-Module (Join-Path $Root 'src\engine\Paper.psm1') -Force

Write-Host '== L4 差分对拍 ==' -ForegroundColor Cyan

$cache = Get-Content -LiteralPath (Join-Path $Root 'tests\fixtures\paper\paper-27q.cache.json') -Raw -Encoding utf8 | ConvertFrom-Json
$qs = @($cache.questions | Sort-Object { [int]$_.No })

function Render-PaperText {
    param([object[]]$Questions, [switch]$WithScore)
    $sb = New-Object System.Text.StringBuilder
    foreach ($q in $Questions) {
        $head = if ($WithScore) { "$($q.No). ($($q.Type), 2 分) $($q.Stem)" } else { "$($q.No). ($($q.Type)) $($q.Stem)" }
        [void]$sb.AppendLine($head)
        foreach ($L in 'A', 'B', 'C', 'D') {
            $v = [string]$q.$L
            if ($v) { [void]$sb.AppendLine("$L. $v") }
        }
        [void]$sb.AppendLine('')
    }
    return $sb.ToString()
}

$corpusLegacy = Render-PaperText -Questions $qs
$corpusExam = Render-PaperText -Questions $qs -WithScore

# ---------- 1) 旧格式：逐字段相同 ----------
$newL = @(Parse-Paper -Raw $corpusLegacy)
$oldL = @(Parse-PaperLegacy -Raw $corpusLegacy)
Assert-Equal $newL.Count 27 'L4/legacy-format/new-count'
Assert-Equal $oldL.Count 27 'L4/legacy-format/old-count'

$diff = @()
for ($i = 0; $i -lt [Math]::Max($newL.Count, $oldL.Count); $i++) {
    $a = $newL[$i]; $b = $oldL[$i]
    foreach ($f in 'No', 'Type', 'Stem', 'A', 'B', 'C', 'D') {
        if ("$($a.$f)" -cne "$($b.$f)") { $diff += "i=$i $f <$($a.$f)> vs <$($b.$f)>" }
    }
}
Assert-True -Condition ($diff.Count -eq 0) -Name 'L4/legacy-format/field-parity' -Detail (($diff | Select-Object -First 5) -join '; ')

# 缓存指纹兼容：同样的题干必须得到同样的指纹
$fp = Get-PaperFingerprint -Questions $newL
Assert-Equal $fp ([string]$cache.fingerprint) 'L4/legacy-format/fingerprint-compatible'

# ---------- 2) 考试格式：旧实现归零，新实现全对 ----------
$newE = @(Parse-Paper -Raw $corpusExam)
$oldE = @(Parse-PaperLegacy -Raw $corpusExam)
Assert-Equal $newE.Count 27 'L4/exam-format/new-count'
Assert-Equal $oldE.Count 0 'L4/exam-format/old-defect-recorded'

$diffE = @()
for ($i = 0; $i -lt [Math]::Min($newE.Count, $qs.Count); $i++) {
    $a = $newE[$i]; $b = $qs[$i]
    foreach ($f in 'No', 'Type', 'Stem', 'A', 'B', 'C', 'D') {
        if ("$($a.$f)" -cne "$($b.$f)") { $diffE += "i=$i $f <$($a.$f)> vs <$($b.$f)>" }
    }
}
Assert-True -Condition ($diffE.Count -eq 0) -Name 'L4/exam-format/matches-cache' -Detail (($diffE | Select-Object -First 5) -join '; ')

# ---------- 3) 两条取题路径必须同集（BUG-16 的正面形式）----------
foreach ($pair in @(@('legacy', $corpusLegacy), @('exam', $corpusExam))) {
    $parsed = @(Parse-Paper -Raw $pair[1])
    $map = Get-StemMap -Raw $pair[1]
    $a = (@(($parsed | ForEach-Object { [int]$_.No }) | Sort-Object) -join ',')
    $b = (@(($map.PSObject.Properties | ForEach-Object { [int]$_.Name }) | Sort-Object) -join ',')
    Assert-Equal $a $b "L4/two-paths-agree/$($pair[0])"
}

# ---------- 4) 题干内容也要一致（不只是题号集合）----------
$mapL = Get-StemMap -Raw $corpusLegacy
$stemDiff = @()
foreach ($q in $qs) {
    $got = Get-StemFor $mapL ([int]$q.No)
    if ($got -notlike ("*" + $q.Stem.Substring(0, [Math]::Min(10, $q.Stem.Length)) + "*")) {
        $stemDiff += "Q$($q.No) <$got>"
    }
}
Assert-True -Condition ($stemDiff.Count -eq 0) -Name 'L4/stemmap-content' -Detail (($stemDiff | Select-Object -First 3) -join '; ')

Test-Layer 'L4'