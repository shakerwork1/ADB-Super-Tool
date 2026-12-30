# Core.ps1 - Shared infrastructure for ADB Super Tool (Windows PowerShell 5.1+)

$script:AppName = 'ADB Super Tool'
$script:AppVersion = '2.0.0'
$script:AppRoot = Split-Path -Parent $PSScriptRoot

$script:DataDir = $null
$script:StateDir = $null
$script:LogDir = $null
$script:LogFile = $null
$script:OutputRoot = $null
$script:AdbPath = $null
$script:ScrcpyPath = $null
$script:ActiveSerial = $null
$script:ActiveDevice = $null
$script:LastAdbResult = $null

$script:SuppressUi = $false
$script:UiInputProvider = $null

# ---------------------------------------------------------------------------
# Logging
# ---------------------------------------------------------------------------

function Write-Log {
    param(
        [string]$Message,
        [string]$Level = 'INFO'
    )
    if ([string]::IsNullOrWhiteSpace($script:LogFile)) { return }
    try {
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
        Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop
    } catch {
        # Logging must never break the tool.
    }
}

function Format-LogSnippet {
    param([string]$Text)
    $one = ($Text -replace "\r?\n", ' | ')
    if ($one.Length -gt 600) { $one = $one.Substring(0, 600) + '...' }
    return $one
}

# ---------------------------------------------------------------------------
# Context / tool discovery
# ---------------------------------------------------------------------------

function Resolve-ToolExecutable {
    param(
        [string]$Name,
        [string[]]$Candidates,
        [string]$Override
    )
    if (-not [string]::IsNullOrWhiteSpace($Override) -and (Test-Path -LiteralPath $Override -PathType Leaf)) {
        return (Resolve-Path -LiteralPath $Override).Path
    }
    foreach ($candidate in @($Candidates)) {
        if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    $cmd = Get-Command ($Name + '.exe') -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $cmd) { return $cmd.Source }
    return $null
}

function Initialize-ToolContext {
    param(
        [string]$AdbPath,
        [string]$ScrcpyPath,
        [string]$OutputRootOverride,
        [string]$DataDirOverride
    )

    $desktop = [Environment]::GetFolderPath('Desktop')
    if ([string]::IsNullOrWhiteSpace($OutputRootOverride)) { $OutputRootOverride = $env:ADB_SUPER_TOOL_OUTPUT_DIR }
    if ([string]::IsNullOrWhiteSpace($OutputRootOverride)) { $OutputRootOverride = Join-Path $desktop 'ADB-Super-Tool' }
    $script:OutputRoot = [System.IO.Path]::GetFullPath($OutputRootOverride)

    if ([string]::IsNullOrWhiteSpace($DataDirOverride)) { $DataDirOverride = $env:ADB_SUPER_TOOL_DATA_DIR }
    if ([string]::IsNullOrWhiteSpace($DataDirOverride)) { $DataDirOverride = Join-Path $env:LOCALAPPDATA 'ADB-Super-Tool' }
    $script:DataDir = [System.IO.Path]::GetFullPath($DataDirOverride)
    $script:StateDir = Join-Path $script:DataDir 'state'
    $script:LogDir = Join-Path $script:DataDir 'logs'
    foreach ($dir in @($script:StateDir, $script:LogDir)) {
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    }
    $script:LogFile = Join-Path $script:LogDir ('session_{0}_{1}.log' -f (Get-Date -Format 'yyyyMMdd_HHmmss'), $PID)

    $parentDir = Split-Path -Parent $script:AppRoot
    $adbCandidates = @(
        (Join-Path $script:AppRoot 'tools\platform-tools\adb.exe'),
        (Join-Path $script:AppRoot 'tools\adb.exe'),
        (Join-Path $script:AppRoot 'adb.exe'),
        (Join-Path $parentDir 'adb.exe'),
        (Join-Path $parentDir 'platform-tools\adb.exe')
    )
    $adbOverride = $AdbPath
    if ([string]::IsNullOrWhiteSpace($adbOverride)) { $adbOverride = $env:ADB_SUPER_TOOL_ADB }
    $script:AdbPath = Resolve-ToolExecutable -Name 'adb' -Candidates $adbCandidates -Override $adbOverride

    $scrcpyCandidates = @(
        (Join-Path $script:AppRoot 'tools\scrcpy\scrcpy.exe'),
        (Join-Path $script:AppRoot 'tools\scrcpy-win64\scrcpy.exe'),
        (Join-Path $script:AppRoot 'scrcpy.exe'),
        (Join-Path $parentDir 'scrcpy.exe'),
        (Join-Path $parentDir 'scrcpy-win64\scrcpy.exe')
    )
    $scrcpyOverride = $ScrcpyPath
    if ([string]::IsNullOrWhiteSpace($scrcpyOverride)) { $scrcpyOverride = $env:ADB_SUPER_TOOL_SCRCPY }
    $script:ScrcpyPath = Resolve-ToolExecutable -Name 'scrcpy' -Candidates $scrcpyCandidates -Override $scrcpyOverride

    $script:ActiveSerial = $null
    $script:ActiveDevice = $null
    $script:LastAdbResult = $null
    Write-Log ("Context initialised. AppRoot=$($script:AppRoot) Output=$($script:OutputRoot) Adb=$($script:AdbPath) Scrcpy=$($script:ScrcpyPath)")
}

