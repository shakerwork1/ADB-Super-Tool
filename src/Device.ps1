# Device.ps1 - Device information, reports and diagnostics

# ---------------------------------------------------------------------------
# Pure parsers (unit-tested)
# ---------------------------------------------------------------------------

function ConvertFrom-GetpropOutput {
    param([string[]]$Lines)
    $map = @{}
    foreach ($line in @($Lines)) {
        $s = ([string]$line).Trim()
        if ($s -match '^\[([^\]]+)\]:\s*\[(.*)\]$') { $map[$Matches[1]] = $Matches[2] }
    }
    return $map
}

function ConvertFrom-BatteryDump {
    param([string[]]$Lines)
    $b = @{
        Level         = $null
        Scale         = 100
        Percent       = $null
        TemperatureC  = $null
        VoltageMv     = $null
        Status        = 'Unknown'
        Health        = 'Unknown'
        AcPowered     = $false
        UsbPowered    = $false
        WirelessPower = $false
    }
    foreach ($line in @($Lines)) {
        $s = ([string]$line).Trim()
        if ($s -match '^level:\s*(\d+)') { $b['Level'] = [int]$Matches[1] }
        elseif ($s -match '^scale:\s*(\d+)') { $b['Scale'] = [int]$Matches[1] }
        elseif ($s -match '^temperature:\s*(-?\d+)') { $b['TemperatureC'] = [Math]::Round(([int]$Matches[1]) / 10.0, 1) }
        elseif ($s -match '^voltage:\s*(\d+)') { $b['VoltageMv'] = [int]$Matches[1] }
        elseif ($s -match '^status:\s*(\d+)') {
            switch ([int]$Matches[1]) {
                1 { $b['Status'] = 'Unknown' }
                2 { $b['Status'] = 'Charging' }
                3 { $b['Status'] = 'Discharging' }
                4 { $b['Status'] = 'Not charging' }
                5 { $b['Status'] = 'Full' }
                default { $b['Status'] = ('Code ' + $Matches[1]) }
            }
        }
        elseif ($s -match '^health:\s*(\d+)') {
            switch ([int]$Matches[1]) {
                1 { $b['Health'] = 'Unknown' }
                2 { $b['Health'] = 'Good' }
                3 { $b['Health'] = 'Overheat' }
                4 { $b['Health'] = 'Dead' }
                5 { $b['Health'] = 'Over voltage' }
                6 { $b['Health'] = 'Failure' }
                7 { $b['Health'] = 'Cold' }
                default { $b['Health'] = ('Code ' + $Matches[1]) }
            }
        }
        elseif ($s -match '^AC powered:\s*(\w+)') { $b['AcPowered'] = ($Matches[1] -eq 'true') }
        elseif ($s -match '^USB powered:\s*(\w+)') { $b['UsbPowered'] = ($Matches[1] -eq 'true') }
        elseif ($s -match '^Wireless powered:\s*(\w+)') { $b['WirelessPower'] = ($Matches[1] -eq 'true') }
    }
    if ($null -ne $b['Level']) {
        if ($b['Scale'] -gt 0 -and $b['Scale'] -ne 100) { $b['Percent'] = [int][Math]::Round(($b['Level'] * 100.0) / $b['Scale']) }
        else { $b['Percent'] = [int]$b['Level'] }
    }
    return $b
}

function ConvertFrom-MemInfo {
    param([string[]]$Lines)
    $values = @{}
    foreach ($line in @($Lines)) {
        if (([string]$line) -match '^(\w+):\s+(\d+)\s+kB') { $values[$Matches[1]] = [int64]$Matches[2] }
    }
    $total = [int64]0
    if ($values.ContainsKey('MemTotal')) { $total = [int64]$values['MemTotal'] }
    $available = [int64]0
    if ($values.ContainsKey('MemAvailable')) { $available = [int64]$values['MemAvailable'] }
    elseif ($values.ContainsKey('MemFree')) { $available = [int64]$values['MemFree'] }
    $used = [Math]::Max([int64]0, ($total - $available))
    $pct = 0.0
    if ($total -gt 0) { $pct = [Math]::Round(($used / $total) * 100, 1) }
    return @{
        TotalKb     = $total
        AvailableKb = $available
        UsedKb      = $used
        UsedPercent = $pct
    }
}

