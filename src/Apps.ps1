# Apps.ps1 - Package management, debloat presets, APK extraction and app launcher

# ---------------------------------------------------------------------------
# Package listing / validation helpers
# ---------------------------------------------------------------------------

function ConvertFrom-PackageList {
    param([string[]]$Lines)
    $pkgs = New-Object System.Collections.Generic.List[string]
    foreach ($line in @($Lines)) {
        $s = ([string]$line).Trim()
        if ($s -match '^package:(?:.+?=)?([A-Za-z0-9_.]+)$') {
            $name = $Matches[1]
            if (-not $pkgs.Contains($name)) { $pkgs.Add($name) }
        }
    }
    return $pkgs.ToArray()
}

function ConvertFrom-PmPathOutput {
    param([string[]]$Lines)
    $paths = New-Object System.Collections.Generic.List[string]
    foreach ($line in @($Lines)) {
        $s = ([string]$line).Trim()
        if ($s -match '^package:(.+)$') { $paths.Add($Matches[1].Trim()) }
    }
    return $paths.ToArray()
}

function Get-InstalledPackages {
    param(
        [switch]$ThirdPartyOnly,
        [switch]$IncludePath
    )
    $cmdArgs = @('shell', 'pm', 'list', 'packages')
    if ($ThirdPartyOnly) { $cmdArgs += '-3' }
    if ($IncludePath) { $cmdArgs += '-f' }
    $res = Invoke-Adb -Arguments $cmdArgs
    if (Test-ShellFailure $res) { return @() }
    return (ConvertFrom-PackageList -Lines $res.Lines)
}

function Test-AndroidPackageInstalled {
    param([Parameter(Mandatory = $true)][string]$Package)
    if (-not (Test-PackageName $Package)) { return $false }
    $installed = @(Get-InstalledPackages)
    return ($installed -contains $Package)
}

# ---------------------------------------------------------------------------
# Enable / disable packages (reversible, tracked in state)
# ---------------------------------------------------------------------------

function Disable-AndroidPackage {
    param(
        [Parameter(Mandatory = $true)][string]$Package,
        [string]$Serial = $script:ActiveSerial,
        [switch]$SkipInstalledCheck
    )
    if (-not (Test-PackageName $Package)) {
        return [pscustomobject]@{ Success = $false; Package = $Package; Message = 'Invalid package name.' }
    }
    if (-not $SkipInstalledCheck -and -not (Test-AndroidPackageInstalled -Package $Package)) {
        return [pscustomobject]@{ Success = $false; Package = $Package; Message = 'Package is not installed on the device.' }
    }
    $res = Invoke-Adb -Arguments @('shell', 'pm', 'disable-user', '--user', '0', $Package)
    $text = [string]$res.Text
    $ok = ($res.Success -and ($text -match 'new state:\s*disabled') -and ($text -notmatch '(?i)(Error:|Exception|not installed|Unknown package|Cannot disable|SecurityException)'))
    if ($ok) {
        $state = Get-DeviceState -Serial $Serial
        $list = @($state['disabledPackages'])
        if ($list -notcontains $Package) {
            $state['disabledPackages'] = @($list + $Package)
            Save-DeviceState -Serial $Serial -State $state
        }
        return [pscustomobject]@{ Success = $true; Package = $Package; Message = 'Disabled.' }
    }
    $msg = 'The device refused to disable this package.'
    if (-not [string]::IsNullOrWhiteSpace($text)) { $msg = (($text -split "`r?`n") | Select-Object -First 1).Trim() }
    return [pscustomobject]@{ Success = $false; Package = $Package; Message = $msg }
}