function Get-OutputDir {
    param([AllowEmptyString()][string]$Category = '')
    if ([string]::IsNullOrWhiteSpace($script:OutputRoot)) { throw 'Tool context is not initialized.' }
    if ([string]::IsNullOrWhiteSpace($Category)) { $dir = $script:OutputRoot }
    else { $dir = Join-Path $script:OutputRoot $Category }
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    return $dir
}

function Get-UniquePath {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $Path }
    $dir = Split-Path -Parent $Path
    $base = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    $ext = [System.IO.Path]::GetExtension($Path)
    for ($i = 2; $i -lt 1000; $i++) {
        $candidate = Join-Path $dir ('{0}_{1}{2}' -f $base, $i, $ext)
        if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    return (Join-Path $dir ('{0}_{1}{2}' -f $base, (Get-Random), $ext))
}

function Get-Timestamp {
    return (Get-Date -Format 'yyyyMMdd_HHmmss')
}

# ---------------------------------------------------------------------------
# ADB wrapper
# ---------------------------------------------------------------------------

function Invoke-Adb {
    param(
        [string[]]$Arguments = @(),
        [switch]$NoDevice
    )

    if ([string]::IsNullOrWhiteSpace($script:AdbPath) -or -not (Test-Path -LiteralPath $script:AdbPath -PathType Leaf)) {
        $missing = 'ADB executable was not found. Run Setup.bat or place adb.exe next to the tool.'
        Write-Log $missing 'ERROR'
        return [pscustomobject]@{ ExitCode = 127; Lines = [string[]]@($missing); Text = $missing; Success = $false }
    }

    $fullArgs = New-Object System.Collections.Generic.List[string]
    if (-not $NoDevice -and -not [string]::IsNullOrWhiteSpace($script:ActiveSerial)) {
        $fullArgs.Add('-s')
        $fullArgs.Add($script:ActiveSerial)
    }
    foreach ($a in @($Arguments)) { $fullArgs.Add([string]$a) }

    Write-Log ('adb ' + ($fullArgs -join ' '))

    $argArray = $fullArgs.ToArray()
    $lines = New-Object System.Collections.Generic.List[string]
    $code = 0
    $previousEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $raw = & $script:AdbPath @argArray 2>&1
        $lastCode = $LASTEXITCODE
        if ($null -ne $lastCode) { $code = [int]$lastCode }
        foreach ($item in @($raw)) {
            if ($null -eq $item) { continue }
            if ($item -is [System.Management.Automation.ErrorRecord]) { $lines.Add($item.ToString()) }
            else { $lines.Add([string]$item) }
        }
    } catch {
        $lines.Add('Failed to run adb: ' + $_.Exception.Message)
        $code = 126
    } finally {
        $ErrorActionPreference = $previousEap
    }

    $text = ($lines.ToArray() -join "`n")
    $result = [pscustomobject]@{
        ExitCode = [int]$code
        Lines    = [string[]]$lines.ToArray()
        Text     = $text
        Success  = ([int]$code -eq 0)
    }
    $script:LastAdbResult = $result
    if ($text.Length -gt 0) {
        Write-Log ('  -> exit {0} | {1}' -f $code, (Format-LogSnippet $text))
    } else {
        Write-Log ('  -> exit {0}' -f $code)
    }
    return $result
}

