# Tweaks.ps1 - Reversible performance, battery, DNS, status bar, volume and DND tools

function Get-TweakGroups {
    return [ordered]@{
        Speed = @(
            @{ Namespace = 'global'; Key = 'window_animation_scale'; Value = '0.5'; Default = '1.0' },
            @{ Namespace = 'global'; Key = 'transition_animation_scale'; Value = '0.5'; Default = '1.0' },
            @{ Namespace = 'global'; Key = 'animator_duration_scale'; Value = '0.5'; Default = '1.0' }
        )
        Battery = @(
            @{ Namespace = 'global'; Key = 'wifi_scan_always_enabled'; Value = '0'; Default = '1' },
            @{ Namespace = 'system'; Key = 'screen_off_timeout'; Value = '30000'; Default = '30000' },
            @{ Namespace = 'global'; Key = 'mobile_data_always_on'; Value = '0'; Default = '1' }
        )
        Dns = @(
            @{ Namespace = 'global'; Key = 'private_dns_mode'; Value = 'hostname'; Default = 'off' },
            @{ Namespace = 'global'; Key = 'private_dns_specifier'; Value = 'one.one.one.one'; Default = $null }
        )
    }
}

function ConvertFrom-SettingGetOutput {
    param([string[]]$Lines)
    foreach ($line in @($Lines)) {
        $s = ([string]$line).Trim()
        if ($s -ne '') {
            if ($s -eq 'null') { return $null }
            return $s
        }
    }
    return $null
}

function Get-SettingValue {
    param(
        [Parameter(Mandatory = $true)][string]$Namespace,
        [Parameter(Mandatory = $true)][string]$Key
    )
    $res = Invoke-Adb -Arguments @('shell', 'settings', 'get', $Namespace, $Key)
    if (Test-ShellFailure $res) { return $null }
    return (ConvertFrom-SettingGetOutput -Lines $res.Lines)
}

function Set-TrackedSetting {
    param(
        $State,
        [Parameter(Mandatory = $true)][string]$Namespace,
        [Parameter(Mandatory = $true)][string]$Key,
        [Parameter(Mandatory = $true)][string]$Value
    )
    $id = '{0}.{1}' -f $Namespace, $Key
    if (-not $State['settings'].Contains($id)) {
        $current = Get-SettingValue -Namespace $Namespace -Key $Key
        $State['settings'][$id] = $current
        $shown = if ($null -eq $current) { '<unset>' } else { [string]$current }
        Write-Log ('Snapshot {0} = {1}' -f $id, $shown)
    }
    $res = Invoke-Adb -Arguments @('shell', 'settings', 'put', $Namespace, $Key, $Value)
    return (-not (Test-ShellFailure $res))
}

function Invoke-ApplyTweaks {
    param(
        [Parameter(Mandatory = $true)][string[]]$Groups,
        [string]$Serial = $script:ActiveSerial
    )
    $defs = Get-TweakGroups
    $state = Get-DeviceState -Serial $Serial
    $applied = 0
    $failed = 0
    $total = 0
    foreach ($groupName in @($Groups)) {
        if (-not $defs.Contains($groupName)) { continue }
        foreach ($item in @($defs[$groupName])) {
            $total++
            $ns = [string]$item['Namespace']
            $key = [string]$item['Key']
            $val = [string]$item['Value']
            if (Set-TrackedSetting -State $state -Namespace $ns -Key $key -Value $val) {
                $applied++
            } else {
                $failed++
                Write-UiError ('  Failed to change {0}.{1} on this device.' -f $ns, $key)
            }
        }
    }
    Save-DeviceState -Serial $Serial -State $state
    if ($failed -eq 0 -and $applied -gt 0) {
        Write-UiSuccess ('Applied {0} setting(s): {1}. Changes are active immediately.' -f $applied, ($Groups -join ', '))
    } elseif ($applied -gt 0) {
        Write-UiWarn ('Applied {0} of {1} setting(s); {2} failed on this device.' -f $applied, $total, $failed)
    } else {
        Write-UiError 'No settings could be applied.'
    }
    return [pscustomobject]@{ Applied = $applied; Failed = $failed; Total = $total; Groups = @($Groups) }
}

