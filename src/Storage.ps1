# Storage.ps1 - Cache cleaning, safe trash (recoverable), permanent media deletion

# ---------------------------------------------------------------------------
# Cache cleaning
# ---------------------------------------------------------------------------

function Clear-AppCaches {
    Write-UiTitle 'Clear app caches'
    Write-UiInfo '  Asking Android to trim cached and temporary app files...'
    $res = Invoke-Adb -Arguments @('shell', 'cmd', 'package', 'trim-caches', '999999999999')
    $ok = -not (Test-ShellFailure $res)
    if (-not $ok) {
        $res2 = Invoke-Adb -Arguments @('shell', 'pm', 'trim-caches', '999999999999')
        $ok = -not (Test-ShellFailure $res2)
    }
    if ($ok) { Write-UiSuccess 'App caches were trimmed. Personal files were not touched.' }
    else { Write-UiError 'The device did not accept the cache trim command.' }
    return $ok
}

# ---------------------------------------------------------------------------
# Download clutter -> safe trash
# ---------------------------------------------------------------------------

function Get-DownloadClutterPatterns {
    return @('*.pdf', '*.doc', '*.docx', '*.xls', '*.xlsx', '*.ppt', '*.pptx', '*.txt', '*.rtf', '*.apk')
}

function Get-DownloadClutterFiles {
    $patterns = @(Get-DownloadClutterPatterns)
    $expr = ($patterns | ForEach-Object { "-iname '$_'" }) -join ' -o '
    $cmd = "find /sdcard/Download -maxdepth 1 -type f \( $expr \) 2>/dev/null"
    $res = Invoke-Adb -Arguments @('shell', $cmd)
    $files = @(Get-TrimmedLines -Lines $res.Lines | Where-Object { $_ -like '/sdcard/*' })
    return $files
}

function Get-TrashStatePath {
    param([string]$Serial)
    return (Join-Path $script:StateDir ('trash_' + (Get-SafeSerial $Serial) + '.json'))
}

function Get-TrashState {
    param([string]$Serial)
    $state = [ordered]@{ serial = $Serial; batches = @() }
    $path = Get-TrashStatePath -Serial $Serial
    if (-not (Test-Path -LiteralPath $path)) { return $state }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($raw)) { return $state }
        $obj = $raw | ConvertFrom-Json
        if ($null -eq $obj) { return $state }
        if ($obj.PSObject.Properties['batches'] -and $null -ne $obj.batches) {
            $batches = New-Object System.Collections.Generic.List[object]
            foreach ($b in @($obj.batches)) {
                $fileList = New-Object System.Collections.Generic.List[object]
                foreach ($f in @($b.files)) {
                    $fileList.Add([ordered]@{ original = [string]$f.original; trashed = [string]$f.trashed })
                }
                $batches.Add([ordered]@{ id = [string]$b.id; createdAt = [string]$b.createdAt; kind = [string]$b.kind; files = $fileList.ToArray() })
            }
            $state['batches'] = $batches.ToArray()
        }
    } catch {
        Write-Log ('Trash state read failed: ' + $_.Exception.Message) 'WARN'
    }
    return $state
}

function Save-TrashState {
    param(
        [string]$Serial,
        $State
    )
    if (-not (Test-Path -LiteralPath $script:StateDir)) { New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null }
    $json = $State | ConvertTo-Json -Depth 8
    Set-Content -LiteralPath (Get-TrashStatePath -Serial $Serial) -Value $json -Encoding UTF8
}

function Get-RemoteParentDir {
    param([string]$RemotePath)
    if ($RemotePath -match '^(.*)/[^/]+$') { return $Matches[1] }
    return '/'
}