function Test-ShellFailure {
    param($Result)
    if ($null -eq $Result) { return $true }
    if (-not $Result.Success) { return $true }
    $text = [string]$Result.Text
    if ($text -match '(?i)(Exception occurred|Permission Denial|Error:|Unknown command|Unknown option|Usage:|bad option|Can''t find service|java\.lang\.)') { return $true }
    return $false
}

function Get-TrimmedLines {
    param([string[]]$Lines)
    $out = New-Object System.Collections.Generic.List[string]
    if ($null -ne $Lines) {
        foreach ($line in @($Lines)) {
            $t = ([string]$line).Trim()
            if ($t -ne '') { $out.Add($t) }
        }
    }
    return $out.ToArray()
}

function Get-AdbVersion {
    $res = Invoke-Adb -NoDevice -Arguments @('version')
    $fallback = $null
    foreach ($line in @($res.Lines)) {
        $s = ([string]$line).Trim()
        if ($s -match '^Version\s+(\d+\.\d+(?:\.\d+)?)') { return $Matches[1] }
        if ($null -eq $fallback -and $s -match '^Android Debug Bridge version\s+(.+)$') { $fallback = $Matches[1] }
    }
    return $fallback
}

function Get-ScrcpyVersion {
    if ([string]::IsNullOrWhiteSpace($script:ScrcpyPath) -or -not (Test-Path -LiteralPath $script:ScrcpyPath -PathType Leaf)) { return $null }
    $previousEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $raw = & $script:ScrcpyPath --version 2>&1
        foreach ($item in @($raw)) {
            $s = if ($item -is [System.Management.Automation.ErrorRecord]) { $item.ToString() } else { [string]$item }
            if ($s -match 'scrcpy\s+(\d+\.\d+(?:\.\d+)?)') { return $Matches[1] }
        }
    } catch {
        return $null
    } finally {
        $ErrorActionPreference = $previousEap
    }
    return $null
}

function Test-VersionAtLeast {
    param(
        [string]$Version,
        [int]$Major,
        [int]$Minor = 0
    )
    if ([string]::IsNullOrWhiteSpace($Version)) { return $false }
    if ($Version -notmatch '^(\d+)\.(\d+)') { return $false }
    $vMajor = [int]$Matches[1]
    $vMinor = [int]$Matches[2]
    if ($vMajor -gt $Major) { return $true }
    if ($vMajor -lt $Major) { return $false }
    return ($vMinor -ge $Minor)
}

# ---------------------------------------------------------------------------
# Device listing & selection
# ---------------------------------------------------------------------------

