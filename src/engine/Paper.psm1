<#
  Paper —— 纯函数层：题干解析 / 选项归一化 / 指纹 / 缓存序列化。
  约束（由 tests/L0-static.ps1 强制）：本文件不得出现 UIAutomation、Add-Type、
  Start-Sleep、Start-Process、CopyFromScreen、keybd_event、文件系统以外的副作用。
#>

$script:DefaultTypes = '单选题|多选题|判断题|填空题|简答题'

function Get-DirectoryOrEmpty {
    # Split-Path 不接受 -LiteralPath，统一走 .NET
    param([Parameter(Mandatory)][string]$Path)
    try { return [System.IO.Path]::GetDirectoryName($Path) } catch { return '' }
}

function Get-DefaultAdapter {
    [pscustomobject]@{
        GroupNamePattern       = '^题目\s*(\d+)\s*\.'
        QuestionTypesPattern   = $script:DefaultTypes
        SidebarInputHint       = '请输入你想问的'
        ExtensionButtonPattern = '问答|提问|助手|解题|搜索'
        AnswerMarkers          = '正确答案是|答案是|答案[：:]'
        MaxQuestions           = 200
    }
}

function Normalize-OptionText {
    # 去掉前缀字母与 UI 后缀（"A 出口增加,进口减少选择" -> "出口增加,进口减少"）
    param([AllowEmptyString()][AllowNull()][string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $t = $Text -replace '^\s*[A-D]\s*[\.、．]?\s*', ''
    $t = $t -replace '(选择项|选择)$', ''
    $t = $t -replace '\s+', ' '
    return $t.Trim()
}

function Get-OptLetter {
    # 无障碍名称前缀字母："A 出口增加" / "A对选择" -> 'A'；没有则 ''
    param([AllowEmptyString()][AllowNull()][string]$Name)
    if ([string]::IsNullOrEmpty($Name)) { return '' }
    $m = [regex]::Match($Name, '^\s*([A-D])')
    if ($m.Success) { return $m.Groups[1].Value }
    return ''
}

function Get-OptionNameParts {
    param([AllowEmptyString()][AllowNull()][string]$Name)
    [pscustomobject]@{
        Letter = (Get-OptLetter $Name)
        Body   = (Normalize-OptionText $Name)
    }
}

function Parse-Paper {
    <#
      把整卷可见文本切成结构化题库。
      支持两种真实出现过的题头格式：
        1. (单选题) 题干            <- 作业页
        1. (单选题, 2 分) 题干       <- 考试页（旧 Parse-Paper 对这类返回 0 题，见 BUG-16）
    #>
    param(
        [AllowEmptyString()][AllowNull()][string]$Raw,
        [string]$TypesPattern = $script:DefaultTypes,
        [int]$MaxQuestions = 200
    )
    $list = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrEmpty($Raw)) { return $list.ToArray() }

    $headRe = '^\s*(\d{1,3})\s*[\.、．]\s*[（(]\s*(' + $TypesPattern + ')\s*(?:[，,、]\s*[^）)]*)?\s*[）)]\s*(.*)$'
    $contRe = '^\s*[一二三四五六七八九十]+\s*[\.、．]'
    $bareRe = '^[A-D]$'
    $optRe = '^([A-D])\s*[\.、．]?\s*(.+)$'

    $cur = $null
    $pending = $null
    foreach ($rawLine in ($Raw -split "`r?`n")) {
        $ln = $rawLine.Trim()
        if ($ln -eq '') { continue }

        $head = [regex]::Match($ln, $headRe)
        if ($head.Success) {
            if ($list.Count -ge $MaxQuestions) { break }
            $cur = [pscustomobject]@{
                No          = [int]$head.Groups[1].Value
                Type        = $head.Groups[2].Value
                Stem        = $head.Groups[3].Value.Trim()
                A           = ''
                B           = ''
                C           = ''
                D           = ''
                OptionCount = 0
            }
            [void]$list.Add($cur)
            $pending = $null
            continue
        }
        if (-not $cur) { continue }
        if ($ln -match $contRe) { $cur = $null; continue }

        if ($ln -match $bareRe) { $pending = $ln; continue }

        $opt = [regex]::Match($ln, $optRe)
        if ($opt.Success) {
            $L = $opt.Groups[1].Value
            $cur.$L = Normalize-OptionText $opt.Groups[2].Value.Trim()
            $cur.OptionCount = @(@($cur.A, $cur.B, $cur.C, $cur.D) | Where-Object { $_ }).Count
            $pending = $null
            continue
        }
        if ($pending) {
            $cur.$pending = Normalize-OptionText $ln
            $cur.OptionCount = @(@($cur.A, $cur.B, $cur.C, $cur.D) | Where-Object { $_ }).Count
            $pending = $null
            continue
        }
        if (-not $cur.Stem) { $cur.Stem = $ln }
    }
    return $list.ToArray()
}

function Get-PaperFingerprint {
    # 题干集合指纹：题号 + 题干；-IncludeOptions 时把选项也纳入
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Questions,
        [switch]$IncludeOptions
    )
    $parts = foreach ($q in $Questions) {
        if ($IncludeOptions) { "$($q.No)|$($q.Stem)|$($q.A)|$($q.B)|$($q.C)|$($q.D)" }
        else { "$($q.No)|$($q.Stem)" }
    }
    $src = ($parts -join "`n")
    $md5 = [Security.Cryptography.MD5]::Create()
    try {
        $bytes = $md5.ComputeHash([Text.Encoding]::UTF8.GetBytes($src))
        return ([BitConverter]::ToString($bytes)).Replace('-', '')
    } finally { $md5.Dispose() }
}

