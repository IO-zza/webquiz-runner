<#
  Assistant（io 层）—— 侧边栏提问。
  两处提速：
    1. 终止判据交给 engine/Answer.Test-AnswerArrived（可单测），轮询粒度从 300ms 降到 PollMs（默认 120ms）
    2. 文本用 TextPattern 直接读，不再 Ctrl+A/Ctrl+C 搬剪贴板（省 770ms/卷，并消灭高亮污染整族 bug）
  事件回调只作为「提前唤醒」的优化；权威判据永远是轮询，因为 Chromium 上事件不保证触发。
#>

Import-Module (Join-Path $PSScriptRoot 'Uia.psm1')
Import-Module (Join-Path $PSScriptRoot 'Input.psm1')
Import-Module (Join-Path $PSScriptRoot '..\engine\Answer.psm1')

function Send-QuestionToAssistant {
    param(
        [Parameter(Mandatory)]$Root,
        [Parameter(Mandatory)]$Document,
        [Parameter(Mandatory)][string]$Question,
        [int]$TimeoutSec = 45,
        [AllowEmptyString()][string]$Hint = '',
        [int]$PollMs = 120,
        [int]$MinStable = 2,
        [string]$MarkerPattern = '(?:这道题的)?(?:正确)?答案(?:是|为)?\s*[：:]?'
    )
    $box = Find-InputBox -Root $Root -Hint $Hint
    if (-not $box) { throw '找不到侧边栏输入框：先在浏览器工具栏点开问答助手图标' }

    $vp = $null
    if ($box.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$vp)) {
        $vp.SetValue($Question)
    } else {
        Set-Clipboard -Value $Question
        $box.SetFocus()
        Start-Sleep -Milliseconds 80
        Invoke-KeyCombo -Combo 'paste'
    }
    $box.SetFocus()
    Start-Sleep -Milliseconds 60

    $before = Get-DocumentText -Document $Document
    if ($null -eq $before) { $before = '' }
    $markBefore = Get-MarkerCount -Text $before -Pattern $MarkerPattern

    $sw = [Diagnostics.Stopwatch]::StartNew()
    Invoke-KeyTap -Key 'enter'

    $previousLength = -1
    $stable = 0
    $text = $before
    $deadline = $TimeoutSec * 1000
    while ($true) {
        Start-Sleep -Milliseconds $PollMs
        $live = Get-DocumentText -Document $Document
        if ($null -eq $live) { $live = '' }
        $mark = Get-MarkerCount -Text $live -Pattern $MarkerPattern
        $verdict = Test-AnswerArrived -PreviousLength $previousLength -CurrentLength $live.Length `
            -StableCount $stable -MarkBefore $markBefore -MarkAfter $mark -ElapsedMs $sw.ElapsedMilliseconds `
            -WaitMs $deadline -MinStable $MinStable
        $previousLength = $live.Length
        $stable = $verdict.Stable
        $text = $live
        if ($verdict.Done) { break }
    }

    $scope = Select-AnswerScope -Text $text -Key $Question
    $letters = @(Parse-AnswerLetters -Scope $scope)
    $block = Get-AnswerBlock -Scope $scope

    return [pscustomobject]@{
        Letters = $letters
        Block   = $block
        Ms      = [int]$sw.ElapsedMilliseconds
        TimedOut = ($letters.Count -eq 0)
        Text    = $text
    }
}

function Wait-DocumentTextChanged {
    <#
      轻量等待：给「点完之后页面重绘」这类场景用。
      比固定 Start-Sleep 准，也比事件注册稳（事件在 Chromium 上偶发不触发）。
    #>
    param(
        [Parameter(Mandatory)]$Document,
        [int]$TimeoutMs = 1200,
        [int]$PollMs = 60
    )
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $prev = Get-DocumentText -Document $Document
    $prevLen = if ($null -eq $prev) { -1 } else { $prev.Length }
    $stable = 0
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
        Start-Sleep -Milliseconds $PollMs
        $cur = Get-DocumentText -Document $Document
        $curLen = if ($null -eq $cur) { -1 } else { $cur.Length }
        if ($curLen -eq $prevLen) { $stable++ } else { $stable = 0 }
        $prevLen = $curLen
        if ($stable -ge 2) { return [pscustomobject]@{ Settled = $true; Ms = [int]$sw.ElapsedMilliseconds } }
    }
    return [pscustomobject]@{ Settled = $false; Ms = [int]$sw.ElapsedMilliseconds }
}

Export-ModuleMember -Function Send-QuestionToAssistant, Wait-DocumentTextChanged