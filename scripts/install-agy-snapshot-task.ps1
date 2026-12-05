<#
.SYNOPSIS
    Install or remove a per-user snapshot updater that writes an Antigravity usage
    snapshot to %PROGRAMDATA%\UsageTray\snapshots\agy-<profile>.json.
#>
param(
    [string]$Profile = 'agy2',
    [string]$Title = '',
    [string]$Subtitle = $env:USERNAME,
    [int]$IntervalMinutes = 15,
    [string]$OutDir = (Join-Path $env:PROGRAMDATA 'UsageTray\snapshots'),
    [switch]$BackgroundLoop,
    [PSCredential]$Credential,
    [switch]$Uninstall
)

$ErrorActionPreference = 'Stop'

if ($IntervalMinutes -lt 1) {
    throw 'IntervalMinutes must be at least 1'
}

$slug = ($Profile.Trim() -replace '[^a-zA-Z0-9_-]', '').ToLowerInvariant()
if (-not $slug) { $slug = 'extra' }
$resolvedTitle = if ($Title.Trim()) { $Title.Trim() } else { $Profile.Trim() }
if (-not $resolvedTitle) { $resolvedTitle = $slug }

$taskName = "UsageTray-AgySnapshot-$slug"
$wrapperDir = Join-Path $env:LOCALAPPDATA 'UsageTraySnapshot'
$vbsPath = Join-Path $wrapperDir "run-$slug.vbs"
$loopScriptPath = Join-Path $wrapperDir "loop-$slug.ps1"
$loopVbsPath = Join-Path $wrapperDir "run-loop-$slug.vbs"
$loopPidPath = Join-Path $wrapperDir "loop-$slug.pid"
$snapshotScript = Join-Path $PSScriptRoot 'agy-snapshot.ps1'

function Escape-SingleQuoted([string]$Value) {
    return $Value.Replace("'", "''")
}

function Stop-SnapshotLoop([string]$PidPath) {
    if (-not (Test-Path -LiteralPath $PidPath)) {
        return
    }
    $rawPid = (Get-Content -LiteralPath $PidPath -ErrorAction SilentlyContinue | Select-Object -First 1)
    $parsedPid = 0
    if ($rawPid -and [int]::TryParse($rawPid.Trim(), [ref]$parsedPid) -and $parsedPid -gt 0) {
        $proc = Get-Process -Id $parsedPid -ErrorAction SilentlyContinue
        if ($proc -and $proc.ProcessName -match '^powershell|^pwsh') {
            Stop-Process -Id $parsedPid -Force -ErrorAction SilentlyContinue
            $proc.WaitForExit(3000) | Out-Null
        }
    }
    Remove-Item -LiteralPath $PidPath -Force -ErrorAction SilentlyContinue
}

