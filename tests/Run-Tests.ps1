# Run-Tests.ps1 - Dependency-free test suite for ADB Super Tool.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

$repoRoot = Split-Path -Parent $PSScriptRoot
$srcDir = Join-Path $repoRoot 'src'

. (Join-Path $srcDir 'Core.ps1')
. (Join-Path $srcDir 'Ui.ps1')
. (Join-Path $srcDir 'Device.ps1')
. (Join-Path $srcDir 'Backup.ps1')
. (Join-Path $srcDir 'Tweaks.ps1')
. (Join-Path $srcDir 'Apps.ps1')
. (Join-Path $srcDir 'Screen.ps1')
. (Join-Path $srcDir 'Storage.ps1')

# ---------------------------------------------------------------------------
# Test environment (isolated temp folders + fake adb/scrcpy)
# ---------------------------------------------------------------------------

$script:TestRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('adb_tool_tests_' + $PID)
if (Test-Path -LiteralPath $script:TestRoot) { Remove-Item -LiteralPath $script:TestRoot -Recurse -Force }
New-Item -ItemType Directory -Path $script:TestRoot -Force | Out-Null
$script:OutputRootTest = Join-Path $script:TestRoot 'output'
$script:DataRootTest = Join-Path $script:TestRoot 'data'
$script:FakeStateDir = Join-Path $script:TestRoot 'fake_adb_state'
New-Item -ItemType Directory -Path $script:OutputRootTest, $script:DataRootTest, $script:FakeStateDir -Force | Out-Null

$env:ADB_SUPER_TOOL_ADB = Join-Path $PSScriptRoot 'FakeAdb.ps1'
$env:ADB_SUPER_TOOL_SCRCPY = Join-Path $PSScriptRoot 'FakeScrcpy.ps1'
$env:ADB_SUPER_TOOL_DATA_DIR = $script:DataRootTest
$env:ADB_SUPER_TOOL_OUTPUT_DIR = $script:OutputRootTest
$env:FAKE_ADB_STATE = $script:FakeStateDir
$env:FAKE_ADB_LOG = Join-Path $script:TestRoot 'fake_adb.log'
$env:FAKE_SCRCPY_LOG = Join-Path $script:TestRoot 'fake_scrcpy.log'
foreach ($v in @('FAKE_ADB_DEVICES_MODE', 'FAKE_ADB_WIFI_MODE', 'FAKE_ADB_VOLUME_MODE', 'FAKE_ADB_FAIL_ENABLE', 'FAKE_SCRCPY_FAIL')) {
    [Environment]::SetEnvironmentVariable($v, $null)
}

Initialize-ToolContext -AdbPath $env:ADB_SUPER_TOOL_ADB -ScrcpyPath $env:ADB_SUPER_TOOL_SCRCPY -OutputRootOverride $script:OutputRootTest -DataDirOverride $script:DataRootTest
$script:SuppressUi = $true
$script:UiInputProvider = $null
$script:ActiveSerial = 'FAKE123456'
$script:ActiveDevice = [pscustomobject]@{ Serial = 'FAKE123456'; State = 'device'; Model = 'Pixel_8'; Details = @{} }

# ---------------------------------------------------------------------------
# Assertions and helpers
# ---------------------------------------------------------------------------

$script:Passed = 0
$script:Failed = 0
$script:FailureMessages = New-Object System.Collections.Generic.List[string]

function Assert-True {
    param($Condition, [string]$Message = 'Expected condition to be true.')
    if (-not $Condition) { throw $Message }
}

function Assert-False {
    param($Condition, [string]$Message = 'Expected condition to be false.')
    if ($Condition) { throw $Message }
}

function Assert-Equal {
    param($Expected, $Actual, [string]$Message = '')
    if ($Expected -ne $Actual) {
        throw ("Expected [{0}] but got [{1}]. {2}" -f $Expected, $Actual, $Message)
    }
}

function Assert-Match {
    param([string]$Text, [string]$Pattern, [string]$Message = '')
    if ($Text -notmatch $Pattern) {
        throw ("Expected text to match [{0}]. Text was: [{1}] {2}" -f $Pattern, $Text, $Message)
    }
}

function Assert-Contains {
    param($Collection, $Item, [string]$Message = '')
    foreach ($x in @($Collection)) {
        if ($x -eq $Item) { return }
    }
    throw ("Expected collection to contain [{0}]. {1}" -f $Item, $Message)
}

function Assert-NotContains {
    param($Collection, $Item, [string]$Message = '')
    foreach ($x in @($Collection)) {
        if ($x -eq $Item) { throw ("Expected collection NOT to contain [{0}]. {1}" -f $Item, $Message) }
    }
}

function Set-TestInput {
    param([string[]]$Values)
    $script:TestInputQueue = New-Object System.Collections.Queue
    foreach ($v in @($Values)) { [void]$script:TestInputQueue.Enqueue([string]$v) }
    $script:UiInputProvider = {
        param($Prompt)
        if ($script:TestInputQueue.Count -gt 0) { return [string]$script:TestInputQueue.Dequeue() }
        return ''
    }
}

function Clear-TestInput {
    $script:UiInputProvider = $null
}

function Clear-FakeLog {
    if (Test-Path -LiteralPath $env:FAKE_ADB_LOG) { Remove-Item -LiteralPath $env:FAKE_ADB_LOG -Force }
}

function Clear-FakeScrcpyLog {
    if (Test-Path -LiteralPath $env:FAKE_SCRCPY_LOG) { Remove-Item -LiteralPath $env:FAKE_SCRCPY_LOG -Force }
}

function Get-FakeLogText {
    if (Test-Path -LiteralPath $env:FAKE_ADB_LOG) { return [string](Get-Content -LiteralPath $env:FAKE_ADB_LOG -Raw -Encoding UTF8) }
    return ''
}

function Get-FakeScrcpyLogText {
    if (Test-Path -LiteralPath $env:FAKE_SCRCPY_LOG) { return [string](Get-Content -LiteralPath $env:FAKE_SCRCPY_LOG -Raw -Encoding UTF8) }
    return ''
}

function Reset-FakeAdb {
    $p = Join-Path $env:FAKE_ADB_STATE 'state.json'
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
    # Materialize the fake's initial state without adding noise to the real test commands.
    $null = Invoke-Adb -NoDevice -Arguments @('devices', '-l')
}

function Read-FakeAdbState {
    $p = Join-Path $env:FAKE_ADB_STATE 'state.json'
    return (Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json)
}

function Get-FakeSetting {
    param([string]$Namespace, [string]$Key)
    $p = Join-Path $env:FAKE_ADB_STATE 'state.json'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $st = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
    $prop = $st.settings.PSObject.Properties[($Namespace + '.' + $Key)]
    if ($null -eq $prop) { return $null }
    return [string]$prop.Value
}

function Get-FakeFsKeys {
    $p = Join-Path $env:FAKE_ADB_STATE 'state.json'
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    $st = Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
    $keys = @()
    foreach ($prop in $st.fs.PSObject.Properties) { $keys += [string]$prop.Name }
    return ,$keys
}

function Reset-TestDeviceState {
    param([string]$Serial = 'FAKE123456')
    $p = Get-DeviceStatePath -Serial $Serial
    if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
    $tp = Get-TrashStatePath -Serial $Serial
    if (Test-Path -LiteralPath $tp) { Remove-Item -LiteralPath $tp -Force }
}

function Reset-AllTestState {
    Reset-FakeAdb
    Reset-TestDeviceState
    Clear-TestInput
    $script:ActiveSerial = 'FAKE123456'
    $script:ActiveDevice = [pscustomobject]@{ Serial = 'FAKE123456'; State = 'device'; Model = 'Pixel_8'; Details = @{} }
    foreach ($v in @('FAKE_ADB_DEVICES_MODE', 'FAKE_ADB_WIFI_MODE', 'FAKE_ADB_VOLUME_MODE', 'FAKE_ADB_FAIL_ENABLE', 'FAKE_SCRCPY_FAIL')) {
        [Environment]::SetEnvironmentVariable($v, $null)
    }
}

