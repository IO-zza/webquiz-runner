<#
.SYNOPSIS
    把仓库里的 skill/SKILL.md 安装（覆盖）到 DSH skills 目录。

.DESCRIPTION
    仓库是唯一副本来源；本脚本只做「复制到 DSH 认识的位置」这一件事。
    DSH 的 skills 目录默认在 $env:DSH_HOME\skills（未设置则 ~\.dsh\skills）。
    目标目录名固定为 webquiz-runner，覆盖前会备份旧文件。

.EXAMPLE
    pwsh scripts\install-skill.ps1
    pwsh scripts\install-skill.ps1 -WhatIf
#>
param(
    [string]$TargetRoot = '',
    [switch]$WhatIf
)

$ErrorActionPreference = 'Stop'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$repo = Split-Path $PSScriptRoot -Parent
$source = Join-Path $repo 'skill\SKILL.md'
if (-not (Test-Path -LiteralPath $source)) { throw "找不到源文件: $source" }

if (-not $TargetRoot) {
    $homeDir = $env:DSH_HOME
    if (-not $homeDir) { $homeDir = Join-Path $env:USERPROFILE '.dsh' }
    $TargetRoot = Join-Path $homeDir 'skills'
}

$destDir = Join-Path $TargetRoot 'webquiz-runner'
$destFile = Join-Path $destDir 'SKILL.md'

Write-Host ("源文件 : {0}" -f $source)
Write-Host ("目标   : {0}" -f $destFile)

if ($WhatIf) {
    Write-Host '（WhatIf：不写入）'
    return
}

if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Force -Path $destDir | Out-Null }

if (Test-Path -LiteralPath $destFile) {
    $backup = "$destFile.bak"
    Copy-Item -LiteralPath $destFile -Destination $backup -Force
    Write-Host ("已备份旧文件 -> {0}" -f $backup)
}

Copy-Item -LiteralPath $source -Destination $destFile -Force
$size = (Get-Item -LiteralPath $destFile).Length
Write-Host ("已安装：{0} 行 / {1} 字节" -f (Get-Content -LiteralPath $destFile).Count, $size)
Write-Host 'DSH 会在新会话加载 skill；当前会话如已加载旧版，重开一次对话即可。'