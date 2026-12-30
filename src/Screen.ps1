# Screen.ps1 - Screen mirroring, recording, screenshots and interface extras

# ---------------------------------------------------------------------------
# Argument builders (pure, unit-tested)
# ---------------------------------------------------------------------------

function Build-ScrcpyMirrorArgs {
    param([string]$Serial = '')
    $list = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Serial)) { $list.Add(('--serial={0}' -f $Serial)) }
    return $list.ToArray()
}

function Build-ScrcpyRecordArgs {
    param(
        [Parameter(Mandatory = $true)][string]$RecordPath,
        [switch]$NoMirror,
        [ValidateSet('none', 'device', 'mic')][string]$Audio = 'none',
        [int]$DurationSeconds = 0,
        [switch]$AudioSupported,
        [string]$Serial = ''
    )
    $list = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Serial)) { $list.Add(('--serial={0}' -f $Serial)) }
    if ($NoMirror) {
        $list.Add('--no-playback')
        $list.Add('--no-window')
    }
    if ($AudioSupported) {
        switch ($Audio) {
            'none'   { $list.Add('--no-audio') }
            'device' { $list.Add('--audio-source=output') }
            'mic'    { $list.Add('--audio-source=mic'); $list.Add('--no-audio-playback') }
        }
    }
    if ($DurationSeconds -gt 0) { $list.Add(('--time-limit={0}' -f $DurationSeconds)) }
    $list.Add(('--record={0}' -f $RecordPath))
    return $list.ToArray()
}

function Get-ScrcpyAudioSupport {
    $version = Get-ScrcpyVersion
    if ([string]::IsNullOrWhiteSpace($version)) { return $false }
    return (Test-VersionAtLeast -Version $version -Major 2 -Minor 0)
}

# ---------------------------------------------------------------------------
# scrcpy execution
# ---------------------------------------------------------------------------

function Test-ScrcpyAvailable {
    if ([string]::IsNullOrWhiteSpace($script:ScrcpyPath) -or -not (Test-Path -LiteralPath $script:ScrcpyPath -PathType Leaf)) {
        Write-UiError 'scrcpy.exe was not found. Run Setup.bat or copy scrcpy into the tool folder.'
        return $false
    }
    return $true
}

function Invoke-Scrcpy {
    param([string[]]$Arguments)
    if (-not (Test-ScrcpyAvailable)) { return 127 }
    Write-Log ('scrcpy ' + ($Arguments -join ' '))
    $code = 1
    $previousEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $script:ScrcpyPath @Arguments 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { Write-UiDim $_.ToString() }
            else { Write-UiDim ([string]$_) }
        }
        $lastCode = $LASTEXITCODE
        if ($null -ne $lastCode) { $code = [int]$lastCode } else { $code = 0 }
    } catch {
        Write-UiError ('Failed to start scrcpy: ' + $_.Exception.Message)
        return 126
    } finally {
        $ErrorActionPreference = $previousEap
    }
    Write-Log ('scrcpy exit code ' + $code)
    return [int]$code
}

function Start-MirrorScreen {
    if (-not (Select-ActiveDevice)) { return $false }
    if (-not (Test-ScrcpyAvailable)) { return $false }
    $scrcpyArgs = @(Build-ScrcpyMirrorArgs -Serial $script:ActiveSerial)
    Write-UiInfo '  Launching scrcpy... Close the mirror window to return to the menu.'
    $code = Invoke-Scrcpy -Arguments $scrcpyArgs
    if ($code -eq 0) {
        Write-UiSuccess 'Mirror session ended.'
        return $true
    }
    Write-UiWarn ('scrcpy exited with code {0}. If the phone asked for USB debugging authorization, accept it and try again.' -f $code)
    return $false
}