function Remove-SnapshotTask([string]$Name) {
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & cmd.exe /c "schtasks.exe /Delete /F /TN `"$Name`" >nul 2>&1" | Out-Null
    } finally {
        $ErrorActionPreference = $prev
    }
}

function Test-HasInteractiveExplorer {
    foreach ($e in (Get-Process -Name 'explorer' -ErrorAction SilentlyContinue)) {
        try {
            $null = $e.StartTime
            return $true
        } catch {}
    }
    return $false
}

if ($Uninstall) {
    Remove-SnapshotTask $taskName
    Stop-SnapshotLoop $loopPidPath
    foreach ($f in $vbsPath, $loopScriptPath, $loopVbsPath, $loopPidPath) {
        if (Test-Path -LiteralPath $f) {
            Remove-Item -LiteralPath $f -Force
        }
    }
    Write-Host "Removed snapshot updater '$taskName'"
    exit 0
}

if (-not (Test-Path -LiteralPath $snapshotScript)) {
    throw "Missing exporter script: $snapshotScript"
}

Write-Host "Running initial snapshot for $slug..."
$written = & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $snapshotScript `
    -Profile $slug -Title $resolvedTitle -Subtitle $Subtitle -OutDir $OutDir
if ($LASTEXITCODE -ne 0) {
    throw "Initial snapshot failed ($LASTEXITCODE)"
}

New-Item -ItemType Directory -Force -Path $wrapperDir | Out-Null

if ($BackgroundLoop) {
    Remove-SnapshotTask $taskName
    Stop-SnapshotLoop $loopPidPath

    $intervalSecs = $IntervalMinutes * 60
    $qScript = Escape-SingleQuoted $snapshotScript
    $qSlug = Escape-SingleQuoted $slug
    $qTitle = Escape-SingleQuoted $resolvedTitle
    $qSubtitle = Escape-SingleQuoted $Subtitle
    $qOutDir = Escape-SingleQuoted $OutDir
    $qPidPath = Escape-SingleQuoted $loopPidPath
    $loopBody = @"
`$ErrorActionPreference = 'SilentlyContinue'
`$createdNew = `$false
`$mutex = [System.Threading.Mutex]::new(`$false, 'Local\UsageTray-AgySnapshot-$qSlug', [ref]`$createdNew)
if (-not `$mutex.WaitOne(3000)) {
    `$mutex.Dispose()
    exit 0
}
try {
    [System.IO.File]::WriteAllText('$qPidPath', "`$PID", [System.Text.Encoding]::ASCII)
    while (`$true) {
        Start-Sleep -Seconds $intervalSecs
        try {
            & powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass ``
                -File '$qScript' -Profile '$qSlug' -Title '$qTitle' -Subtitle '$qSubtitle' -OutDir '$qOutDir' 2>`$null | Out-Null
        } catch {}
    }
} finally {
    Remove-Item -LiteralPath '$qPidPath' -Force -ErrorAction SilentlyContinue
    try { `$mutex.ReleaseMutex() } catch {}
    `$mutex.Dispose()
}
"@
    [System.IO.File]::WriteAllText($loopScriptPath, $loopBody, [System.Text.UTF8Encoding]::new($false))

    $loopCmd = "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$loopScriptPath`""
    $loopVbsEscaped = $loopCmd.Replace('"', '""')
    $loopVbsBody = @(
        'Set shell = CreateObject("WScript.Shell")',
        "shell.Run `"$loopVbsEscaped`", 0, False"
    ) -join "`r`n"
    [System.IO.File]::WriteAllText($loopVbsPath, "$loopVbsBody`r`n", [System.Text.Encoding]::ASCII)

    Start-Process -FilePath 'wscript.exe' -ArgumentList @('//B', '//NoLogo', $loopVbsPath) -WindowStyle Hidden
    for ($i = 0; $i -lt 20 -and -not (Test-Path -LiteralPath $loopPidPath); $i++) {
        Start-Sleep -Milliseconds 150
    }
    Write-Host "Background snapshot loop started for '$slug' (every $IntervalMinutes min)"
    Write-Host "Snapshot written to $written"
    exit 0
}

$psCmd = "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$snapshotScript`" -Profile `"$slug`" -Title `"$resolvedTitle`" -Subtitle `"$Subtitle`" -OutDir `"$OutDir`""
$vbsEscaped = $psCmd.Replace('"', '""')
$vbsBody = @(
    'Set shell = CreateObject("WScript.Shell")',
    "rc = shell.Run(`"$vbsEscaped`", 0, True)",
    'WScript.Quit rc'
) -join "`r`n"
[System.IO.File]::WriteAllText($vbsPath, "$vbsBody`r`n", [System.Text.Encoding]::ASCII)

$action = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "//B //NoLogo `"$vbsPath`""
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes($IntervalMinutes) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

if ($Credential) {
    Register-ScheduledTask `
        -TaskName $taskName `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -User $Credential.UserName `
        -Password $Credential.GetNetworkCredential().Password `
        -Force | Out-Null
    Write-Host "Scheduled task '$taskName' registered with password logon (every $IntervalMinutes min)"
} else {
    Register-ScheduledTask `
        -TaskName $taskName `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -Force | Out-Null
    Write-Host "Scheduled task '$taskName' registered (every $IntervalMinutes min)"
    if (-not (Test-HasInteractiveExplorer)) {
        Write-Warning "User '$env:USERNAME' has no active interactive desktop session; InteractiveToken scheduled tasks stay idle (267011). Re-run with -BackgroundLoop or -Credential."
    }
}

Write-Host "Snapshot written to $written"
