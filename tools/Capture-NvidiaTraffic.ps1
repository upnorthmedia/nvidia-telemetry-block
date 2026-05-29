<#
.SYNOPSIS
    Capture NVIDIA network calls with Process Monitor and extract the domains.

.DESCRIPTION
    Runs Procmon headless for a set duration, capturing TCP/UDP connect events,
    then exports to CSV and prints the unique hostnames contacted by NVIDIA
    processes - flagging which ones are NOT yet in data/domains.csv.

    Requires Administrator (Procmon loads a capture driver). Use Run-Capture.bat
    to self-elevate, or run from an elevated PowerShell.

    While it captures, EXERCISE the NVIDIA App: open it, sign in, browse the
    Drivers / Games / Settings tabs, open the overlay (Alt+Z). That provokes the
    telemetry you want to see.

.PARAMETER Seconds
    How long to capture. Default 180 (3 minutes).

.PARAMETER ProcmonPath
    Path to Procmon64.exe. Auto-detected from common locations / PATH if omitted.

.PARAMETER OutDir
    Where to write the .pml/.csv/.txt artifacts. Default: .\capture-output next to this script.

.EXAMPLE
    .\Capture-NvidiaTraffic.ps1 -Seconds 300
#>
[CmdletBinding()]
param(
    [int]$Seconds = 180,
    [string]$ProcmonPath,
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not (Test-Admin)) {
    Write-Warning 'Procmon needs Administrator. Right-click Run-Capture.bat -> Run as administrator.'
    exit 1
}

# --- locate Procmon ---
if (-not $ProcmonPath) {
    $candidates = @(
        "$env:USERPROFILE\Tools\Sysinternals\Procmon64.exe",
        "$env:ProgramFiles\Sysinternals\Procmon64.exe",
        "C:\Sysinternals\Procmon64.exe"
    ) + ((Get-Command Procmon64.exe -ErrorAction SilentlyContinue).Source)
    $ProcmonPath = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
}
if (-not $ProcmonPath) { throw "Procmon64.exe not found. Pass -ProcmonPath, or download Process Monitor from Sysinternals." }

if (-not $OutDir) { $OutDir = Join-Path $PSScriptRoot 'capture-output' }
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
$pml = Join-Path $OutDir "nv-$stamp.pml"
$csv = Join-Path $OutDir "nv-$stamp.csv"
$txt = Join-Path $OutDir "nv-domains-$stamp.txt"

$nvRegex = 'nv|nvidia|geforce'   # process-name match (case-insensitive)

Write-Host "Starting Procmon capture for $Seconds s..." -ForegroundColor Cyan
Write-Host ">> Now USE the NVIDIA App: open it, sign in, click around, open the overlay (Alt+Z)." -ForegroundColor Yellow
& $ProcmonPath /AcceptEula /Quiet /Minimized /BackingFile $pml | Out-Null

$deadline = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 5
    $left = [int]($deadline - (Get-Date)).TotalSeconds
    Write-Host ("  capturing... {0}s left" -f [Math]::Max($left,0)) -ForegroundColor DarkGray
}

Write-Host "Stopping capture..." -ForegroundColor Cyan
& $ProcmonPath /Terminate | Out-Null
Start-Sleep -Seconds 2

Write-Host "Exporting to CSV..." -ForegroundColor Cyan
& $ProcmonPath /OpenLog $pml /SaveAs $csv | Out-Null
# /SaveAs returns immediately; wait for the file to settle.
for ($i=0; $i -lt 30 -and -not (Test-Path $csv); $i++) { Start-Sleep -Seconds 1 }
if (-not (Test-Path $csv)) { throw "Procmon did not produce $csv" }

Write-Host "Parsing network events..." -ForegroundColor Cyan
$rows = Import-Csv $csv
$net = $rows | Where-Object {
    $_.Operation -like 'TCP*' -or $_.Operation -like 'UDP*'
} | Where-Object {
    $_.'Process Name' -match $nvRegex
}

# Procmon Path looks like:  SRC:port -> dest.host.name:port   (or ...:https)
$hosts = foreach ($r in $net) {
    if ($r.Path -match '->\s*(.+?):[^:]+$') {
        $h = $Matches[1].Trim()
        if ($h -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { $h }   # keep hostnames; drop raw IPs
    }
}
$unique = $hosts | Sort-Object -Unique

# Compare against the curated list
$csvPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'data\domains.csv'
$known = if (Test-Path $csvPath) { (Import-Csv $csvPath).domain } else { @() }
$new = $unique | Where-Object { $known -notcontains $_ }

$unique | Set-Content -Path $txt -Encoding ASCII

Write-Host "`n================ RESULTS ================" -ForegroundColor Green
Write-Host "Capture : $pml"
Write-Host "CSV     : $csv"
Write-Host "Domains : $txt"
Write-Host "`nHostnames contacted by NVIDIA processes ($($unique.Count)):" -ForegroundColor Cyan
$unique | ForEach-Object {
    $tag = if ($known -contains $_) { '[known]' } else { '[NEW]  ' }
    Write-Host "  $tag $_"
}
if ($new) {
    Write-Host "`nNEW domains not yet in data/domains.csv ($($new.Count)) - consider adding:" -ForegroundColor Yellow
    $new | ForEach-Object { Write-Host "  $_" }
    Write-Host "After adding rows to data/domains.csv, run: pwsh tools/Generate-Artifacts.ps1" -ForegroundColor Yellow
} else {
    Write-Host "`nNo new domains - the curated list already covers what was observed." -ForegroundColor Green
}