function Restore-TrackedSetting {
    param(
        $State,
        [Parameter(Mandatory = $true)][string]$Namespace,
        [Parameter(Mandatory = $true)][string]$Key,
        $DefaultValue
    )
    $id = '{0}.{1}' -f $Namespace, $Key
    if ($State['settings'].Contains($id)) { $value = $State['settings'][$id] }
    else { $value = $DefaultValue }

    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value) -or [string]$value -eq 'null') {
        $res = Invoke-Adb -Arguments @('shell', 'settings', 'delete', $Namespace, $Key)
    } else {
        $res = Invoke-Adb -Arguments @('shell', 'settings', 'put', $Namespace, $Key, [string]$value)
    }
    if ($State['settings'].Contains($id)) { $State['settings'].Remove($id) }
    return (-not (Test-ShellFailure $res))
}

function Invoke-ResetTweaks {
    param(
        [Parameter(Mandatory = $true)][string[]]$Groups,
        [string]$Serial = $script:ActiveSerial
    )
    $defs = Get-TweakGroups
    $state = Get-DeviceState -Serial $Serial
    $restored = 0
    $failed = 0
    foreach ($groupName in @($Groups)) {
        if (-not $defs.Contains($groupName)) { continue }
        foreach ($item in @($defs[$groupName])) {
            $default = $null
            if ($item.ContainsKey('Default')) { $default = $item['Default'] }
            if (Restore-TrackedSetting -State $state -Namespace ([string]$item['Namespace']) -Key ([string]$item['Key']) -DefaultValue $default) {
                $restored++
            } else {
                $failed++
                Write-UiError ('  Failed to restore {0}.{1}.' -f $item['Namespace'], $item['Key'])
            }
        }
    }
    Save-DeviceState -Serial $Serial -State $state
    if ($failed -eq 0) {
        Write-UiSuccess ('Restored {0} setting(s) to their previous values ({1}).' -f $restored, ($Groups -join ', '))
    } else {
        Write-UiWarn ('Restored {0} setting(s); {1} failed on this device.' -f $restored, $failed)
    }
    return [pscustomobject]@{ Restored = $restored; Failed = $failed; Groups = @($Groups) }
}

# ---------------------------------------------------------------------------
# Status bar icons
# ---------------------------------------------------------------------------

function ConvertFrom-IconBlacklist {
    param([string]$Value)
    $list = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Value)) {
        foreach ($part in ($Value -split ',')) {
            $t = $part.Trim()
            if ($t -ne '') { $list.Add($t) }
        }
    }
    return $list.ToArray()
}

function Test-StatusBarBlacklistWriteFailure {
    param($Result)
    return (Test-ShellFailure $Result)
}

function Invoke-HideStatusBarIcons {
    param(
        [Parameter(Mandatory = $true)][ValidateSet('clock', 'battery', 'both')][string]$Mode,
        [string]$Serial = $script:ActiveSerial
    )
    $state = Get-DeviceState -Serial $Serial
    $current = Get-SettingValue -Namespace 'secure' -Key 'icon_blacklist'
    if (-not $state['icons']['saved']) {
        $state['icons']['saved'] = $true
        $state['icons']['original'] = $current
    }
    $items = New-Object System.Collections.Generic.List[string]
    foreach ($token in @(ConvertFrom-IconBlacklist -Value $current)) { $items.Add($token) }
    $wanted = @()
    switch ($Mode) {
        'clock'   { $wanted = @('clock') }
        'battery' { $wanted = @('battery') }
        'both'    { $wanted = @('clock', 'battery') }
    }
    foreach ($w in $wanted) {
        if (-not $items.Contains($w)) { $items.Add($w) }
    }
    $newValue = ($items.ToArray() -join ',')
    $res = Invoke-Adb -Arguments @('shell', 'settings', 'put', 'secure', 'icon_blacklist', $newValue)
    $ok = -not (Test-StatusBarBlacklistWriteFailure $res)
    if ($ok) {
        Save-DeviceState -Serial $Serial -State $state
        Write-UiSuccess ('Status bar icons updated ({0}). Note: some OEM skins ignore this Android setting.' -f $Mode)
    } else {
        Write-UiError 'The device rejected the status bar setting.'
    }
    return $ok
}

