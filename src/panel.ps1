<#
.SYNOPSIS
    作业答题 —— 图形控制面板（本地网页）。
    用 TcpListener 自写极简 HTTP，避免 HttpListener 需要的 URL ACL 权限。
    只在 127.0.0.1 上监听，带一次性 token。

.EXAMPLE
    .\panel.ps1 -Port 8765
#>
param(
    [int]$Port = 8765,
    [string]$Xhs = (Join-Path $PSScriptRoot 'quiz.ps1'),
    [string]$Runner = (Join-Path $PSScriptRoot 'batch.ps1'),
    [string]$Html = (Join-Path $PSScriptRoot 'panel.html'),
    [switch]$NoBrowser,
    [switch]$NoToken
)

$ErrorActionPreference = 'Continue'
try { $OutputEncoding = [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$token = [guid]::NewGuid().ToString('N').Substring(0, 12)
$script:sessionDir = $null
$script:runnerProc = $null
$script:flag = Join-Path $env:TEMP 'xhs_stop.flag'
$script:hits = 0
$script:lastOrigin = ''

function Get-FreePort([int]$start, [int]$tries = 20) {
    for ($p = $start; $p -lt $start + $tries; $p++) {
        try {
            $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $p)
            $l.Start(); $l.Stop(); return $p
        } catch { }
    }
    throw "找不到可用端口"
}

$Port = Get-FreePort $Port
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
$listener.Start()

$url = "http://127.0.0.1:$Port/?t=$token"
Write-Host "面板已启动：$url"
Write-Host "按 Ctrl+C 关闭"
if (-not $NoBrowser) { Start-Process msedge $url | Out-Null }

function Read-Request($client) {
    $stream = $client.GetStream()
    $stream.ReadTimeout = 5000
    $buf = New-Object byte[] 8192
    $ms = New-Object System.IO.MemoryStream
    $headerEnd = -1
    $latin = [Text.Encoding]::Latin1
    while ($headerEnd -lt 0) {
        $n = $stream.Read($buf, 0, $buf.Length)
        if ($n -le 0) { return $null }
        $ms.Write($buf, 0, $n)
        $all = $ms.ToArray()
        $s = $latin.GetString($all)
        $headerEnd = $s.IndexOf("`r`n`r`n")
    }
    $all = $ms.ToArray()
    $headText = $latin.GetString($all, 0, $headerEnd)
    $lines = $headText -split "`r`n"
    $requestLine = $lines[0]
    $headers = @{}
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $j = $lines[$i].IndexOf(':')
        if ($j -gt 0) { $headers[$lines[$i].Substring(0, $j).Trim().ToLower()] = $lines[$i].Substring($j + 1).Trim() }
    }
    $len = 0
    if ($headers.ContainsKey('content-length')) { $len = [int]$headers['content-length'] }
    $bodyStart = $headerEnd + 4
    $bodyBytes = New-Object System.Collections.Generic.List[byte]
    for ($k = $bodyStart; $k -lt $all.Length; $k++) { $bodyBytes.Add($all[$k]) }
    while ($bodyBytes.Count -lt $len) {
        $n = $stream.Read($buf, 0, [Math]::Min($buf.Length, $len - $bodyBytes.Count))
        if ($n -le 0) { break }
        for ($k = 0; $k -lt $n; $k++) { $bodyBytes.Add($buf[$k]) }
    }
    $body = ''
    if ($len -gt 0) { $body = [Text.Encoding]::UTF8.GetString($bodyBytes.ToArray()) }

    $parts = $requestLine.Split(' ')
    return [pscustomobject]@{
        Method  = $parts[0]
        RawPath = $parts[1]
        Path    = ($parts[1] -split '\?')[0]
        Query   = $(if ($parts[1].Contains('?')) { $parts[1].Substring($parts[1].IndexOf('?') + 1) } else { '' })
        Origin  = $(if ($headers.ContainsKey('origin')) { $headers['origin'] } else { '' })
        Body    = $body
    }
}
function Write-Response($client, [int]$code, [string]$ctype, [byte[]]$bytes) {
    $stream = $client.GetStream()
    $reason = switch ($code) { 200 { 'OK' } 400 { 'Bad Request' } 403 { 'Forbidden' } 404 { 'Not Found' } default { 'OK' } }
    # 允许 DSH 客户端（不同端口）跨源调用
    $cors = "Access-Control-Allow-Origin: *`r`nAccess-Control-Allow-Headers: Content-Type`r`nAccess-Control-Allow-Methods: GET, POST, OPTIONS`r`n"
    $head = "HTTP/1.1 $code $reason`r`nContent-Type: $ctype`r`nContent-Length: $($bytes.Length)`r`nCache-Control: no-store`r`n$cors`r`nConnection: close`r`n`r`n"
    $headBytes = [Text.Encoding]::UTF8.GetBytes($head)
    $stream.Write($headBytes, 0, $headBytes.Length)
    if ($bytes.Length -gt 0) { $stream.Write($bytes, 0, $bytes.Length) }
    $stream.Flush()
}

function Send-Json($client, $obj, [int]$code = 200) {
    $json = $obj | ConvertTo-Json -Depth 6 -Compress
    Write-Response $client $code 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($json))
}

function Get-Rows {
    if (-not $script:sessionDir) { return @() }
    $f = Join-Path $script:sessionDir 'ledger.jsonl'
    if (-not (Test-Path $f)) { return @() }
    @(Get-Content $f -Encoding utf8 | Where-Object { $_.Trim() } | ForEach-Object { $_ | ConvertFrom-Json })
}