# ---------------------------------------------------------------------------
# Tests
# ---------------------------------------------------------------------------

function Test_Syntax_AllScriptsParseAndAreAscii {
    $files = @()
    $files += @(Get-ChildItem -LiteralPath $srcDir -Filter '*.ps1' -File)
    $files += @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File)
    $files += @(Get-Item -LiteralPath (Join-Path $repoRoot 'setup.ps1'))
    foreach ($f in $files) {
        $tokens = $null
        $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
        if ($errors.Count -gt 0) {
            throw ("Parse error in {0}: {1} (line {2})" -f $f.Name, $errors[0].Message, $errors[0].Extent.StartLineNumber)
        }
    }

    $asciiFiles = @()
    $asciiFiles += @(Get-ChildItem -LiteralPath $srcDir -Filter '*.ps1' -File)
    $asciiFiles += @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File)
    $asciiFiles += @(Get-Item -LiteralPath (Join-Path $repoRoot 'setup.ps1'))
    $asciiFiles += @(Get-Item -LiteralPath (Join-Path $repoRoot 'ADB-Super-Tool.bat'))
    $asciiFiles += @(Get-Item -LiteralPath (Join-Path $repoRoot 'Setup.bat'))
    foreach ($f in $asciiFiles) {
        $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
        $bad = @($bytes | Where-Object { $_ -gt 127 })
        if ($bad.Count -gt 0) { throw ("Non-ASCII byte found in source file: " + $f.Name) }
    }
}

function Test_Core_ToolDiscoveryAndVersions {
    Assert-True ($script:AdbPath.EndsWith('FakeAdb.ps1')) 'AdbPath should point to fake adb'
    Assert-True ($script:ScrcpyPath.EndsWith('FakeScrcpy.ps1')) 'ScrcpyPath should point to fake scrcpy'
    Assert-Equal '37.0.0' (Get-AdbVersion)
    Assert-Equal '3.3.4' (Get-ScrcpyVersion)
    Assert-True (Test-VersionAtLeast -Version '3.3.4' -Major 2 -Minor 0)
    Assert-True (Test-VersionAtLeast -Version '2.0' -Major 2 -Minor 0)
    Assert-False (Test-VersionAtLeast -Version '1.9.9' -Major 2 -Minor 0)
    Assert-False (Test-VersionAtLeast -Version '' -Major 2 -Minor 0)
    Assert-False (Test-VersionAtLeast -Version 'garbage' -Major 2 -Minor 0)
}

function Test_Core_DeviceOutputParsing {
    $lines = @(
        'List of devices attached',
        "SER1`tdevice product:a model:Pixel_8 device:a transport_id:1",
        "SER2`tunauthorized",
        "SER3`toffline",
        "SER4`tno permissions (user in plugdev group; are your udev rules wrong?)",
        ''
    )
    $list = @(ConvertFrom-AdbDevicesOutput -Lines $lines)
    Assert-Equal 4 $list.Count
    Assert-Equal 'SER1' $list[0].Serial
    Assert-Equal 'device' $list[0].State
    Assert-Equal 'Pixel_8' $list[0].Model
    Assert-Equal 'Pixel 8' (Get-FriendlyDeviceName -Device $list[0])
    Assert-Equal 'unauthorized' $list[1].State
    Assert-Equal 'offline' $list[2].State
    Assert-Equal 'no permissions' $list[3].State
    Assert-Equal 'Android device' (Get-FriendlyDeviceName -Device $list[1])
}

function Test_Core_DeviceSelection {
    Reset-AllTestState
    $env:FAKE_ADB_DEVICES_MODE = 'multi'
    $script:ActiveSerial = $null
    Set-TestInput @('2')
    Assert-True (Select-ActiveDevice) 'Should select second device'
    Assert-Equal 'EMU5555' $script:ActiveSerial

    $env:FAKE_ADB_DEVICES_MODE = 'unauthorized'
    Assert-False (Select-ActiveDevice -Quiet)
    Assert-True ($null -eq $script:ActiveSerial)
    $label = Get-DeviceStatusLabel
    Assert-Match $label 'No online device'

    $env:FAKE_ADB_DEVICES_MODE = 'none'
    Assert-False (Select-ActiveDevice -Quiet)
    Assert-Equal 'No device connected' (Get-DeviceStatusLabel)

    [Environment]::SetEnvironmentVariable('FAKE_ADB_DEVICES_MODE', $null)
    $script:ActiveSerial = $null
    Clear-TestInput
    Assert-True (Select-ActiveDevice -Quiet)
    Assert-Equal 'FAKE123456' $script:ActiveSerial
    Assert-Match (Get-DeviceStatusLabel) 'Pixel 8'
    Assert-Match (Get-DeviceStatusLabel) 'FAKE123456'
}

function Test_Core_InvokeAdb {
    Reset-AllTestState
    Clear-FakeLog
    $script:ActiveSerial = 'SER123'
    $r = Invoke-Adb -Arguments @('shell', 'getprop', 'ro.product.model')
    Assert-True $r.Success
    Assert-Match $r.Text 'Pixel 8'
    $log = Get-FakeLogText
    Assert-Match $log '-s SER123 shell getprop ro.product.model'

    Clear-FakeLog
    $r2 = Invoke-Adb -NoDevice -Arguments @('version')
    Assert-True $r2.Success
    Assert-Match $r2.Text 'Android Debug Bridge version'
    Assert-True ($r2.Lines.Count -ge 3)
    Assert-False ((Get-FakeLogText) -match '-s ') 'NoDevice call must not include -s'

    $r3 = Invoke-Adb -Arguments @('shell', 'totally-unknown-command')
    Assert-False $r3.Success
    Assert-Equal 99 $r3.ExitCode
    Assert-True (Test-ShellFailure $r3)
    Assert-Equal 99 $script:LastAdbResult.ExitCode

    $script:ActiveSerial = 'FAKE123456'
}

function Test_Core_ShellFailureDetection {
    Assert-True (Test-ShellFailure $null)
    Assert-True (Test-ShellFailure ([pscustomobject]@{ Success = $false; Text = 'ok' }))
    Assert-False (Test-ShellFailure ([pscustomobject]@{ Success = $true; Text = 'fine output' }))
    Assert-True (Test-ShellFailure ([pscustomobject]@{ Success = $true; Text = 'Error: something went wrong' }))
    Assert-True (Test-ShellFailure ([pscustomobject]@{ Success = $true; Text = 'Exception occurred while executing' }))
    Assert-True (Test-ShellFailure ([pscustomobject]@{ Success = $true; Text = 'Unknown command: foo' }))
}

function Test_Core_ValidatorsAndFormatting {
    Assert-True (Test-SafeFileName 'MyBackup')
    Assert-True (Test-SafeFileName 'name with spaces 123')
    Assert-True (Test-SafeFileName 'photo_2026-01-01')
    Assert-False (Test-SafeFileName '')
    Assert-False (Test-SafeFileName '   ')
    Assert-False (Test-SafeFileName 'bad:name')
    Assert-False (Test-SafeFileName '..\evil')
    Assert-False (Test-SafeFileName 'a/b')
    Assert-False (Test-SafeFileName 'CON')
    Assert-False (Test-SafeFileName 'con.txt')
    Assert-False (Test-SafeFileName 'trailing.')
    Assert-False (Test-SafeFileName '..')
    Assert-False (Test-SafeFileName ('x' * 81))

    Assert-True (Test-PackageName 'com.whatsapp')
    Assert-True (Test-PackageName 'com.i1ab.mobilebanking')
    Assert-False (Test-PackageName 'singleword')
    Assert-False (Test-PackageName '1com.example')
    Assert-False (Test-PackageName 'com..example')
    Assert-False (Test-PackageName 'com.example; rm -rf /')
    Assert-False (Test-PackageName '')

    Assert-Equal '0 B' (Format-ByteSize 0)
    Assert-Equal '512 B' (Format-ByteSize 512)
    Assert-Equal '1.0 KB' (Format-ByteSize 1024)
    Assert-Equal '1.5 MB' (Format-ByteSize 1572864)
    Assert-Equal '1.0 GB' (Format-ByteSize 1073741824)

    Assert-Equal "'a'\''b'" (ConvertTo-RemoteQuoted "a'b")
    Assert-Equal "'plain'" (ConvertTo-RemoteQuoted 'plain')

    Assert-True (Test-IsWindowsAbsolutePath 'C:\Users\x')
    Assert-False (Test-IsWindowsAbsolutePath 'relative\path')
    Assert-False (Test-IsWindowsAbsolutePath '')
}

