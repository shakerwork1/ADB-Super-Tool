# AdbSuperTool.ps1 - Entry point for ADB Super Tool

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$srcDir = $PSScriptRoot
. (Join-Path $srcDir 'Core.ps1')
. (Join-Path $srcDir 'Ui.ps1')
. (Join-Path $srcDir 'Device.ps1')
. (Join-Path $srcDir 'Backup.ps1')
. (Join-Path $srcDir 'Tweaks.ps1')
. (Join-Path $srcDir 'Apps.ps1')
. (Join-Path $srcDir 'Screen.ps1')
. (Join-Path $srcDir 'Storage.ps1')

function Show-Usage {
    $lines = @(
        ("{0} v{1} - Android control, backup and screen toolkit for Windows" -f $script:AppName, $script:AppVersion),
        '',
        'Usage:',
        '  ADB-Super-Tool.bat                 Start the interactive menu',
        '  ADB-Super-Tool.bat --doctor        Check ADB, scrcpy, folders and device',
        '  ADB-Super-Tool.bat --version       Print the version',
        '  ADB-Super-Tool.bat --help          Show this help',
        '',
        'Options:',
        '  --adb <path>      Path to adb.exe (or set ADB_SUPER_TOOL_ADB)',
        '  --scrcpy <path>   Path to scrcpy.exe (or set ADB_SUPER_TOOL_SCRCPY)',
        '  --output <dir>    Output folder (default: Desktop\ADB-Super-Tool)',
        '  --data <dir>      State/log folder (default: %LOCALAPPDATA%\ADB-Super-Tool)',
        '  --no-clear        Do not clear the console between menus',
        '',
        'Tool discovery order:',
        '  1. Command-line option / environment variable',
        '  2. tools\platform-tools\adb.exe and tools\scrcpy\scrcpy.exe (created by Setup.bat)',
        '  3. The tool folder and its parent folder (for example an existing platform-tools folder)',
        '  4. System PATH',
        '',
        'First time? Run Setup.bat to download Android Platform Tools and scrcpy.'
    )
    Write-Output ($lines -join "`r`n")
}

function Show-AboutScreen {
    Write-UiTitle 'About'
    Write-UiInfo ('  {0} v{1}' -f $script:AppName, $script:AppVersion)
    Write-UiInfo '  Android control, backup and screen toolkit for Windows PowerShell.'
    Write-UiBlank
    Write-UiInfo ('  Output folder : {0}' -f $script:OutputRoot)
    Write-UiInfo ('  Data folder   : {0}' -f $script:DataDir)
    Write-UiInfo ('  Session log   : {0}' -f $script:LogFile)
    Write-UiBlank
    Write-UiInfo '  Features: device diagnostics, backups, reversible tweaks, app manager,'
    Write-UiInfo '            storage tools, screen mirroring/recording and screenshots.'
    Write-UiBlank
    Write-UiDim '  Requires: Android Platform Tools (adb) and optionally scrcpy.'
    Write-UiDim '  Both are open-source tools by Google and Genymobile (Apache-2.0); they are not bundled.'
    Write-UiDim '  Run Setup.bat to download them into the tools folder.'
    Write-UiBlank
}

# ---------------------------------------------------------------------------
# Argument parsing
# ---------------------------------------------------------------------------

$rawArgs = @($args)
$optShowHelp = $false
$optShowVersion = $false
$optDoctor = $false
$optNoClear = $false
$optAdb = $null
$optScrcpy = $null
$optOutput = $null
$optData = $null
$argError = $null

for ($i = 0; $i -lt $rawArgs.Count; $i++) {
    $a = [string]$rawArgs[$i]
    switch -Regex ($a) {
        '^(--help|-h|-\?|/help)$'   { $optShowHelp = $true; continue }
        '^(--version|-v)$'          { $optShowVersion = $true; continue }
        '^--doctor$'                { $optDoctor = $true; continue }
        '^--no-clear$'              { $optNoClear = $true; continue }
        '^--adb$'                   { if ($i + 1 -lt $rawArgs.Count) { $i++; $optAdb = [string]$rawArgs[$i] } else { $argError = 'Missing value for --adb' }; continue }
        '^--scrcpy$'                { if ($i + 1 -lt $rawArgs.Count) { $i++; $optScrcpy = [string]$rawArgs[$i] } else { $argError = 'Missing value for --scrcpy' }; continue }
        '^--output$'                { if ($i + 1 -lt $rawArgs.Count) { $i++; $optOutput = [string]$rawArgs[$i] } else { $argError = 'Missing value for --output' }; continue }
        '^--data$'                  { if ($i + 1 -lt $rawArgs.Count) { $i++; $optData = [string]$rawArgs[$i] } else { $argError = 'Missing value for --data' }; continue }
        default                     { $argError = ('Unknown option: ' + $a); continue }
    }
}

