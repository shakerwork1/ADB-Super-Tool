# FakeAdb.ps1 - In-process fake adb used only by the automated tests.
# It mimics the subset of adb behavior that ADB Super Tool uses, keeps mutable
# state in a JSON file (FAKE_ADB_STATE\state.json) and logs every call
# (FAKE_ADB_LOG). It is NEVER used by the real application.

$ErrorActionPreference = 'Continue'

$raw = @($args)
$logFile = $env:FAKE_ADB_LOG
if (-not [string]::IsNullOrWhiteSpace($logFile)) {
    try { Add-Content -LiteralPath $logFile -Value ($raw -join ' ') -Encoding UTF8 } catch { }
}

$stateDir = $env:FAKE_ADB_STATE
if ([string]::IsNullOrWhiteSpace($stateDir)) { $stateDir = Join-Path $env:TEMP 'fake_adb_default_state' }
if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Path $stateDir -Force | Out-Null }
$statePath = Join-Path $stateDir 'state.json'

$script:DefaultPackages = @(
    'com.whatsapp',
    'com.android.settings',
    'com.android.chrome',
    'com.facebook.katana',
    'com.i1ab.mobilebanking',
    'com.broken.launcher',
    'com.miui.analytics',
    'com.miui.systemAdSolution',
    'com.miui.msa.global',
    'com.samsung.android.game.gos'
)

function New-FakeState {
    $fs = @{}
    $fs['/sdcard/Download/report.pdf'] = $true
    $fs['/sdcard/Download/notes.txt'] = $true
    $fs['/sdcard/Download/app.apk'] = $true
    $fs['/sdcard/Download/photo.jpg'] = $true
    $settings = @{}
    $settings['global.window_animation_scale'] = '1.0'
    $settings['global.transition_animation_scale'] = '1.0'
    $settings['global.animator_duration_scale'] = '1.0'
    $settings['global.wifi_scan_always_enabled'] = '1'
    $settings['system.screen_off_timeout'] = '60000'
    $settings['global.mobile_data_always_on'] = '1'
    $settings['global.private_dns_mode'] = 'off'
    $settings['secure.icon_blacklist'] = 'alarm_clock'
    $settings['global.zen_mode'] = '0'
    return @{
        settings   = $settings
        volume     = 7
        disabled   = @()
        fs         = $fs
        screencaps = @()
    }
}

function Read-FakeState {
    if (Test-Path -LiteralPath $statePath) {
        try {
            $rawJson = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8
            if (-not [string]::IsNullOrWhiteSpace($rawJson)) {
                $obj = $rawJson | ConvertFrom-Json
                $settings = @{}
                foreach ($p in $obj.settings.PSObject.Properties) { $settings[$p.Name] = [string]$p.Value }
                $fs = @{}
                foreach ($p in $obj.fs.PSObject.Properties) { $fs[$p.Name] = [bool]$p.Value }
                $disabled = @()
                foreach ($d in @($obj.disabled)) { if ($null -ne $d) { $disabled += [string]$d } }
                $screencaps = @()
                foreach ($s in @($obj.screencaps)) { if ($null -ne $s) { $screencaps += [string]$s } }
                return @{
                    settings   = $settings
                    volume     = [int]$obj.volume
                    disabled   = $disabled
                    fs         = $fs
                    screencaps = $screencaps
                }
            }
        } catch { }
    }
    return (New-FakeState)
}

function Write-FakeState {
    param($State)
    $json = $State | ConvertTo-Json -Depth 8
    Set-Content -LiteralPath $statePath -Value $json -Encoding UTF8
}

function ConvertTo-Unquoted {
    param([string]$Value)
    $v = $Value.Trim()
    if ($v.Length -ge 2 -and $v.StartsWith("'") -and $v.EndsWith("'")) {
        $v = $v.Substring(1, $v.Length - 2)
        $v = $v -replace "'\\''", "'"
    }
    return $v
}

$state = Read-FakeState
$saveNeeded = $false