function Invoke-ResetStatusBarIcons {
    param([string]$Serial = $script:ActiveSerial)
    $state = Get-DeviceState -Serial $Serial
    $ok = $false
    $mode = ''
    if ($state['icons']['saved']) {
        $original = $state['icons']['original']
        if ($null -eq $original -or [string]::IsNullOrWhiteSpace([string]$original)) {
            $res = Invoke-Adb -Arguments @('shell', 'settings', 'delete', 'secure', 'icon_blacklist')
        } else {
            $res = Invoke-Adb -Arguments @('shell', 'settings', 'put', 'secure', 'icon_blacklist', [string]$original)
        }
        $ok = -not (Test-ShellFailure $res)
        $mode = 'snapshot'
    } else {
        $current = Get-SettingValue -Namespace 'secure' -Key 'icon_blacklist'
        $remaining = New-Object System.Collections.Generic.List[string]
        foreach ($token in @(ConvertFrom-IconBlacklist -Value $current)) {
            if ($token -ne 'clock' -and $token -ne 'battery') { $remaining.Add($token) }
        }
        if ($remaining.Count -eq 0) {
            $res = Invoke-Adb -Arguments @('shell', 'settings', 'delete', 'secure', 'icon_blacklist')
        } else {
            $res = Invoke-Adb -Arguments @('shell', 'settings', 'put', 'secure', 'icon_blacklist', ($remaining.ToArray() -join ','))
        }
        $ok = -not (Test-ShellFailure $res)
        $mode = 'cleanup'
    }
    if ($ok) {
        $state['icons']['saved'] = $false
        $state['icons']['original'] = $null
        Save-DeviceState -Serial $Serial -State $state
        Write-UiSuccess ('Status bar icons restored ({0}).' -f $mode)
    } else {
        Write-UiError 'Could not restore the status bar icons on this device.'
    }
    return $ok
}

# ---------------------------------------------------------------------------
# Music volume
# ---------------------------------------------------------------------------

function ConvertFrom-VolumeOutput {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $null }
    if ($Text -match '(?i)volume is\s+(\d+)\s+in range\s+\[(\d+)\.\.(\d+)\]') {
        return [pscustomobject]@{ Current = [int]$Matches[1]; Min = [int]$Matches[2]; Max = [int]$Matches[3] }
    }
    if ($Text -match '(?i)volume is\s+(\d+)') {
        return [pscustomobject]@{ Current = [int]$Matches[1]; Min = 0; Max = 15 }
    }
    if ($Text -match '^\s*(\d+)\s*$') {
        return [pscustomobject]@{ Current = [int]$Matches[1]; Min = 0; Max = 15 }
    }
    return $null
}

function Get-MusicVolumeInfo {
    $res = Invoke-Adb -Arguments @('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--get')
    $parsed = ConvertFrom-VolumeOutput -Text ([string]$res.Text)
    if ($null -ne $parsed) { return $parsed }
    $res2 = Invoke-Adb -Arguments @('shell', 'media', 'volume', '--stream', '3', '--get')
    return (ConvertFrom-VolumeOutput -Text ([string]$res2.Text))
}

function Set-MusicVolume {
    param([Parameter(Mandatory = $true)][int]$Level)
    $res = Invoke-Adb -Arguments @('shell', 'cmd', 'media_session', 'volume', '--stream', '3', '--set', [string]$Level)
    $ok = -not (Test-ShellFailure $res)
    if (-not $ok) {
        $res2 = Invoke-Adb -Arguments @('shell', 'media', 'volume', '--stream', '3', '--set', [string]$Level)
        $ok = -not (Test-ShellFailure $res2)
    }
    return $ok
}

function Invoke-ApplyMusicVolume {
    param(
        [Parameter(Mandatory = $true)][int]$Level,
        [string]$Serial = $script:ActiveSerial
    )
    $rangeMax = 15
    $info = Get-MusicVolumeInfo
    if ($null -ne $info) { $rangeMax = [int]$info.Max }
    if ($Level -lt 0 -or $Level -gt $rangeMax) {
        Write-UiError ('Volume level must be between 0 and {0}.' -f $rangeMax)
        return $false
    }
    $state = Get-DeviceState -Serial $Serial
    if (-not $state['volume']['saved']) {
        $state['volume']['saved'] = $true
        if ($null -ne $info) { $state['volume']['original'] = [string]$info.Current }
        else { $state['volume']['original'] = $null }
    }
    $ok = Set-MusicVolume -Level $Level
    if ($ok) {
        Save-DeviceState -Serial $Serial -State $state
        Write-UiSuccess ('Music volume set to {0} (range 0-{1}).' -f $Level, $rangeMax)
    } else {
        Write-UiError 'The device did not accept the volume change.'
    }
    return $ok
}