function Move-RemoteFilesToTrash {
    param(
        [Parameter(Mandatory = $true)][string[]]$Files,
        [string]$Kind = 'files',
        [string]$Serial = $script:ActiveSerial
    )
    $state = Get-TrashState -Serial $Serial
    $existingIds = @($state['batches'] | ForEach-Object { $_['id'] })
    $baseId = Get-Date -Format 'yyyyMMdd_HHmmss'
    $batchId = $baseId
    $suffix = 2
    while ($existingIds -contains $batchId) {
        $batchId = '{0}_{1}' -f $baseId, $suffix
        $suffix++
    }
    $trashRoot = '/sdcard/.ADB-Super-Tool/Trash/' + $batchId
    $entries = New-Object System.Collections.Generic.List[object]
    $moved = 0
    $failed = 0

    foreach ($file in @($Files)) {
        if (-not ([string]$file).StartsWith('/sdcard/')) {
            $failed++
            continue
        }
        $relative = ([string]$file).Substring('/sdcard/'.Length)
        $target = $trashRoot + '/' + $relative
        $targetDir = Get-RemoteParentDir -RemotePath $target

        $mk = Invoke-Adb -Arguments @('shell', ('mkdir -p ' + (ConvertTo-RemoteQuoted $targetDir)))
        if (Test-ShellFailure $mk) { $failed++; continue }
        $mv = Invoke-Adb -Arguments @('shell', ('mv ' + (ConvertTo-RemoteQuoted ([string]$file)) + ' ' + (ConvertTo-RemoteQuoted $target)))
        if (Test-ShellFailure $mv) { $failed++; continue }
        $moved++
        $entries.Add([ordered]@{ original = [string]$file; trashed = $target })
        Write-UiSuccess ('  moved: {0}' -f $file)
    }

    if ($entries.Count -gt 0) {
        $batch = [ordered]@{
            id        = $batchId
            createdAt = (Get-Date).ToString('o')
            kind      = $Kind
            files     = $entries.ToArray()
        }
        $existing = @($state['batches'])
        $state['batches'] = @($existing + @($batch))
        Save-TrashState -Serial $Serial -State $state
    }

    return [pscustomobject]@{ BatchId = $batchId; Moved = $moved; Failed = $failed; Entries = $entries.ToArray() }
}

function Restore-LastTrashBatch {
    param([string]$Serial = $script:ActiveSerial)
    $state = Get-TrashState -Serial $Serial
    $batches = @($state['batches'])
    if ($batches.Count -eq 0) {
        Write-UiInfo '  There is no trash batch to restore for this device.'
        return [pscustomobject]@{ Restored = 0; Failed = 0; BatchId = '' }
    }
    $last = $batches[$batches.Count - 1]
    $restored = 0
    $failed = 0
    $remaining = New-Object System.Collections.Generic.List[object]
    foreach ($entry in @($last['files'])) {
        $original = [string]$entry['original']
        $trashed = [string]$entry['trashed']
        $parent = Get-RemoteParentDir -RemotePath $original
        $mk = Invoke-Adb -Arguments @('shell', ('mkdir -p ' + (ConvertTo-RemoteQuoted $parent)))
        if (Test-ShellFailure $mk) { $failed++; $remaining.Add($entry); continue }
        $mv = Invoke-Adb -Arguments @('shell', ('mv ' + (ConvertTo-RemoteQuoted $trashed) + ' ' + (ConvertTo-RemoteQuoted $original)))
        if (Test-ShellFailure $mv) { $failed++; $remaining.Add($entry); continue }
        $restored++
        Write-UiSuccess ('  restored: {0}' -f $original)
    }
    if ($remaining.Count -eq 0) {
        $state['batches'] = @($batches | Select-Object -First ($batches.Count - 1))
    } else {
        $last['files'] = $remaining.ToArray()
        $state['batches'] = @($batches | Select-Object -First ($batches.Count - 1)) + @($last)
    }
    Save-TrashState -Serial $Serial -State $state
    Write-UiBlank
    if ($failed -eq 0) { Write-UiSuccess ('Restored {0} item(s) from batch {1}.' -f $restored, $last['id']) }
    else { Write-UiWarn ('Restored {0} item(s); {1} failed.' -f $restored, $failed) }
    return [pscustomobject]@{ Restored = $restored; Failed = $failed; BatchId = [string]$last['id'] }
}

function Clear-RemoteTrash {
    param([string]$Serial = $script:ActiveSerial)
    $state = Get-TrashState -Serial $Serial
    $count = @($state['batches']).Count
    if ($count -eq 0) {
        Write-UiInfo '  The tool trash is already empty.'
        return $false
    }
    if (-not (Read-UiConfirm ('Permanently delete {0} trash batch(es) from the device? This cannot be undone.' -f $count))) {
        return $false
    }
    $res = Invoke-Adb -Arguments @('shell', "rm -rf '/sdcard/.ADB-Super-Tool/Trash'")
    if (Test-ShellFailure $res) {
        Write-UiError 'Could not empty the trash on the device.'
        return $false
    }
    $state['batches'] = @()
    Save-TrashState -Serial $Serial -State $state
    Write-UiSuccess 'Device trash emptied.'
    return $true
}

