<#
  L0 静态属性层：不需要运行任何业务逻辑就能判死的规则。
  这一层存在的理由：16 条历史 bug 里有 4 条（BOM、子进程目标不存在、CORS 通配、
  硬编码屏幕边界）根本不需要跑页面就能抓，代价是 0.1 秒。
#>
param([string]$Root = (Split-Path $PSScriptRoot -Parent))

. (Join-Path $PSScriptRoot 'lib\harness.ps1')

function Get-CodeOnly {
    # 先剥掉块注释与行注释，再扫描——否则「禁止出现 Start-Sleep」会被自己的注释判死
    param([AllowEmptyString()][string]$Text)
    $t = [regex]::Replace($Text, '(?s)<#.*?#>', '')
    $lines = foreach ($ln in ($t -split "`r?`n")) {
        if ($ln -match '^\s*#') { continue }
        ($ln -replace '\s+#\s.*$', '')
    }
    return ($lines -join "`n")
}

$srcDir = Join-Path $Root 'src'
$testDir = Join-Path $Root 'tests'
$scriptDir = Join-Path $Root 'scripts'

Write-Host '== L0 静态属性 ==' -ForegroundColor Cyan

# ---------- L0-1 BOM：所有 .ps1/.psm1 必须以 EF BB BF 开头（BUG-12 / E1）----------
$codeFiles = @()
foreach ($d in @($srcDir, $testDir, $scriptDir)) {
    if (Test-Path $d) {
        $codeFiles += @(Get-ChildItem -Path $d -Recurse -File -Include *.ps1, *.psm1 |
                Where-Object { $_.FullName -notmatch '\\node_modules\\' })
    }
}
Assert-True -Condition ($codeFiles.Count -gt 0) -Name 'L0/code-files-found' -Detail "找到 $($codeFiles.Count) 个脚本"

