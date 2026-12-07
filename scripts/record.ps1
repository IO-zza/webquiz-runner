<#
  录制器：把当前浏览器页面的无障碍树 dump 成夹具 JSON。
  与 src/host.ps1 共用同一个快照实现（src/io/Uia.psm1 的 Get-UiaSnapshot），
  所以「录下来的形状」和「线上跑的形状」天生一致——这是 L3 回放能代表线上路径的前提。

  用法：
    .\record.ps1                                  # 自动找最大的浏览器窗口
    .\record.ps1 -TabMatch '整卷预览'              # 先切到指定标签（会改变当前标签页）
    .\record.ps1 -Out tests\fixtures\uia\new.json
#>
param(
    [int]$Hwnd = 0,
    [string]$TabMatch = '',
    [string]$Out = '',
    [int]$MaxNodes = 4000,
    [string]$Root = (Split-Path $PSScriptRoot -Parent)
)

$ErrorActionPreference = 'Stop'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

Import-Module (Join-Path $Root 'src\io\Uia.psm1') -Force

$handle = Get-BrowserHandle -Hwnd $Hwnd
$winRoot = Get-UiaRoot -Handle $handle
$tabUsed = ''
if ($TabMatch) { $tabUsed = [string](Select-TargetTab -Root $winRoot -Match $TabMatch) }
$doc = Get-UiaDocument -Root $winRoot
$nodes = @(Get-UiaSnapshot -Document $doc -MaxNodes $MaxNodes)

# 只留可序列化的字段（El 是活对象，写进 JSON 会变成一堆噪音）
$clean = @($nodes | ForEach-Object {
        [pscustomobject]@{ depth = $_.depth; type = $_.type; name = $_.name; x = $_.x; y = $_.y; w = $_.w; h = $_.h }
    })

if (-not $Out) {
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $Out = Join-Path $Root "tests\fixtures\uia\record_$stamp.json"
}
$dir = [System.IO.Path]::GetDirectoryName($Out)
if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
$clean | ConvertTo-Json -Depth 4 | Out-File -LiteralPath $Out -Encoding utf8

$byType = @($clean | Group-Object type | Sort-Object Count -Descending | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ' '
"窗口      : $($winRoot.Current.Name)"
"文档      : $($doc.Current.Name)"
if ($tabUsed) { "标签      : $tabUsed" }
"节点      : $($clean.Count)  ->  $Out"
"类型分布  : $byType"
"选项行    : radio=$(@($clean | Where-Object type -eq 'RadioButton').Count) check=$(@($clean | Where-Object type -eq 'CheckBox').Count) group=$(@($clean | Where-Object type -eq 'Group').Count)"