function Invoke-CleanDownloadClutter {
    Write-UiTitle 'Clean Download clutter (safe)'
    Write-UiInfo '  Looking for PDF, Office, text and APK files directly inside /sdcard/Download...'
    $files = @(Get-DownloadClutterFiles)
    if ($files.Count -eq 0) {
        Write-UiSuccess 'No clutter files were found in Download.'
        return $null
    }
    Write-UiInfo ('  Found {0} file(s):' -f $files.Count)
    $shown = 0
    foreach ($f in $files) {
        if ($shown -ge 15) { Write-UiDim ('  ... and {0} more' -f ($files.Count - $shown)); break }
        Write-UiInfo ('    ' + $f)
        $shown++
    }
    Write-UiBlank
    Write-UiInfo '  Files are moved to the device trash (/sdcard/.ADB-Super-Tool/Trash) so they can be restored.'
    if (-not (Read-UiConfirm ('Move {0} file(s) to device trash?' -f $files.Count))) {
        Write-UiInfo '  Cancelled.'
        return $null
    }
    Write-UiBlank
    $res = Move-RemoteFilesToTrash -Files $files -Kind 'download-clutter'
    Write-UiBlank
    if ($res.Failed -eq 0) { Write-UiSuccess ('Moved {0} file(s) to trash. Use "Restore last trash batch" to undo.' -f $res.Moved) }
    else { Write-UiWarn ('Moved {0} file(s); {1} failed.' -f $res.Moved, $res.Failed) }
    return $res
}

# ---------------------------------------------------------------------------
# Permanent media deletion (strong confirmation)
# ---------------------------------------------------------------------------

function Get-PermanentDeleteCategories {
    return [ordered]@{
        photos = @{
            Label      = 'Photos (images in DCIM/Camera, Pictures, DCIM/Screenshots)'
            Dirs       = @('/sdcard/DCIM/Camera', '/sdcard/Pictures', '/sdcard/DCIM/Screenshots')
            Extensions = @('*.jpg', '*.jpeg', '*.png', '*.webp', '*.gif', '*.bmp', '*.heic', '*.heif', '*.dng', '*.tif', '*.tiff')
            Downloads  = $false
        }
        videos = @{
            Label      = 'Videos (DCIM/Camera, Movies, DCIM/ScreenRecorder)'
            Dirs       = @('/sdcard/DCIM/Camera', '/sdcard/Movies', '/sdcard/DCIM/ScreenRecorder')
            Extensions = @('*.mp4', '*.mov', '*.mkv', '*.webm', '*.3gp', '*.avi', '*.m4v', '*.ts')
            Downloads  = $false
        }
        audio = @{
            Label      = 'Audio (recordings in Recordings, VoiceRecorder, Music/Recordings)'
            Dirs       = @('/sdcard/Recordings', '/sdcard/VoiceRecorder', '/sdcard/Music/Recordings')
            Extensions = @('*.m4a', '*.mp3', '*.wav', '*.aac', '*.ogg', '*.opus', '*.amr', '*.flac', '*.3gp')
            Downloads  = $false
        }
        downloads = @{
            Label      = 'Downloads (EVERYTHING inside /sdcard/Download)'
            Dirs       = @('/sdcard/Download')
            Extensions = @()
            Downloads  = $true
        }
    }
}

function Build-DeleteCommand {
    param(
        [Parameter(Mandatory = $true)]$Category,
        [switch]$Execute
    )
    if ($Category['Downloads']) {
        if ($Execute) { return "find '/sdcard/Download' -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null" }
        return "find '/sdcard/Download' -mindepth 1 -maxdepth 1 2>/dev/null | wc -l"
    }
    $dirs = @($Category['Dirs'] | ForEach-Object { ConvertTo-RemoteQuoted ([string]$_) }) -join ' '
    $exts = @($Category['Extensions'] | ForEach-Object { "-iname '$_'" }) -join ' -o '
    $filter = "\( $exts \)"
    if ($Execute) { return "find $dirs -type f $filter -delete 2>/dev/null" }
    return "find $dirs -type f $filter 2>/dev/null | wc -l"
}