$noBom = @()
foreach ($f in $codeFiles) {
    $b = [System.IO.File]::ReadAllBytes($f.FullName)
    $hasBom = ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF)
    if (-not $hasBom) { $noBom += $f.FullName.Replace($Root + '\', '') }
}
Assert-True -Condition ($noBom.Count -eq 0) -Name 'L0/utf8-bom' -Detail ("缺少 BOM：" + ($noBom -join ', '))

# ---------- L0-2 engine 层禁止副作用 ----------
$engineDir = Join-Path $srcDir 'engine'
$forbidden = @(
    @{ Token = 'Start-Sleep'; Why = 'engine 不得睡眠（轮询/固定等待属于 io 层）' }
    @{ Token = 'Start-Process'; Why = 'engine 不得起子进程' }
    @{ Token = 'Add-Type'; Why = 'engine 不得编译/加载 P/Invoke' }
    @{ Token = 'CopyFromScreen'; Why = 'engine 不得截屏' }
    @{ Token = 'UIAutomation'; Why = 'engine 不得触碰 UI Automation' }
    @{ Token = 'keybd_event'; Why = 'engine 不得发送按键' }
    @{ Token = 'SendKeys'; Why = 'engine 不得发送按键' }
    @{ Token = 'Get-Clipboard'; Why = 'engine 不得读剪贴板（BUG-02 根因）' }
    @{ Token = 'Set-Clipboard'; Why = 'engine 不得写剪贴板' }
    @{ Token = 'Invoke-RestMethod'; Why = 'engine 不得联网' }
)
if (Test-Path $engineDir) {
    $engineFiles = @(Get-ChildItem -Path $engineDir -File -Filter *.psm1)
    Assert-True -Condition ($engineFiles.Count -ge 5) -Name 'L0/engine-modules' -Detail "找到 $($engineFiles.Count) 个模块"
    foreach ($f in $engineFiles) {
        $text = Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8
        foreach ($rule in $forbidden) {
            # 只扫代码行（注释里说明规则本身是允许的）
            $codeLines = @((Get-CodeOnly $text) -split "`r?`n")
            $hit = @($codeLines | Where-Object { $_ -like "*$($rule.Token)*" })
            Assert-True -Condition ($hit.Count -eq 0) -Name "L0/engine-pure/$($f.Name)/$($rule.Token)" `
                -Detail ("$($rule.Why)；命中：" + (($hit | Select-Object -First 1) -join ''))
        }
    }
}

# ---------- L0-3 子进程目标必须存在（E5：unified 调了不存在的 runner.ps1）----------
$launchRe = "Join-Path\s+\`$PSScriptRoot\s+'([^']+\.ps1)'"
foreach ($f in @(Get-ChildItem -Path $srcDir -File -Filter *.ps1)) {
    $text = Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8
    foreach ($m in [regex]::Matches($text, $launchRe)) {
        $target = $m.Groups[1].Value
        $exists = Test-Path -LiteralPath (Join-Path $srcDir $target)
        Assert-True -Condition $exists -Name "L0/child-target/$($f.Name)->$target" `
            -Detail "CLI 里引用了不存在的脚本：$target"
    }
}

# ---------- L0-4 面板不得无脑放开跨源（I8）----------
foreach ($f in @(Get-ChildItem -Path $srcDir -File -Include *.ps1, *.psm1 -Recurse)) {
    $text = Get-CodeOnly (Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8)
    Assert-True -Condition ($text -notmatch 'Access-Control-Allow-Origin:\s*\*') `
        -Name "L0/no-cors-wildcard/$($f.Name)" -Detail '通配 CORS 会让任意本机页面驱动答题'
}

# ---------- L0-5 不得硬编码屏幕边界（E4：y>1470 静默丢弃点击）----------
foreach ($f in @(Get-ChildItem -Path $srcDir -File -Include *.ps1, *.psm1 -Recurse)) {
    $text = Get-CodeOnly (Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8)
    $hit = @($text -split "`r?`n" | Where-Object { $_ -match '\b2450\b|\b1470\b' })
    Assert-True -Condition ($hit.Count -eq 0) -Name "L0/no-hardcoded-screen/$($f.Name)" `
        -Detail (($hit | Select-Object -First 1) -join '')
}

# ---------- L0-6 不得遮蔽内置 cmdlet（D9）----------
foreach ($f in @(Get-ChildItem -Path $srcDir -File -Include *.ps1, *.psm1 -Recurse)) {
    $text = Get-CodeOnly (Get-Content -LiteralPath $f.FullName -Raw -Encoding utf8)
    foreach ($m in [regex]::Matches($text, '(?m)^\s*function\s+(Start-Job|Get-Content|Set-Content|Where-Object|ForEach-Object)\b')) {
        Assert-True -Condition $false -Name "L0/no-cmdlet-shadow/$($f.Name)" -Detail "遮蔽了内置命令：$($m.Groups[1].Value)"
    }
}

# ---------- L0-7 回归注册表覆盖率（把「每一个 bug」变成机器强制）----------
$regPath = Join-Path $testDir 'regressions\registry.psd1'
Assert-True -Condition (Test-Path $regPath) -Name 'L0/registry-exists' -Detail $regPath
if (Test-Path $regPath) {
    $reg = Import-PowerShellDataFile -Path $regPath
    Assert-True -Condition ($reg.Count -ge 16) -Name 'L0/registry-count' -Detail "只有 $($reg.Count) 条，目标是 16 条"
    foreach ($bug in $reg.Keys) {
        $e = $reg[$bug]
        $tp = Join-Path $Root ($e.Test -replace '/', '\')
        Assert-True -Condition (Test-Path $tp) -Name "L0/registry-test/$bug" -Detail "测试文件不存在：$($e.Test)"
        if (Test-Path $tp) {
            $t = Get-Content -LiteralPath $tp -Raw -Encoding utf8
            Assert-True -Condition ($t -like "*$($e.Prop)*") -Name "L0/registry-prop/$bug" `
                -Detail "属性名 <$($e.Prop)> 未出现在 $($e.Test)"
        }
        Assert-True -Condition ([bool]$e.Evidence) -Name "L0/registry-evidence/$bug" -Detail '缺少证据出处'
    }
}

# ---------- L0-8 已废弃入口不得复活 ----------
$mustNotExist = @('runner.ps1', 'xhs.ps1')
foreach ($n in $mustNotExist) {
    Assert-True -Condition (-not (Test-Path (Join-Path $srcDir $n))) -Name "L0/no-legacy-entry/$n" `
        -Detail '旧入口名会让人以为两条路径都在维护'
}

# ---------- L0-9 参数名与局部变量同名（只差大小写）----------
# PowerShell 变量不区分大小写：[string]$Want 和局部 $want 是同一个变量，
# 于是 $want = @('A','C') 会被静默转成字符串 "A C"。这条用 AST 判，零误报。
$parseErrors = 0
$parseTargets = @()
foreach ($d in @($srcDir, $testDir, $scriptDir)) {
    if (Test-Path $d) { $parseTargets += @(Get-ChildItem -Path $d -Recurse -File -Include *.ps1, *.psm1) }
}
foreach ($f in $parseTargets) {
    $tokens = $null; $errs = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errs)
    if ($errs -and $errs.Count -gt 0) {
        $parseErrors++
        Assert-True -Condition $false -Name "L0/parse/$($f.Name)" -Detail ($errs[0].Message)
        continue
    }
    $funcs = $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)
    foreach ($fn in $funcs) {
        $pb = $fn.Body.ParamBlock
        if (-not $pb) { continue }
        $pnames = @($pb.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        if ($pnames.Count -eq 0) { continue }
        $assigns = $fn.Body.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)
        foreach ($a in $assigns) {
            $left = $a.Left
            if ($left -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
            $vn = $left.VariablePath.UserPath
            foreach ($p in $pnames) {
                if ($p -ieq $vn -and $p -cne $vn) {
                    Assert-True -Condition $false -Name ("L0/param-shadow/{0}/{1}" -f $f.Name, $fn.Name) `
                        -Detail ("参数 `${0} 与局部 `${1} 是同一个变量（只差大小写），赋值会被静默类型转换" -f $p, $vn)
                }
            }
        }
    }
}
Assert-True -Condition ($parseErrors -eq 0) -Name 'L0/parse-all-clean'

# ---------- L0-10 脚本级 param 与局部变量同名（只差大小写）----------
# 函数内部的撞车上一节已查；脚本顶层的 param() 同样会造出带类型的变量：
#   param([string]$Root = ...)  +  $root = Get-UiaRoot ...   =>  $root 变成字符串，整条链路炸
# 这条规则在 P3 收尾时真的抓到两处（record.ps1 的 $Root/$root、quiz.ps1 的 $Hwnd/$hwnd）。
foreach ($f in $parseTargets) {
    $tk = $null; $er = $null
    $ast2 = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tk, [ref]$er)
    if ($er -and $er.Count -gt 0) { continue }
    $sbParam = $ast2.ParamBlock
    if (-not $sbParam) { continue }
    $spNames = @($sbParam.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
    if ($spNames.Count -eq 0) { continue }
    $sbAssigns = $ast2.FindAll({ param($n) $n -is [System.Management.Automation.Language.AssignmentStatementAst] }, $true)
    foreach ($a in $sbAssigns) {
        $left = $a.Left
        if ($left -isnot [System.Management.Automation.Language.VariableExpressionAst]) { continue }
        $vn = $left.VariablePath.UserPath
        foreach ($p in $spNames) {
            if ($p -ieq $vn -and $p -cne $vn) {
                Assert-True -Condition $false -Name ("L0/param-shadow-script/" + $f.Name) `
                    -Detail ("脚本级参数 `${0} 与局部 `${1} 是同一个变量（只差大小写），位于第 {2} 行" -f $p, $vn, $a.Extent.StartLineNumber)
            }
        }
    }
}

Test-Layer 'L0'