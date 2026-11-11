# Build and install UsageTray for Windows from this clone.
#
#   .\install.ps1              the notch app (UsageTrayNotch.exe) and the terminal app (usagetray.exe)
#   .\install.ps1 -Uninstall   remove both (keeps your data; add -Purge to delete it)
#
# Options: -InstallDir <dir>, -NoLaunch, -BinaryDir <prebuilt executable folder>.
# Update with: git pull; .\install.ps1
#
# Installs per user, no administrator rights needed: Start menu shortcut, an entry in
# Settings > Apps, and the install folder on your user PATH for `usagetray`.
# An earlier UsageTray build (the Tauri app) is removed first; its data is not reused.
# WSL/network clones are mirrored to %USERPROFILE%\.usagetray-build before compiling.

param(
    [switch]$Uninstall,
    [switch]$Purge,
    [switch]$NoLaunch,
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'Programs\UsageTray'),
    [string]$BinaryDir
)

$ErrorActionPreference = 'Stop'

# Cargo runs generated build helpers, so keep both source and output on a local drive.
if (-not $Uninstall -and -not $BinaryDir -and $PSScriptRoot.StartsWith('\\')) {
    $buildRoot = Join-Path $env:USERPROFILE '.usagetray-build'
    if ($buildRoot.StartsWith('\\')) {
        throw 'Building UsageTray requires a local Windows user profile directory.'
    }
    Write-Host "Copying UsageTray source to $buildRoot for a local Windows build..."
    & robocopy.exe $PSScriptRoot $buildRoot /MIR /XD .git target dist /XJ /R:2 /W:1 /NFL /NDL /NJH /NJS /NP
    if ($LASTEXITCODE -ge 8) { throw "Source copy failed ($LASTEXITCODE)" }
    & (Join-Path $buildRoot 'install.ps1') @PSBoundParameters
    exit 0
}

Set-Location -LiteralPath $PSScriptRoot

$DataDir = if ($env:USAGETRAY_DATA_DIR) { $env:USAGETRAY_DATA_DIR } else { Join-Path $env:LOCALAPPDATA 'UsageTray' }
$UninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\UsageTray'
$RunKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$Shortcut = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\UsageTray.lnk'

function Say($msg) { Write-Host $msg }

function Stop-UsageTray {
    $running = Get-Process -Name 'UsageTrayNotch', 'usage-tray' -ErrorAction SilentlyContinue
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

if ($BinaryDir) {
    $BinaryDir = (Resolve-Path -LiteralPath $BinaryDir).Path
    foreach ($exe in 'UsageTrayNotch.exe', 'usagetray.exe') {
        if (-not (Test-Path -LiteralPath (Join-Path $BinaryDir $exe) -PathType Leaf)) {
            throw "Missing prebuilt executable: $BinaryDir\$exe"
        }
    }
    Say "Using prebuilt executables from $BinaryDir"
} else {
    if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
        throw 'needs Rust. Install it from https://rustup.rs (with the MSVC toolchain), then run this again.'
    }
    Say 'Building UsageTray (release)...'
    $targetDir = Join-Path $PSScriptRoot 'target'
    cargo build --release --locked --target-dir $targetDir -p usagetray-windows -p usagetray-tui
    if ($LASTEXITCODE -ne 0) { throw "cargo build failed ($LASTEXITCODE)" }
    $BinaryDir = Join-Path $targetDir 'release'
}

Remove-TauriBuild
Stop-UsageTray
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
# Copy to a temporary name first, so a failed copy never leaves a half-written exe.
foreach ($exe in 'UsageTrayNotch.exe', 'usagetray.exe') {
    $tmp = Join-Path $InstallDir ".$exe.new"
    Copy-Item -LiteralPath (Join-Path $BinaryDir $exe) -Destination $tmp -Force
    Move-Item -LiteralPath $tmp -Destination (Join-Path $InstallDir $exe) -Force
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'install.ps1') -Destination (Join-Path $InstallDir 'install.ps1') -Force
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
Say 'Open it from the Start menu. The notch sits at the top of your main display; hover it to open.'
Say 'In a new terminal, run `usagetray` for the terminal app or `usagetray --once` for a summary.'
if (-not $NoLaunch) { Invoke-Fresh { Start-Process -FilePath $app -ErrorAction Stop } | Out-Null }
