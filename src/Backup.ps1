# Backup.ps1 - Device backups and contact / call log / SMS exports

# ---------------------------------------------------------------------------
# Destination handling
# ---------------------------------------------------------------------------

function Read-BackupDestination {
    param([string]$DefaultName)
    $base = Join-Path $script:OutputRoot 'Backups'
    Write-UiInfo ('  Backups folder: ' + $base)
    $name = Read-UiLine 'Folder name' $DefaultName
    if (-not (Test-SafeFileName $name)) {
        Write-UiError 'Invalid folder name. Avoid these characters: < > : " / \ | ? * and reserved names like CON.'
        return $null
    }
    $full = [System.IO.Path]::GetFullPath((Join-Path $base $name))
    $rootFull = [System.IO.Path]::GetFullPath($script:OutputRoot)
    if (-not $full.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-UiError 'Invalid destination path.'
        return $null
    }
    if (Test-Path -LiteralPath $full) {
        $existing = @(Get-ChildItem -LiteralPath $full -Force -ErrorAction SilentlyContinue)
        if ($existing.Count -gt 0) {
            if (-not (Read-UiConfirm ('Folder already exists and is not empty: {0}. Merge into it?' -f $full))) {
                Write-UiInfo '  Backup cancelled.'
                return $null
            }
        }
    }
    if (-not (Test-Path -LiteralPath $full)) { New-Item -ItemType Directory -Path $full -Force | Out-Null }
    return $full
}

function Resolve-BackupDestination {
    param(
        [string]$DestinationDir,
        [string]$DefaultName
    )
    if (-not [string]::IsNullOrWhiteSpace($DestinationDir)) {
        if (-not (Test-Path -LiteralPath $DestinationDir)) {
            New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null
        }
        return $DestinationDir
    }
    return (Read-BackupDestination -DefaultName $DefaultName)
}

# ---------------------------------------------------------------------------
# Folder pull
# ---------------------------------------------------------------------------

function Merge-DirectoryContents {
    param(
        [Parameter(Mandatory = $true)][string]$SourceDir,
        [Parameter(Mandatory = $true)][string]$DestinationDir
    )
    if (-not (Test-Path -LiteralPath $DestinationDir)) { New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null }
    foreach ($item in @(Get-ChildItem -LiteralPath $SourceDir -Force)) {
        $target = Join-Path $DestinationDir $item.Name
        if ($item.PSIsContainer) {
            Merge-DirectoryContents -SourceDir $item.FullName -DestinationDir $target
        } else {
            if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Force }
            Move-Item -LiteralPath $item.FullName -Destination $target
        }
    }
    Remove-Item -LiteralPath $SourceDir -Recurse -Force -ErrorAction SilentlyContinue
}

