<#
  Control（io 层）—— 停止信号。
  存在理由：README 承诺「250ms 内中断」，但这句承诺原来没有任何测试托底（BUG-14）。
  变成函数以后，时延就可以被测量、被断言。
#>

function Get-DirectoryOrEmpty {
    # Split-Path 不接受 -LiteralPath，统一走 .NET
    param([Parameter(Mandatory)][string]$Path)
    try { return [System.IO.Path]::GetDirectoryName($Path) } catch { return '' }
}

function Set-StopFlag {
    param([Parameter(Mandatory)][string]$Path)
    $dir = Get-DirectoryOrEmpty -Path $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    Set-Content -LiteralPath $Path -Value (Get-Date -Format 'o') -Encoding utf8
}

function Test-StopFlag {
    param([Parameter(Mandatory)][string]$Path)
    return (Test-Path -LiteralPath $Path)
}

function Clear-StopFlag {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue }
}

function Wait-StopFlag {
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$IntervalMs = 50,
        [int]$TimeoutMs = 10000
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        if (Test-Path -LiteralPath $Path) { return [pscustomobject]@{ Stopped = $true; Ms = [int]$sw.ElapsedMilliseconds } }
        Start-Sleep -Milliseconds $IntervalMs
    }
    return [pscustomobject]@{ Stopped = $false; Ms = [int]$sw.ElapsedMilliseconds }
}

Export-ModuleMember -Function Set-StopFlag, Test-StopFlag, Clear-StopFlag, Wait-StopFlag