# Strip the optional "-s SERIAL" prefix that ADB Super Tool adds.
$idx = 0
if ($raw.Count -ge 2 -and $raw[0] -eq '-s') { $idx = 2 }
$rest = @()
for ($i = $idx; $i -lt $raw.Count; $i++) { $rest += [string]$raw[$i] }

$output = New-Object System.Collections.Generic.List[string]
$code = 0

if ($rest.Count -eq 0) {
    $output.Add('FAKE_ADB_UNHANDLED: (no arguments)')
    $code = 99
} else {
    $verb = $rest[0]

    if ($verb -eq 'version') {
        $output.Add('Android Debug Bridge version 1.0.41')
        $output.Add('Version 37.0.0-14910828')
        $output.Add('Installed as C:\fake\platform-tools\adb.exe')
        $code = 0
    } elseif ($verb -eq 'devices') {
        $mode = $env:FAKE_ADB_DEVICES_MODE
        $output.Add('List of devices attached')
        if ($mode -eq 'none') {
            # nothing
        } elseif ($mode -eq 'unauthorized') {
            $output.Add('FAKE123456	unauthorized')
        } elseif ($mode -eq 'offline') {
            $output.Add('FAKE123456	offline')
        } elseif ($mode -eq 'multi') {
            $output.Add('FAKE123456	device product:shiba model:Pixel_8 device:shiba transport_id:1')
            $output.Add('EMU5555	device product:emu64 model:Sdk_Gphone64 device:emu64 transport_id:2')
        } else {
            $output.Add('FAKE123456	device product:shiba model:Pixel_8 device:shiba transport_id:1')
        }
        $output.Add('')
        $code = 0
    } elseif ($verb -eq 'pull') {
        $remote = ''
        $local = ''
        if ($rest.Count -ge 2) { $remote = $rest[1] }
        if ($rest.Count -ge 3) { $local = $rest[2] }

        if ($remote -like '/data/local/tmp/*') {
            if ($state.fs.ContainsKey($remote)) {
                $parent = Split-Path -Parent $local
                if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
                [System.IO.File]::WriteAllBytes($local, [byte[]](137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3))
                $output.Add('1 file pulled, 0 skipped.')
                $code = 0
            } else {
                $output.Add("adb: error: failed to stat remote object '$remote': No such file or directory")
                $code = 1
            }
        } elseif ($remote -like '/data/app/*') {
            $parent = Split-Path -Parent $local
            if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            Set-Content -LiteralPath $local -Value ('FAKEAPK ' + $remote) -Encoding ASCII
            $output.Add('1 file pulled, 0 skipped.')
            $code = 0
        } else {
            $present = @{
                '/sdcard/DCIM/Camera'      = @('IMG_0001.jpg', 'VID_0001.mp4')
                '/sdcard/Pictures'         = @('Screenshot_1.png')
                '/sdcard/DCIM/Screenshots' = @('Shot_1.png')
                '/sdcard/Movies'           = @('Movie_1.mp4')
                '/sdcard/Music'            = @('song.mp3')
                '/sdcard/VoiceRecorder'    = @('voice.m4a')
                '/sdcard/Download'         = @('report.pdf')
                '/sdcard/Documents'        = @('doc.txt')
            }
            if ($remote -eq '/sdcard/Forbidden') {
                $output.Add("adb: error: failed to copy '$remote/x' to '$local': remote Permission denied")
                $code = 1
            } elseif ($present.ContainsKey($remote)) {
                # Mimic real adb directory semantics:
                # - existing local dir  -> remote folder becomes a child of it
                # - missing local path  -> created directly, but its parent must exist
                $remoteBase = Split-Path -Leaf $remote
                $target = $local
                if (Test-Path -LiteralPath $local -PathType Container) {
                    $target = Join-Path $local $remoteBase
                } elseif (Test-Path -LiteralPath $local) {
                    $output.Add("adb: error: target '$local' is not a directory")
                    $code = 1
                    $target = $null
                } else {
                    $parentDir = Split-Path -Parent $local
                    if ($parentDir -and -not (Test-Path -LiteralPath $parentDir -PathType Container)) {
                        $output.Add("adb: error: cannot create file/directory '$local': No such file or directory")
                        $code = 1
                        $target = $null
                    }
                }
                if ($null -ne $target) {
                    if (-not (Test-Path -LiteralPath $target)) { New-Item -ItemType Directory -Path $target -Force | Out-Null }
                    foreach ($f in @($present[$remote])) {
                        Set-Content -LiteralPath (Join-Path $target $f) -Value ('fake content of ' + $f) -Encoding ASCII
                    }
                    $output.Add(('{0} files pulled, 0 skipped.' -f @($present[$remote]).Count))
                    $code = 0
                }
            } else {
                $output.Add("adb: error: failed to stat remote object '$remote': No such file or directory")
                $code = 1
            }
        }
    } elseif ($verb -eq 'shell') {
        $cmd = ''
        if ($rest.Count -ge 2) {
            $cmdParts = @()
            for ($j = 1; $j -lt $rest.Count; $j++) { $cmdParts += $rest[$j] }
            $cmd = ($cmdParts -join ' ').Trim()
        }

        if ($cmd -eq 'getprop') {
            $output.Add('[ro.product.manufacturer]: [Google]')
            $output.Add('[ro.product.model]: [Pixel 8]')
            $output.Add('[ro.product.device]: [shiba]')
            $output.Add('[ro.build.version.release]: [14]')
            $output.Add('[ro.build.version.sdk]: [34]')
            $output.Add('[ro.build.version.security_patch]: [2024-05-05]')
            $output.Add('[ro.product.cpu.abi]: [arm64-v8a]')
            $output.Add('[ro.build.display.id]: [AP2A.240605.024]')
        } elseif ($cmd -match '^getprop\s+(\S+)$') {
            $prop = $Matches[1]
            $props = @{
                'ro.build.version.release' = '14'
                'ro.build.version.sdk'     = '34'
                'ro.product.model'         = 'Pixel 8'
            }
            if ($props.ContainsKey($prop)) { $output.Add($props[$prop]) }
        } elseif ($cmd -eq 'dumpsys battery') {
            $output.Add('Current Battery Service state:')
            $output.Add('  AC powered: false')
            $output.Add('  USB powered: true')
            $output.Add('  Wireless powered: false')
            $output.Add('  status: 2')
            $output.Add('  health: 2')
            $output.Add('  level: 73')
            $output.Add('  scale: 100')
            $output.Add('  voltage: 4160')
            $output.Add('  temperature: 285')
        } elseif ($cmd -eq 'cat /proc/meminfo') {
            $output.Add('MemTotal:        7812345 kB')
            $output.Add('MemFree:          234567 kB')
            $output.Add('MemAvailable:    3123456 kB')
            $output.Add('Buffers:          123456 kB')
            $output.Add('Cached:          2345678 kB')
        } elseif ($cmd -eq 'df -k /data') {
            $output.Add('Filesystem     1K-blocks     Used Available Use% Mounted on')
            $output.Add('/dev/block/dm-8 115938408 58923120  57015288  51% /data')
        } elseif ($cmd -eq 'df -h') {
            $output.Add('Filesystem      Size  Used Avail Use% Mounted on')
            $output.Add('/dev/block/dm-8 111G   57G   55G  51% /data')
        } elseif ($cmd -eq 'wm size') {
            $output.Add('Physical size: 1080x2400')
        } elseif ($cmd -eq 'wm density') {
            $output.Add('Physical density: 420')
        } elseif ($cmd -like 'cat /sys/class/thermal*') {
            $output.Add('38000')
            $output.Add('29500')
        } elseif ($cmd -eq 'dumpsys meminfo') {
            $output.Add('Applications Memory Usage (in Kilobytes):')
            $output.Add('')
            $output.Add('Total PSS by process:')
            $output.Add('    345,678K: com.whatsapp (pid 1234 / activities)')
            $output.Add('    123,456K: com.android.systemui (pid 5678)')
            $output.Add('    100,000K: system (pid 999)')
            $output.Add('')
            $output.Add('Total PSS by OOM adjustment:')
            $output.Add('    999,999K: Native')
        } elseif ($cmd -match '^top -n 1') {
            $output.Add('Tasks: 1 total, 1 running')
            $output.Add('  PID USER         PR  NI VIRT  RES  SHR S[%CPU] %MEM     TIME+ ARGS')
            $output.Add(' 1234 u0_a123      20   0 1.2G 200M 100M R 12.5  2.5 0:01.23 com.whatsapp')
        } elseif ($cmd -match '^settings get (\S+) (\S+)$') {
            $id = $Matches[1] + '.' + $Matches[2]
            if ($state.settings.ContainsKey($id)) { $output.Add([string]$state.settings[$id]) }
            else { $output.Add('null') }
        } elseif ($cmd -match '^settings put (\S+) (\S+) (.*)$') {
            $id = $Matches[1] + '.' + $Matches[2]
            $state.settings[$id] = $Matches[3].Trim()
            $saveNeeded = $true
        } elseif ($cmd -match '^settings delete (\S+) (\S+)$') {
            $id = $Matches[1] + '.' + $Matches[2]
            if ($state.settings.ContainsKey($id)) { $state.settings.Remove($id) }
            $saveNeeded = $true
        } elseif ($cmd -match '^cmd media_session volume --stream 3 --get$') {
            if ($env:FAKE_ADB_VOLUME_MODE -eq 'legacy') {
                $output.Add('Unknown command: media_session')
                $code = 1
            } else {
                $output.Add(('volume is {0} in range [0..15]' -f $state.volume))
            }
        } elseif ($cmd -match '^cmd media_session volume --stream 3 --set (\d+)$') {
            if ($env:FAKE_ADB_VOLUME_MODE -eq 'legacy') {
                $output.Add('Unknown command: media_session')
                $code = 1
            } else {
                $v = [int]$Matches[1]
                if ($v -lt 0 -or $v -gt 15) {
                    $output.Add('Error: volume out of range')
                    $code = 1
                } else {
                    $state.volume = $v
                    $saveNeeded = $true
                    $output.Add('Set volume stream 3 to ' + $v)
                }
            }
        } elseif ($cmd -match '^media volume --stream 3 --get$') {
            $output.Add(('volume is {0} in range [0..15]' -f $state.volume))
        } elseif ($cmd -match '^media volume --stream 3 --set (\d+)$') {
            $v = [int]$Matches[1]
            $state.volume = $v
            $saveNeeded = $true
            $output.Add('volume is ' + $v + ' in range [0..15]')
        } elseif ($cmd -match '^pm list packages(?:\s+(.*))?$') {
            $flags = ''
            if ($Matches.Count -gt 1 -and $null -ne $Matches[1]) { $flags = [string]$Matches[1] }
            foreach ($pkg in $script:DefaultPackages) {
                if ($flags -match '(^|\s)-f(\s|$)') {
                    $output.Add(('package:/data/app/~~abc==/{0}-xyz==/base.apk={0}' -f $pkg))
                } else {
                    $output.Add(('package:{0}' -f $pkg))
                }
            }
        } elseif ($cmd -match '^pm path (\S+)$') {
            $pkg = $Matches[1]
            if ($script:DefaultPackages -contains $pkg) {
                if ($pkg -eq 'com.whatsapp') {
                    $output.Add('package:/data/app/~~abc==/com.whatsapp-xyz==/base.apk')
                    $output.Add('package:/data/app/~~abc==/com.whatsapp-xyz==/split_config.arm64_v8a.apk')
                    $output.Add('package:/data/app/~~abc==/com.whatsapp-xyz==/split_config.en.apk')
                } else {
                    $output.Add(('package:/data/app/~~abc==/{0}-xyz==/base.apk' -f $pkg))
                }
            }
        } elseif ($cmd -match '^pm disable-user --user 0 (\S+)$') {
            $pkg = $Matches[1]
            if ($script:DefaultPackages -notcontains $pkg) {
                $output.Add(('Error: Unknown package: {0}' -f $pkg))
                $code = 1
            } else {
                if ($state.disabled -notcontains $pkg) { $state.disabled = @($state.disabled + $pkg) }
                $saveNeeded = $true
                $output.Add(('Package {0} new state: disabled-user' -f $pkg))
            }
        } elseif ($cmd -match '^pm enable --user 0 (\S+)$') {
            $pkg = $Matches[1]
            if ($env:FAKE_ADB_FAIL_ENABLE -eq '1') {
                $output.Add(('Error: Unknown package: {0}' -f $pkg))
                $code = 1
            } elseif ($script:DefaultPackages -notcontains $pkg) {
                $output.Add(('Error: Unknown package: {0}' -f $pkg))
                $code = 1
            } else {
                if ($state.disabled -contains $pkg) {
                    $state.disabled = @($state.disabled | Where-Object { $_ -ne $pkg })
                    $saveNeeded = $true
                }
                $output.Add(('Package {0} new state: enabled' -f $pkg))
            }
        } elseif ($cmd -match '^pm install-existing --user 0 (\S+)$') {
            $pkg = $Matches[1]
            if ($script:DefaultPackages -notcontains $pkg) {
                $output.Add(('Error: Unknown package: {0}' -f $pkg))
                $code = 1
            } else {
                if ($state.disabled -contains $pkg) {
                    $state.disabled = @($state.disabled | Where-Object { $_ -ne $pkg })
                    $saveNeeded = $true
                }
                $output.Add(('Package {0} installed for user: 0' -f $pkg))
            }
        } elseif ($cmd -match '^cmd package resolve-activity --brief (\S+)$') {
            $pkg = $Matches[1]
            if ($script:DefaultPackages -contains $pkg) {
                $output.Add('priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=true')
                $output.Add(($pkg + '/.MainActivity'))
            } else {
                $output.Add('No activity found')
                $code = 1
            }
        } elseif ($cmd -match '^monkey -p (\S+) -c android\.intent\.category\.LAUNCHER 1$') {
            $pkg = $Matches[1]
            if ($pkg -eq 'com.broken.launcher') {
                $output.Add('** No activities found to run, monkey aborted.')
            } else {
                $output.Add('Events injected: 1')
            }
        } elseif ($cmd -match '^am start -n (\S+)$') {
            $comp = $Matches[1]
            if ($comp -like '*/.MainActivity') {
                $output.Add('Starting: Intent { cmp=' + $comp + ' }')
            } else {
                $output.Add('Error: Activity not started, unable to resolve Intent')
                $code = 1
            }
        } elseif ($cmd -match '^content query --uri (\S+)') {
            $uri = $Matches[1]
            if ($uri -like '*com.android.contacts*') {
                $output.Add('Row: 0 display_name=Ahmed, data1=+967770000000')
                $output.Add('Row: 1 display_name=Sara, data1=+967711111111')
            } elseif ($uri -like '*call_log*') {
                $output.Add('Error while accessing provider:call_log')
                $output.Add('java.lang.SecurityException: Permission Denial: reading call_log')
            } elseif ($uri -like '*sms/inbox*') {
                $output.Add('Row: 0 _id=1, address=+967770000000, body=Hello')
                $output.Add('Row: 1 _id=2, address=+967711111111, body=Test message')
                $output.Add('Row: 2 _id=3, address=+967722222222, body=Third')
            } else {
                $output.Add('No result found.')
            }
        } elseif ($cmd -eq 'cmd wifi list-networks') {
            if ($env:FAKE_ADB_WIFI_MODE -eq 'dumpsys') {
                $output.Add('Unknown command: wifi')
            } else {
                $output.Add('1  HomeWiFi  WPA2')
                $output.Add('2  OfficeNet  WPA2')
            }
        } elseif ($cmd -eq 'dumpsys wifi') {
            $output.Add('mWifiInfo SSID: "HomeWiFi", BSSID: 00:11:22:33:44:55')
            $output.Add('curState SSID: "OfficeNet"')
        } elseif ($cmd -match '^(cmd package|pm) trim-caches \d+$') {
            $output.Add('Cache trimmed.')
        } elseif ($cmd -like 'find /sdcard -type f -exec du -k*') {
            $output.Add('204800 /sdcard/Download/movie.mp4')
            $output.Add('102400 /sdcard/DCIM/Camera/VID_001.mp4')
            $output.Add('5120 /sdcard/Download/report.pdf')
        } elseif ($cmd -like 'find /sdcard/Download -maxdepth 1 -type f*' -and $cmd -like '*-iname*') {
            $exts = @('.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.txt', '.rtf', '.apk')
            $found = @()
            foreach ($k in @($state.fs.Keys)) {
                if ($k -like '/sdcard/Download/*') {
                    $ext = [System.IO.Path]::GetExtension($k).ToLowerInvariant()
                    if ($exts -contains $ext) { $found += $k }
                }
            }
            foreach ($f in @($found | Sort-Object)) { $output.Add($f) }
        } elseif ($cmd -like "*find '/sdcard/Download' -mindepth 1 -maxdepth 1*" -and $cmd -like '*wc -l*') {
            $count = 0
            foreach ($k in @($state.fs.Keys)) { if ($k -like '/sdcard/Download/*') { $count++ } }
            $output.Add([string]$count)
        } elseif ($cmd -like 'find *' -and $cmd -like '*wc -l*') {
            if ($cmd -like "*-iname '*.jpg'*") { $output.Add('3') }
            elseif ($cmd -like "*-iname '*.mp4'*") { $output.Add('2') }
            elseif ($cmd -like "*-iname '*.m4a'*") { $output.Add('0') }
            else { $output.Add('0') }
        } elseif ($cmd -like "find '/sdcard/Download' -mindepth 1 -maxdepth 1 -exec rm -rf*") {
            $removeKeys = @()
            foreach ($k in @($state.fs.Keys)) { if ($k -like '/sdcard/Download/*') { $removeKeys += $k } }
            foreach ($k in $removeKeys) { $state.fs.Remove($k) }
            $saveNeeded = $true
        } elseif ($cmd -like 'find *' -and $cmd -like '*-delete*') {
            # simulated success for media deletion
        } elseif ($cmd -match '^screencap -p (\S+)$') {
            $p = $Matches[1]
            $state.fs[$p] = $true
            if ($state.screencaps -notcontains $p) { $state.screencaps = @($state.screencaps + $p) }
            $saveNeeded = $true
        } elseif ($cmd -match "^mkdir -p '(.+)'$") {
            # directories are implied by moved files
        } elseif ($cmd -match "^mv '(.+)' '(.+)'$") {
            $src = ConvertTo-Unquoted $Matches[1]
            $dst = ConvertTo-Unquoted $Matches[2]
            if ($state.fs.ContainsKey($src)) {
                $state.fs.Remove($src)
                $state.fs[$dst] = $true
                $saveNeeded = $true
            } else {
                $output.Add("mv: cannot stat '$src': No such file or directory")
                $code = 1
            }
        } elseif ($cmd -match '^rm -f (\S+)$') {
            $p = ConvertTo-Unquoted $Matches[1]
            if ($state.fs.ContainsKey($p)) { $state.fs.Remove($p) }
            $state.screencaps = @($state.screencaps | Where-Object { $_ -ne $p })
            $saveNeeded = $true
        } elseif ($cmd -match "^rm -rf '(.+)'$") {
            $prefix = ConvertTo-Unquoted $Matches[1]
            $removeKeys = @()
            foreach ($k in @($state.fs.Keys)) {
                if ($k -eq $prefix -or $k.StartsWith($prefix + '/')) { $removeKeys += $k }
            }
            foreach ($k in $removeKeys) { $state.fs.Remove($k) }
            $saveNeeded = $true
        } else {
            $output.Add('FAKE_ADB_UNHANDLED: shell ' + $cmd)
            $code = 99
        }
    } else {
        $output.Add('FAKE_ADB_UNHANDLED: ' + ($rest -join ' '))
        $code = 99
    }
}

if ($saveNeeded -or -not (Test-Path -LiteralPath $statePath)) { Write-FakeState -State $state }
foreach ($line in $output) { Write-Output $line }
exit $code