function Start-ScreenRecording {
    param(
        [ValidateSet('headless', 'mirror')][string]$Mode = 'headless',
        [ValidateSet('none', 'device', 'mic')][string]$Audio = 'none',
        [int]$DurationSeconds = 0,
        [Parameter(Mandatory = $true)][string]$OutputFile
    )
    if (-not (Test-ScrcpyAvailable)) { return $false }
    if ($DurationSeconds -lt 0) { $DurationSeconds = 0 }

    $audioSupported = Get-ScrcpyAudioSupport
    if (-not $audioSupported -and $Audio -ne 'none') {
        Write-UiWarn 'Audio capture needs scrcpy 2.0 or newer. Recording video only.'
        $Audio = 'none'
    }

    $dir = Split-Path -Parent $OutputFile
    if (-not [string]::IsNullOrWhiteSpace($dir) -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $OutputFile = Get-UniquePath -Path $OutputFile

    $scrcpyArgs = @(Build-ScrcpyRecordArgs -RecordPath $OutputFile -NoMirror:($Mode -eq 'headless') -Audio $Audio -DurationSeconds $DurationSeconds -AudioSupported:$audioSupported -Serial $script:ActiveSerial)
    if ($Mode -eq 'headless') {
        Write-UiInfo '  Recording in the background (no mirror window).'
        if ($DurationSeconds -eq 0) {
            Write-UiInfo '  Press Ctrl+C in this window to stop. Wait a moment for scrcpy to finalize the file.'
        } else {
            Write-UiInfo ('  Recording will stop automatically after {0} second(s).' -f $DurationSeconds)
        }
        Write-UiBlank
    } else {
        Write-UiInfo '  Mirror window opened. Recording runs while it is open; close the mirror window to finish.'
        Write-UiBlank
    }

    $code = Invoke-Scrcpy -Arguments $scrcpyArgs
    if ((Test-Path -LiteralPath $OutputFile) -and ((Get-Item -LiteralPath $OutputFile).Length -gt 0)) {
        $size = Format-ByteSize ((Get-Item -LiteralPath $OutputFile).Length)
        Write-UiSuccess ('Record saved ({0}): {1}' -f $size, $OutputFile)
        return $true
    }
    if ($code -ne 0) { Write-UiError ('scrcpy exited with code {0} and no video file was created.' -f $code) }
    else { Write-UiError 'No video file was created. Check the device connection and that the screen is unlocked.' }
    return $false
}

function Invoke-ScreenRecordingWizard {
    param([ValidateSet('headless', 'mirror')][string]$Mode = 'headless')

    if (-not (Select-ActiveDevice)) { return }
    if (-not (Test-ScrcpyAvailable)) { return }

    Write-UiTitle $(if ($Mode -eq 'headless') { 'Record screen (no mirror window)' } else { 'Mirror + record together' })
    Write-UiInfo '  Audio source:'
    Write-UiInfo '    [1] None (video only)'
    Write-UiInfo '    [2] Device audio (Android 11+; records internal sound)'
    Write-UiInfo '    [3] Microphone'
    $audioChoice = Read-UiLine 'Audio source (1-3)' '1'
    $audio = 'none'
    switch ($audioChoice) {
        '2' { $audio = 'device' }
        '3' { $audio = 'mic' }
        default { $audio = 'none' }
    }

    $durationText = Read-UiLine 'Duration in seconds (0 = until stopped manually)' '0'
    $duration = 0
    if ($durationText -match '^\d+$') { $duration = [int]$durationText }
    if ($duration -gt 86400) { $duration = 0 }
    if ($Mode -eq 'mirror' -and $duration -eq 0) {
        Write-UiDim '  Tip: close the mirror window when you want to finish recording.'
    }

    $defaultName = ('rec_{0}' -f (Get-Timestamp))
    $name = Read-UiLine 'File name (without extension)' $defaultName
    if (-not (Test-SafeFileName $name)) {
        Write-UiError 'Invalid file name.'
        return
    }
    if ($name -match '(?i)\.mp4$') { $name = $name.Substring(0, $name.Length - 4) }
    $dir = Get-OutputDir 'Recordings'
    $outputFile = Join-Path $dir ($name + '.mp4')
    [void](Start-ScreenRecording -Mode $Mode -Audio $audio -DurationSeconds $duration -OutputFile $outputFile)
}

function Save-Screenshot {
    param([string]$DestinationDir)
    if (-not (Select-ActiveDevice)) { return $null }
    if ([string]::IsNullOrWhiteSpace($DestinationDir)) { $DestinationDir = Get-OutputDir 'Screenshots' }
    if (-not (Test-Path -LiteralPath $DestinationDir)) { New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null }

    $ts = Get-Timestamp
    $remote = '/data/local/tmp/adt_screenshot_' + $ts + '.png'
    $local = Get-UniquePath -Path (Join-Path $DestinationDir ('Screenshot_{0}.png' -f $ts))

    $r1 = Invoke-Adb -Arguments @('shell', 'screencap', '-p', $remote)
    if (Test-ShellFailure $r1) {
        Write-UiError 'The device did not create the screenshot file.'
        return $null
    }
    $r2 = Invoke-Adb -Arguments @('pull', $remote, $local)
    [void](Invoke-Adb -Arguments @('shell', 'rm', '-f', $remote))
    if ($r2.Success -and (Test-Path -LiteralPath $local) -and ((Get-Item -LiteralPath $local).Length -gt 0)) {
        Write-UiSuccess ('Screenshot saved: ' + $local)
        return $local
    }
    Write-UiError 'The screenshot could not be pulled from the device.'
    return $null
}

# ---------------------------------------------------------------------------
# Status bar icons / volume / DND / ADB shell (interface extras)
# ---------------------------------------------------------------------------

function Show-StatusBarMenu {
    Write-UiTitle 'Status bar icons'
    Write-UiInfo '  Uses the Android "icon_blacklist" setting (stock Android / many AOSP-based ROMs).'
    Write-UiInfo '  Some OEM skins ignore it. The original value is snapshotted and restored from Reset / Restore.'
    Write-UiBlank
    Write-UiInfo '  [1] Hide clock'
    Write-UiInfo '  [2] Hide battery'
    Write-UiInfo '  [3] Hide both'
    Write-UiInfo '  [4] Restore default icons'
    Write-UiInfo '  [0] Back'
    Write-UiBlank
    $choice = Read-UiLine 'Select an option'
    switch ($choice) {
        '1' { [void](Invoke-HideStatusBarIcons -Mode 'clock') }
        '2' { [void](Invoke-HideStatusBarIcons -Mode 'battery') }
        '3' { [void](Invoke-HideStatusBarIcons -Mode 'both') }
        '4' { [void](Invoke-ResetStatusBarIcons) }
        default { }
    }
}

function Show-VolumeAction {
    Write-UiTitle 'Music volume'
    $info = Get-MusicVolumeInfo
    if ($null -ne $info) {
        Write-UiInfo ('  Current music volume: {0} (range {1}-{2})' -f $info.Current, $info.Min, $info.Max)
    }
    $inputValue = Read-UiLine 'New volume level (0-15, empty to cancel)' ''
    if ($inputValue -eq '' -or $inputValue -notmatch '^\d+$') { return }
    [void](Invoke-ApplyMusicVolume -Level ([int]$inputValue))
}

function Show-DndAction {
    Write-UiTitle 'Do Not Disturb'
    $current = Get-SettingValue -Namespace 'global' -Key 'zen_mode'
    $isOn = ($null -ne $current -and [string]$current -ne '0')
    if ($isOn) {
        Write-UiInfo ('  Current zen_mode: {0} (enabled)' -f $current)
        if (Read-UiConfirm 'Disable Do Not Disturb?') { [void](Set-DoNotDisturb -Enabled $false) }
    } else {
        Write-UiInfo '  Current zen_mode: 0 (off)'
        if (Read-UiConfirm 'Enable Do Not Disturb?') { [void](Set-DoNotDisturb -Enabled $true) }
    }
}

function Open-AdbShellWindow {
    if ([string]::IsNullOrWhiteSpace($script:AdbPath) -or -not (Test-Path -LiteralPath $script:AdbPath -PathType Leaf)) {
        Write-UiError 'ADB was not found.'
        return $false
    }
    $dir = Split-Path -Parent $script:AdbPath
    $cmd = 'title ADB Shell && echo ADB terminal is ready. Try: adb devices && echo.'
    try {
        Start-Process -FilePath 'cmd.exe' -ArgumentList @('/k', $cmd) -WorkingDirectory $dir | Out-Null
        Write-UiSuccess ('Opened a new ADB terminal in: ' + $dir)
        return $true
    } catch {
        Write-UiError ('Could not open the ADB terminal: ' + $_.Exception.Message)
        return $false
    }
}

# ---------------------------------------------------------------------------
# Menus
# ---------------------------------------------------------------------------

function Show-ScreenMenu {
    while ($true) {
        Show-UiMenu -Title 'Screen Mirroring & Recording' -Items @(
            '[1] Mirror phone screen on PC (scrcpy)',
            '[2] Record screen - no mirror window (scrcpy, internal audio supported)',
            '[3] Mirror + record together',
            '[4] Take a screenshot',
            '[0] Back'
        ) -Footer 'Recordings are saved under: <Desktop>\ADB-Super-Tool\Recordings'
        $choice = Read-UiLine 'Select an option'
        if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { return }
        switch ($choice) {
            '1' { [void](Start-MirrorScreen); Wait-UiContinue }
            '2' { Invoke-ScreenRecordingWizard -Mode 'headless'; Wait-UiContinue }
            '3' { Invoke-ScreenRecordingWizard -Mode 'mirror'; Wait-UiContinue }
            '4' { if (Select-ActiveDevice) { [void](Save-Screenshot) }; Wait-UiContinue }
            default { Write-UiWarn 'Invalid option. Enter a number from the menu.' }
        }
    }
}

function Show-InterfaceMenu {
    while ($true) {
        Show-UiMenu -Title 'Interface & Extras' -Items @(
            '[1] Hide / show status bar icons (clock, battery)',
            '[2] Set music volume',
            '[3] Toggle Do Not Disturb',
            '[4] Open an ADB command prompt',
            '[0] Back'
        )
        $choice = Read-UiLine 'Select an option'
        if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { return }
        switch ($choice) {
            '1' { if (Select-ActiveDevice) { Show-StatusBarMenu }; Wait-UiContinue }
            '2' { if (Select-ActiveDevice) { Show-VolumeAction }; Wait-UiContinue }
            '3' { if (Select-ActiveDevice) { Show-DndAction }; Wait-UiContinue }
            '4' { [void](Open-AdbShellWindow); Wait-UiContinue }
            default { Write-UiWarn 'Invalid option. Enter a number from the menu.' }
        }
    }
}
