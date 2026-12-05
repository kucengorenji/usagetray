<#
.SYNOPSIS
    Capture `agy -p /usage --output-format json` for the current Windows user and write a
    passive shared UsageTray snapshot to %PROGRAMDATA%\UsageTray\snapshots\agy-<profile>.json.
#>
param(
    [string]$Profile = 'agy2',
    [string]$Title = '',
    [string]$Subtitle = $env:USERNAME,
    [string]$OutDir = (Join-Path $env:PROGRAMDATA 'UsageTray\snapshots'),
    [string]$AgyBin = ''
)

$ErrorActionPreference = 'Stop'

$slug = ($Profile.Trim() -replace '[^a-zA-Z0-9_-]', '').ToLowerInvariant()
if (-not $slug) { $slug = 'extra' }
$resolvedTitle = if ($Title.Trim()) { $Title.Trim() } else { $Profile.Trim() }
if (-not $resolvedTitle) { $resolvedTitle = $slug }

function Resolve-AgyBin([string]$Explicit) {
    if ($Explicit -and (Test-Path -LiteralPath $Explicit)) {
        return $Explicit
    }
    $cmd = Get-Command agy -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) {
        return $cmd.Source
    }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'agy\bin\agy.exe'),
        (Join-Path $env:USERPROFILE '.gemini\bin\agy.exe')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }
    return $null
}

function Test-OAuthEndpoint {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect('oauth2.googleapis.com', 443, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne(3000, $false)) {
            return $false
        }
        $client.EndConnect($iar)
        return $true
    } catch {
        return $false
    } finally {
        $client.Dispose()
    }
}

function Extract-FirstJsonObject([string]$Text) {
    $start = $Text.IndexOf('{')
    if ($start -lt 0) { return $null }
    $depth = 0
    $inString = $false
    $escaped = $false
    for ($i = $start; $i -lt $Text.Length; $i++) {
        $ch = $Text[$i]
        if ($inString) {
            if ($escaped) {
                $escaped = $false
            } elseif ($ch -eq '\') {
                $escaped = $true
            } elseif ($ch -eq '"') {
                $inString = $false
            }
            continue
        }
        if ($ch -eq '"') {
            $inString = $true
        } elseif ($ch -eq '{') {
            $depth++
        } elseif ($ch -eq '}') {
            $depth--
            if ($depth -eq 0) {
                return $Text.Substring($start, $i - $start + 1)
            }
        }
    }
    return $null
}

$agy = Resolve-AgyBin $AgyBin
if (-not $agy) {
    [Console]::Error.WriteLine('agy.exe not found')
    exit 1
}

if (-not (Test-OAuthEndpoint)) {
    [Console]::Error.WriteLine('skipped: oauth2.googleapis.com unreachable')
    exit 0
}

$sshTokenFile = Join-Path $env:USERPROFILE '.gemini\antigravity-cli\antigravity-oauth-token'
$hasSshEnv = [bool](
    [Environment]::GetEnvironmentVariable('SSH_CONNECTION', 'Process') -or
    [Environment]::GetEnvironmentVariable('SSH_CLIENT', 'Process') -or
    [Environment]::GetEnvironmentVariable('SSH_TTY', 'Process')
)
$keepSshEnv = $hasSshEnv -and (Test-Path -LiteralPath $sshTokenFile)

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $agy
$psi.Arguments = '-p /usage --output-format json'
$psi.UseShellExecute = $false
$psi.CreateNoWindow = $true
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
$psi.StandardErrorEncoding = [System.Text.UTF8Encoding]::new($false)
$psi.EnvironmentVariables['AGY_CLI_DISABLE_AUTO_UPDATE'] = 'true'
if (-not $keepSshEnv) {
    foreach ($sshVar in 'SSH_CONNECTION', 'SSH_CLIENT', 'SSH_TTY') {
        if ($psi.EnvironmentVariables.ContainsKey($sshVar)) {
            $psi.EnvironmentVariables.Remove($sshVar)
        }
    }
}