function Copy-DeviceFolder {
    param(
        [Parameter(Mandatory = $true)][string]$RemotePath,
        [Parameter(Mandatory = $true)][string]$LocalPath
    )
    # Real "adb pull <remote-dir> <local>" copies the remote folder as a child when
    # <local> already exists. To get predictable results (new folder or merge) we
    # always pull into a path that does not exist yet and merge afterwards if needed.
    $parent = Split-Path -Parent $LocalPath
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    if (Test-Path -LiteralPath $LocalPath -PathType Leaf) {
        return [pscustomobject]@{
            RemotePath = $RemotePath
            LocalPath  = $LocalPath
            Status     = 'failed'
            ExitCode   = 1
            Output     = ('Local target exists and is a file, not a folder: ' + $LocalPath)
        }
    }
    $merge = Test-Path -LiteralPath $LocalPath -PathType Container
    $pullTarget = $LocalPath
    if ($merge) { $pullTarget = $LocalPath.TrimEnd('\', '/') + '_pulltmp_' + (Get-Random) }

    $res = Invoke-Adb -Arguments @('pull', $RemotePath, $pullTarget)
    $text = [string]$res.Text
    $status = 'failed'
    if ($text -match '(?i)remote object .* does not exist|No such file or directory|cannot stat') {
        $status = 'missing'
    } elseif ($res.Success -and $text -notmatch '(?i)adb: error|failed to pull|error:') {
        $status = 'copied'
    }

    if ($merge) {
        if ($status -eq 'copied' -and (Test-Path -LiteralPath $pullTarget -PathType Container)) {
            try {
                Merge-DirectoryContents -SourceDir $pullTarget -DestinationDir $LocalPath
            } catch {
                $status = 'failed'
                $text = $text + "`nLocal merge failed: " + $_.Exception.Message
            }
        }
        if (Test-Path -LiteralPath $pullTarget) {
            Remove-Item -LiteralPath $pullTarget -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    return [pscustomobject]@{
        RemotePath = $RemotePath
        LocalPath  = $LocalPath
        Status     = $status
        ExitCode   = $res.ExitCode
        Output     = $text
    }
}

function Copy-DeviceFolders {
    param(
        [Parameter(Mandatory = $true)][string]$DestinationDir,
        [Parameter(Mandatory = $true)][object[]]$Folders
    )
    if (-not (Test-Path -LiteralPath $DestinationDir)) { New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null }
    $results = New-Object System.Collections.Generic.List[object]
    $foldersArray = @($Folders)
    $index = 0
    foreach ($folder in $foldersArray) {
        $index++
        $remote = [string]$folder['Remote']
        $sub = [string]$folder['Local']
        $optional = $true
        if ($folder.ContainsKey('Optional')) { $optional = [bool]$folder['Optional'] }
        $localPath = Join-Path $DestinationDir $sub

        Write-UiInfo ('  [{0}/{1}] {2}' -f $index, $foldersArray.Count, $remote)
        $r = Copy-DeviceFolder -RemotePath $remote -LocalPath $localPath
        if ($r.Status -eq 'copied') {
            $firstLine = ''
            $outLines = @(([string]$r.Output) -split "`r?`n")
            foreach ($ol in $outLines) { if ($ol.Trim() -ne '') { $firstLine = $ol.Trim(); break } }
            if ($firstLine -ne '') { Write-UiSuccess ('      saved -> {0}  ({1})' -f $sub, $firstLine) }
            else { Write-UiSuccess ('      saved -> {0}' -f $sub) }
        } elseif ($r.Status -eq 'missing') {
            if ($optional) { Write-UiDim ('      skipped (not present on this device): {0}' -f $remote) }
            else { Write-UiWarn ('      not found on device: {0}' -f $remote) }
        } else {
            $firstErr = ''
            foreach ($ol in @(([string]$r.Output) -split "`r?`n")) { if ($ol.Trim() -ne '') { $firstErr = $ol.Trim(); break } }
            Write-UiError ('      FAILED: {0}' -f $firstErr)
        }
        $results.Add($r)
    }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------
# Contacts / Call log / SMS export
# ---------------------------------------------------------------------------

function Test-ContentQueryFailed {
    param($Result)
    if ($null -eq $Result) { return $true }
    if (-not $Result.Success) { return $true }
    return ([string]$Result.Text -match '(?i)(Error while accessing provider|Permission Denial|Unknown URI|IllegalArgumentException|Error:|Exception occurred)')
}

function Export-ContactData {
    param([Parameter(Mandatory = $true)][string]$DestinationDir)

    if (-not (Test-Path -LiteralPath $DestinationDir)) { New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null }

    $items = @(
        @{ Name = 'Contacts.txt'; Uri = 'content://com.android.contacts/data/phones'; Projection = 'display_name:data1' },
        @{ Name = 'Call_Log.txt'; Uri = 'content://call_log/calls'; Projection = '' },
        @{ Name = 'SMS_Inbox.txt'; Uri = 'content://sms/inbox'; Projection = '' }
    )

    $results = New-Object System.Collections.Generic.List[object]
    foreach ($item in $items) {
        $cmdArgs = @('shell', 'content', 'query', '--uri', [string]$item['Uri'])
        if ([string]$item['Projection'] -ne '') { $cmdArgs += @('--projection', [string]$item['Projection']) }
        $res = Invoke-Adb -Arguments $cmdArgs
        $failed = Test-ContentQueryFailed -Result $res
        $rows = 0
        foreach ($line in @($res.Lines)) {
            if (([string]$line) -match '^\s*Row:\s*\d+') { $rows++ }
        }
        $ok = (-not $failed) -and ($rows -gt 0)

        $outFile = Join-Path $DestinationDir ([string]$item['Name'])
        $body = New-Object System.Collections.Generic.List[string]
        $body.Add('# Exported by ' + $script:AppName + ' v' + $script:AppVersion)
        $body.Add('# Device: ' + $script:ActiveSerial + '    Date: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        $body.Add('# Query: ' + [string]$item['Uri'])
        if ($ok) {
            foreach ($line in @($res.Lines)) { $body.Add([string]$line) }
            Write-UiSuccess ('      {0}  ({1} row(s))' -f $item['Name'], $rows)
        } else {
            $body.Add('# WARNING: no records were returned. This Android ROM may restrict this export over ADB.')
            if ($res.Lines.Count -gt 0) {
                foreach ($line in @($res.Lines)) { $body.Add('# ' + [string]$line) }
            }
            Write-UiWarn ('      {0}  (empty or blocked by the device)' -f $item['Name'])
        }
        Set-Content -LiteralPath $outFile -Value $body.ToArray() -Encoding UTF8
        $results.Add([pscustomobject]@{ Name = [string]$item['Name']; Path = $outFile; Rows = $rows; Success = $ok })
    }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------

function Write-BackupSummary {
    param(
        [string]$DestinationDir,
        [object[]]$FolderResults = @(),
        [object[]]$ExportResults = @(),
        [string]$Kind = 'Backup'
    )
    $copied = @($FolderResults | Where-Object { $_.Status -eq 'copied' }).Count
    $missing = @($FolderResults | Where-Object { $_.Status -eq 'missing' }).Count
    $failed = @($FolderResults | Where-Object { $_.Status -eq 'failed' }).Count
    $exportsOk = @($ExportResults | Where-Object { $_.Success }).Count
    $exportsWarn = $ExportResults.Count - $exportsOk

    Write-UiBlank
    if ($failed -eq 0) {
        Write-UiSuccess ('{0} completed.' -f $Kind)
    } else {
        Write-UiWarn ('{0} completed with errors.' -f $Kind)
    }
    Write-UiInfo ('  Destination : {0}' -f $DestinationDir)
    if ($FolderResults.Count -gt 0) {
        Write-UiInfo ('  Folders     : {0} copied, {1} not present, {2} failed' -f $copied, $missing, $failed)
    }
    if ($ExportResults.Count -gt 0) {
        $summary = '  Data export : {0} file(s) ok' -f $exportsOk
        if ($exportsWarn -gt 0) { $summary += (', {0} empty/blocked' -f $exportsWarn) }
        Write-UiInfo $summary
    }
    Write-UiBlank
}

# ---------------------------------------------------------------------------
# Backup actions
# ---------------------------------------------------------------------------

function Invoke-BackupPhotos {
    param([string]$DestinationDir)
    Write-UiTitle 'Backup photos'
    $dest = Resolve-BackupDestination -DestinationDir $DestinationDir -DefaultName ('Photos_Backup_' + (Get-Timestamp))
    if ($null -eq $dest) { return $null }
    $folders = @(
        @{ Remote = '/sdcard/DCIM/Camera'; Local = 'Camera' },
        @{ Remote = '/sdcard/Pictures'; Local = 'Pictures' },
        @{ Remote = '/sdcard/DCIM/Screenshots'; Local = 'Screenshots' }
    )
    Write-UiInfo '  Copying photos from Camera, Pictures and Screenshots...'
    $results = @(Copy-DeviceFolders -DestinationDir $dest -Folders $folders)
    Write-BackupSummary -DestinationDir $dest -FolderResults $results -Kind 'Photo backup'
    return [pscustomobject]@{ Destination = $dest; FolderResults = $results }
}

function Invoke-BackupVideos {
    param([string]$DestinationDir)
    Write-UiTitle 'Backup videos'
    $dest = Resolve-BackupDestination -DestinationDir $DestinationDir -DefaultName ('Videos_Backup_' + (Get-Timestamp))
    if ($null -eq $dest) { return $null }
    $folders = @(
        @{ Remote = '/sdcard/DCIM/Camera'; Local = 'Camera' },
        @{ Remote = '/sdcard/Movies'; Local = 'Movies' },
        @{ Remote = '/sdcard/DCIM/ScreenRecorder'; Local = 'ScreenRecorder' }
    )
    Write-UiInfo '  Copying videos (Camera folder includes its photos as well)...'
    $results = @(Copy-DeviceFolders -DestinationDir $dest -Folders $folders)
    Write-BackupSummary -DestinationDir $dest -FolderResults $results -Kind 'Video backup'
    return [pscustomobject]@{ Destination = $dest; FolderResults = $results }
}

function Invoke-BackupAudio {
    param([string]$DestinationDir)
    Write-UiTitle 'Backup audio'
    $dest = Resolve-BackupDestination -DestinationDir $DestinationDir -DefaultName ('Audio_Backup_' + (Get-Timestamp))
    if ($null -eq $dest) { return $null }
    $folders = @(
        @{ Remote = '/sdcard/Recordings'; Local = 'Recordings' },
        @{ Remote = '/sdcard/VoiceRecorder'; Local = 'VoiceRecorder' },
        @{ Remote = '/sdcard/Music/Recordings'; Local = 'Music_Recordings' },
        @{ Remote = '/sdcard/Music'; Local = 'Music' }
    )
    Write-UiInfo '  Copying recordings and music...'
    $results = @(Copy-DeviceFolders -DestinationDir $dest -Folders $folders)
    Write-BackupSummary -DestinationDir $dest -FolderResults $results -Kind 'Audio backup'
    return [pscustomobject]@{ Destination = $dest; FolderResults = $results }
}

function Invoke-BackupFiles {
    param([string]$DestinationDir)
    Write-UiTitle 'Backup files and documents'
    $dest = Resolve-BackupDestination -DestinationDir $DestinationDir -DefaultName ('Files_Backup_' + (Get-Timestamp))
    if ($null -eq $dest) { return $null }
    $folders = @(
        @{ Remote = '/sdcard/Download'; Local = 'Download' },
        @{ Remote = '/sdcard/Documents'; Local = 'Documents' }
    )
    Write-UiInfo '  Copying Download and Documents...'
    $results = @(Copy-DeviceFolders -DestinationDir $dest -Folders $folders)
    Write-BackupSummary -DestinationDir $dest -FolderResults $results -Kind 'Files backup'
    return [pscustomobject]@{ Destination = $dest; FolderResults = $results }
}

function Invoke-BackupContacts {
    param([string]$DestinationDir)
    Write-UiTitle 'Backup contacts, call log and SMS'
    $dest = Resolve-BackupDestination -DestinationDir $DestinationDir -DefaultName ('Contacts_Backup_' + (Get-Timestamp))
    if ($null -eq $dest) { return $null }
    Write-UiInfo '  Exporting contacts, call log and SMS inbox...'
    $results = @(Export-ContactData -DestinationDir $dest)
    Write-UiBlank
    $okCount = @($results | Where-Object { $_.Success }).Count
    if ($okCount -eq $results.Count) {
        Write-UiSuccess ('Export completed ({0} file(s)).' -f $results.Count)
    } else {
        Write-UiWarn ('Export finished: {0} of {1} file(s) contain data. Some ROMs restrict these queries over ADB.' -f $okCount, $results.Count)
    }
    Write-UiInfo ('  Destination : {0}' -f $dest)
    Write-UiBlank
    return [pscustomobject]@{ Destination = $dest; ExportResults = $results }
}

function Invoke-BackupAll {
    param([string]$DestinationDir)
    Write-UiTitle 'Full backup (all in one folder)'
    $dest = Resolve-BackupDestination -DestinationDir $DestinationDir -DefaultName ('Full_Backup_' + (Get-Timestamp))
    if ($null -eq $dest) { return $null }
    $folders = @(
        @{ Remote = '/sdcard/DCIM/Camera'; Local = 'Photos\Camera' },
        @{ Remote = '/sdcard/Pictures'; Local = 'Photos\Pictures' },
        @{ Remote = '/sdcard/DCIM/Screenshots'; Local = 'Photos\Screenshots' },
        @{ Remote = '/sdcard/Movies'; Local = 'Videos\Movies' },
        @{ Remote = '/sdcard/Recordings'; Local = 'Audio\Recordings' },
        @{ Remote = '/sdcard/VoiceRecorder'; Local = 'Audio\VoiceRecorder' },
        @{ Remote = '/sdcard/Music/Recordings'; Local = 'Audio\Music_Recordings' },
        @{ Remote = '/sdcard/Download'; Local = 'Files\Download' },
        @{ Remote = '/sdcard/Documents'; Local = 'Files\Documents' }
    )
    Write-UiInfo '  [1/2] Copying media and files...'
    $folderResults = @(Copy-DeviceFolders -DestinationDir $dest -Folders $folders)
    Write-UiInfo '  [2/2] Exporting contacts, call log and SMS...'
    $exportResults = @(Export-ContactData -DestinationDir $dest)
    Write-BackupSummary -DestinationDir $dest -FolderResults $folderResults -ExportResults $exportResults -Kind 'Full backup'

    try {
        $info = New-Object System.Collections.Generic.List[string]
        $info.Add('ADB Super Tool v' + $script:AppVersion + ' - Full backup')
        $info.Add('Date       : ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
        $info.Add('Device     : ' + $script:ActiveSerial)
        $info.Add('Destination: ' + $dest)
        $info.Add('')
        foreach ($r in $folderResults) { $info.Add(('{0}  {1}  ->  {2}' -f $r.Status.ToUpperInvariant(), $r.RemotePath, $r.LocalPath)) }
        foreach ($r in $exportResults) { $info.Add(('{0}  {1}  ({2} rows)' -f $(if ($r.Success) { 'EXPORTED' } else { 'EMPTY/BLOCKED' }), $r.Path, $r.Rows)) }
        Set-Content -LiteralPath (Join-Path $dest 'backup_info.txt') -Value $info.ToArray() -Encoding UTF8
    } catch {
        Write-Log ('Failed to write backup_info.txt: ' + $_.Exception.Message) 'WARN'
    }
    return [pscustomobject]@{ Destination = $dest; FolderResults = $folderResults; ExportResults = $exportResults }
}

# ---------------------------------------------------------------------------
# Menu
# ---------------------------------------------------------------------------

function Show-BackupMenu {
    while ($true) {
        Show-UiMenu -Title 'Backup & Export' -Items @(
            '[1] Photos (Camera, Pictures, Screenshots)',
            '[2] Videos (Camera, Movies, ScreenRecorder)',
            '[3] Audio (recordings and music)',
            '[4] Files (Download, Documents)',
            '[5] Contacts, call log and SMS',
            '[6] FULL BACKUP - everything in one folder',
            '[0] Back'
        ) -Footer 'Backups are saved under: <Desktop>\ADB-Super-Tool\Backups'
        $choice = Read-UiLine 'Select an option'
        if ([string]::IsNullOrWhiteSpace($choice) -or $choice -eq '0') { return }
        switch ($choice) {
            '1' { if (Select-ActiveDevice) { [void](Invoke-BackupPhotos) }; Wait-UiContinue }
            '2' { if (Select-ActiveDevice) { [void](Invoke-BackupVideos) }; Wait-UiContinue }
            '3' { if (Select-ActiveDevice) { [void](Invoke-BackupAudio) }; Wait-UiContinue }
            '4' { if (Select-ActiveDevice) { [void](Invoke-BackupFiles) }; Wait-UiContinue }
            '5' { if (Select-ActiveDevice) { [void](Invoke-BackupContacts) }; Wait-UiContinue }
            '6' { if (Select-ActiveDevice) { [void](Invoke-BackupAll) }; Wait-UiContinue }
            default { Write-UiWarn 'Invalid option. Enter a number from the menu.' }
        }
    }
}