function Enable-AndroidPackage {
    param(
        [Parameter(Mandatory = $true)][string]$Package,
        [string]$Serial = $script:ActiveSerial
    )
    if (-not (Test-PackageName $Package)) {
        return [pscustomobject]@{ Success = $false; Package = $Package; Message = 'Invalid package name.' }
    }
    $res = Invoke-Adb -Arguments @('shell', 'pm', 'enable', '--user', '0', $Package)
    $text = [string]$res.Text
    $ok = ($res.Success -and ($text -match 'new state:\s*enabled') -and ($text -notmatch '(?i)(Error:|Exception|Unknown package|not installed)'))
    $how = 'pm enable'
    if (-not $ok) {
        $res2 = Invoke-Adb -Arguments @('shell', 'pm', 'install-existing', '--user', '0', $Package)
        $text2 = [string]$res2.Text
        $ok = ($res2.Success -and ($text2 -match '(?i)installed for user') -and ($text2 -notmatch '(?i)(Error:|Exception|Unknown package|not installed)'))
        if ($ok) { $how = 'pm install-existing' }
        else { $text = $text2 }
    }
    if ($ok) {
        $state = Get-DeviceState -Serial $Serial
        $list = @($state['disabledPackages'])
        if ($list -contains $Package) {
            $state['disabledPackages'] = @($list | Where-Object { $_ -ne $Package })
            Save-DeviceState -Serial $Serial -State $state
        }
        return [pscustomobject]@{ Success = $true; Package = $Package; Message = ('Enabled via ' + $how + '.') }
    }
    $msg = 'The device could not enable this package.'
    if (-not [string]::IsNullOrWhiteSpace($text)) { $msg = (($text -split "`r?`n") | Select-Object -First 1).Trim() }
    return [pscustomobject]@{ Success = $false; Package = $Package; Message = $msg }
}

function Restore-AllDisabledPackages {
    param([string]$Serial = $script:ActiveSerial)
    $state = Get-DeviceState -Serial $Serial
    $packages = @($state['disabledPackages'])
    if ($packages.Count -eq 0) {
        Write-UiInfo '  No packages are tracked as disabled by this tool.'
        return [pscustomobject]@{ Restored = 0; Failed = 0 }
    }
    $restored = 0
    $failed = 0
    foreach ($pkg in $packages) {
        $r = Enable-AndroidPackage -Package $pkg -Serial $Serial
        if ($r.Success) {
            $restored++
            Write-UiSuccess ('  re-enabled {0}' -f $pkg)
        } else {
            $failed++
            Write-UiWarn ('  could not re-enable {0}: {1}' -f $pkg, $r.Message)
        }
    }
    if ($failed -eq 0) { Write-UiSuccess ('Re-enabled {0} package(s).' -f $restored) }
    else { Write-UiWarn ('Re-enabled {0} package(s); {1} failed.' -f $restored, $failed) }
    return [pscustomobject]@{ Restored = $restored; Failed = $failed }
}

# ---------------------------------------------------------------------------
# Debloat presets
# ---------------------------------------------------------------------------

function Get-DebloatPresets {
    return @(
        @{
            Id          = 'xiaomi-ads'
            Name        = 'Xiaomi / Redmi / POCO - ads and telemetry'
            Description = 'Disables MSA ad services and analytics packages when present on the device.'
            Packages    = @('com.miui.analytics', 'com.miui.systemAdSolution', 'com.miui.msa.global')
        },
        @{
            Id          = 'samsung-bloat'
            Name        = 'Samsung - common preinstalled extras'
            Description = 'Disables Bixby wakeup, Samsung Internet, Facebook system services, Game Launcher/GOS and AR Emoji.'
            Packages    = @(
                'com.samsung.android.bixby.wakeup',
                'com.samsung.android.app.sbrowser',
                'com.facebook.appmanager',
                'com.facebook.system',
                'com.facebook.services',
                'com.samsung.android.game.gos',
                'com.samsung.android.game.gamehome',
                'com.samsung.android.aremoji'
            )
        }
    )
}