$proc = $null
$raw = $null
$exitCode = -1
$needsSignIn = $false
try {
    $proc = [System.Diagnostics.Process]::Start($psi)
    $proc.StandardInput.Close()
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadLineAsync()
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        if ($errTask.IsCompleted) {
            $errLine = $errTask.Result
            if ($null -ne $errLine) {
                $lower = $errLine.ToLowerInvariant()
                if ($lower.Contains('authorization code') -or $lower.Contains('authentication required') -or $lower.Contains('accounts.google.com/o/oauth2/')) {
                    $needsSignIn = $true
                    try { if (-not $proc.HasExited) { $proc.Kill() } } catch {}
                    break
                }
                $errTask = $proc.StandardError.ReadLineAsync()
                continue
            }
        }
        if ($proc.HasExited -and $outTask.IsCompleted -and $errTask.IsCompleted) {
            break
        }
        if ($sw.ElapsedMilliseconds -ge 30000) {
            try { if (-not $proc.HasExited) { $proc.Kill() } } catch {}
            [Console]::Error.WriteLine('agy /usage timed out after 30s')
            exit 1
        }
        Start-Sleep -Milliseconds 50
    }
    if ($needsSignIn) {
        [Console]::Error.WriteLine('Antigravity sign-in required; kept saved usage')
        exit 1
    }
    $proc.WaitForExit(1000) | Out-Null
    $exitCode = $proc.ExitCode
    $raw = $outTask.GetAwaiter().GetResult()
} finally {
    if ($proc) { $proc.Dispose() }
}

if ($exitCode -ne 0 -or -not $raw) {
    [Console]::Error.WriteLine("agy /usage failed (exit $exitCode)")
    exit 1
}

$jsonBody = Extract-FirstJsonObject $raw
if (-not $jsonBody) {
    [Console]::Error.WriteLine('agy printed no JSON')
    exit 1
}

try {
    $usage = $jsonBody | ConvertFrom-Json
} catch {
    [Console]::Error.WriteLine("agy JSON invalid: $_")
    exit 1
}

if ($usage.status -ne 'SUCCESS' -or -not $usage.command -or -not $usage.command.data -or -not $usage.command.data.groups) {
    [Console]::Error.WriteLine("agy /usage incomplete (status: $($usage.status))")
    exit 1
}

$dirExisted = Test-Path -LiteralPath $OutDir
if (-not $dirExisted) {
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
}
# Best-effort: grant BUILTIN\Users (*S-1-5-32-545) read/execute so other Windows accounts can read snapshots.
try {
    & icacls $OutDir /grant '*S-1-5-32-545:(OI)(CI)(RX)' /Q 2>$null | Out-Null
} catch {}

$envelope = [ordered]@{
    schema_version = 1
    provider       = 'antigravity'
    profile        = $slug
    title          = $resolvedTitle
    subtitle       = if ($Subtitle) { $Subtitle.Trim() } else { $null }
    observed_at    = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    usage          = $usage
}

$json = $envelope | ConvertTo-Json -Depth 12
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$dest = Join-Path $OutDir "agy-$slug.json"
$tmp = Join-Path $OutDir ".agy-$slug.json.tmp"

[System.IO.File]::WriteAllText($tmp, $json, $utf8NoBom)
for ($attempt = 0; $attempt -lt 5; $attempt++) {
    try {
        if (Test-Path -LiteralPath $dest) {
            [System.IO.File]::Replace($tmp, $dest, [NullString]::Value)
        } else {
            [System.IO.File]::Move($tmp, $dest)
        }
        break
    } catch [System.IO.IOException] {
        if ($attempt -ge 4) { throw }
        Start-Sleep -Milliseconds 100
    }
}
try {
    & icacls $dest /inheritance:e /Q 2>$null | Out-Null
} catch {}

Write-Output $dest
