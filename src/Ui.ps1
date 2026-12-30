# Ui.ps1 - Console UI helpers for ADB Super Tool

function Write-UiBlank {
    if ($script:SuppressUi) { return }
    Write-Host ''
}

function Write-UiInfo {
    param([string]$Text = '')
    if ($script:SuppressUi) { return }
    Write-Host $Text
}

function Write-UiDim {
    param([string]$Text = '')
    if ($script:SuppressUi) { return }
    Write-Host $Text -ForegroundColor DarkGray
}

function Write-UiSuccess {
    param([string]$Text)
    if ($script:SuppressUi) { return }
    Write-Host ('  [OK] ' + $Text) -ForegroundColor Green
}

function Write-UiWarn {
    param([string]$Text)
    if ($script:SuppressUi) { return }
    Write-Host ('  [!!] ' + $Text) -ForegroundColor Yellow
}

function Write-UiError {
    param([string]$Text)
    if ($script:SuppressUi) { return }
    Write-Host ('  [XX] ' + $Text) -ForegroundColor Red
}

function Write-UiTitle {
    param([string]$Text)
    if ($script:SuppressUi) { return }
    Write-Host ''
    Write-Host ('=' * 68) -ForegroundColor DarkCyan
    Write-Host ('  ' + $Text.ToUpperInvariant()) -ForegroundColor Cyan
    Write-Host ('=' * 68) -ForegroundColor DarkCyan
}

function Write-UiBanner {
    param([string]$DeviceLabel = '')
    if ($script:SuppressUi) { return }
    Write-Host ''
    Write-Host '  ================================================================' -ForegroundColor DarkCyan
    Write-Host ('    {0}  v{1}' -f $script:AppName.ToUpperInvariant(), $script:AppVersion) -ForegroundColor Cyan
    Write-Host '    Android control, backup and screen toolkit for Windows' -ForegroundColor Gray
    Write-Host '  ================================================================' -ForegroundColor DarkCyan
    if (-not [string]::IsNullOrWhiteSpace($DeviceLabel)) {
        Write-Host ('    Device: ' + $DeviceLabel) -ForegroundColor DarkGray
    }
}

function Show-UiMenu {
    param(
        [string]$Title,
        [string[]]$Items,
        [string]$Footer = ''
    )
    Write-UiTitle $Title
    Write-UiBlank
    foreach ($item in @($Items)) { Write-UiInfo ('  ' + $item) }
    if (-not [string]::IsNullOrWhiteSpace($Footer)) {
        Write-UiBlank
        Write-UiDim ('  ' + $Footer)
    }
    Write-UiBlank
}

function Read-UiLine {
    param(
        [string]$Prompt,
        [string]$Default = ''
    )
    $value = $null
    if ($null -ne $script:UiInputProvider) {
        $value = & $script:UiInputProvider $Prompt
        if ($null -eq $value) { return '' }
    } else {
        $display = $Prompt
        if ($Default -ne '') { $display = '{0} [{1}]' -f $Prompt, $Default }
        $value = Read-Host -Prompt $display
        if ($null -eq $value) { return '' }
    }
    $text = ([string]$value).Trim()
    if ($text -eq '' -and $Default -ne '') { return $Default }
    return $text
}

function Read-UiConfirm {
    param(
        [string]$Prompt,
        [switch]$DefaultYes
    )
    $hint = if ($DefaultYes) { '(Y/n)' } else { '(y/N)' }
    $answer = Read-UiLine ('{0} {1}' -f $Prompt, $hint)
    if ($answer -eq '') { return [bool]$DefaultYes.IsPresent }
    return ($answer -match '^(?i)y(es)?$')
}

function Read-UiKeyword {
    param(
        [string]$Prompt,
        [string]$Keyword
    )
    $answer = Read-UiLine $Prompt
    return ($answer -ceq $Keyword)
}

function Wait-UiContinue {
    param([string]$Prompt = 'Press Enter to continue')
    [void](Read-UiLine $Prompt)
}
