#requires -version 5.1
[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$scriptPath = Join-Path $repoRoot 'EnvironmentRepair.ps1'
$batchPath = Join-Path $repoRoot ([string]([char]0x73AF) + [char]0x5883 + [char]0x53D8 + [char]0x91CF + [char]0x4FEE + [char]0x590D + [char]0x5DE5 + [char]0x5177 + '.bat')
$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Get-PersistentEnvironmentSnapshot {
    $snapshot = [ordered]@{}
    foreach ($target in @([EnvironmentVariableTarget]::Machine, [EnvironmentVariableTarget]::User)) {
        $table = [Environment]::GetEnvironmentVariables($target)
        $entries = @()
        foreach ($key in @($table.Keys | Sort-Object)) {
            $entries += ('{0}={1}' -f [string]$key, [string]$table[$key])
        }
        $snapshot[$target.ToString()] = $entries
    }
    return ($snapshot | ConvertTo-Json -Compress)
}

if (-not (Test-Path -LiteralPath $scriptPath -PathType Leaf)) { throw 'EnvironmentRepair.ps1 is missing.' }
if (-not (Test-Path -LiteralPath $batchPath -PathType Leaf)) { throw 'The BAT launcher is missing.' }

$scriptBytes = [IO.File]::ReadAllBytes($scriptPath)
if ($scriptBytes.Length -lt 3 -or $scriptBytes[0] -ne 0xEF -or $scriptBytes[1] -ne 0xBB -or $scriptBytes[2] -ne 0xBF) {
    throw 'EnvironmentRepair.ps1 must keep its UTF-8 BOM for Windows PowerShell 5.1.'
}

$batchBytes = [IO.File]::ReadAllBytes($batchPath)
for ($i = 0; $i -lt $batchBytes.Length; $i++) {
    if ($batchBytes[$i] -eq 0x0A -and ($i -eq 0 -or $batchBytes[$i - 1] -ne 0x0D)) {
        throw 'The BAT launcher contains a bare LF; CRLF is required by cmd.exe.'
    }
}

$tokens = $null
$parseErrors = $null
[void][Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count -gt 0) {
    throw ('PowerShell parser errors: ' + (($parseErrors | ForEach-Object { $_.ToString() }) -join ' | '))
}

$before = Get-PersistentEnvironmentSnapshot
try {
    & $windowsPowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $scriptPath -Mode SelfTest
    if ($LASTEXITCODE -ne 0) { throw "SelfTest failed with exit code $LASTEXITCODE." }

    $scanOutput = & $windowsPowerShell -NoLogo -NoProfile -ExecutionPolicy Bypass -File $scriptPath -Mode Scan 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "Read-only scan failed with exit code $LASTEXITCODE.`n$scanOutput" }
}
finally {
    foreach ($folder in @('logs', 'backups')) {
        $path = Join-Path $repoRoot $folder
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Recurse -Force }
    }
}

$after = Get-PersistentEnvironmentSnapshot
if ($before -cne $after) { throw 'Persistent environment variables changed during tests.' }

Write-Host 'All validation checks passed. Persistent environment variables are unchanged.' -ForegroundColor Green

