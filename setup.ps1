# setup.ps1 - Downloads Android Platform Tools (adb) and scrcpy into .\tools
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File setup.ps1 [-Force]

param(
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch { }

$appRoot = $PSScriptRoot
$toolsDir = Join-Path $appRoot 'tools'
$adbTargetDir = Join-Path $toolsDir 'platform-tools'
$adbTarget = Join-Path $adbTargetDir 'adb.exe'
$scrcpyTargetDir = Join-Path $toolsDir 'scrcpy'
$scrcpyTarget = Join-Path $scrcpyTargetDir 'scrcpy.exe'

$platformToolsUrl = 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip'
$scrcpyApi = 'https://api.github.com/repos/Genymobile/scrcpy/releases/latest'

function Write-Step {
    param([string]$Text)
    Write-Host ''
    Write-Host ('== ' + $Text) -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Text)
    Write-Host ('  [OK] ' + $Text) -ForegroundColor Green
}

function Write-WarnLine {
    param([string]$Text)
    Write-Host ('  [!!] ' + $Text) -ForegroundColor Yellow
}

function Write-ErrLine {
    param([string]$Text)
    Write-Host ('  [XX] ' + $Text) -ForegroundColor Red
}

function Get-RemoteFile {
    param(
        [string]$Url,
        [string]$Destination
    )
    $dir = Split-Path -Parent $Destination
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Write-Host ('  Downloading: ' + $Url)
    $progress = $ProgressPreference
    try {
        $ProgressPreference = 'SilentlyContinue'
        Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -TimeoutSec 300
    } finally {
        $ProgressPreference = $progress
    }
    if (-not (Test-Path -LiteralPath $Destination) -or ((Get-Item -LiteralPath $Destination).Length -lt 1024)) {
        throw ('Download failed or file is too small: ' + $Url)
    }
}

function Expand-ZipClean {
    param(
        [string]$ZipPath,
        [string]$Destination
    )
    if (Test-Path -LiteralPath $Destination) {
        Remove-Item -LiteralPath $Destination -Recurse -Force
    }
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    Expand-Archive -LiteralPath $ZipPath -DestinationPath $Destination -Force
}

function Get-AdbVersionText {
    param([string]$AdbExe)
    try {
        $out = & $AdbExe version 2>&1
        foreach ($line in @($out)) {
            $s = ([string]$line).Trim()
            if ($s -match '^Android Debug Bridge version') { return $s }
        }
    } catch { }
    return 'adb.exe found (version not reported)'
}

function Get-ScrcpyVersionText {
    param([string]$ScrcpyExe)
    try {
        $out = & $ScrcpyExe --version 2>&1
        foreach ($line in @($out)) {
            $s = ([string]$line).Trim()
            if ($s -match '^scrcpy\s+\d') { return $s }
        }
    } catch { }
    return 'scrcpy.exe found (version not reported)'
}

Write-Host ''
Write-Host '================================================================' -ForegroundColor DarkCyan
Write-Host '  ADB SUPER TOOL - SETUP' -ForegroundColor Cyan
Write-Host '  Downloads the free open-source tools this app controls:' -ForegroundColor Gray
Write-Host '    - Android Platform Tools (adb)  - from Google' -ForegroundColor Gray
Write-Host '    - scrcpy                        - from Genymobile (GitHub)' -ForegroundColor Gray
Write-Host '================================================================' -ForegroundColor DarkCyan