if ($argError) {
    Write-Output ('Error: ' + $argError)
    Show-Usage
    exit 2
}

if ($optShowHelp) { Show-Usage; exit 0 }
if ($optShowVersion) { Write-Output ('{0} {1}' -f $script:AppName, $script:AppVersion); exit 0 }

Initialize-ToolContext -AdbPath $optAdb -ScrcpyPath $optScrcpy -OutputRootOverride $optOutput -DataDirOverride $optData

if ($optDoctor) {
    $items = Get-DoctorItems
    $ok = Show-DoctorReport -Items $items
    if ($ok) { exit 0 } else { exit 1 }
}

# Interactive mode: use UTF-8 so device output (for example Arabic contact names) is captured correctly.
try {
    [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
} catch { }
try {
    if ([string]::IsNullOrWhiteSpace($Host.UI.RawUI.WindowTitle) -or $Host.UI.RawUI.WindowTitle -notlike '*ADB Super Tool*') {
        $Host.UI.RawUI.WindowTitle = 'ADB Super Tool v' + $script:AppVersion
    }
} catch { }

if ($optNoClear) { $script:NoClearUi = $true } else { $script:NoClearUi = $false }

try {
    :mainLoop while ($true) {
        if (-not $script:NoClearUi) { try { Clear-Host } catch { } }
        $deviceLabel = Get-DeviceStatusLabel
        Write-UiBanner -DeviceLabel $deviceLabel
        Write-UiBlank
        Write-UiInfo '  [1] Device & Diagnostics   - overview, report, largest files, apps, Wi-Fi'
        Write-UiInfo '  [2] Backup & Export        - photos, videos, audio, files, contacts/SMS, full backup'
        Write-UiInfo '  [3] Performance & Battery  - animations, battery tweaks, Private DNS'
        Write-UiInfo '  [4] App Manager            - disable/enable apps, debloat presets, APK, launch'
        Write-UiInfo '  [5] Storage & Cleanup      - caches, safe trash, reclaim space'
        Write-UiInfo '  [6] Screen & Recording     - mirror, record (with audio), screenshot'
        Write-UiInfo '  [7] Interface & Extras     - status bar icons, volume, DND, ADB prompt'
        Write-UiInfo '  [8] Reset / Restore        - undo everything this tool changed'
        Write-UiBlank
        Write-UiInfo '  [D] Doctor                 - check ADB, scrcpy, folders and connection'
        Write-UiInfo '  [S] Switch active device'
        Write-UiInfo '  [A] About'
        Write-UiInfo '  [0] Exit'
        Write-UiBlank
        $choice = Read-UiLine 'Select an option'
        if ([string]::IsNullOrWhiteSpace($choice)) { break mainLoop }
        switch -Regex ($choice) {
            '^1$'      { Show-DeviceMenu }
            '^2$'      { Show-BackupMenu }
            '^3$'      { Show-PerformanceMenu }
            '^4$'      { Show-AppsMenu }
            '^5$'      { Show-StorageMenu }
            '^6$'      { Show-ScreenMenu }
            '^7$'      { Show-InterfaceMenu }
            '^8$'      { Show-ResetMenu }
            '^(?i)d$'  { $items = Get-DoctorItems; [void](Show-DoctorReport -Items $items); Wait-UiContinue }
            '^(?i)s$'  {
                if (Select-ActiveDevice -Force) { Write-UiSuccess ('Active device: ' + $script:ActiveSerial) }
                else { Write-UiInfo '  No device selected.' }
                Wait-UiContinue
            }
            '^(?i)a$'  { Show-AboutScreen; Wait-UiContinue }
            '^0$'      { break mainLoop }
            default    { Write-UiWarn 'Invalid option. Enter a number from the menu.'; Wait-UiContinue }
        }
    }
    if (-not $script:NoClearUi) { try { Clear-Host } catch { } }
    Write-UiSuccess ('Thank you for using ' + $script:AppName + '. Goodbye!')
    exit 0
} catch {
    Write-UiBlank
    Write-UiError ('Unexpected error: ' + $_.Exception.Message)
    if (-not [string]::IsNullOrWhiteSpace($script:LogFile)) {
        Write-UiInfo ('  Details were written to: ' + $script:LogFile)
    }
    Write-Log ('FATAL: ' + $_.Exception.ToString()) 'ERROR'
    try { Wait-UiContinue 'Press Enter to close' } catch { }
    exit 1
}