function Invoke-DebloatPreset {
    param(
        [Parameter(Mandatory = $true)][string]$PresetId,
        [string]$Serial = $script:ActiveSerial
    )
    $preset = $null
    foreach ($p in @(Get-DebloatPresets)) { if ($p['Id'] -eq $PresetId) { $preset = $p; break } }
    if ($null -eq $preset) { Write-UiError ('Unknown preset: ' + $PresetId); return $null }

    Write-UiTitle ('Debloat preset: ' + $preset['Name'])
    Write-UiInfo ('  ' + $preset['Description'])
    Write-UiBlank
    if (-not (Read-UiConfirm 'Disable these packages? You can re-enable them from Reset / Restore.')) {
        Write-UiInfo '  Cancelled.'
        return $null
    }

    $installed = @(Get-InstalledPackages)
    $results = New-Object System.Collections.Generic.List[object]
    foreach ($pkg in @($preset['Packages'])) {
        if ($installed -notcontains $pkg) {
            $results.Add([pscustomobject]@{ Package = $pkg; Result = 'skipped (not installed)' })
            Write-UiDim ('  [--] {0}  (not installed on this device)' -f $pkg)
            continue
        }
        $r = Disable-AndroidPackage -Package $pkg -Serial $Serial -SkipInstalledCheck
        if ($r.Success) {
            $results.Add([pscustomobject]@{ Package = $pkg; Result = 'disabled' })
            Write-UiSuccess ('  {0}  disabled' -f $pkg)
        } else {
            $results.Add([pscustomobject]@{ Package = $pkg; Result = 'failed' })
            Write-UiError ('  {0}  {1}' -f $pkg, $r.Message)
        }
    }
    Write-UiBlank
    $disabledCount = (@($results | Where-Object { $_.Result -eq 'disabled' })).Count
    $skippedCount = (@($results | Where-Object { $_.Result -like 'skipped*' })).Count
    $failedCount = (@($results | Where-Object { $_.Result -eq 'failed' })).Count
    Write-UiInfo ('  Disabled: {0}   Skipped: {1}   Failed: {2}' -f $disabledCount, $skippedCount, $failedCount)
    return $results.ToArray()
}

# ---------------------------------------------------------------------------
# APK extraction
# ---------------------------------------------------------------------------