function Get-DeletePreviewCount {
    param($Category)
    $cmd = Build-DeleteCommand -Category $Category
    $res = Invoke-Adb -Arguments @('shell', $cmd)
    $count = 0
    foreach ($line in @($res.Lines)) {
        if (([string]$line).Trim() -match '^\d+$') { $count = [int]$Matches[0] }
    }
    return $count
}

function Invoke-DeleteCategory {
    param($Category)
    $cmd = Build-DeleteCommand -Category $Category -Execute
    $res = Invoke-Adb -Arguments @('shell', $cmd)
    return [pscustomobject]@{ Success = (-not (Test-ShellFailure $res)); Output = [string]$res.Text }
}

function Show-PermanentDeleteMenu {
    $categories = Get-PermanentDeleteCategories

    while ($true) {
        Write-UiTitle 'Permanently delete media / files'
        Write-UiWarn 'Files deleted here are NOT moved to the trash and cannot be recovered.'
        Write-UiBlank
        Write-UiInfo '  [1] Photos - ' + $categories['photos']['Label']
        Write-UiInfo '  [2] Videos - ' + $categories['videos']['Label']
        Write-UiInfo '  [3] Audio  - ' + $categories['audio']['Label']
        Write-UiInfo '  [4] Downloads - ' + $categories['downloads']['Label']
        Write-UiInfo '  [5] ALL of the above'
        Write-UiInfo '  [0] Cancel'
        Write-UiBlank
        $choice = Read-UiLine 'Select what to delete'

        $selected = @()
        switch ($choice) {
            '1' { $selected = @('photos') }
            '2' { $selected = @('videos') }
            '3' { $selected = @('audio') }
            '4' { $selected = @('downloads') }
            '5' { $selected = @('photos', 'videos', 'audio', 'downloads') }
            default { return }
        }

        Write-UiBlank
        Write-UiInfo '  Scanning matching files on the device...'
        $total = 0
        $counts = @{}
        foreach ($key in $selected) {
            $c = Get-DeletePreviewCount -Category $categories[$key]
            $counts[$key] = $c
            $total += $c
            Write-UiInfo ('    {0,-10}: {1} matching item(s)  [{2}]' -f $key, $c, $categories[$key]['Label'])
        }
        Write-UiBlank
        if ($total -eq 0) {
            Write-UiSuccess 'Nothing matched. No files were deleted.'
            Wait-UiContinue
            return
        }
        Write-UiWarn ('This will permanently delete about {0} item(s). There is no undo.' -f $total)
        $typed = Read-UiKeyword -Prompt 'Type DELETE in capital letters to confirm' -Keyword 'DELETE'
        if (-not $typed) {
            Write-UiInfo '  Cancelled. Nothing was deleted.'
            return
        }
        Write-UiBlank
        foreach ($key in $selected) {
            $r = Invoke-DeleteCategory -Category $categories[$key]
            if ($r.Success) { Write-UiSuccess ('  {0} deleted ({1} matched item(s)).' -f $key, $counts[$key]) }
            else { Write-UiError ('  {0} deletion failed: {1}' -f $key, (($r.Output -split "`r?`n") | Select-Object -First 1)) }
        }
        Write-UiBlank
        return
    }
}

# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------

function Show-StorageMenu {
    while ($true) {
        Show-UiMenu -Title 'Storage & Cleanup' -Items @(
            '[1] Clear app caches (personal files are not touched)',
            '[2] Clean Download clutter - safe move to device trash (PDF, DOC, XLS, PPT, TXT, APK)',
            '[3] Restore last trash batch',
            '[4] Permanently delete photos / videos / audio / downloads',
            '[5] Empty device trash permanently',
            '[0] Back'
        ) -Footer 'Prefer option 2 for downloads: it is fully recoverable with option 3.'
        $choice = Read-UiLine 'Select an option'
        if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { return }
        switch ($choice) {
            '1' { if (Select-ActiveDevice) { [void](Clear-AppCaches) }; Wait-UiContinue }
            '2' { if (Select-ActiveDevice) { [void](Invoke-CleanDownloadClutter) }; Wait-UiContinue }
            '3' { if (Select-ActiveDevice) { [void](Restore-LastTrashBatch) }; Wait-UiContinue }
            '4' { if (Select-ActiveDevice) { Show-PermanentDeleteMenu }; Wait-UiContinue }
            '5' { if (Select-ActiveDevice) { [void](Clear-RemoteTrash) }; Wait-UiContinue }
            default { Write-UiWarn 'Invalid option. Enter a number from the menu.' }
        }
    }
}
