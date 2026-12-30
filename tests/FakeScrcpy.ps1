# FakeScrcpy.ps1 - In-process fake scrcpy used only by the automated tests.

$raw = @($args)
if (-not [string]::IsNullOrWhiteSpace($env:FAKE_SCRCPY_LOG)) {
    try { Add-Content -LiteralPath $env:FAKE_SCRCPY_LOG -Value ($raw -join ' ') -Encoding UTF8 } catch { }
}

if ($raw -contains '--version') {
    Write-Output 'scrcpy 3.3.4 <https://github.com/Genymobile/scrcpy>'
    exit 0
}

if ($env:FAKE_SCRCPY_FAIL -eq '1') {
    Write-Output 'ERROR: Could not find any ADB device'
    exit 1
}

$recordPath = $null
foreach ($a in $raw) {
    $s = [string]$a
    if ($s.StartsWith('--record=')) { $recordPath = $s.Substring('--record='.Length) }
}
if (-not [string]::IsNullOrWhiteSpace($recordPath)) {
    $dir = Split-Path -Parent $recordPath
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Set-Content -LiteralPath $recordPath -Value 'FAKE_MP4_DATA' -Encoding ASCII
}
Write-Output 'INFO: fake scrcpy finished'
exit 0