function Invoke-ResetMusicVolume {
    param([string]$Serial = $script:ActiveSerial)
    $state = Get-DeviceState -Serial $Serial
    $target = 10
    $hadSnapshot = $false
    if ($state['volume']['saved'] -and $state['volume']['original'] -match '^\d+$') {
        $target = [int]$state['volume']['original']
        $hadSnapshot = $true
    }
    $ok = Set-MusicVolume -Level $target
    if ($ok) {
        $state['volume']['saved'] = $false
        $state['volume']['original'] = $null
        Save-DeviceState -Serial $Serial -State $state
        if ($hadSnapshot) { Write-UiSuccess ('Music volume restored to {0}.' -f $target) }
        else { Write-UiSuccess ('Music volume reset to default level {0}.' -f $target) }
    } else {
        Write-UiError 'Could not restore the music volume.'
    }
    return $ok
}

# ---------------------------------------------------------------------------
# Do Not Disturb
# ---------------------------------------------------------------------------

function Set-DoNotDisturb {
    param([Parameter(Mandatory = $true)][bool]$Enabled)
    $value = if ($Enabled) { '2' } else { '0' }
    $res = Invoke-Adb -Arguments @('shell', 'settings', 'put', 'global', 'zen_mode', $value)
    $ok = -not (Test-ShellFailure $res)
    if ($ok) {
        if ($Enabled) { Write-UiSuccess 'Do Not Disturb enabled.' }
        else { Write-UiSuccess 'Do Not Disturb disabled.' }
    } else {
        Write-UiError 'The device rejected the Do Not Disturb change.'
    }
    return $ok
}

# ---------------------------------------------------------------------------
# State summary
# ---------------------------------------------------------------------------

function Get-StateSummaryLines {
    param([string]$Serial = $script:ActiveSerial)
    $state = Get-DeviceState -Serial $Serial
    $defs = Get-TweakGroups
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($groupName in @('Speed', 'Battery', 'Dns')) {
        $count = 0
        foreach ($item in @($defs[$groupName])) {
            $id = '{0}.{1}' -f $item['Namespace'], $item['Key']
            if ($state['settings'].Contains($id)) { $count++ }
        }
        $lines.Add(('  {0,-8}: {1} tracked setting(s)' -f $groupName, $count))
    }
    $lines.Add(('  {0,-8}: {1} disabled package(s)' -f 'Packages', @($state['disabledPackages']).Count))
    $iconText = 'no snapshot'
    if ($state['icons']['saved']) {
        if ($null -eq $state['icons']['original']) { $iconText = 'snapshot saved (original was empty)' }
        else { $iconText = 'snapshot saved (' + [string]$state['icons']['original'] + ')' }
    }
    $lines.Add(('  {0,-8}: {1}' -f 'Icons', $iconText))
    $volText = 'no snapshot'
    if ($state['volume']['saved']) {
        if ($null -eq $state['volume']['original']) { $volText = 'set by tool (original unknown)' }
        else { $volText = 'snapshot saved (original level ' + [string]$state['volume']['original'] + ')' }
    }
    $lines.Add(('  {0,-8}: {1}' -f 'Volume', $volText))
    return $lines.ToArray()
}

# ---------------------------------------------------------------------------
# Menus
# ---------------------------------------------------------------------------