function ConvertFrom-AdbDevicesOutput {
    param([string[]]$Lines)
    $devices = New-Object System.Collections.Generic.List[object]
    if ($null -ne $Lines) {
        foreach ($rawLine in @($Lines)) {
            $line = ([string]$rawLine).Trim()
            if ($line -eq '') { continue }
            if ($line -like 'List of devices*' -or $line -like '*daemon*' -or $line -like '*server*') { continue }
            $parts = @($line -split '\s+')
            if ($parts.Count -lt 2) { continue }
            $serial = $parts[0]
            $state = $parts[1]
            $restIndex = 2
            if ($state -eq 'no' -and $parts.Count -ge 3 -and $parts[2] -eq 'permissions') {
                $state = 'no permissions'
                $restIndex = 3
            }
            $details = @{}
            if ($parts.Count -gt $restIndex) {
                for ($i = $restIndex; $i -lt $parts.Count; $i++) {
                    if ($parts[$i] -match '^([^:]+):(.*)$') { $details[$Matches[1]] = $Matches[2] }
                }
            }
            $model = ''
            if ($details.ContainsKey('model')) { $model = [string]$details['model'] }
            $devices.Add([pscustomobject]@{
                Serial  = $serial
                State   = $state
                Model   = $model
                Details = $details
            })
        }
    }
    return $devices.ToArray()
}

function Get-AdbDevices {
    $res = Invoke-Adb -NoDevice -Arguments @('devices', '-l')
    if (-not $res.Success) { return @() }
    return (ConvertFrom-AdbDevicesOutput -Lines $res.Lines)
}

function Get-FriendlyDeviceName {
    param($Device)
    if ($null -eq $Device) { return 'Android device' }
    if (-not [string]::IsNullOrWhiteSpace($Device.Model)) { return ($Device.Model -replace '_', ' ') }
    return 'Android device'
}

function Select-ActiveDevice {
    param(
        [switch]$Quiet,
        [switch]$Force
    )
    if ([string]::IsNullOrWhiteSpace($script:AdbPath) -or -not (Test-Path -LiteralPath $script:AdbPath -PathType Leaf)) {
        if (-not $Quiet) { Write-UiError 'ADB was not found. Run Doctor [D] or Setup.bat first.' }
        return $false
    }
    $devices = @(Get-AdbDevices)
    $online = @($devices | Where-Object { $_.State -eq 'device' })

    if ($online.Count -eq 0) {
        $script:ActiveSerial = $null
        $script:ActiveDevice = $null
        if (-not $Quiet) {
            Write-UiWarn 'No authorized Android device is connected.'
            if ($devices.Count -gt 0) {
                foreach ($d in $devices) {
                    switch ($d.State) {
                        'unauthorized' { Write-UiInfo ("  {0}: UNAUTHORIZED - unlock the phone and tap 'Allow USB debugging'." -f $d.Serial) }
                        'offline'      { Write-UiInfo ("  {0}: OFFLINE - reconnect the USB cable or restart the adb server." -f $d.Serial) }
                        default        { Write-UiInfo ("  {0}: {1}" -f $d.Serial, $d.State) }
                    }
                }
            } else {
                Write-UiInfo '  Checklist: enable USB debugging, use a data cable, and accept the RSA prompt on the phone.'
                Write-UiInfo '  Wireless debugging: run "adb pair <ip:port>" then "adb connect <ip:port>".'
            }
        }
        return $false
    }

    if ($online.Count -eq 1) {
        $script:ActiveSerial = $online[0].Serial
        $script:ActiveDevice = $online[0]
        return $true
    }

    if (-not $Force -and -not [string]::IsNullOrWhiteSpace($script:ActiveSerial)) {
        $match = @($online | Where-Object { $_.Serial -eq $script:ActiveSerial })
        if ($match.Count -eq 1) {
            $script:ActiveDevice = $match[0]
            return $true
        }
    }

    if ($Quiet) { return $false }

    Write-UiTitle 'Multiple devices connected'
    for ($i = 0; $i -lt $online.Count; $i++) {
        $label = Get-FriendlyDeviceName -Device $online[$i]
        Write-UiInfo ("  [{0}] {1}  {2} (online)" -f ($i + 1), $online[$i].Serial, $label)
    }
    $sel = Read-UiLine ("Select device (1-{0}, empty to cancel)" -f $online.Count)
    $idx = 0
    if (-not [int]::TryParse($sel, [ref]$idx)) { return $false }
    if ($idx -lt 1 -or $idx -gt $online.Count) { return $false }
    $script:ActiveSerial = $online[$idx - 1].Serial
    $script:ActiveDevice = $online[$idx - 1]
    return $true
}

