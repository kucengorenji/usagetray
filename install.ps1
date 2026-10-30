# UsageTray installer for Windows (terminal app).
#
#   irm https://raw.githubusercontent.com/kucengorenji/usagetray/main/install.ps1 | iex
#
# Environment overrides (handy with `irm | iex`, which takes no arguments):
#   USAGETRAY_VERSION   release tag to install, e.g. v0.1.0 (default: latest)
#   USAGETRAY_BIN_DIR   install folder (default: %LOCALAPPDATA%\Programs\usagetray)
#   USAGETRAY_UNINSTALL set to 1 to remove the binary and its PATH entry (keeps data)
#
# Downloads only from this repository's GitHub Releases and checks SHA-256 before installing.

$ErrorActionPreference = 'Stop'
$Repo = 'kucengorenji/usagetray'
$BinDir = if ($env:USAGETRAY_BIN_DIR) { $env:USAGETRAY_BIN_DIR } else { Join-Path $env:LOCALAPPDATA 'Programs\usagetray' }
$Version = if ($env:USAGETRAY_VERSION) { $env:USAGETRAY_VERSION } else { 'latest' }

function Get-UserPath { [Environment]::GetEnvironmentVariable('Path', 'User') }
function Set-UserPath($value) { [Environment]::SetEnvironmentVariable('Path', $value, 'User') }

if ($env:USAGETRAY_UNINSTALL -eq '1') {
    Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $BinDir 'usagetray.exe')
    $parts = (Get-UserPath) -split ';' | Where-Object { $_ -and ($_ -ne $BinDir) }
    Set-UserPath ($parts -join ';')
    Write-Host "Removed usagetray from $BinDir. Your data in $env:LOCALAPPDATA\UsageTray was kept."
    return
}

$arch = switch ($env:PROCESSOR_ARCHITECTURE) {
    'AMD64' { 'x86_64' }
    'ARM64' { 'aarch64' }
    default { throw "Unsupported CPU: $env:PROCESSOR_ARCHITECTURE" }
}
$target = "$arch-pc-windows-msvc"

if ($Version -eq 'latest') {
    $base = "https://github.com/$Repo/releases/latest/download"
} else {
    if (-not $Version.StartsWith('v')) { $Version = "v$Version" }
    $base = "https://github.com/$Repo/releases/download/$Version"
}
if ($env:USAGETRAY_BASE_URL) { $base = $env:USAGETRAY_BASE_URL }

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("usagetray-" + [Guid]::NewGuid())
New-Item -ItemType Directory -Path $tmp | Out-Null
try {
    $ProgressPreference = 'SilentlyContinue'
    Write-Host 'Downloading checksums...'
    $sumsPath = Join-Path $tmp 'SHA256SUMS'
    Invoke-WebRequest -UseBasicParsing -Uri "$base/SHA256SUMS" -OutFile $sumsPath
    $line = Get-Content $sumsPath | Where-Object { $_ -match "^([0-9a-f]{64})\s+(usagetray-\S+-$([regex]::Escape($target))\.zip)$" } | Select-Object -First 1
    if (-not $line) { throw "This release has no build for $target" }
    $null = $line -match "^([0-9a-f]{64})\s+(\S+)$"
    $want = $Matches[1]
    $name = $Matches[2]
    Write-Host "Downloading $name..."
    $zip = Join-Path $tmp $name
    Invoke-WebRequest -UseBasicParsing -Uri "$base/$name" -OutFile $zip
    $got = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLower()
    if ($got -ne $want) { throw "Checksum mismatch for $name (expected $want, got $got)" }

    Expand-Archive -Path $zip -DestinationPath (Join-Path $tmp 'x') -Force
    $exe = Get-ChildItem -Recurse -Filter 'usagetray.exe' (Join-Path $tmp 'x') | Select-Object -First 1
    if (-not $exe) { throw 'Archive has no usagetray.exe' }
    New-Item -ItemType Directory -Force -Path $BinDir | Out-Null
    Copy-Item -Force $exe.FullName (Join-Path $BinDir 'usagetray.exe')

    # Edit the user PATH through the environment API; `setx` truncates long values.
    $userPath = Get-UserPath
    if (-not (($userPath -split ';') -contains $BinDir)) {
        Set-UserPath ((@($userPath, $BinDir) | Where-Object { $_ }) -join ';')
        Write-Host "Added $BinDir to your user PATH. Open a new terminal to use it."
    }
    $installed = & (Join-Path $BinDir 'usagetray.exe') --version
    Write-Host "Installed $installed to $BinDir"
    Write-Host 'Run `usagetray` for the terminal UI, or `usagetray --once` for a quick summary.'
} finally {
    Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $tmp
}