function Show-PerformanceMenu {
    while ($true) {
        Show-UiMenu -Title 'Performance & Battery' -Items @(
            '[1] Speed up device - animation scales 0.5x',
            '[2] Improve battery life - Wi-Fi scanning, screen timeout, mobile data',
            '[3] Internet - Private DNS over TLS (Cloudflare one.one.one.one)',
            '[4] Apply ALL performance, battery and DNS tweaks',
            '[0] Back'
        ) -Footer 'All changes are snapshotted and can be undone from Reset / Restore.'
        $choice = Read-UiLine 'Select an option'
        if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { return }
        switch ($choice) {
            '1' {
                if (Select-ActiveDevice) {
                    Write-UiInfo '  This sets window, transition and animator scales to 0.5.'
                    if (Read-UiConfirm 'Apply speed tweaks now?') { [void](Invoke-ApplyTweaks -Groups @('Speed')) }
                }
                Wait-UiContinue
            }
            '2' {
                if (Select-ActiveDevice) {
                    Write-UiInfo '  Disables Wi-Fi scan-always, sets screen timeout to 30 s and mobile data always-on to off.'
                    if (Read-UiConfirm 'Apply battery tweaks now?') { [void](Invoke-ApplyTweaks -Groups @('Battery')) }
                }
                Wait-UiContinue
            }
            '3' {
                if (Select-ActiveDevice) {
                    Write-UiInfo '  Sets Android Private DNS (DNS-over-TLS) to Cloudflare: one.one.one.one.'
                    Write-UiInfo '  If your network blocks DNS-over-TLS, internet may stop until you reset it from Reset / Restore.'
                    if (Read-UiConfirm 'Apply Private DNS now?') { [void](Invoke-ApplyTweaks -Groups @('Dns')) }
                }
                Wait-UiContinue
            }
            '4' {
                if (Select-ActiveDevice) {
                    Write-UiInfo '  This applies: animation scales 0.5x, battery tweaks and Cloudflare Private DNS.'
                    if (Read-UiConfirm 'Apply all tweaks now?') { [void](Invoke-ApplyTweaks -Groups @('Speed', 'Battery', 'Dns')) }
                }
                Wait-UiContinue
            }
            default { Write-UiWarn 'Invalid option. Enter a number from the menu.' }
        }
    }
}

function Show-ResetMenu {
    while ($true) {
        Write-UiTitle 'Reset / Restore'
        if (Select-ActiveDevice -Quiet) {
            Write-UiInfo ('  Device: {0} ({1})' -f (Get-FriendlyDeviceName -Device $script:ActiveDevice), $script:ActiveSerial)
            Write-UiBlank
            foreach ($line in @(Get-StateSummaryLines)) { Write-UiInfo $line }
        } else {
            Write-UiWarn '  No device connected - tracked state will be shown when a device is available.'
        }
        Write-UiBlank
        foreach ($item in @(
            '[1] Reset performance tweaks (animations)',
            '[2] Reset battery tweaks',
            '[3] Reset Private DNS',
            '[4] Reset all performance / battery / DNS tweaks',
            '[5] Restore status bar icons',
            '[6] Restore music volume',
            '[7] Re-enable packages disabled by this tool',
            '[8] Reset EVERYTHING tracked for this device',
            '[0] Back'
        )) { Write-UiInfo ('  ' + $item) }
        Write-UiBlank
        $choice = Read-UiLine 'Select an option'
        if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { return }
        if ($choice -eq '8') {
            if (-not (Select-ActiveDevice)) { Wait-UiContinue; continue }
            if (-not (Read-UiConfirm 'Restore every tracked setting and re-enable all packages disabled by this tool?')) { Wait-UiContinue; continue }
        }
        switch ($choice) {
            '1' { if (Select-ActiveDevice) { [void](Invoke-ResetTweaks -Groups @('Speed')) }; Wait-UiContinue }
            '2' { if (Select-ActiveDevice) { [void](Invoke-ResetTweaks -Groups @('Battery')) }; Wait-UiContinue }
            '3' { if (Select-ActiveDevice) { [void](Invoke-ResetTweaks -Groups @('Dns')) }; Wait-UiContinue }
            '4' { if (Select-ActiveDevice) { [void](Invoke-ResetTweaks -Groups @('Speed', 'Battery', 'Dns')) }; Wait-UiContinue }
            '5' { if (Select-ActiveDevice) { [void](Invoke-ResetStatusBarIcons) }; Wait-UiContinue }
            '6' { if (Select-ActiveDevice) { [void](Invoke-ResetMusicVolume) }; Wait-UiContinue }
            '7' { if (Select-ActiveDevice) { [void](Restore-AllDisabledPackages) }; Wait-UiContinue }
            '8' {
                if (Select-ActiveDevice) {
                    [void](Invoke-ResetTweaks -Groups @('Speed', 'Battery', 'Dns'))
                    [void](Invoke-ResetStatusBarIcons)
                    [void](Invoke-ResetMusicVolume)
                    [void](Restore-AllDisabledPackages)
                }
                Wait-UiContinue
            }
            default { Write-UiWarn 'Invalid option. Enter a number from the menu.' }
        }
    }
}