function Get-DeviceStatusLabel {
    if ([string]::IsNullOrWhiteSpace($script:AdbPath) -or -not (Test-Path -LiteralPath $script:AdbPath -PathType Leaf)) {
        return 'ADB not found - press [D] for Doctor'
    }
    $devices = @(Get-AdbDevices)
    $online = @($devices | Where-Object { $_.State -eq 'device' })
    if ($online.Count -eq 1) {
        $script:ActiveSerial = $online[0].Serial
        $script:ActiveDevice = $online[0]
        return ('Connected: {0} ({1})' -f (Get-FriendlyDeviceName -Device $online[0]), $online[0].Serial)
    }
    if ($online.Count -gt 1) {
        if (-not [string]::IsNullOrWhiteSpace($script:ActiveSerial)) {
            return ('Connected: {0} devices - active: {1}' -f $online.Count, $script:ActiveSerial)
        }
        return ('Connected: {0} devices - pick one inside any feature' -f $online.Count)
    }
    if ($devices.Count -gt 0) {
        $states = @($devices | ForEach-Object { $_.State }) -join ', '
        return ('No online device (found: {0})' -f $states)
    }
    return 'No device connected'
}

# ---------------------------------------------------------------------------
# State store (per-device, JSON)
# ---------------------------------------------------------------------------

function Get-SafeSerial {
    param([string]$Serial)
    if ([string]::IsNullOrWhiteSpace($Serial)) { return 'unknown' }
    return ($Serial -replace '[^A-Za-z0-9._-]', '_')
}

function New-DefaultDeviceState {
    param([string]$Serial)
    return [ordered]@{
        serial           = $Serial
        settings         = [ordered]@{}
        disabledPackages = @()
        icons            = [ordered]@{ saved = $false; original = $null }
        volume           = [ordered]@{ saved = $false; original = $null }
        updatedAt        = $null
    }
}

function Get-DeviceStatePath {
    param([string]$Serial)
    return (Join-Path $script:StateDir ('device_' + (Get-SafeSerial $Serial) + '.json'))
}

function Get-DeviceState {
    param([string]$Serial)
    $state = New-DefaultDeviceState -Serial $Serial
    $path = Get-DeviceStatePath -Serial $Serial
    if (-not (Test-Path -LiteralPath $path)) { return $state }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return $state }
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj) { return $state }
        if ($obj.PSObject.Properties['settings'] -and $null -ne $obj.settings) {
            foreach ($p in $obj.settings.PSObject.Properties) { $state['settings'][$p.Name] = $p.Value }
        }
        if ($obj.PSObject.Properties['disabledPackages'] -and $null -ne $obj.disabledPackages) {
            $state['disabledPackages'] = @($obj.disabledPackages | ForEach-Object { [string]$_ })
        }
        if ($obj.PSObject.Properties['icons'] -and $null -ne $obj.icons) {
            $state['icons']['saved'] = [bool]$obj.icons.saved
            if ($null -eq $obj.icons.original) { $state['icons']['original'] = $null }
            else { $state['icons']['original'] = [string]$obj.icons.original }
        }
        if ($obj.PSObject.Properties['volume'] -and $null -ne $obj.volume) {
            $state['volume']['saved'] = [bool]$obj.volume.saved
            if ($null -eq $obj.volume.original) { $state['volume']['original'] = $null }
            else { $state['volume']['original'] = [string]$obj.volume.original }
        }
        if ($obj.PSObject.Properties['updatedAt']) { $state['updatedAt'] = $obj.updatedAt }
    } catch {
        Write-Log ("State read failed for {0}: {1}" -f $Serial, $_.Exception.Message) 'WARN'
    }
    return $state
}