function Test_Core_StateStore {
    Reset-TestDeviceState -Serial 'TESTSTATE'
    $s = Get-DeviceState -Serial 'TESTSTATE'
    Assert-Equal 'TESTSTATE' $s['serial']
    Assert-Equal 0 $s['settings'].Count
    $s['settings']['global.window_animation_scale'] = '1.0'
    $s['disabledPackages'] = @('com.example.one')
    $s['icons']['saved'] = $true
    $s['icons']['original'] = 'wifi,clock'
    $s['volume']['saved'] = $true
    $s['volume']['original'] = '9'
    Save-DeviceState -Serial 'TESTSTATE' -State $s

    $loaded = Get-DeviceState -Serial 'TESTSTATE'
    Assert-Equal '1.0' $loaded['settings']['global.window_animation_scale']
    Assert-Contains $loaded['disabledPackages'] 'com.example.one'
    Assert-True $loaded['icons']['saved']
    Assert-Equal 'wifi,clock' $loaded['icons']['original']
    Assert-True $loaded['volume']['saved']
    Assert-Equal '9' $loaded['volume']['original']
    Assert-True ($null -ne $loaded['updatedAt'])

    $emptyList = Get-DeviceState -Serial 'TESTSTATE'
    $emptyList['disabledPackages'] = @()
    $emptyList['settings'].Remove('global.window_animation_scale')
    Save-DeviceState -Serial 'TESTSTATE' -State $emptyList
    $reloaded = Get-DeviceState -Serial 'TESTSTATE'
    Assert-Equal 0 $reloaded['disabledPackages'].Count
    Assert-Equal 0 $reloaded['settings'].Count
    Reset-TestDeviceState -Serial 'TESTSTATE'
}

function Test_Core_OutputDirectories {
    $backups = Get-OutputDir 'Backups'
    Assert-True (Test-Path -LiteralPath $backups)
    Assert-True ($backups.StartsWith($script:OutputRoot))
    $root = Get-OutputDir ''
    Assert-Equal $script:OutputRoot $root
    Assert-Equal $script:StateDir (Join-Path $script:DataDir 'state')
    Assert-Equal $script:LogDir (Join-Path $script:DataDir 'logs')
}

function Test_Device_Parsers {
    $props = ConvertFrom-GetpropOutput -Lines @('[ro.product.model]: [Pixel 8]', '[ro.build.version.sdk]: [34]', 'garbage line')
    Assert-Equal 'Pixel 8' $props['ro.product.model']
    Assert-Equal '34' $props['ro.build.version.sdk']
    Assert-Equal 2 $props.Count

    $battery = ConvertFrom-BatteryDump -Lines @(
        'Current Battery Service state:',
        '  AC powered: false',
        '  USB powered: true',
        '  Wireless powered: false',
        '  status: 2',
        '  health: 2',
        '  level: 73',
        '  scale: 100',
        '  voltage: 4160',
        '  temperature: 285'
    )
    Assert-Equal 73 $battery['Percent']
    Assert-Equal 28.5 $battery['TemperatureC']
    Assert-Equal 4160 $battery['VoltageMv']
    Assert-Equal 'Charging' $battery['Status']
    Assert-Equal 'Good' $battery['Health']
    Assert-True $battery['UsbPowered']
    Assert-False $battery['AcPowered']

    $scaled = ConvertFrom-BatteryDump -Lines @('level: 50', 'scale: 200', 'status: 3')
    Assert-Equal 25 $scaled['Percent']
    Assert-Equal 'Discharging' $scaled['Status']

    $mem = ConvertFrom-MemInfo -Lines @('MemTotal:        7812345 kB', 'MemFree:          234567 kB', 'MemAvailable:    3123456 kB')
    Assert-Equal ([int64]7812345) $mem['TotalKb']
    Assert-Equal ([int64]3123456) $mem['AvailableKb']
    Assert-Equal ([int64]4688889) $mem['UsedKb']
    Assert-Equal 60.0 $mem['UsedPercent']

    $df = @(ConvertFrom-DfOutput -Lines @(
        'Filesystem     1K-blocks     Used Available Use% Mounted on',
        '/dev/block/dm-8 115938408 58923120  57015288  51% /data'
    ))
    Assert-Equal 1 $df.Count
    Assert-Equal '/data' $df[0]['Mount']
    Assert-Equal 51 $df[0]['UsePercent']
    Assert-Equal ([int64]115938408) $df[0]['TotalKb']

    $du = @(ConvertFrom-DuOutput -Lines @('204800 /sdcard/Download/movie.mp4', 'garbage', '5120 /sdcard/a b.txt'))
    Assert-Equal 2 $du.Count
    Assert-Equal ([int64]204800) $du[0].SizeKb
    Assert-Equal '/sdcard/Download/movie.mp4' $du[0].Path
    Assert-Equal '/sdcard/a b.txt' $du[1].Path

    $procs = @(ConvertFrom-MeminfoProcessList -Lines @(
        'Total PSS by process:',
        '    345,678K: com.whatsapp (pid 1234 / activities)',
        '    123,456K: com.android.systemui (pid 5678)',
        '    100,000K: system (pid 999)',
        '',
        'Total PSS by OOM adjustment:',
        '    999,999K: Native'
    ))
    Assert-Equal 3 $procs.Count
    Assert-Equal ([int64]345678) $procs[0].SizeKb
    Assert-Equal 'com.whatsapp' $procs[0].Name
    Assert-Equal 1234 $procs[0].Pid
    Assert-Equal 'system' $procs[2].Name
}

function Test_Device_OverviewAndDataCollection {
    Reset-AllTestState
    $data = Get-DeviceOverviewData
    Assert-Equal 'Pixel 8' $data.Props['ro.product.model']
    Assert-Equal 73 $data.Battery['Percent']
    Assert-Equal ([int64]7812345) $data.Memory['TotalKb']
    Assert-Equal '/data' $data.Storage['Mount']

    $lines = @(Format-DeviceOverview -Props $data.Props -Battery $data.Battery -Memory $data.Memory -Storage $data.Storage -Serial 'FAKE123456')
    $joined = $lines -join "`n"
    Assert-Match $joined 'Google Pixel 8'
    Assert-Match $joined 'FAKE123456'
    Assert-Match $joined '73% \(Charging\)'
    Assert-Match $joined '28\.5 C'
    Assert-Match $joined '4\.16 V'
    Assert-Match $joined '60\.0%'
    Assert-Match $joined '51%'
    Assert-Match $joined 'Android\s+: 14 \(SDK 34\)'
}

function Test_Device_ReportAndDiagnostics {
    Reset-AllTestState
    $reportDir = Join-Path $script:TestRoot 'reports'
    $file = New-DeviceReport -DestinationDir $reportDir
    Assert-True (Test-Path -LiteralPath $file)
    $content = [string](Get-Content -LiteralPath $file -Raw -Encoding UTF8)
    Assert-Match $content 'DEVICE STATUS REPORT'
    Assert-Match $content 'Google Pixel 8'
    Assert-Match $content 'BATTERY'
    Assert-Match $content 'CPU / TOP PROCESSES'
    Assert-Match $content '38000'
    Assert-Match $content 'com\.whatsapp'

    $items = Show-StorageAnalysis
    Assert-Equal 3 $items.Count
    Assert-Equal ([int64]204800) $items[0].SizeKb

    $proc = Show-TopProcesses
    Assert-Equal 3 $proc.Processes.Count
    Assert-True ($proc.TopLines.Count -ge 2)

    $exportFile = Export-InstalledApps
    Assert-True (Test-Path -LiteralPath $exportFile)
    $exportText = [string](Get-Content -LiteralPath $exportFile -Raw -Encoding UTF8)
    Assert-Match $exportText 'package:.*com\.whatsapp'
    Assert-Match $exportText '# Count: 10'

    $wifi = Show-WifiNetworks
    Assert-Equal 2 $wifi.Count
    Assert-Match ($wifi -join "`n") 'HomeWiFi'

    $env:FAKE_ADB_WIFI_MODE = 'dumpsys'
    $wifiFallback = Show-WifiNetworks
    Assert-Match ($wifiFallback -join "`n") 'HomeWiFi'
    Assert-Match ($wifiFallback -join "`n") 'OfficeNet'
    [Environment]::SetEnvironmentVariable('FAKE_ADB_WIFI_MODE', $null)
}