function ConvertFrom-DfOutput {
    param([string[]]$Lines)
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($line in @($Lines)) {
        $s = ([string]$line).Trim()
        if ($s -match '^(\S+)\s+(\d+)\s+(\d+)\s+(\d+)\s+(\d+)%\s+(\S+)$') {
            $rows.Add(@{
                Filesystem  = $Matches[1]
                TotalKb     = [int64]$Matches[2]
                UsedKb      = [int64]$Matches[3]
                AvailableKb = [int64]$Matches[4]
                UsePercent  = [int]$Matches[5]
                Mount       = $Matches[6]
            })
        }
    }
    return $rows.ToArray()
}

function ConvertFrom-DuOutput {
    param([string[]]$Lines)
    $items = New-Object System.Collections.Generic.List[object]
    foreach ($line in @($Lines)) {
        if (([string]$line) -match '^\s*(\d+)\s+(.+?)\s*$') {
            $items.Add([pscustomobject]@{ SizeKb = [int64]$Matches[1]; Path = $Matches[2] })
        }
    }
    return $items.ToArray()
}

function ConvertFrom-MeminfoProcessList {
    param([string[]]$Lines)
    $items = New-Object System.Collections.Generic.List[object]
    $inSection = $false
    foreach ($line in @($Lines)) {
        $s = ([string]$line).Trim()
        if (-not $inSection) {
            if ($s -match '^Total PSS by process:') { $inSection = $true }
            continue
        }
        if ($s -eq '') {
            if ($items.Count -gt 0) { break }
            continue
        }
        if ($s -match '^([\d,]+)K:\s+(.+?)\s+\(pid\s+(\d+)') {
            $kb = [int64](($Matches[1]) -replace ',', '')
            $items.Add([pscustomobject]@{ SizeKb = $kb; Name = $Matches[2]; Pid = [int]$Matches[3] })
        } elseif ($items.Count -gt 0) {
            break
        }
    }
    return $items.ToArray()
}

function Format-DeviceOverview {
    param(
        $Props,
        $Battery,
        $Memory,
        $Storage,
        [string]$Serial = ''
    )
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $lines = New-Object System.Collections.Generic.List[string]

    $manufacturer = ''
    if ($Props.ContainsKey('ro.product.manufacturer')) { $manufacturer = [string]$Props['ro.product.manufacturer'] }
    $model = ''
    if ($Props.ContainsKey('ro.product.model')) { $model = [string]$Props['ro.product.model'] }
    $deviceName = ($manufacturer + ' ' + $model).Trim()
    if ($deviceName -eq '') { $deviceName = 'Android device' }

    $release = ''
    if ($Props.ContainsKey('ro.build.version.release')) { $release = [string]$Props['ro.build.version.release'] }
    $sdk = ''
    if ($Props.ContainsKey('ro.build.version.sdk')) { $sdk = [string]$Props['ro.build.version.sdk'] }
    $patch = ''
    if ($Props.ContainsKey('ro.build.version.security_patch')) { $patch = [string]$Props['ro.build.version.security_patch'] }
    $abi = ''
    if ($Props.ContainsKey('ro.product.cpu.abi')) { $abi = [string]$Props['ro.product.cpu.abi'] }
    $build = ''
    if ($Props.ContainsKey('ro.build.display.id')) { $build = [string]$Props['ro.build.display.id'] }

    $lines.Add(('  Device          : {0}' -f $deviceName))
    if ($Serial -ne '') { $lines.Add(('  Serial          : {0}' -f $Serial)) }
    $androidLine = '  Android         : {0} (SDK {1})' -f $release, $sdk
    if ($patch -ne '') { $androidLine += ', security patch ' + $patch }
    $lines.Add($androidLine)
    if ($abi -ne '') { $lines.Add(('  CPU ABI         : {0}' -f $abi)) }
    if ($build -ne '') { $lines.Add(('  Build           : {0}' -f $build)) }

    if ($null -ne $Battery -and $null -ne $Battery['Percent']) {
        $batt = '  Battery         : {0}% ({1})' -f $Battery['Percent'], $Battery['Status']
        if ($null -ne $Battery['TemperatureC']) { $batt += [string]::Format($inv, ', {0:0.0} C', [double]$Battery['TemperatureC']) }
        if ($null -ne $Battery['VoltageMv']) { $batt += [string]::Format($inv, ', {0:0.00} V', ([double]$Battery['VoltageMv'] / 1000.0)) }
        $lines.Add($batt)
    }

    if ($null -ne $Memory -and $Memory['TotalKb'] -gt 0) {
        $totalBytes = [double]$Memory['TotalKb'] * 1024
        $usedBytes = [double]$Memory['UsedKb'] * 1024
        $lines.Add([string]::Format($inv, '  Memory          : {0} used / {1} total ({2:0.0}%)', (Format-ByteSize $usedBytes), (Format-ByteSize $totalBytes), [double]$Memory['UsedPercent']))
    }

    if ($null -ne $Storage) {
        $lines.Add([string]::Format($inv, '  Storage ({0}) : {1} used / {2} total ({3}%)', $Storage['Mount'], (Format-ByteSize ([double]$Storage['UsedKb'] * 1024)), (Format-ByteSize ([double]$Storage['TotalKb'] * 1024)), $Storage['UsePercent']))
    }

    return $lines.ToArray()
}