function Get-Pending {
    if (-not $script:sessionDir) { return @() }
    $f = Join-Path $script:sessionDir 'pending.json'
    if (-not (Test-Path $f)) { return @() }
    try { return @(Get-Content $f -Raw -Encoding utf8 | ConvertFrom-Json) } catch { return @() }
}

function Start-Job([string]$body) {
    $job = $body | ConvertFrom-Json
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
    $script:sessionDir = Join-Path $PSScriptRoot "..\runs\session_$stamp"
    New-Item -ItemType Directory -Force -Path $script:sessionDir | Out-Null
    $jobPath = Join-Path $script:sessionDir 'job.json'
    $job | ConvertTo-Json -Depth 6 | Out-File -Encoding utf8 $jobPath

    if (Test-Path $script:flag) { Remove-Item $script:flag -Force -ErrorAction SilentlyContinue }
    $procArgs = @('-NoProfile', '-File', $Runner, '-Job', $jobPath, '-SessionDir', $script:sessionDir, '-FlagPath', $script:flag)
    $script:runnerProc = Start-Process pwsh -ArgumentList $procArgs -PassThru -WindowStyle Hidden
    return $script:sessionDir
}

Write-Host "token=$token"

try {
    while ($true) {
        $client = $listener.AcceptTcpClient()
        try {
            $client.ReceiveTimeout = 5000
            $req = Read-Request $client
            if (-not $req) { continue }

            $q = @{}
            if ($req.Query) {
                foreach ($kv in $req.Query.Split('&')) {
                    $p = $kv.Split('=', 2)
                    if ($p.Count -eq 2) { $q[$p[0]] = [uri]::UnescapeDataString($p[1]) }
                }
            }
            $script:hits++
            $script:lastOrigin = $req.Origin
            $ok = if ($NoToken) { $true } else { $q['t'] -eq $token }

            if ($req.Method -eq 'OPTIONS') { Write-Response $client 204 'text/plain' ([byte[]]@()); $client.Close(); continue }

            switch ($req.Path) {
                '/' {
                    $pageBytes = [IO.File]::ReadAllBytes($Html)
                    Write-Response $client 200 'text/html; charset=utf-8' $pageBytes
                }
                '/api/status' {
                    if (-not $ok) { Send-Json $client @{ error = 'token' } 403; break }
                    $st = $null
                    if ($script:sessionDir) {
                        $sf = Join-Path $script:sessionDir 'status.json'
                        if (Test-Path $sf) { try { $st = Get-Content $sf -Raw -Encoding utf8 | ConvertFrom-Json } catch { } }
                    }
                    if (-not $st) { $st = [pscustomobject]@{ phase = 'idle'; total = 0; done = 0; current = 0; elapsed = 0; state = 'idle' } }
                    Send-Json $client @{ status = $st; rows = @(Get-Rows); pending = @(Get-Pending); hits = $script:hits; lastOrigin = $script:lastOrigin }
                }
                '/api/start' {
                    if (-not $ok) { Send-Json $client @{ error = 'token' } 403; break }
                    $dir = Start-Job $req.Body
                    Send-Json $client @{ ok = $true; session = $dir }
                }
                '/api/stop' {
                    if (-not $ok) { Send-Json $client @{ error = 'token' } 403; break }
                    Set-Content -Path $script:flag -Value (Get-Date -Format 'o') -Encoding utf8
                    Send-Json $client @{ ok = $true }
                }
                '/api/decide' {
                    if (-not $ok) { Send-Json $client @{ error = 'token' } 403; break }
                    $d = $req.Body | ConvertFrom-Json
                    $out = & $Xhs select -Q ([int]$d.no) -Option ([string]$d.letters) 2>&1
                    if ($script:sessionDir) {
                        # 裁决后把该题从待确认队列里移除，避免卡片不消失
                        $pf = Join-Path $script:sessionDir 'pending.json'
                        if (Test-Path $pf) {
                            try {
                                $rest = @(Get-Content $pf -Raw -Encoding utf8 | ConvertFrom-Json | Where-Object { [int]$_.no -ne [int]$d.no })
                                if ($rest.Count -gt 0) { $rest | ConvertTo-Json -Depth 4 | Out-File -Encoding utf8 $pf }
                                else { Remove-Item $pf -Force }
                            } catch { }
                        }
                        $row = [pscustomobject]@{
                            ts = (Get-Date -Format 'o'); no = [int]$d.no; type = ''; stem = ''
                            searched = ''; second = ''; final = [string]$d.letters; confidence = 'manual'
                            note = 'decided'; applied = $true; exact = $true; ms = 0; state = 'done'; error = ($out -join ' ')
                        }
                        ($row | ConvertTo-Json -Depth 5 -Compress) | Add-Content -Path (Join-Path $script:sessionDir 'ledger.jsonl') -Encoding utf8
                    }
                    Send-Json $client @{ ok = $true; output = ($out -join "`n") }
                }
                '/api/ledger' {
                    if (-not $ok) { Send-Json $client @{ error = 'token' } 403; break }
                    $f = if ($script:sessionDir) { Join-Path $script:sessionDir 'ledger.md' } else { '' }
                    $text = if ($f -and (Test-Path $f)) { Get-Content $f -Raw -Encoding utf8 } else { '还没有台账' }
                    Write-Response $client 200 'text/plain; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($text))
                }
                default {
                    Write-Response $client 404 'text/plain; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes('not found'))
                }
            }
        } catch {
            try { Send-Json $client @{ error = $_.Exception.Message } 400 } catch { }
        } finally {
            $client.Close()
        }
    }
}
finally {
    $listener.Stop()
    if ($script:flag -and (Test-Path $script:flag)) { Remove-Item $script:flag -Force -ErrorAction SilentlyContinue }
}