function Test_Backup_FoldersAndFullBackup {
    Reset-AllTestState
    $photoDest = Join-Path $script:TestRoot 'PhotosBackup'
    $r = Invoke-BackupPhotos -DestinationDir $photoDest
    Assert-True ($null -ne $r)
    Assert-Equal $photoDest $r.Destination
    Assert-Equal 3 $r.FolderResults.Count
    foreach ($fr in $r.FolderResults) { Assert-Equal 'copied' $fr.Status }
    Assert-True (Test-Path -LiteralPath (Join-Path $photoDest 'Camera\IMG_0001.jpg'))
    Assert-True (Test-Path -LiteralPath (Join-Path $photoDest 'Pictures\Screenshot_1.png'))
    Assert-True (Test-Path -LiteralPath (Join-Path $photoDest 'Screenshots\Shot_1.png'))

    $missing = Copy-DeviceFolder -RemotePath '/sdcard/DoesNotExist' -LocalPath (Join-Path $script:TestRoot 'missing')
    Assert-Equal 'missing' $missing.Status
    $failed = Copy-DeviceFolder -RemotePath '/sdcard/Forbidden' -LocalPath (Join-Path $script:TestRoot 'forbidden')
    Assert-Equal 'failed' $failed.Status
    Assert-Match $failed.Output 'Permission denied'

    $fullDest = Join-Path $script:TestRoot 'FullBackup'
    $full = Invoke-BackupAll -DestinationDir $fullDest
    Assert-True ($null -ne $full)
    Assert-Equal 9 $full.FolderResults.Count
    $copied = @($full.FolderResults | Where-Object { $_.Status -eq 'copied' }).Count
    $notPresent = @($full.FolderResults | Where-Object { $_.Status -eq 'missing' }).Count
    $failedCount = @($full.FolderResults | Where-Object { $_.Status -eq 'failed' }).Count
    Assert-Equal 7 $copied
    Assert-Equal 2 $notPresent
    Assert-Equal 0 $failedCount
    Assert-Equal 3 $full.ExportResults.Count
    $contacts = @($full.ExportResults | Where-Object { $_.Name -eq 'Contacts.txt' })[0]
    Assert-True $contacts.Success
    Assert-Equal 2 $contacts.Rows
    $callLog = @($full.ExportResults | Where-Object { $_.Name -eq 'Call_Log.txt' })[0]
    Assert-False $callLog.Success
    Assert-Equal 0 $callLog.Rows
    $sms = @($full.ExportResults | Where-Object { $_.Name -eq 'SMS_Inbox.txt' })[0]
    Assert-True $sms.Success
    Assert-Equal 3 $sms.Rows

    # Re-running into the same destination merges without adb's nested-folder behavior.
    Set-Content -LiteralPath (Join-Path $photoDest 'Camera\keep_me.txt') -Value 'user file' -Encoding ASCII
    $mergeRun = Invoke-BackupPhotos -DestinationDir $photoDest
    Assert-True ($null -ne $mergeRun)
    foreach ($fr in $mergeRun.FolderResults) { Assert-Equal 'copied' $fr.Status }
    Assert-True (Test-Path -LiteralPath (Join-Path $photoDest 'Camera\IMG_0001.jpg'))
    Assert-True (Test-Path -LiteralPath (Join-Path $photoDest 'Camera\keep_me.txt'))
    Assert-False (Test-Path -LiteralPath (Join-Path $photoDest 'Camera\Camera')) 'Remote folder must not be nested inside itself'
    Assert-False (Test-Path -LiteralPath (Join-Path $photoDest 'Pictures\Pictures')) 'Remote folder must not be nested inside itself'

    Assert-True (Test-Path -LiteralPath (Join-Path $fullDest 'backup_info.txt'))
    $info = [string](Get-Content -LiteralPath (Join-Path $fullDest 'backup_info.txt') -Raw -Encoding UTF8)
    Assert-Match $info 'COPIED'
    Assert-Match $info 'EXPORTED'
    Assert-Match $info 'EMPTY/BLOCKED'
    $contactsText = [string](Get-Content -LiteralPath (Join-Path $fullDest 'Contacts.txt') -Raw -Encoding UTF8)
    Assert-Match $contactsText 'Ahmed'
    $callText = [string](Get-Content -LiteralPath (Join-Path $fullDest 'Call_Log.txt') -Raw -Encoding UTF8)
    Assert-Match $callText 'WARNING'
    $smsText = [string](Get-Content -LiteralPath (Join-Path $fullDest 'SMS_Inbox.txt') -Raw -Encoding UTF8)
    Assert-Match $smsText 'Test message'
}

function Test_Backup_OtherCategoriesAndDestinationValidation {
    Reset-AllTestState
    foreach ($kind in @('Videos', 'Audio', 'Files', 'Contacts')) {
        $dest = Join-Path $script:TestRoot ('Cat_' + $kind)
        $res = $null
        switch ($kind) {
            'Videos'   { $res = Invoke-BackupVideos -DestinationDir $dest }
            'Audio'    { $res = Invoke-BackupAudio -DestinationDir $dest }
            'Files'    { $res = Invoke-BackupFiles -DestinationDir $dest }
            'Contacts' { $res = Invoke-BackupContacts -DestinationDir $dest }
        }
        Assert-True ($null -ne $res) ("Category returned null: " + $kind)
        Assert-Equal $dest $res.Destination
    }
    Assert-True (Test-Path -LiteralPath (Join-Path $script:TestRoot 'Cat_Videos\Movies\Movie_1.mp4'))
    Assert-True (Test-Path -LiteralPath (Join-Path $script:TestRoot 'Cat_Audio\Music\song.mp3'))
    Assert-True (Test-Path -LiteralPath (Join-Path $script:TestRoot 'Cat_Files\Download\report.pdf'))
    Assert-True (Test-Path -LiteralPath (Join-Path $script:TestRoot 'Cat_Contacts\Contacts.txt'))

    $base = Join-Path $script:OutputRoot 'Backups'
    if (-not (Test-Path -LiteralPath $base)) { New-Item -ItemType Directory -Path $base -Force | Out-Null }

    Set-TestInput @('..\evil')
    $bad = Read-BackupDestination -DefaultName 'x'
    Assert-True ($null -eq $bad) 'Path traversal must be rejected'

    Set-TestInput @('bad:name')
    $bad2 = Read-BackupDestination -DefaultName 'x'
    Assert-True ($null -eq $bad2) 'Invalid characters must be rejected'

    $existing = Join-Path $base 'ExistingBackup'
    New-Item -ItemType Directory -Path $existing -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $existing 'file.txt') -Value 'x' -Encoding ASCII

    Set-TestInput @('ExistingBackup', 'n')
    $declined = Read-BackupDestination -DefaultName 'x'
    Assert-True ($null -eq $declined) 'Non-empty existing folder requires confirmation'

    Set-TestInput @('ExistingBackup', 'y')
    $accepted = Read-BackupDestination -DefaultName 'x'
    Assert-Equal $existing $accepted

    Set-TestInput @('')
    $defaulted = Read-BackupDestination -DefaultName 'DefaultFolder'
    Assert-True ($defaulted.EndsWith('DefaultFolder'))
    Clear-TestInput
}