function Get-StemMap {
    <#
      考试页取题干：从整页文本切出 题号 -> 题干。
      与 Parse-Paper 同一语料必须同集（BUG-16 差分属性）。
    #>
    param(
        [AllowEmptyString()][AllowNull()][string]$Raw,
        [string]$TypesPattern = $script:DefaultTypes,
        [int]$MaxQuestions = 200
    )
    $map = [ordered]@{}
    if ([string]::IsNullOrEmpty($Raw)) { return [pscustomobject]$map }
    $re = '(?s)(?m)^\s*(\d{1,3})\s*[\.、．]\s*[（(]\s*(' + $TypesPattern + ')[^）)]*[）)]\s*(.+?)(?=^\s*\d{1,3}\s*[\.、．]\s*[（(]|\z)'
    $n = 0
    foreach ($m in [regex]::Matches($Raw, $re)) {
        $n++
        if ($n -gt $MaxQuestions) { break }
        $no = [int]$m.Groups[1].Value
        $body = $m.Groups[3].Value -replace '\s*\r?\n\s*', ' '
        $body = $body -replace '\s*标记\s*', ' '
        $body = $body -replace '\s+', ' '
        if (-not $map.Contains([string]$no)) { $map[[string]$no] = $body.Trim() }
    }
    return [pscustomobject]$map
}

function Get-StemFor {
    param($StemMap, [int]$No)
    $p = $StemMap.PSObject.Properties[[string]$No]
    if ($p) { return [string]$p.Value }
    return ''
}

function Read-PaperCache {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try { return (Get-Content -LiteralPath $Path -Raw -Encoding utf8 | ConvertFrom-Json) } catch { return $null }
}

function Write-PaperCache {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Questions,
        [string]$Fingerprint = '',
        [string]$Now = ''
    )
    if (-not $Fingerprint) { $Fingerprint = Get-PaperFingerprint -Questions $Questions }
    if (-not $Now) { $Now = (Get-Date -Format 'o') }
    $dir = Get-DirectoryOrEmpty -Path $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [pscustomobject]@{ fingerprint = $Fingerprint; savedAt = $Now; questions = @($Questions) } |
        ConvertTo-Json -Depth 6 | Out-File -LiteralPath $Path -Encoding utf8
    return $Fingerprint
}

function Test-PaperCacheHit {
    param($Cache, [object[]]$Questions)
    if (-not $Cache) { return $false }
    if (@($Cache.questions).Count -eq 0) { return $false }
    return ($Cache.fingerprint -eq (Get-PaperFingerprint -Questions $Questions))
}

Export-ModuleMember -Function Get-DefaultAdapter, Normalize-OptionText, Get-OptLetter, Get-OptionNameParts,
Parse-Paper, Get-PaperFingerprint, Get-StemMap, Get-StemFor, Read-PaperCache, Write-PaperCache, Test-PaperCacheHit