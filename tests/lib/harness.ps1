<#
  极简断言器：零依赖、可 dot-source。
  用法：
    . (Join-Path $PSScriptRoot 'lib\harness.ps1')
    Assert-True -Condition (...) -Name 'xxx'
    Test-Layer 'L1'
#>

$script:Pass = 0
$script:Fail = 0
$script:FailList = New-Object System.Collections.ArrayList

function Assert-True {
    param([bool]$Condition, [string]$Name, [string]$Detail = '')
    if ($Condition) { $script:Pass++; return }
    $script:Fail++
    [void]$script:FailList.Add("$Name :: $Detail")
    Write-Host ("  FAIL  {0}" -f $Name) -ForegroundColor Red
    if ($Detail) { Write-Host ("        {0}" -f $Detail) -ForegroundColor DarkGray }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Name)
    $a = "$Actual"; $e = "$Expected"
    Assert-True -Condition ($a -ceq $e) -Name $Name -Detail "expected=<$e> actual=<$a>"
}

function Assert-InRange {
    param($Actual, $Min, $Max, [string]$Name)
    Assert-True -Condition ($Actual -ge $Min -and $Actual -le $Max) -Name $Name -Detail "actual=<$Actual> range=[$Min,$Max]"
}

function Assert-Throws {
    param([scriptblock]$Block, [string]$Name, [string]$MessageLike = '')
    try {
        & $Block | Out-Null
        Assert-True -Condition $false -Name $Name -Detail '期望抛异常，实际正常返回'
    } catch {
        $msg = $_.Exception.Message
        if ($MessageLike) {
            Assert-True -Condition ($msg -like "*$MessageLike*") -Name $Name -Detail "异常信息不含 <$MessageLike>：$msg"
        } else {
            $script:Pass++
        }
    }
}

function Assert-NoThrow {
    param([scriptblock]$Block, [string]$Name)
    try { & $Block | Out-Null; $script:Pass++ }
    catch { Assert-True -Condition $false -Name $Name -Detail $_.Exception.Message }
}

function Test-Layer {
    param([string]$Layer)
    $status = if ($script:Fail -eq 0) { 'PASS' } else { 'FAIL' }
    Write-Host ''
    Write-Host ("{0}  pass={1} fail={2}" -f $status, $script:Pass, $script:Fail) `
        -ForegroundColor $(if ($script:Fail -eq 0) { 'Green' } else { 'Red' })
    Write-Host ("RESULT {0} pass={1} fail={2}" -f $Layer, $script:Pass, $script:Fail)
    if ($script:Fail -gt 0) {
        Write-Host '失败明细：' -ForegroundColor Yellow
        foreach ($f in $script:FailList) { Write-Host "  - $f" -ForegroundColor Yellow }
        exit 1
    }
    exit 0
}