function Test_Tweaks_SnapshotApplyReset {
    Reset-AllTestState
    Assert-Equal '1.0' (Get-FakeSetting 'global' 'window_animation_scale')
    Assert-Equal '60000' (Get-FakeSetting 'system' 'screen_off_timeout')

    $res = Invoke-ApplyTweaks -Groups @('Speed') -Serial 'FAKE123456'
    Assert-Equal 3 $res.Applied
    Assert-Equal 0 $res.Failed
    Assert-Equal '0.5' (Get-FakeSetting 'global' 'window_animation_scale')
    Assert-Equal '0.5' (Get-FakeSetting 'global' 'transition_animation_scale')
    Assert-Equal '0.5' (Get-FakeSetting 'global' 'animator_duration_scale')
    $st = Get-DeviceState -Serial 'FAKE123456'
    Assert-Equal '1.0' $st['settings']['global.window_animation_scale']

    $res2 = Invoke-ApplyTweaks -Groups @('Battery') -Serial 'FAKE123456'
    Assert-Equal 3 $res2.Applied
    Assert-Equal '0' (Get-FakeSetting 'global' 'wifi_scan_always_enabled')
    Assert-Equal '30000' (Get-FakeSetting 'system' 'screen_off_timeout')
    Assert-Equal '0' (Get-FakeSetting 'global' 'mobile_data_always_on')
    $st2 = Get-DeviceState -Serial 'FAKE123456'
    Assert-Equal '60000' $st2['settings']['system.screen_off_timeout']
    Assert-Equal '1' $st2['settings']['global.wifi_scan_always_enabled']

    $reset = Invoke-ResetTweaks -Groups @('Speed', 'Battery') -Serial 'FAKE123456'
    Assert-Equal 6 $reset.Restored
    Assert-Equal 0 $reset.Failed
    Assert-Equal '1.0' (Get-FakeSetting 'global' 'window_animation_scale')
    Assert-Equal '1.0' (Get-FakeSetting 'global' 'transition_animation_scale')
    Assert-Equal '1.0' (Get-FakeSetting 'global' 'animator_duration_scale')
    Assert-Equal '1' (Get-FakeSetting 'global' 'wifi_scan_always_enabled')
    Assert-Equal '60000' (Get-FakeSetting 'system' 'screen_off_timeout')
    Assert-Equal '1' (Get-FakeSetting 'global' 'mobile_data_always_on')
    $st3 = Get-DeviceState -Serial 'FAKE123456'
    Assert-Equal 0 $st3['settings'].Count

    $summary = Get-StateSummaryLines -Serial 'FAKE123456'
    Assert-Match ($summary -join "`n") 'Speed\s+: 0 tracked'
}

function Test_Tweaks_DnsRegression {
    Reset-AllTestState
    $defs = Get-TweakGroups
    $specifier = @($defs['Dns'] | Where-Object { $_['Key'] -eq 'private_dns_specifier' })[0]['Value']
    Assert-Equal 'one.one.one.one' $specifier
    Assert-False ($specifier -eq '1.1.1.1') 'Private DNS specifier must be a hostname, never an IP address'

    $res = Invoke-ApplyTweaks -Groups @('Dns') -Serial 'FAKE123456'
    Assert-Equal 2 $res.Applied
    Assert-Equal 'hostname' (Get-FakeSetting 'global' 'private_dns_mode')
    Assert-Equal 'one.one.one.one' (Get-FakeSetting 'global' 'private_dns_specifier')
    Assert-True ((Get-FakeSetting 'global' 'private_dns_specifier') -ne '1.1.1.1')

    $reset = Invoke-ResetTweaks -Groups @('Dns') -Serial 'FAKE123456'
    Assert-Equal 2 $reset.Restored
    Assert-Equal 'off' (Get-FakeSetting 'global' 'private_dns_mode')
    Assert-True ($null -eq (Get-FakeSetting 'global' 'private_dns_specifier')) 'Specifier should be deleted again'
    $st = Get-DeviceState -Serial 'FAKE123456'
    Assert-Equal 0 $st['settings'].Count
}

function Test_Tweaks_StatusBarMergeAndCleanup {
    Reset-AllTestState
    Assert-Equal 'alarm_clock' (Get-FakeSetting 'secure' 'icon_blacklist')
    $ok = Invoke-HideStatusBarIcons -Mode 'both' -Serial 'FAKE123456'
    Assert-True $ok
    Assert-Equal 'alarm_clock,clock,battery' (Get-FakeSetting 'secure' 'icon_blacklist')
    $st = Get-DeviceState -Serial 'FAKE123456'
    Assert-True $st['icons']['saved']
    Assert-Equal 'alarm_clock' $st['icons']['original']

    Assert-True (Invoke-ResetStatusBarIcons -Serial 'FAKE123456')
    Assert-Equal 'alarm_clock' (Get-FakeSetting 'secure' 'icon_blacklist')
    $st2 = Get-DeviceState -Serial 'FAKE123456'
    Assert-False $st2['icons']['saved']
    Assert-True ($null -eq $st2['icons']['original'])

    # Cleanup mode: no snapshot exists, remove only the icons this tool manages.
    $null = Invoke-Adb -Arguments @('shell', 'settings', 'put', 'secure', 'icon_blacklist', 'wifi,clock')
    Assert-True (Invoke-ResetStatusBarIcons -Serial 'FAKE123456')
    Assert-Equal 'wifi' (Get-FakeSetting 'secure' 'icon_blacklist')

    $null = Invoke-Adb -Arguments @('shell', 'settings', 'put', 'secure', 'icon_blacklist', 'clock')
    Assert-True (Invoke-ResetStatusBarIcons -Serial 'FAKE123456')
    Assert-True ($null -eq (Get-FakeSetting 'secure' 'icon_blacklist'))

    $tokens = @(ConvertFrom-IconBlacklist -Value ' a , b ,, c ')
    Assert-Equal 3 $tokens.Count
    Assert-Contains $tokens 'b'
}

function Test_Tweaks_VolumeAndFallback {
    Reset-AllTestState
    $info = Get-MusicVolumeInfo
    Assert-Equal 7 $info.Current
    Assert-Equal 15 $info.Max

    Assert-True (Invoke-ApplyMusicVolume -Level 12 -Serial 'FAKE123456')
    Assert-Equal 12 (Read-FakeAdbState).volume
    $st = Get-DeviceState -Serial 'FAKE123456'
    Assert-True $st['volume']['saved']
    Assert-Equal '7' $st['volume']['original']

    Assert-True (Invoke-ResetMusicVolume -Serial 'FAKE123456')
    Assert-Equal 7 (Read-FakeAdbState).volume
    $st2 = Get-DeviceState -Serial 'FAKE123456'
    Assert-False $st2['volume']['saved']

    Assert-False (Invoke-ApplyMusicVolume -Level 16 -Serial 'FAKE123456')
    Assert-Equal 7 (Read-FakeAdbState).volume

    # Legacy Android 10 fallback path.
    Reset-AllTestState
    $env:FAKE_ADB_VOLUME_MODE = 'legacy'
    $legacyInfo = Get-MusicVolumeInfo
    Assert-Equal 7 $legacyInfo.Current
    Clear-FakeLog
    Assert-True (Invoke-ApplyMusicVolume -Level 9 -Serial 'FAKE123456')
    Assert-Equal 9 (Read-FakeAdbState).volume
    $log = Get-FakeLogText
    Assert-Match $log 'media volume --stream 3 --set 9'
    Assert-True (Invoke-ResetMusicVolume -Serial 'FAKE123456')
    Assert-Equal 7 (Read-FakeAdbState).volume
    [Environment]::SetEnvironmentVariable('FAKE_ADB_VOLUME_MODE', $null)
}

function Test_Tweaks_DoNotDisturb {
    Reset-AllTestState
    Assert-True (Set-DoNotDisturb -Enabled $true)
    Assert-Equal '2' (Get-FakeSetting 'global' 'zen_mode')
    Assert-True (Set-DoNotDisturb -Enabled $false)
    Assert-Equal '0' (Get-FakeSetting 'global' 'zen_mode')
}

