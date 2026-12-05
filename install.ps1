# Build and install UsageTray for Windows from this clone.
#
#   .\install.ps1              the notch app (UsageTrayNotch.exe) and the terminal app (usagetray.exe)
#   .\install.ps1 -Uninstall   remove both (keeps your data; add -Purge to delete it)
#
# Options: -InstallDir <dir> (default %LOCALAPPDATA%\Programs\UsageTray), -NoLaunch.
# Update with: git pull; .\install.ps1
#
# Installs per user, no administrator rights needed: Start menu shortcut, an entry in
# Settings > Apps, and the install folder on your user PATH for `usagetray`.
# An earlier UsageTray build (the Tauri app) is removed first; its data is not reused.

param(
    [switch]$Uninstall,
    [switch]$Purge,
    [switch]$NoLaunch,
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\UsageTray')
)

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $PSScriptRoot

$DataDir = if ($env:USAGETRAY_DATA_DIR) { $env:USAGETRAY_DATA_DIR } else { Join-Path $env:LOCALAPPDATA 'UsageTray' }
$UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\UsageTray'
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$Shortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\UsageTray.lnk'

function Say($msg) { Write-Host $msg }

function Stop-UsageTray {
    $running = Get-Process -Name 'UsageTrayNotch', 'usagetray', 'usage-tray' -ErrorAction SilentlyContinue
    if ($running) {
        $running | Stop-Process -Force
        $running | Wait-Process -Timeout 10 -ErrorAction SilentlyContinue
    }
}

# Smart App Control can refuse an executable for a moment right after it is written, while
# it checks it. Retry briefly instead of failing the install.
function Invoke-Fresh([scriptblock]$run) {
    for ($i = 0; ; $i++) {
        try { return & $run } catch {
            if ($i -ge 15) { throw }
            Start-Sleep -Milliseconds 500
        }
    }
}

function Set-UserPath([string]$dir, [bool]$present) {
    $path = [Environment]::GetEnvironmentVariable('Path', 'User')
    $parts = @($path -split ';' | Where-Object { $_ -and ($_.TrimEnd('\') -ne $dir.TrimEnd('\')) })
    if ($present) { $parts += $dir }
    $new = $parts -join ';'
    if ($new -ne $path) { [Environment]::SetEnvironmentVariable('Path', $new, 'User') }
}

# The Tauri build installed with NSIS into %LOCALAPPDATA%\UsageTray, which is now the data
# folder. Remove it quietly so its files do not mix with the database.
function Remove-TauriBuild {
    $old = Join-Path $env:LOCALAPPDATA 'UsageTray\uninstall.exe'
    if (-not (Test-Path -LiteralPath $old)) { return }
    Say 'Removing the earlier UsageTray build (Tauri)...'
    Stop-UsageTray
    Start-Process -FilePath $old -ArgumentList '/S' -Wait
    # The NSIS uninstaller copies itself to %TEMP% and returns early; wait for the files.
    for ($i = 0; $i -lt 40 -and (Test-Path -LiteralPath $old); $i++) { Start-Sleep -Milliseconds 250 }
}

if ($Uninstall) {
    Stop-UsageTray
    Remove-ItemProperty -Path $RunKey -Name 'UsageTray' -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $Shortcut -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $UninstallKey -Recurse -ErrorAction SilentlyContinue
    Set-UserPath $InstallDir $false
    if (Test-Path -LiteralPath $InstallDir) {
        Remove-Item -LiteralPath $InstallDir -Recurse -Force
        Say "removed $InstallDir"
    }
    if ($Purge) {
        Remove-Item -LiteralPath $DataDir -Recurse -Force -ErrorAction SilentlyContinue
        Say "removed $DataDir"
    } else {
        Say "kept your data in $DataDir (add -Purge to delete it)"
    }
    exit 0
}

if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
    throw 'needs Rust. Install it from https://rustup.rs (with the MSVC toolchain), then run this again.'
}

Say 'Building UsageTray (release)...'
cargo build --release --locked -p usagetray-windows -p usagetray-tui
if ($LASTEXITCODE -ne 0) { throw "cargo build failed ($LASTEXITCODE)" }

Remove-TauriBuild
Stop-UsageTray
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
# Copy to a temporary name first, so a failed copy never leaves a half-written exe.
# Windows PowerShell 5.1 `Move-Item -Force` refuses to overwrite a file, so swap with .NET.
foreach ($exe in 'UsageTrayNotch.exe', 'usagetray.exe') {
    $tmp = Join-Path $InstallDir ".$exe.new"
    $dest = Join-Path $InstallDir $exe
    Copy-Item -LiteralPath (Join-Path 'target\release' $exe) -Destination $tmp -Force
    Invoke-Fresh {
        if (Test-Path -LiteralPath $dest) {
            [System.IO.File]::Replace($tmp, $dest, [NullString]::Value)
        } else {
            [System.IO.File]::Move($tmp, $dest)
        }
    }
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'install.ps1') -Destination (Join-Path $InstallDir 'install.ps1') -Force
New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
Remove-Item -LiteralPath (Join-Path $DataDir 'usage-repo.txt') -ErrorAction SilentlyContinue
if ($env:USAGETRAY_SYNC_DIR) {
    [System.IO.File]::WriteAllText((Join-Path $DataDir 'sync-dir.txt'), $env:USAGETRAY_SYNC_DIR)
}
$app = Join-Path $InstallDir 'UsageTrayNotch.exe'
$cli = Join-Path $InstallDir 'usagetray.exe'
$version = (Invoke-Fresh { & $cli --version }) -replace '^usagetray\s+', ''

$shell = New-Object -ComObject WScript.Shell
$lnk = $shell.CreateShortcut($Shortcut)
$lnk.TargetPath = $app
$lnk.WorkingDirectory = $InstallDir
$lnk.Description = 'AI plan limits in a notch at the top of the screen'
$lnk.Save()

New-Item -Path $UninstallKey -Force | Out-Null
$props = @{
    DisplayName     = 'UsageTray'
    DisplayVersion  = $version
    Publisher       = 'UsageTray'
    InstallLocation = $InstallDir
    DisplayIcon     = $app
    URLInfoAbout    = 'https://github.com/kucengorenji/usagetray'
    UninstallString = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$InstallDir\install.ps1`" -Uninstall"
}
foreach ($k in $props.Keys) { Set-ItemProperty -Path $UninstallKey -Name $k -Value $props[$k] }
Set-ItemProperty -Path $UninstallKey -Name 'NoModify' -Value 1 -Type DWord
Set-ItemProperty -Path $UninstallKey -Name 'NoRepair' -Value 1 -Type DWord

# "Start with Windows" stays as the user set it, pointed at the new location.
if (Get-ItemProperty -Path $RunKey -Name 'UsageTray' -ErrorAction SilentlyContinue) {
    Set-ItemProperty -Path $RunKey -Name 'UsageTray' -Value "`"$app`""
}
Set-UserPath $InstallDir $true

Say "Installed UsageTray $version to $InstallDir"
Say 'Open it from the Start menu. The notch sits at the top of every display; push upward into the top edge and click to open.'
Say 'In a new terminal, run `usagetray` for the terminal app or `usagetray --once` for a summary.'
if (-not $NoLaunch) { Invoke-Fresh { Start-Process -FilePath $app -ErrorAction Stop } | Out-Null }