# ---------------------------------------------------------------------------
# Data collection
# ---------------------------------------------------------------------------

function Get-DeviceProps {
    $res = Invoke-Adb -Arguments @('shell', 'getprop')
    return (ConvertFrom-GetpropOutput -Lines $res.Lines)
}

function Get-DeviceBatteryInfo {
    $res = Invoke-Adb -Arguments @('shell', 'dumpsys', 'battery')
    return (ConvertFrom-BatteryDump -Lines $res.Lines)
}

function Get-DeviceMemoryInfo {
    $res = Invoke-Adb -Arguments @('shell', 'cat', '/proc/meminfo')
    return (ConvertFrom-MemInfo -Lines $res.Lines)
}

function Get-DeviceStorageInfo {
    $res = Invoke-Adb -Arguments @('shell', 'df', '-k', '/data')
    $rows = @(ConvertFrom-DfOutput -Lines $res.Lines)
    if ($rows.Count -eq 0) { return $null }
    $match = @($rows | Where-Object { $_.Mount -eq '/data' })
    if ($match.Count -gt 0) { return $match[0] }
    return $rows[$rows.Count - 1]
}

function Get-DeviceOverviewData {
    $props = Get-DeviceProps
    $battery = Get-DeviceBatteryInfo
    $memory = Get-DeviceMemoryInfo
    $storage = Get-DeviceStorageInfo
    return [pscustomobject]@{
        Props   = $props
        Battery = $battery
        Memory  = $memory
        Storage = $storage
    }
}

function Show-DeviceOverview {
    Write-UiTitle 'Device overview'
    Write-UiInfo '  Reading device information...'
    $data = Get-DeviceOverviewData
    $lines = @(Format-DeviceOverview -Props $data.Props -Battery $data.Battery -Memory $data.Memory -Storage $data.Storage -Serial $script:ActiveSerial)
    Write-UiBlank
    foreach ($line in $lines) { Write-UiInfo $line }
    Write-UiBlank
}

# ---------------------------------------------------------------------------
# Device report
# ---------------------------------------------------------------------------

function Invoke-TopSnapshot {
    $res = Invoke-Adb -Arguments @('shell', 'top', '-n', '1', '-m', '10')
    if ((Test-ShellFailure $res) -or [string]::IsNullOrWhiteSpace($res.Text)) {
        $res = Invoke-Adb -Arguments @('shell', 'top', '-n', '1')
    }
    return $res
}

