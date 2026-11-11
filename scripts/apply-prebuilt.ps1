#requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$binaries = Join-Path $repo 'dist\windows'
$manifest = Get-Content -LiteralPath (Join-Path $binaries 'sha256.json') -Raw | ConvertFrom-Json
foreach ($name in 'UsageTrayNotch.exe', 'usagetray.exe') {
    $path = Join-Path $binaries $name
    $expected = $manifest.$name
    if (-not $expected -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $expected) {
        throw "Hash executable tidak cocok: $name"
    }
}

Write-Host 'Hash executable valid. Memperbarui UsageTray tanpa build ulang...'
& (Join-Path $repo 'install.ps1') -BinaryDir $binaries -NoLaunch

$installed = Join-Path $env:LOCALAPPDATA 'Programs\UsageTray'
$cli = Join-Path $installed 'usagetray.exe'
$app = Join-Path $installed 'UsageTrayNotch.exe'
$qaDir = Join-Path $env:LOCALAPPDATA ('UsageTray\qa\' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
New-Item -ItemType Directory -Path $qaDir -Force | Out-Null

Write-Host 'Membaca ulang sumber kuota. Perintah ini tidak mengirim prompt model...'
$output = Join-Path $qaDir 'state.json'
$errors = Join-Path $qaDir 'refresh-errors.txt'
$refresh = Start-Process -FilePath $cli -ArgumentList '--json' -RedirectStandardOutput $output -RedirectStandardError $errors -PassThru
$timer = [Diagnostics.Stopwatch]::StartNew()
$nextStatus = 15
while (-not $refresh.WaitForExit(1000)) {
    $elapsed = [int]$timer.Elapsed.TotalSeconds
    if ($elapsed -ge 120) {
        $refresh | Stop-Process -Force
        Write-Warning 'Refresh awal melewati batas 120 detik. Aplikasi akan mencoba lagi melalui Refresh.'
        break
    }
    if ($elapsed -ge $nextStatus) {
        Write-Host "Pembacaan kuota masih berjalan ($elapsed detik)..."
        $nextStatus += 15
    }
}

try {
    $state = Get-Content -LiteralPath $output -Raw | ConvertFrom-Json
    foreach ($account in $state.accounts | Where-Object { $_.provider -eq 'grok' }) {
        if ($account.windows.Count -gt 0) {
            foreach ($window in $account.windows) {
                Write-Host ("{0}: {1} {2:N2}% used" -f $account.provider, $window.label, $window.used_percent)
            }
        } else {
            Write-Host ("{0}: {1}" -f $account.provider, $account.note)
        }
    }
} catch {
    Write-Warning "Status refresh belum dapat dibaca. Diagnosis: $qaDir"
}

Write-Host 'Menyimpan snapshot tampilan Windows...'
$capture = Start-Process -FilePath $app -ArgumentList ('--snapshot "' + $qaDir + '"') -PassThru
if (-not $capture.WaitForExit(60000)) {
    $capture | Stop-Process -Force
    Write-Warning 'Snapshot belum selesai dalam 60 detik.'
} elseif ($capture.ExitCode -ne 0) {
    Write-Warning "Snapshot gagal dengan kode $($capture.ExitCode)."
}
Start-Process -FilePath $app -ArgumentList '--open'
Write-Host "UsageTray baru dibuka. Hasil refresh dan snapshot: $qaDir"