function Test_Apps_PackageDisableEnableAndFallback {
    Reset-AllTestState
    $pkgs = Get-InstalledPackages
    Assert-Equal 10 $pkgs.Count
    Assert-Contains $pkgs 'com.whatsapp'
    Assert-True (Test-AndroidPackageInstalled -Package 'com.whatsapp')
    Assert-False (Test-AndroidPackageInstalled -Package 'com.not.installed')

    $r = Disable-AndroidPackage -Package 'com.miui.analytics' -Serial 'FAKE123456'
    Assert-True $r.Success $r.Message
    Assert-Contains (Read-FakeAdbState).disabled 'com.miui.analytics'
    $st = Get-DeviceState -Serial 'FAKE123456'
    Assert-Contains $st['disabledPackages'] 'com.miui.analytics'

    $e = Enable-AndroidPackage -Package 'com.miui.analytics' -Serial 'FAKE123456'
    Assert-True $e.Success $e.Message
    Assert-Match $e.Message 'pm enable'
    Assert-NotContains (Read-FakeAdbState).disabled 'com.miui.analytics'
    $st2 = Get-DeviceState -Serial 'FAKE123456'
    Assert-Equal 0 (@($st2['disabledPackages'])).Count

    $r2 = Disable-AndroidPackage -Package 'com.facebook.katana' -Serial 'FAKE123456'
    Assert-True $r2.Success $r2.Message
    $env:FAKE_ADB_FAIL_ENABLE = '1'
    $e2 = Enable-AndroidPackage -Package 'com.facebook.katana' -Serial 'FAKE123456'
    Assert-True $e2.Success $e2.Message
    Assert-Match $e2.Message 'install-existing'
    [Environment]::SetEnvironmentVariable('FAKE_ADB_FAIL_ENABLE', $null)
    Assert-NotContains (Read-FakeAdbState).disabled 'com.facebook.katana'
    $st3 = Get-DeviceState -Serial 'FAKE123456'
    Assert-Equal 0 (@($st3['disabledPackages'])).Count

    $bad = Disable-AndroidPackage -Package 'not a package' -Serial 'FAKE123456'
    Assert-False $bad.Success
    Assert-Match $bad.Message 'Invalid package'

    $missing = Disable-AndroidPackage -Package 'com.not.installed' -Serial 'FAKE123456'
    Assert-False $missing.Success
    Assert-Match $missing.Message 'not installed'

    $badEnable = Enable-AndroidPackage -Package '..\evil' -Serial 'FAKE123456'
    Assert-False $badEnable.Success
}

function Test_Apps_DebloatPresets {
    $presets = @(Get-DebloatPresets)
    Assert-Equal 2 $presets.Count
    $allPresetPackages = @()
    foreach ($p in $presets) {
        foreach ($pkg in @($p['Packages'])) {
            $allPresetPackages += $pkg
            Assert-True (Test-PackageName $pkg) ('Preset contains an invalid package name: ' + $pkg)
        }
        Assert-NotContains @($p['Packages']) 'com.xiaomi.joyose' 'Joyose is a system daemon and must never be in a debloat preset'
    }
    Assert-Contains $allPresetPackages 'com.miui.analytics'
    Assert-Contains $allPresetPackages 'com.miui.systemAdSolution'
    Assert-Contains $allPresetPackages 'com.miui.msa.global'
    Assert-Contains $allPresetPackages 'com.samsung.android.game.gos'

    Reset-AllTestState
    Set-TestInput @('y')
    $res = Invoke-DebloatPreset -PresetId 'xiaomi-ads' -Serial 'FAKE123456'
    Assert-True ($null -ne $res)
    Assert-Equal 3 $res.Count
    Assert-Equal 3 (@($res | Where-Object { $_.Result -eq 'disabled' })).Count
    Assert-Equal 3 (@((Read-FakeAdbState).disabled)).Count
    $st = Get-DeviceState -Serial 'FAKE123456'
    Assert-Equal 3 (@($st['disabledPackages'])).Count

    $restore = Restore-AllDisabledPackages -Serial 'FAKE123456'
    Assert-Equal 3 $restore.Restored
    Assert-Equal 0 $restore.Failed
    Assert-Equal 0 (@((Read-FakeAdbState).disabled)).Count
    $st2 = Get-DeviceState -Serial 'FAKE123456'
    Assert-Equal 0 (@($st2['disabledPackages'])).Count

    Reset-AllTestState
    Set-TestInput @('y')
    $res2 = Invoke-DebloatPreset -PresetId 'samsung-bloat' -Serial 'FAKE123456'
    Assert-Equal 8 $res2.Count
    Assert-Equal 1 (@($res2 | Where-Object { $_.Result -eq 'disabled' })).Count
    Assert-Equal 7 (@($res2 | Where-Object { $_.Result -like 'skipped*' })).Count
    Assert-Equal 0 (@($res2 | Where-Object { $_.Result -eq 'failed' })).Count
    Assert-Contains (Read-FakeAdbState).disabled 'com.samsung.android.game.gos'

    Set-TestInput @('n')
    $cancelled = Invoke-DebloatPreset -PresetId 'xiaomi-ads' -Serial 'FAKE123456'
    Assert-True ($null -eq $cancelled)
}

function Test_Apps_ExtractApkAndLaunch {
    Reset-AllTestState
    $apkRoot = Join-Path $script:TestRoot 'apks'
    $dir = Invoke-ExtractApk -Package 'com.whatsapp' -DestinationRoot $apkRoot
    Assert-True ($null -ne $dir)
    Assert-True (Test-Path -LiteralPath (Join-Path $dir 'base.apk'))
    Assert-True (Test-Path -LiteralPath (Join-Path $dir 'split_config.arm64_v8a.apk'))
    Assert-True (Test-Path -LiteralPath (Join-Path $dir 'split_config.en.apk'))
    Assert-Match ([string](Get-Content -LiteralPath (Join-Path $dir 'base.apk') -Raw)) 'FAKEAPK'

    $single = Invoke-ExtractApk -Package 'com.android.chrome' -DestinationRoot $apkRoot
    Assert-True (Test-Path -LiteralPath (Join-Path $single 'base.apk'))

    Assert-True ($null -eq (Invoke-ExtractApk -Package 'com.not.installed' -DestinationRoot $apkRoot))
    Assert-True ($null -eq (Invoke-ExtractApk -Package 'bad name' -DestinationRoot $apkRoot))

    $r = Start-AndroidApp -Package 'com.whatsapp' -Serial 'FAKE123456'
    Assert-True $r.Success $r.Message
    Assert-Equal 'monkey' $r.Method

    $broken = Start-AndroidApp -Package 'com.broken.launcher' -Serial 'FAKE123456'
    Assert-True $broken.Success $broken.Message
    Assert-Equal 'am start' $broken.Method
    Assert-Match $broken.Message 'MainActivity'

    $missing = Start-AndroidApp -Package 'com.not.installed' -Serial 'FAKE123456'
    Assert-False $missing.Success
    Assert-Match $missing.Message 'not installed'

    $invalid = Start-AndroidApp -Package 'bad name' -Serial 'FAKE123456'
    Assert-False $invalid.Success

    $shortcuts = @(Get-AppShortcuts)
    $bank = @($shortcuts | Where-Object { $_.Package -eq 'com.i1ab.mobilebanking' })
    Assert-Equal 1 $bank.Count
}

