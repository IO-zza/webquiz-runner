<#
  冻结的「旧实现」参照物：从 HEAD 的 src/quiz.ps1:234-259 原样转录，
  只改函数名。它存在的唯一目的是 L4 差分对拍——
  新解析器必须和它在旧格式上**逐字段相同**，在新格式上必须比它更强。
  不要「顺手修一下」这个文件，它的 bug 就是被测对象。
#>

function Parse-PaperLegacy {
    param([string]$Raw, [string]$TypesPattern = '单选题|多选题|判断题|填空题|简答题')
    $lines = $Raw -split "`r?`n"
    $list = New-Object System.Collections.ArrayList
    $cur = $null
    $pending = $null
    foreach ($rawLine in $lines) {
        $ln = $rawLine.Trim()
        if ($ln -eq '') { continue }
        $head = [regex]::Match($ln, ('^\s*(\d{1,2})\s*[\.、]\s*[\(（]\s*(' + $TypesPattern + ')\s*[\)）]\s*(.*)$'))
        if ($head.Success) {
            $cur = [pscustomobject]@{
                No = [int]$head.Groups[1].Value; Type = $head.Groups[2].Value
                Stem = $head.Groups[3].Value.Trim(); A = ''; B = ''; C = ''; D = ''
            }
            [void]$list.Add($cur); $pending = $null; continue
        }
        if (-not $cur) { continue }
        if ($ln -match '^\s*[一二三四五六七八九十]+\s*[\.、]') { $cur = $null; continue }
        if ($ln -match '^[A-D]$') { $pending = $ln; continue }
        $opt = [regex]::Match($ln, '^([A-D])\s*[\.、]?\s*(.+)$')
        if ($opt.Success) { $cur.($opt.Groups[1].Value) = $opt.Groups[2].Value.Trim(); $pending = $null; continue }
        if ($pending) { $cur.$pending = $ln; $pending = $null; continue }
        if (-not $cur.Stem) { $cur.Stem = $ln }
    }
    return $list.ToArray()
}