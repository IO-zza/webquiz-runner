<#
  Screen（io 层）—— 一次截屏，多次采样。
  旧实现每判定一个选项就 CopyFromScreen 一次（27 题 × 4 选项 = 108 次截图），
  这里改成「取一块包含目标区域的位图 → 从中裁剪多个采样窗口」。
  判定本身（阈值、三值语义）在 engine/Probe.psm1，本文件只负责取像素。
#>

Add-Type -AssemblyName System.Drawing
Import-Module (Join-Path $PSScriptRoot '..\engine\Probe.psm1')

function Get-ScreenSnapshot {
    param(
        [Parameter(Mandatory)][int]$X,
        [Parameter(Mandatory)][int]$Y,
        [Parameter(Mandatory)][int]$Width,
        [Parameter(Mandatory)][int]$Height
    )
    if ($Width -le 0 -or $Height -le 0) { throw "probe-invalid-rect: 截图区域 $Width x $Height" }
    $bmp = New-Object System.Drawing.Bitmap $Width, $Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    try { $g.CopyFromScreen($X, $Y, 0, 0, (New-Object System.Drawing.Size $Width, $Height)) }
    finally { $g.Dispose() }
    return $bmp
}

function Get-SamplesFromBitmap {
    # 从快照里按偏移取样本；纯读取，不判定
    param(
        [Parameter(Mandatory)]$Bitmap,
        [Parameter(Mandatory)]$Offset,
        $Calibration = $null
    )
    if (-not $Calibration) { $Calibration = Get-DefaultCalibration }
    $samples = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $Calibration.SampleW; $i += $Calibration.Step) {
        for ($j = 0; $j -lt $Calibration.SampleH; $j += $Calibration.Step) {
            $px = $Offset.X + $i
            $py = $Offset.Y + $j
            if ($px -lt 0 -or $py -lt 0 -or $px -ge $Bitmap.Width -or $py -ge $Bitmap.Height) { continue }
            $c = $Bitmap.GetPixel($px, $py)
            $samples.Add([pscustomobject]@{ R = [int]$c.R; B = [int]$c.B })
        }
    }
    return $samples.ToArray()
}

function Get-MarkerFractionFromBitmap {
    # 给若干个 rect，返回每个 rect 的蓝色占比（-1 表示几何越界，调用方必须当错误处理）
    param(
        [Parameter(Mandatory)]$Bitmap,
        [Parameter(Mandatory)][int]$OriginX,
        [Parameter(Mandatory)][int]$OriginY,
        [AllowEmptyCollection()][object[]]$Rects = @(),
        $Calibration = $null
    )
    if (-not $Calibration) { $Calibration = Get-DefaultCalibration }
    $out = foreach ($r in $Rects) {
        $mb = Get-MarkerBounds -Rect $r -Calibration $Calibration
        $off = [pscustomobject]@{ X = $mb.X - $OriginX; Y = $mb.Y - $OriginY }
        if ($off.X -lt 0 -or $off.Y -lt 0 -or ($off.X + $Calibration.SampleW) -gt $Bitmap.Width -or ($off.Y + $Calibration.SampleH) -gt $Bitmap.Height) {
            [pscustomobject]@{ Fraction = -1.0; Hit = 'unknown'; Reason = 'out-of-snapshot' }
        } else {
            $samples = @(Get-SamplesFromBitmap -Bitmap $Bitmap -Offset $off -Calibration $Calibration)
            $f = Get-BlueFraction -Samples $samples -Calibration $Calibration
            [pscustomobject]@{ Fraction = $f; Hit = (Test-MarkerHit -Fraction $f -Calibration $Calibration); Reason = '' }
        }
    }
    return @($out)
}

function Get-OptionStates {
    <#
      一次截屏判定一屏内所有选项的状态。
      Rects 必须在视口内；屏幕外的区域 GDI 会返回黑像素，蓝色占比恒为 0，
      于是「没看到」会被伪装成「未选中」——这是 R16 的教训，所以这里显式标 unknown。
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rects = @(),
        [int]$PadX = 80,
        [int]$PadY = 40,
        [int]$ScreenWidth = 0,
        [int]$ScreenHeight = 0,
        $Calibration = $null
    )
    if ($Rects.Count -eq 0) { return @() }
    if (-not $Calibration) { $Calibration = Get-DefaultCalibration }
    $x1 = [int](($Rects | Measure-Object -Property X -Minimum).Minimum) - $PadX
    $y1 = [int](($Rects | Measure-Object -Property Y -Minimum).Minimum) - $PadY
    $x2 = [int](($Rects | ForEach-Object { $_.X + [Math]::Max($_.Width, $Calibration.SampleDx + $Calibration.SampleW + 20) } | Measure-Object -Maximum).Maximum) + $PadX
    $y2 = [int](($Rects | ForEach-Object { $_.Y + $_.Height } | Measure-Object -Maximum).Maximum) + $PadY

    if ($ScreenWidth -gt 0 -and $ScreenHeight -gt 0) {
        if ($x1 -lt 0 -or $y1 -lt 0 -or $x2 -gt $ScreenWidth -or $y2 -gt $ScreenHeight) {
            return @($Rects | ForEach-Object {
                    [pscustomobject]@{ Fraction = -1.0; Hit = 'unknown'; Reason = 'offscreen' }
                })
        }
    }

    $x1 = [Math]::Max(0, $x1); $y1 = [Math]::Max(0, $y1)
    $w = [Math]::Max(1, $x2 - $x1); $h = [Math]::Max(1, $y2 - $y1)
    $bmp = Get-ScreenSnapshot -X $x1 -Y $y1 -Width $w -Height $h
    try { return @(Get-MarkerFractionFromBitmap -Bitmap $bmp -OriginX $x1 -OriginY $y1 -Rects $Rects -Calibration $Calibration) }
    finally { $bmp.Dispose() }
}

Export-ModuleMember -Function Get-ScreenSnapshot, Get-SamplesFromBitmap, Get-MarkerFractionFromBitmap, Get-OptionStates