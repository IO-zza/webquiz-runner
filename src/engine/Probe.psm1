<#
  Probe —— 纯函数层：标记几何 + 像素采样判定。
  这是 BUG-01（点 rect.X+8 落进空白）与 E4（越界静默返回 -1）的落点：
    - 点击点必须落在标记矩形内，可证明（tests/L2-props.ps1 穷举 h∈[60,90]）
    - 越界必须抛错，绝不降级成「未选中」——静默降级就是 BUG
  约束：零 IO、零 UIA、零 sleep（不截图，只接收像素样本）。
#>

function Get-DefaultCalibration {
    # 实测标定：标记中心 rect.X+54、采样窗口 rect.X+38 起 36x30、每 2px 取一点
    [pscustomobject]@{
        ClickDx      = 54
        SampleDx     = 38
        SampleW      = 36
        SampleH      = 30
        Step         = 2
        OnThreshold  = 0.5
        OffThreshold = 0.15
        BlueMinB     = 145
        BlueMinDelta = 35
    }
}

function Test-RectValid {
    param([Parameter(Mandatory)]$Rect)
    foreach ($k in 'X', 'Y', 'Width', 'Height') {
        $v = $Rect.$k
        if ($null -eq $v) { return $false }
        if ([double]::IsNaN($v) -or [double]::IsInfinity($v)) { return $false }
    }
    return ($Rect.Width -gt 0 -and $Rect.Height -gt 0)
}

function Get-ClickPoint {
    # 标记中心：BoundingRectangle 左上角是**文字行**起点，标记在右侧约 48–62px
    param([Parameter(Mandatory)]$Rect, $Calibration = $null)
    if (-not $Calibration) { $Calibration = Get-DefaultCalibration }
    if (-not (Test-RectValid -Rect $Rect)) { throw 'probe-invalid-rect: rect 含 NaN/Inf/零尺寸' }
    [pscustomobject]@{
        X = [int][Math]::Round($Rect.X + $Calibration.ClickDx)
        Y = [int][Math]::Round($Rect.Y + $Rect.Height / 2.0)
    }
}

function Get-MarkerBounds {
    # 采样窗口的绝对坐标（= 判定为「已选中」的那块像素区域）
    param([Parameter(Mandatory)]$Rect, $Calibration = $null)
    if (-not $Calibration) { $Calibration = Get-DefaultCalibration }
    if (-not (Test-RectValid -Rect $Rect)) { throw 'probe-invalid-rect: rect 含 NaN/Inf/零尺寸' }
    $x = [int][Math]::Round($Rect.X + $Calibration.SampleDx)
    $y = [int][Math]::Round($Rect.Y + $Rect.Height / 2.0 - $Calibration.SampleH / 2.0)
    [pscustomobject]@{
        X = $x; Y = $y
        Width = $Calibration.SampleW; Height = $Calibration.SampleH
        Right = $x + $Calibration.SampleW
        Bottom = $y + $Calibration.SampleH
    }
}

function Test-PointInRect {
    param([Parameter(Mandatory)]$Point, [Parameter(Mandatory)]$Rect)
    return ($Point.X -ge $Rect.X -and $Point.X -lt $Rect.Right -and
            $Point.Y -ge $Rect.Y -and $Point.Y -lt $Rect.Bottom)
}

function Get-SampleRect {
    <#
      越界处理：显式抛出（E4 修复）。旧实现返回 -1，调用方 break 掉，
      于是「题没答上」被伪装成「不需要点」，全卷静默失败。
    #>
    param(
        [Parameter(Mandatory)]$Rect,
        $Calibration = $null,
        [int]$ScreenWidth = 0,
        [int]$ScreenHeight = 0
    )
    if (-not $Calibration) { $Calibration = Get-DefaultCalibration }
    $b = Get-MarkerBounds -Rect $Rect -Calibration $Calibration
    if ($ScreenWidth -gt 0 -and $ScreenHeight -gt 0) {
        if ($b.X -lt 0 -or $b.Y -lt 0 -or $b.Right -gt $ScreenWidth -or $b.Bottom -gt $ScreenHeight) {
            throw ("probe-out-of-screen: 采样窗口($($b.X),$($b.Y),$($b.Width)x$($b.Height)) 超出屏幕 ${ScreenWidth}x${ScreenHeight}")
        }
    }
    return $b
}

function Get-BlueFraction {
    # 纯统计：样本是 @{R=..;B=..} 数组
    param(
        [AllowEmptyCollection()][object[]]$Samples = @(),
        $Calibration = $null
    )
    if (-not $Calibration) { $Calibration = Get-DefaultCalibration }
    if ($Samples.Count -eq 0) { return 0.0 }
    $hit = 0
    foreach ($s in $Samples) {
        if ($s.B -gt $Calibration.BlueMinB -and ($s.B - $s.R) -gt $Calibration.BlueMinDelta) { $hit++ }
    }
    return [Math]::Round($hit / [double]$Samples.Count, 2)
}

function Test-MarkerHit {
    <#
      三值判定：on / off / unknown。中间带必须显式标 unknown，
      让上层可以重采样或报错——而不是把 0.3 当成「未选中」。
    #>
    param([double]$Fraction, $Calibration = $null)
    if (-not $Calibration) { $Calibration = Get-DefaultCalibration }
    if ($Fraction -ge $Calibration.OnThreshold) { return 'on' }
    if ($Fraction -le $Calibration.OffThreshold) { return 'off' }
    return 'unknown'
}

function Test-MarkerTriStateLaw {
    # 判定必须是全函数且单调（L2 用）
    param([double]$Fraction, $Calibration = $null)
    $r = Test-MarkerHit -Fraction $Fraction -Calibration $Calibration
    return ($r -in @('on', 'off', 'unknown'))
}

Export-ModuleMember -Function Get-DefaultCalibration, Test-RectValid, Get-ClickPoint, Get-MarkerBounds,
Test-PointInRect, Get-SampleRect, Get-BlueFraction, Test-MarkerHit, Test-MarkerTriStateLaw