# ---------------------------------------------------------------------------
# 1. Android Platform Tools (adb)
# ---------------------------------------------------------------------------
Write-Step 'Android Platform Tools (adb)'
$adbAlready = (Test-Path -LiteralPath $adbTarget) -or (Test-Path -LiteralPath (Join-Path $appRoot 'adb.exe')) -or (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $appRoot) 'adb.exe'))
if ($adbAlready -and -not $Force) {
    if (Test-Path -LiteralPath $adbTarget) {
        Write-Ok ('Already installed: ' + (Get-AdbVersionText $adbTarget))
    } else {
        Write-Ok 'adb.exe was already found next to the tool folder - no download needed.'
    }
} else {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('adt_platform_tools_' + $PID + '.zip')
    try {
        Get-RemoteFile -Url $platformToolsUrl -Destination $tmp
        $extractDir = Join-Path ([System.IO.Path]::GetTempPath()) ('adt_pt_extract_' + $PID)
        Expand-ZipClean -ZipPath $tmp -Destination $extractDir
        $sourceDir = Join-Path $extractDir 'platform-tools'
        if (-not (Test-Path -LiteralPath $sourceDir)) { throw 'The downloaded platform-tools archive had an unexpected layout.' }
        if (-not (Test-Path -LiteralPath $toolsDir)) { New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null }
        if (Test-Path -LiteralPath $adbTargetDir) { Remove-Item -LiteralPath $adbTargetDir -Recurse -Force }
        Move-Item -LiteralPath $sourceDir -Destination $adbTargetDir
        Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $adbTarget)) { throw 'adb.exe was not found after extracting the archive.' }
        Write-Ok ('Installed: ' + (Get-AdbVersionText $adbTarget))
    } catch {
        Write-ErrLine ('Could not install Android Platform Tools: ' + $_.Exception.Message)
        Write-WarnLine 'Check your internet connection, or download platform-tools manually from:'
        Write-WarnLine 'https://developer.android.com/tools/releases/platform-tools'
        Write-WarnLine 'and place adb.exe (with its DLLs) in the folder next to ADB-Super-Tool.'
        Write-ErrLine 'ADB is required. Stopping.'
        exit 1
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------------------
# 2. scrcpy (optional: mirroring and recording)
# ---------------------------------------------------------------------------
Write-Step 'scrcpy (screen mirroring and recording - optional)'
$scrcpyFound = (Test-Path -LiteralPath $scrcpyTarget) -or (Test-Path -LiteralPath (Join-Path $appRoot 'scrcpy.exe')) -or (Test-Path -LiteralPath (Join-Path (Split-Path -Parent $appRoot) 'scrcpy.exe'))
if ($scrcpyFound -and -not $Force) {
    if (Test-Path -LiteralPath $scrcpyTarget) {
        Write-Ok ('Already installed: ' + (Get-ScrcpyVersionText $scrcpyTarget))
    } else {
        Write-Ok 'scrcpy.exe was already found next to the tool folder - no download needed.'
    }
} else {
    $tmpZip = Join-Path ([System.IO.Path]::GetTempPath()) ('adt_scrcpy_' + $PID + '.zip')
    try {
        $headers = @{ 'User-Agent' = 'ADB-Super-Tool-Setup' }
        $progress = $ProgressPreference
        try {
            $ProgressPreference = 'SilentlyContinue'
            $release = Invoke-RestMethod -Uri $scrcpyApi -Headers $headers -UseBasicParsing -TimeoutSec 60
        } finally {
            $ProgressPreference = $progress
        }
        $asset = $null
        foreach ($a in @($release.assets)) {
            if ([string]$a.name -match '^scrcpy-win64-v[\d.]+\.zip$') { $asset = $a; break }
        }
        if ($null -eq $asset) { throw 'Could not find a scrcpy-win64 release asset on GitHub.' }
        Write-Ok ('Latest scrcpy release: ' + $release.tag_name)
        Get-RemoteFile -Url ([string]$asset.browser_download_url) -Destination $tmpZip
        $extractDir = Join-Path ([System.IO.Path]::GetTempPath()) ('adt_scrcpy_extract_' + $PID)
        Expand-ZipClean -ZipPath $tmpZip -Destination $extractDir
        $exe = Get-ChildItem -LiteralPath $extractDir -Filter 'scrcpy.exe' -Recurse -File | Select-Object -First 1
        if ($null -eq $exe) { throw 'scrcpy.exe was not found inside the downloaded archive.' }
        $sourceDir = Split-Path -Parent $exe.FullName
        if (-not (Test-Path -LiteralPath $toolsDir)) { New-Item -ItemType Directory -Path $toolsDir -Force | Out-Null }
        if (Test-Path -LiteralPath $scrcpyTargetDir) { Remove-Item -LiteralPath $scrcpyTargetDir -Recurse -Force }
        Move-Item -LiteralPath $sourceDir -Destination $scrcpyTargetDir
        Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path -LiteralPath $scrcpyTarget)) { throw 'scrcpy.exe was not found after extracting the archive.' }
        Write-Ok ('Installed: ' + (Get-ScrcpyVersionText $scrcpyTarget))
    } catch {
        Write-WarnLine ('Could not install scrcpy: ' + $_.Exception.Message)
        Write-WarnLine 'Mirroring and screen recording will be unavailable, but adb features will still work.'
        Write-WarnLine 'You can install it later from: https://github.com/Genymobile/scrcpy/releases'
    } finally {
        if (Test-Path -LiteralPath $tmpZip) { Remove-Item -LiteralPath $tmpZip -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------------------
# 3. Final verification using the tool itself
# ---------------------------------------------------------------------------
Write-Step 'Verification'
$entry = Join-Path $appRoot 'src\AdbSuperTool.ps1'
if (Test-Path -LiteralPath $entry) {
    & powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File $entry --doctor
    $doctorCode = $LASTEXITCODE
    if ($doctorCode -ne 0) {
        Write-ErrLine 'The doctor check reported a problem. Review the messages above.'
        exit 1
    }
    Write-Ok 'Environment check passed.'
} else {
    Write-WarnLine 'src\AdbSuperTool.ps1 was not found; skipping doctor check.'
}

Write-Host ''
Write-Host '================================================================' -ForegroundColor DarkCyan
Write-Host '  SETUP COMPLETE' -ForegroundColor Green
Write-Host '  Start the tool with: ADB-Super-Tool.bat' -ForegroundColor Cyan
Write-Host '================================================================' -ForegroundColor DarkCyan
exit 0