function Save-DeviceState {
    param(
        [string]$Serial,
        $State
    )
    $State['updatedAt'] = (Get-Date).ToString('o')
    if (-not (Test-Path -LiteralPath $script:StateDir)) {
        New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
    }
    $json = $State | ConvertTo-Json -Depth 8
    Set-Content -LiteralPath (Get-DeviceStatePath -Serial $Serial) -Value $json -Encoding UTF8
    Write-Log ("State saved for {0}" -f $Serial)
}

# ---------------------------------------------------------------------------
# Validation & formatting helpers
# ---------------------------------------------------------------------------

function Test-SafeFileName {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    $trimmed = $Name.Trim()
    if ($trimmed.Length -gt 80) { return $false }
    if ($trimmed -eq '.' -or $trimmed -eq '..') { return $false }
    if ($trimmed.EndsWith('.')) { return $false }
    if ($trimmed -match '[<>:"/\\|?*\x00-\x1F]') { return $false }
    $base = ($trimmed -split '\.')[0]
    if ($base -match '^(?i)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])$') { return $false }
    return $true
}

function Test-PackageName {
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return $false }
    if ($Name.Length -gt 128) { return $false }
    return ($Name -match '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$')
}

function Format-ByteSize {
    param([double]$Bytes)
    $units = @('B', 'KB', 'MB', 'GB', 'TB')
    $value = [double]$Bytes
    $idx = 0
    while ([Math]::Abs($value) -ge 1024 -and $idx -lt ($units.Count - 1)) {
        $value = $value / 1024
        $idx++
    }
    if ($idx -eq 0) {
        return ([string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0} {1}', [int64][Math]::Round($value), $units[$idx]))
    }
    return ([string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0:0.0} {1}', $value, $units[$idx]))
}

function ConvertTo-RemoteQuoted {
    param([string]$Value)
    return ("'" + ($Value -replace "'", "'\''") + "'")
}

function Test-IsWindowsAbsolutePath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    return ($Path -match '^[A-Za-z]:\\')
}

# ---------------------------------------------------------------------------
# Doctor
# ---------------------------------------------------------------------------

function Get-DoctorItems {
    $items = New-Object System.Collections.Generic.List[object]

    $items.Add([pscustomobject]@{ Status = 'OK'; Label = 'PowerShell'; Detail = ('{0} on {1}' -f $PSVersionTable.PSVersion.ToString(), [Environment]::OSVersion.VersionString) })

    if (-not [string]::IsNullOrWhiteSpace($script:AdbPath) -and (Test-Path -LiteralPath $script:AdbPath -PathType Leaf)) {
        $adbVersion = Get-AdbVersion
        if ($adbVersion) {
            $items.Add([pscustomobject]@{ Status = 'OK'; Label = 'ADB'; Detail = ("{0} ({1})" -f $adbVersion, $script:AdbPath) })
        } else {
            $items.Add([pscustomobject]@{ Status = 'WARN'; Label = 'ADB'; Detail = ("Found at {0} but 'adb version' did not return a version." -f $script:AdbPath) })
        }
    } else {
        $items.Add([pscustomobject]@{ Status = 'FAIL'; Label = 'ADB'; Detail = 'Not found. Run Setup.bat or place adb.exe next to the tool.' })
    }

    if (-not [string]::IsNullOrWhiteSpace($script:ScrcpyPath) -and (Test-Path -LiteralPath $script:ScrcpyPath -PathType Leaf)) {
        $scrcpyVersion = Get-ScrcpyVersion
        if ($scrcpyVersion) {
            $items.Add([pscustomobject]@{ Status = 'OK'; Label = 'scrcpy'; Detail = ("{0} ({1})" -f $scrcpyVersion, $script:ScrcpyPath) })
        } else {
            $items.Add([pscustomobject]@{ Status = 'WARN'; Label = 'scrcpy'; Detail = ("Found at {0} but its version could not be read." -f $script:ScrcpyPath) })
        }
    } else {
        $items.Add([pscustomobject]@{ Status = 'WARN'; Label = 'scrcpy'; Detail = 'Not found. Mirroring and recording are unavailable until you run Setup.bat.' })
    }

    try {
        $null = Get-OutputDir ''
        $probe = Join-Path $script:OutputRoot ('.write_test_' + $PID)
        Set-Content -LiteralPath $probe -Value 'ok' -Encoding ASCII -ErrorAction Stop
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        $items.Add([pscustomobject]@{ Status = 'OK'; Label = 'Output folder'; Detail = $script:OutputRoot })
    } catch {
        $items.Add([pscustomobject]@{ Status = 'FAIL'; Label = 'Output folder'; Detail = ("Not writable: {0} ({1})" -f $script:OutputRoot, $_.Exception.Message) })
    }

    $items.Add([pscustomobject]@{ Status = 'OK'; Label = 'Data folder'; Detail = $script:DataDir })

    if (-not [string]::IsNullOrWhiteSpace($script:AdbPath) -and (Test-Path -LiteralPath $script:AdbPath -PathType Leaf)) {
        $devices = @(Get-AdbDevices)
        $online = @($devices | Where-Object { $_.State -eq 'device' })
        if ($online.Count -ge 1) {
            foreach ($d in $online) {
                $android = ''
                if ($online.Count -eq 1) {
                    $script:ActiveSerial = $d.Serial
                    $release = Invoke-Adb -Arguments @('shell', 'getprop', 'ro.build.version.release')
                    $sdk = Invoke-Adb -Arguments @('shell', 'getprop', 'ro.build.version.sdk')
                    if ($release.Success -and $sdk.Success) {
                        $android = (' - Android {0} (SDK {1})' -f (($release.Text -replace "`r?`n", ' ').Trim()), (($sdk.Text -replace "`r?`n", ' ').Trim()))
                    }
                }
                $items.Add([pscustomobject]@{ Status = 'OK'; Label = 'Device'; Detail = ('{0} ({1}){2}' -f (Get-FriendlyDeviceName -Device $d), $d.Serial, $android) })
            }
            if ($online.Count -gt 1) {
                $items.Add([pscustomobject]@{ Status = 'WARN'; Label = 'Device'; Detail = ('{0} online devices. You will be asked to choose one inside features.' -f $online.Count) })
            }
        } elseif ($devices.Count -gt 0) {
            $states = @($devices | ForEach-Object { '{0}: {1}' -f $_.Serial, $_.State }) -join '; '
            $items.Add([pscustomobject]@{ Status = 'WARN'; Label = 'Device'; Detail = ('Not ready ({0})' -f $states) })
        } else {
            $items.Add([pscustomobject]@{ Status = 'INFO'; Label = 'Device'; Detail = 'No device connected (connect a phone with USB debugging enabled).' })
        }
    }

    return $items.ToArray()
}

function Show-DoctorReport {
    param([object[]]$Items)
    Write-UiTitle 'Doctor - environment check'
    foreach ($item in @($Items)) {
        $prefix = '[{0}]' -f $item.Status
        $line = '{0} {1}: {2}' -f $prefix, $item.Label, $item.Detail
        switch ($item.Status) {
            'OK'    { Write-UiSuccess ("{0}: {1}" -f $item.Label, $item.Detail) }
            'WARN'  { Write-UiWarn ("{0}: {1}" -f $item.Label, $item.Detail) }
            'FAIL'  { Write-UiError ("{0}: {1}" -f $item.Label, $item.Detail) }
            default { Write-UiInfo ("{0}: {1}" -f $item.Label, $item.Detail) }
        }
    }
    $failedItems = @($Items | Where-Object { $_.Status -eq 'FAIL' })
    return ($failedItems.Count -eq 0)
}