function New-DeviceReport {
    param([string]$DestinationDir)
    if ([string]::IsNullOrWhiteSpace($DestinationDir)) { $DestinationDir = Get-OutputDir 'Reports' }
    if (-not (Test-Path -LiteralPath $DestinationDir)) { New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null }

    $ts = Get-Timestamp
    $file = Get-UniquePath -Path (Join-Path $DestinationDir ('DeviceReport_{0}.txt' -f $ts))
    $props = Get-DeviceProps
    $model = ''
    if ($props.ContainsKey('ro.product.model')) { $model = [string]$props['ro.product.model'] }
    $release = ''
    if ($props.ContainsKey('ro.build.version.release')) { $release = [string]$props['ro.build.version.release'] }

    $out = New-Object System.Collections.Generic.List[string]
    $out.Add('============================================================')
    $out.Add(' DEVICE STATUS REPORT - generated by ADB Super Tool v' + $script:AppVersion)
    $out.Add('============================================================')
    $out.Add('Generated : ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    $out.Add('Device    : ' + ((@($props['ro.product.manufacturer'], $props['ro.product.model']) | Where-Object { $_ }) -join ' ').Trim())
    $out.Add('Serial    : ' + $script:ActiveSerial)
    $out.Add('Android   : ' + $release)
    $out.Add('')

    $sections = @(
        @{ Title = 'DEVICE PROPERTIES'; Args = @('shell', 'getprop') },
        @{ Title = 'BATTERY'; Args = @('shell', 'dumpsys', 'battery') },
        @{ Title = 'MEMORY'; Args = @('shell', 'cat', '/proc/meminfo') },
        @{ Title = 'STORAGE'; Args = @('shell', 'df', '-h') },
        @{ Title = 'DISPLAY SIZE'; Args = @('shell', 'wm', 'size') },
        @{ Title = 'DISPLAY DENSITY'; Args = @('shell', 'wm', 'density') },
        @{ Title = 'THERMAL ZONES (tenths of a degree C)'; Args = @('shell', 'cat /sys/class/thermal/thermal_zone*/temp') }
    )

    foreach ($section in $sections) {
        $out.Add('---------- ' + $section['Title'] + ' ----------')
        $res = Invoke-Adb -Arguments @($section['Args'])
        if ($res.Lines.Count -gt 0) { foreach ($l in $res.Lines) { $out.Add([string]$l) } }
        else { $out.Add('(no output)') }
        $out.Add('')
    }

    $out.Add('---------- CPU / TOP PROCESSES ----------')
    $top = Invoke-TopSnapshot
    if ($top.Lines.Count -gt 0) { foreach ($l in $top.Lines) { $out.Add([string]$l) } }
    else { $out.Add('(no output)') }
    $out.Add('')
    $out.Add('============================================================')
    $out.Add(' END OF REPORT')
    $out.Add('============================================================')

    Set-Content -LiteralPath $file -Value $out.ToArray() -Encoding UTF8
    return $file
}

function Save-DeviceReport {
    Write-UiTitle 'Device status report'
    Write-UiInfo '  Collecting battery, memory, storage, display and CPU data...'
    $file = New-DeviceReport
    Write-UiBlank
    Write-UiSuccess ('Report saved: ' + $file)
    Write-UiBlank
    return $file
}

# ---------------------------------------------------------------------------
# Storage analysis / processes / apps / wifi
# ---------------------------------------------------------------------------

function Show-StorageAnalysis {
    Write-UiTitle 'Storage analysis - largest files'
    Write-UiInfo '  Scanning /sdcard on the device. This can take up to a minute...'
    $res = Invoke-Adb -Arguments @('shell', "find /sdcard -type f -exec du -k {} + 2>/dev/null | sort -rn | head -n 16")
    $items = @(ConvertFrom-DuOutput -Lines $res.Lines)
    Write-UiBlank
    if ($items.Count -eq 0) {
        Write-UiWarn 'No files were returned. The device may restrict scanning of shared storage.'
        return $items
    }
    $rank = 0
    foreach ($item in $items) {
        $rank++
        $size = Format-ByteSize ([double]$item.SizeKb * 1024)
        Write-UiInfo ('  {0,2}. {1,10}  {2}' -f $rank, $size, $item.Path)
    }
    Write-UiBlank
    Write-UiDim '  Tip: back up important files before deleting anything.'
    return $items
}

function Show-TopProcesses {
    Write-UiTitle 'Top memory & CPU usage'
    $res = Invoke-Adb -Arguments @('shell', 'dumpsys', 'meminfo')
    $procs = @(ConvertFrom-MeminfoProcessList -Lines $res.Lines)

    Write-UiInfo '  Top RAM consumers (PSS):'
    if ($procs.Count -eq 0) {
        Write-UiWarn '  Could not parse the process list from dumpsys meminfo.'
    } else {
        $rank = 0
        foreach ($p in ($procs | Select-Object -First 10)) {
            $rank++
            Write-UiInfo ('  {0,2}. {1,10}  {2} (pid {3})' -f $rank, (Format-ByteSize ([double]$p.SizeKb * 1024)), $p.Name, $p.Pid)
        }
    }
    Write-UiBlank
    Write-UiInfo '  CPU snapshot:'
    $top = Invoke-TopSnapshot
    if ($top.Lines.Count -eq 0) {
        Write-UiWarn '  No CPU snapshot was returned.'
    } else {
        $shown = 0
        foreach ($line in $top.Lines) {
            if ($shown -ge 18) { break }
            if (([string]$line).Trim() -ne '') {
                Write-UiInfo ('  ' + ([string]$line).TrimEnd())
                $shown++
            }
        }
    }
    Write-UiBlank
    return [pscustomobject]@{ Processes = $procs; TopLines = $top.Lines }
}

function Export-InstalledApps {
    Write-UiTitle 'Installed apps'
    $res = Invoke-Adb -Arguments @('shell', 'pm', 'list', 'packages', '-f')
    if ((Test-ShellFailure $res) -or $res.Lines.Count -eq 0) {
        Write-UiError 'Could not list installed packages from the device.'
        return $null
    }
    $packages = New-Object System.Collections.Generic.List[string]
    foreach ($line in $res.Lines) {
        if (([string]$line).Trim() -match '^package:') { $packages.Add(([string]$line).Trim()) }
    }
    $dir = Get-OutputDir 'Exports'
    $file = Get-UniquePath -Path (Join-Path $dir ('InstalledApps_{0}.txt' -f (Get-Timestamp)))
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# Installed packages exported by ADB Super Tool v' + $script:AppVersion)
    $lines.Add('# Device: ' + $script:ActiveSerial + '   Date: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    $lines.Add('# Count: ' + $packages.Count)
    foreach ($p in $packages) { $lines.Add($p) }
    Set-Content -LiteralPath $file -Value $lines.ToArray() -Encoding UTF8
    Write-UiSuccess ('Found {0} packages. List saved: {1}' -f $packages.Count, $file)
    return $file
}

function Show-WifiNetworks {
    Write-UiTitle 'Saved Wi-Fi networks'
    $res = Invoke-Adb -Arguments @('shell', 'cmd', 'wifi', 'list-networks')
    $lines = @(Get-TrimmedLines -Lines $res.Lines)
    if (-not (Test-ShellFailure $res) -and $lines.Count -gt 0) {
        Write-UiInfo '  Saved networks on the device:'
        Write-UiBlank
        foreach ($line in $lines) { Write-UiInfo ('  ' + $line) }
        Write-UiBlank
        Write-UiDim '  Network passwords are never shown.'
        return $lines
    }

    # Fallback for older Android versions that do not have "cmd wifi list-networks".
    Write-UiWarn '  "cmd wifi list-networks" is not available on this device. Trying fallback...'
    $dump = Invoke-Adb -Arguments @('shell', 'dumpsys', 'wifi')
    $ssids = New-Object System.Collections.Generic.List[string]
    foreach ($line in $dump.Lines) {
        $s = ([string]$line).Trim()
        if ($s -match 'SSID') {
            if ($s.Length -gt 160) { $s = $s.Substring(0, 160) }
            if (-not $ssids.Contains($s)) { $ssids.Add($s) }
            if ($ssids.Count -ge 20) { break }
        }
    }
    if ($ssids.Count -eq 0) {
        Write-UiWarn '  No saved Wi-Fi networks were found (or access is restricted on this ROM).'
        return @()
    }
    foreach ($s in $ssids) { Write-UiInfo ('  ' + $s) }
    return $ssids.ToArray()
}

# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------

function Show-DeviceMenu {
    while ($true) {
        Show-UiMenu -Title 'Device & Diagnostics' -Items @(
            '[1] Device overview (model, Android, battery, RAM, storage)',
            '[2] Save full device report to a text file',
            '[3] Storage analysis - top 15 largest files',
            '[4] Top memory & CPU usage',
            '[5] List installed apps (export to file)',
            '[6] Saved Wi-Fi networks',
            '[0] Back'
        )
        $choice = Read-UiLine 'Select an option'
        if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { return }
        switch ($choice) {
            '1' { if (Select-ActiveDevice) { Show-DeviceOverview }; Wait-UiContinue }
            '2' { if (Select-ActiveDevice) { [void](Save-DeviceReport) }; Wait-UiContinue }
            '3' { if (Select-ActiveDevice) { [void](Show-StorageAnalysis) }; Wait-UiContinue }
            '4' { if (Select-ActiveDevice) { [void](Show-TopProcesses) }; Wait-UiContinue }
            '5' { if (Select-ActiveDevice) { [void](Export-InstalledApps) }; Wait-UiContinue }
            '6' { if (Select-ActiveDevice) { [void](Show-WifiNetworks) }; Wait-UiContinue }
            default { Write-UiWarn 'Invalid option. Enter a number from the menu.' }
        }
    }
}