function Test_Screen_ScrcpyArgumentBuilders {
    $m = @(Build-ScrcpyMirrorArgs -Serial 'SER1')
    Assert-Equal 1 $m.Count
    Assert-Equal '--serial=SER1' $m[0]
    $empty = @(Build-ScrcpyMirrorArgs -Serial '')
    Assert-Equal 0 $empty.Count

    $rec = @(Build-ScrcpyRecordArgs -RecordPath 'C:\x\rec.mp4' -NoMirror -Audio 'none' -DurationSeconds 0 -AudioSupported)
    Assert-Contains $rec '--no-playback'
    Assert-Contains $rec '--no-window'
    Assert-Contains $rec '--no-audio'
    Assert-Contains $rec '--record=C:\x\rec.mp4'
    Assert-NotContains $rec '--time-limit=0'

    $mirrorAudio = @(Build-ScrcpyRecordArgs -RecordPath 'C:\x\rec.mp4' -Audio 'device' -DurationSeconds 10 -AudioSupported)
    Assert-Contains $mirrorAudio '--audio-source=output'
    Assert-Contains $mirrorAudio '--time-limit=10'
    Assert-Contains $mirrorAudio '--record=C:\x\rec.mp4'
    Assert-NotContains $mirrorAudio '--no-window'
    Assert-NotContains $mirrorAudio '--no-playback'

    $mic = @(Build-ScrcpyRecordArgs -RecordPath 'C:\x\rec.mp4' -Audio 'mic' -AudioSupported)
    Assert-Contains $mic '--audio-source=mic'
    Assert-Contains $mic '--no-audio-playback'

    $oldScrcpy = @(Build-ScrcpyRecordArgs -RecordPath 'C:\x\rec.mp4' -NoMirror -Audio 'device')
    Assert-NotContains $oldScrcpy '--audio-source=output'
    Assert-Contains $oldScrcpy '--no-window'
}

function Test_Screen_ScrcpyFlowAndScreenshot {
    Reset-AllTestState
    Clear-FakeScrcpyLog
    $recDir = Join-Path $script:TestRoot 'recordings'
    $ok = Start-ScreenRecording -Mode 'headless' -Audio 'device' -DurationSeconds 5 -OutputFile (Join-Path $recDir 'test.mp4')
    Assert-True $ok
    Assert-True (Test-Path -LiteralPath (Join-Path $recDir 'test.mp4'))
    $slog = Get-FakeScrcpyLogText
    $lines = @($slog -split "`r?`n" | Where-Object { $_ -ne '' })
    $recLine = @($lines | Where-Object { $_ -like '*--record=*test.mp4*' })
    Assert-Equal 1 $recLine.Count
    Assert-Match $recLine[0] '--no-playback'
    Assert-Match $recLine[0] '--no-window'
    Assert-Match $recLine[0] '--audio-source=output'
    Assert-Match $recLine[0] '--time-limit=5'
    Assert-Match $recLine[0] '--serial=FAKE123456'

    Clear-FakeScrcpyLog
    $ok2 = Start-ScreenRecording -Mode 'mirror' -Audio 'none' -OutputFile (Join-Path $recDir 'mirror.mp4')
    Assert-True $ok2
    Assert-True (Test-Path -LiteralPath (Join-Path $recDir 'mirror.mp4'))
    $mline = @((Get-FakeScrcpyLogText) -split "`r?`n" | Where-Object { $_ -like '*mirror.mp4*' })
    Assert-Equal 1 $mline.Count
    Assert-True ($mline[0] -notmatch '--no-window')
    Assert-Match $mline[0] '--no-audio'

    $env:FAKE_SCRCPY_FAIL = '1'
    $fail = Start-ScreenRecording -Mode 'headless' -Audio 'none' -OutputFile (Join-Path $recDir 'fail.mp4')
    Assert-False $fail
    [Environment]::SetEnvironmentVariable('FAKE_SCRCPY_FAIL', $null)

    $shot = Save-Screenshot -DestinationDir (Join-Path $script:TestRoot 'screens')
    Assert-True ($null -ne $shot)
    Assert-True (Test-Path -LiteralPath $shot)
    Assert-True ((Get-Item -LiteralPath $shot).Length -gt 0)
    $shotLog = Get-FakeLogText
    Assert-Match $shotLog 'shell screencap -p /data/local/tmp/adt_screenshot_'
    Assert-Match $shotLog "pull /data/local/tmp/adt_screenshot_"
    Assert-Match $shotLog 'shell rm -f /data/local/tmp/adt_screenshot_'
}

function Test_Storage_CacheAndTrash {
    Reset-AllTestState
    Clear-FakeLog
    Assert-True (Clear-AppCaches)
    Assert-Match (Get-FakeLogText) 'trim-caches 999999999999'

    $files = Get-DownloadClutterFiles
    Assert-Equal 3 $files.Count
    Assert-Contains $files '/sdcard/Download/report.pdf'
    Assert-Contains $files '/sdcard/Download/notes.txt'
    Assert-Contains $files '/sdcard/Download/app.apk'
    Assert-NotContains $files '/sdcard/Download/photo.jpg'

    $move = Move-RemoteFilesToTrash -Files $files -Kind 'test' -Serial 'FAKE123456'
    Assert-Equal 3 $move.Moved
    Assert-Equal 0 $move.Failed
    Assert-True ($move.BatchId.Length -gt 0)
    $fsKeys = Get-FakeFsKeys
    Assert-Contains $fsKeys ('/sdcard/.ADB-Super-Tool/Trash/' + $move.BatchId + '/Download/report.pdf')
    Assert-NotContains $fsKeys '/sdcard/Download/report.pdf'
    Assert-Contains $fsKeys '/sdcard/Download/photo.jpg'

    $trash = Get-TrashState -Serial 'FAKE123456'
    Assert-Equal 1 $trash['batches'].Count
    Assert-Equal 3 $trash['batches'][0]['files'].Count

    $remaining = @(Get-DownloadClutterFiles)
    Assert-Equal 0 $remaining.Count

    $restore = Restore-LastTrashBatch -Serial 'FAKE123456'
    Assert-Equal 3 $restore.Restored
    Assert-Equal 0 $restore.Failed
    $fsKeys2 = Get-FakeFsKeys
    Assert-Contains $fsKeys2 '/sdcard/Download/report.pdf'
    Assert-Contains $fsKeys2 '/sdcard/Download/notes.txt'
    Assert-Contains $fsKeys2 '/sdcard/Download/app.apk'
    Assert-Contains $fsKeys2 '/sdcard/Download/photo.jpg'
    $trash2 = Get-TrashState -Serial 'FAKE123456'
    Assert-Equal 0 $trash2['batches'].Count
    Assert-Equal 3 @(Get-DownloadClutterFiles).Count

    # Interactive flow: clean -> empty trash permanently
    Set-TestInput @('y')
    $clean = Invoke-CleanDownloadClutter
    Assert-True ($null -ne $clean)
    Assert-Equal 3 $clean.Moved
    Assert-Equal 0 @(Get-DownloadClutterFiles).Count
    Set-TestInput @('y')
    Assert-True (Clear-RemoteTrash -Serial 'FAKE123456')
    $fsKeys3 = Get-FakeFsKeys
    $trashKeys = @($fsKeys3 | Where-Object { $_ -like '/sdcard/.ADB-Super-Tool/Trash*' })
    Assert-Equal 0 $trashKeys.Count
    $trashStateAfterEmpty = Get-TrashState -Serial 'FAKE123456'
    Assert-Equal 0 (@($trashStateAfterEmpty['batches'])).Count

    # Cancelled clean leaves files untouched
    Reset-FakeAdb
    Reset-TestDeviceState
    Set-TestInput @('n')
    $cancelled = Invoke-CleanDownloadClutter
    Assert-True ($null -eq $cancelled)
    Assert-Equal 3 @(Get-DownloadClutterFiles).Count
}

function Test_Storage_PermanentDelete {
    Reset-AllTestState
    $cats = Get-PermanentDeleteCategories
    Assert-Equal 4 $cats.Count

    $photosPreview = Build-DeleteCommand -Category $cats['photos']
    Assert-Match $photosPreview "find '/sdcard/DCIM/Camera' '/sdcard/Pictures' '/sdcard/DCIM/Screenshots' -type f"
    Assert-True ($photosPreview.Contains("-iname '*.jpg'"))
    Assert-Match $photosPreview '\| wc -l$'

    $photosExec = Build-DeleteCommand -Category $cats['photos'] -Execute
    Assert-Match $photosExec '-delete 2>/dev/null$'

    Assert-Equal "find '/sdcard/Download' -mindepth 1 -maxdepth 1 2>/dev/null | wc -l" (Build-DeleteCommand -Category $cats['downloads'])
    Assert-Equal "find '/sdcard/Download' -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null" (Build-DeleteCommand -Category $cats['downloads'] -Execute)

    Assert-Equal 2 (Get-DeletePreviewCount -Category $cats['videos'])
    $delResult = Invoke-DeleteCategory -Category $cats['photos']
    Assert-True $delResult.Success

    # Confirm deletion with exact keyword
    Set-TestInput @('4', 'DELETE')
    Show-PermanentDeleteMenu
    $downloadKeys = @((Get-FakeFsKeys) | Where-Object { $_ -like '/sdcard/Download/*' })
    Assert-Equal 0 $downloadKeys.Count

    # Wrong case keyword must not delete anything
    Reset-FakeAdb
    Clear-FakeLog
    Set-TestInput @('1', 'delete')
    Show-PermanentDeleteMenu
    Assert-True ((Get-FakeLogText) -notmatch '-delete') 'Lowercase keyword must not trigger permanent delete'
}