function Invoke-ExtractApk {
    param(
        [Parameter(Mandatory = $true)][string]$Package,
        [string]$DestinationRoot
    )
    if (-not (Test-PackageName $Package)) {
        Write-UiError 'Invalid package name. Example: com.whatsapp'
        return $null
    }
    $res = Invoke-Adb -Arguments @('shell', 'pm', 'path', $Package)
    $paths = @(ConvertFrom-PmPathOutput -Lines $res.Lines)
    if ($paths.Count -eq 0) {
        Write-UiError ('Package not found or it has no APK on the device: {0}' -f $Package)
        $msg = ([string]$res.Text).Trim()
        if ($msg -ne '') { Write-UiInfo ('  ' + $msg) }
        return $null
    }
    if ([string]::IsNullOrWhiteSpace($DestinationRoot)) { $DestinationRoot = Get-OutputDir 'APKs' }
    $dest = Join-Path $DestinationRoot $Package
    if (-not (Test-Path -LiteralPath $dest)) { New-Item -ItemType Directory -Path $dest -Force | Out-Null }

    $okCount = 0
    foreach ($remote in $paths) {
        $parts = @($remote -split '/')
        $fileName = $parts[$parts.Count - 1]
        $local = Join-Path $dest $fileName
        $pull = Invoke-Adb -Arguments @('pull', $remote, $local)
        if ($pull.Success -and (Test-Path -LiteralPath $local)) {
            $okCount++
            Write-UiSuccess ('  pulled {0}' -f $fileName)
        } else {
            $firstErr = (([string]$pull.Text -split "`r?`n") | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
            Write-UiError ('  failed to pull {0}: {1}' -f $remote, $firstErr)
        }
    }
    Write-UiBlank
    if ($okCount -eq 0) {
        Write-UiError 'APK extraction failed.'
        return $null
    }
    Write-UiSuccess ('Extracted {0} of {1} APK file(s) to: {2}' -f $okCount, $paths.Count, $dest)
    if ($paths.Count -gt 1) { Write-UiDim '  Split APK: install all files together with "adb install-multiple".' }
    return $dest
}

# ---------------------------------------------------------------------------
# Launch apps
# ---------------------------------------------------------------------------

function Start-AndroidApp {
    param(
        [Parameter(Mandatory = $true)][string]$Package,
        [string]$Serial = $script:ActiveSerial
    )
    if (-not (Test-PackageName $Package)) {
        return [pscustomobject]@{ Success = $false; Package = $Package; Method = ''; Message = 'Invalid package name.' }
    }
    if (-not (Test-AndroidPackageInstalled -Package $Package)) {
        return [pscustomobject]@{ Success = $false; Package = $Package; Method = ''; Message = 'Package is not installed on the device.' }
    }

    $res = Invoke-Adb -Arguments @('shell', 'monkey', '-p', $Package, '-c', 'android.intent.category.LAUNCHER', '1')
    if ([string]$res.Text -match 'Events injected:\s*[1-9]') {
        return [pscustomobject]@{ Success = $true; Package = $Package; Method = 'monkey'; Message = 'App launched.' }
    }

    # Fallback: resolve the launcher activity and start it explicitly.
    $resolve = Invoke-Adb -Arguments @('shell', 'cmd', 'package', 'resolve-activity', '--brief', $Package)
    $component = ''
    foreach ($line in @($resolve.Lines)) {
        $s = ([string]$line).Trim()
        if ($s -match '^[A-Za-z0-9_.]+/[A-Za-z0-9_.$]+$') { $component = $s }
    }
    if ($component -eq '') {
        return [pscustomobject]@{ Success = $false; Package = $Package; Method = ''; Message = 'No launchable activity was found for this package.' }
    }
    $start = Invoke-Adb -Arguments @('shell', 'am', 'start', '-n', $component)
    $started = ($start.Success -and ([string]$start.Text -notmatch '(?i)(Error:|Exception|does not exist|Unable to find)'))
    if ($started) { return [pscustomobject]@{ Success = $true; Package = $Package; Method = 'am start'; Message = ('Started ' + $component) } }
    $msg = (([string]$start.Text -split "`r?`n") | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
    return [pscustomobject]@{ Success = $false; Package = $Package; Method = 'am start'; Message = [string]$msg }
}

function Get-AppShortcuts {
    return @(
        @{ Label = 'WhatsApp'; Package = 'com.whatsapp' },
        @{ Label = 'Instagram'; Package = 'com.instagram.android' },
        @{ Label = 'YouTube'; Package = 'com.google.android.youtube' },
        @{ Label = 'Gmail'; Package = 'com.google.android.gm' },
        @{ Label = 'Google Maps'; Package = 'com.google.android.apps.maps' },
        @{ Label = 'Chrome'; Package = 'com.android.chrome' },
        @{ Label = 'Telegram'; Package = 'org.telegram.messenger' },
        @{ Label = 'Facebook'; Package = 'com.facebook.katana' },
        @{ Label = 'Bank app (edit list in src\Apps.ps1)'; Package = 'com.i1ab.mobilebanking' },
        @{ Label = 'Settings'; Package = 'com.android.settings' }
    )
}

function Show-AppLauncherMenu {
    $shortcuts = @(Get-AppShortcuts)
    while ($true) {
        Write-UiTitle 'Launch an app'
        for ($i = 0; $i -lt $shortcuts.Count; $i++) {
            Write-UiInfo ('  [{0}] {1}  ({2})' -f ($i + 1), $shortcuts[$i]['Label'], $shortcuts[$i]['Package'])
        }
        Write-UiInfo '  [C] Custom package name'
        Write-UiInfo '  [0] Back'
        Write-UiBlank
        $choice = Read-UiLine 'Select an app'
        if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { return }
        $package = ''
        if ($choice -match '^(?i)c$') {
            $package = Read-UiLine 'Package name (e.g. com.example.app)'
        } else {
            $idx = 0
            if ([int]::TryParse($choice, [ref]$idx) -and $idx -ge 1 -and $idx -le $shortcuts.Count) {
                $package = [string]$shortcuts[$idx - 1]['Package']
            }
        }
        if ($package -eq '') { Write-UiWarn 'Invalid choice.'; continue }
        $res = Start-AndroidApp -Package $package
        if ($res.Success) { Write-UiSuccess ('{0}: {1}' -f $package, $res.Message) }
        else { Write-UiError ('{0}: {1}' -f $package, $res.Message) }
        Wait-UiContinue
    }
}

# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------

function Show-AppsMenu {
    while ($true) {
        Show-UiMenu -Title 'App Manager' -Items @(
            '[1] List installed packages (export to file)',
            '[2] Disable a package',
            '[3] Enable / restore a package',
            '[4] Debloat preset: Xiaomi / Redmi / POCO ads & telemetry',
            '[5] Debloat preset: Samsung common preinstalled extras',
            '[6] Extract APK of an app (base + split APKs)',
            '[7] Launch an app (shortcuts / custom package)',
            '[0] Back'
        ) -Footer 'Every disabled package is tracked per device and can be re-enabled from Reset / Restore.'
        $choice = Read-UiLine 'Select an option'
        if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { return }
        switch ($choice) {
            '1' {
                if (Select-ActiveDevice) { [void](Export-InstalledApps) }
                Wait-UiContinue
            }
            '2' {
                if (Select-ActiveDevice) {
                    $pkg = Read-UiLine 'Package name to disable (e.g. com.facebook.katana)'
                    if ($pkg -ne '') {
                        Write-UiWarn 'Disabling system apps can break features. Everything here can be re-enabled from Reset / Restore.'
                        if (Read-UiConfirm ('Disable {0}?' -f $pkg)) {
                            $r = Disable-AndroidPackage -Package $pkg
                            if ($r.Success) { Write-UiSuccess ('{0} disabled. Re-enable it anytime from Reset / Restore.' -f $pkg) }
                            else { Write-UiError ('{0}: {1}' -f $pkg, $r.Message) }
                        }
                    }
                }
                Wait-UiContinue
            }
            '3' {
                if (Select-ActiveDevice) {
                    $state = Get-DeviceState -Serial $script:ActiveSerial
                    $tracked = @($state['disabledPackages'])
                    if ($tracked.Count -gt 0) {
                        Write-UiInfo ('  Disabled by this tool: ' + ($tracked -join ', '))
                    } else {
                        Write-UiInfo '  No packages are tracked as disabled by this tool.'
                    }
                    $pkg = Read-UiLine 'Package name to enable (empty to cancel)'
                    if ($pkg -ne '') {
                        $r = Enable-AndroidPackage -Package $pkg
                        if ($r.Success) { Write-UiSuccess ('{0}: {1}' -f $pkg, $r.Message) }
                        else { Write-UiError ('{0}: {1}' -f $pkg, $r.Message) }
                    }
                }
                Wait-UiContinue
            }
            '4' {
                if (Select-ActiveDevice) { [void](Invoke-DebloatPreset -PresetId 'xiaomi-ads') }
                Wait-UiContinue
            }
            '5' {
                if (Select-ActiveDevice) { [void](Invoke-DebloatPreset -PresetId 'samsung-bloat') }
                Wait-UiContinue
            }
            '6' {
                if (Select-ActiveDevice) {
                    $pkg = Read-UiLine 'Package name (e.g. com.whatsapp)'
                    if ($pkg -ne '') { [void](Invoke-ExtractApk -Package $pkg) }
                }
                Wait-UiContinue
            }
            '7' {
                if (Select-ActiveDevice) { Show-AppLauncherMenu }
            }
            default { Write-UiWarn 'Invalid option. Enter a number from the menu.' }
        }
    }
}