function Test_Ui_InputHelpers {
    Set-TestInput @('', 'Y', 'n', 'yes', 'DELETE', 'delete')
    Assert-False (Read-UiConfirm 'Q1')
    Assert-True (Read-UiConfirm 'Q2')
    Assert-False (Read-UiConfirm 'Q3')
    Assert-True (Read-UiConfirm 'Q4')
    Assert-True (Read-UiKeyword -Prompt 'type' -Keyword 'DELETE')
    Assert-False (Read-UiKeyword -Prompt 'type' -Keyword 'DELETE')

    Set-TestInput @('')
    Assert-Equal 'DefaultValue' (Read-UiLine 'Prompt' 'DefaultValue')
    Set-TestInput @('  trimmed  ')
    Assert-Equal 'trimmed' (Read-UiLine 'Prompt')
    Clear-TestInput
}

function Test_Doctor_EnvironmentItems {
    Reset-AllTestState
    $savedAdb = $script:AdbPath
    $savedScrcpy = $script:ScrcpyPath
    $savedSerial = $script:ActiveSerial

    $items = @(Get-DoctorItems)
    $adbItem = @($items | Where-Object { $_.Label -eq 'ADB' })[0]
    Assert-Equal 'OK' $adbItem.Status
    Assert-Match $adbItem.Detail '37\.0\.0'
    $scrcpyItem = @($items | Where-Object { $_.Label -eq 'scrcpy' })[0]
    Assert-Equal 'OK' $scrcpyItem.Status
    Assert-Match $scrcpyItem.Detail '3\.3\.4'
    $deviceItem = @($items | Where-Object { $_.Label -eq 'Device' })[0]
    Assert-Equal 'OK' $deviceItem.Status
    Assert-Match $deviceItem.Detail 'Pixel 8'
    $outItem = @($items | Where-Object { $_.Label -eq 'Output folder' })[0]
    Assert-Equal 'OK' $outItem.Status
    Assert-True (Show-DoctorReport -Items $items)

    $script:ScrcpyPath = $null
    $itemsNoScrcpy = @(Get-DoctorItems)
    $scrcpyWarn = @($itemsNoScrcpy | Where-Object { $_.Label -eq 'scrcpy' })[0]
    Assert-Equal 'WARN' $scrcpyWarn.Status
    Assert-True (Show-DoctorReport -Items $itemsNoScrcpy)

    $script:AdbPath = $null
    $itemsNoAdb = @(Get-DoctorItems)
    $adbFail = @($itemsNoAdb | Where-Object { $_.Label -eq 'ADB' })[0]
    Assert-Equal 'FAIL' $adbFail.Status
    $devMissing = @($itemsNoAdb | Where-Object { $_.Label -eq 'Device' })
    Assert-Equal 0 $devMissing.Count
    Assert-False (Show-DoctorReport -Items $itemsNoAdb)

    $script:AdbPath = $savedAdb
    $script:ScrcpyPath = $savedScrcpy
    $script:ActiveSerial = $savedSerial
}

function Test_BatchLauncherSmoke {
    $bat = Join-Path $repoRoot 'ADB-Super-Tool.bat'
    Assert-True (Test-Path -LiteralPath $bat)

    $cmdLine = '"' + $bat + '" --version'
    $out = & $env:ComSpec /c $cmdLine 2>&1
    $code = $LASTEXITCODE
    Assert-Equal 0 $code ('--version exit code. Output: ' + ($out -join ' '))
    Assert-Match (@($out) -join "`n") 'ADB Super Tool 2\.0\.0'

    $cmdLine = '"' + $bat + '" --help'
    $outHelp = & $env:ComSpec /c $cmdLine 2>&1
    Assert-Equal 0 $LASTEXITCODE
    $helpText = @($outHelp) -join "`n"
    Assert-Match $helpText 'Usage:'
    Assert-Match $helpText '--doctor'
    Assert-Match $helpText 'Setup\.bat'

    $cmdLine = '"' + $bat + '" --bogus-option'
    $outBad = & $env:ComSpec /c $cmdLine 2>&1
    Assert-Equal 2 $LASTEXITCODE
    Assert-Match (@($outBad) -join "`n") 'Unknown option'

    $cmdLine = '"' + $bat + '" --doctor'
    $outDoc = & $env:ComSpec /c $cmdLine 2>&1
    $docCode = $LASTEXITCODE
    $docText = @($outDoc) -join "`n"
    Assert-Equal 0 $docCode ('--doctor exit code. Output: ' + $docText)
    Assert-Match $docText 'ADB:'
    Assert-Match $docText '37\.0\.0'
    Assert-Match $docText 'scrcpy:'
    Assert-Match $docText '3\.3\.4'
    Assert-Match $docText 'Pixel 8'
}

# ---------------------------------------------------------------------------
# Runner
# ---------------------------------------------------------------------------

$testFunctions = @(Get-ChildItem function: | Where-Object { $_.Name -like 'Test_*' } | Sort-Object Name)
Write-Host ''
Write-Host ('Running {0} test groups...' -f $testFunctions.Count) -ForegroundColor Cyan
Write-Host ''

foreach ($fn in $testFunctions) {
    try {
        & $fn.Name
        $script:Passed++
        Write-Host ('[PASS] ' + $fn.Name) -ForegroundColor Green
    } catch {
        $script:Failed++
        $msg = '[' + $fn.Name + '] ' + $_.Exception.Message
        if ($_.InvocationInfo -and $_.InvocationInfo.ScriptLineNumber -gt 0) {
            $msg += (' (line ' + $_.InvocationInfo.ScriptLineNumber + ')')
        }
        foreach ($stLine in @(([string]$_.ScriptStackTrace) -split "`r?`n")) {
            if ($stLine -like 'at *' -and $stLine -notlike 'at Assert-*' -and $stLine -notlike 'at <ScriptBlock>*') {
                $msg += ' <' + $stLine.Trim() + '>'
                break
            }
        }
        $script:FailureMessages.Add($msg)
        Write-Host ('[FAIL] ' + $msg) -ForegroundColor Red
    } finally {
        Clear-TestInput
        [Environment]::SetEnvironmentVariable('FAKE_ADB_DEVICES_MODE', $null)
        [Environment]::SetEnvironmentVariable('FAKE_ADB_WIFI_MODE', $null)
        [Environment]::SetEnvironmentVariable('FAKE_ADB_VOLUME_MODE', $null)
        [Environment]::SetEnvironmentVariable('FAKE_ADB_FAIL_ENABLE', $null)
        [Environment]::SetEnvironmentVariable('FAKE_SCRCPY_FAIL', $null)
    }
}

Write-Host ''
Write-Host ('=' * 60) -ForegroundColor DarkCyan
Write-Host ('  Tests passed: {0}   Tests failed: {1}' -f $script:Passed, $script:Failed) -ForegroundColor Cyan
Write-Host ('=' * 60) -ForegroundColor DarkCyan
if ($script:Failed -gt 0) {
    Write-Host ''
    foreach ($m in $script:FailureMessages) { Write-Host ('  - ' + $m) -ForegroundColor Red }
}

try {
    if (Test-Path -LiteralPath $script:TestRoot) { Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue }
} catch { }

if ($script:Failed -gt 0) { exit 1 } else { exit 0 }
