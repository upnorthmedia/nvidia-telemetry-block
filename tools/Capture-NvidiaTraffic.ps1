<#
.SYNOPSIS
    Capture NVIDIA network calls with Process Monitor and extract the endpoints.

.DESCRIPTION
    Runs Procmon headless for a bounded duration (auto-stops via /Runtime),
    exports to CSV, and prints the unique hostnames AND IPs contacted by NVIDIA
    processes - flagging which are NOT yet in data/domains.csv and which fall in
    NVIDIA's own IP range.

    IMPORTANT - read this first:
      * Procmon captures EVERYTHING system-wide (it has no built-in process
        pre-filter from the command line). A long capture produces a huge .pml
        whose CSV export is very slow. Keep captures SHORT (60-120s) and busy.
      * The modern NVIDIA App is Chromium/CEF based and resolves telemetry over
        DNS-over-HTTPS, so many connections show only as IP addresses (no
        hostname). That's expected - this script reports those IPs too.
      * For the quick, no-admin, no-install alternative, use Watch-NvidiaDns.ps1.

    Requires Administrator (Procmon loads a capture driver). Use Run-Capture.bat
    to self-elevate, or run from an elevated PowerShell.

    While it captures, EXERCISE the NVIDIA App: open it, sign in, browse the
    Drivers / Games / Settings tabs, open the overlay (Alt+Z).

.PARAMETER Seconds
    How long to capture. Default 90. Keep it short - the export time and .pml
    size grow with this.

.PARAMETER ExportTimeoutSeconds
    Max time to wait for the CSV export before giving up (the capture is unfiltered,
    so a long capture can take minutes to export). Default 180.

.PARAMETER ProcmonPath
    Path to Procmon64.exe. Auto-detected from common locations / PATH if omitted.

.PARAMETER OutDir
    Where to write the .pml/.csv/.txt artifacts. Default: .\capture-output next to this script.

.PARAMETER KeepPml
    Keep the (potentially large) raw .pml capture. By default it is deleted after export.

.EXAMPLE
    .\Capture-NvidiaTraffic.ps1 -Seconds 90
#>
[CmdletBinding()]
param(
    [int]$Seconds = 90,
    [int]$ExportTimeoutSeconds = 180,
    [string]$ProcmonPath,
    [string]$OutDir,
    [switch]$KeepPml
)

$ErrorActionPreference = 'Stop'

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}
if (-not (Test-Admin)) {
    Write-Warning 'Procmon needs Administrator. Right-click Run-Capture.bat -> Run as administrator.'
    Write-Warning 'Or use the no-admin alternative:  pwsh tools/Watch-NvidiaDns.ps1'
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
$txt = Join-Path $OutDir "nv-endpoints-$stamp.txt"

$nvRegex      = 'nv|nvidia|geforce'   # process-name match (case-insensitive)
$nvidiaCidrs  = @('72.25.64.0/18')    # ARIN NET-72-25-64-0-1 "NVIDIA-2"

# Make sure no stale Procmon is still capturing from a previous aborted run.
& $ProcmonPath /Terminate 2>$null | Out-Null
Start-Sleep -Seconds 1

Write-Host "Starting Procmon capture for $Seconds s (auto-stops)..." -ForegroundColor Cyan
Write-Host ">> Now USE the NVIDIA App: open it, sign in, click around, open the overlay (Alt+Z)." -ForegroundColor Yellow
# /Runtime auto-terminates the capture after N seconds - more reliable than a manual stop.
& $ProcmonPath /AcceptEula /Quiet /Minimized /BackingFile $pml /Runtime $Seconds | Out-Null

# Wait out the capture window with a countdown, then make sure it has stopped.
$deadline = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 5
    $left = [int]($deadline - (Get-Date)).TotalSeconds
    Write-Host ("  capturing... {0}s left" -f [Math]::Max($left,0)) -ForegroundColor DarkGray
}
& $ProcmonPath /Terminate 2>$null | Out-Null   # belt-and-suspenders in case /Runtime is unsupported
Start-Sleep -Seconds 2

if (Test-Path $pml) {
    $sizeMB = [math]::Round((Get-Item $pml).Length / 1MB, 1)
    Write-Host "Captured $sizeMB MB. Exporting to CSV (this can take a while for large captures)..." -ForegroundColor Cyan
} else {
    throw "No capture file was produced ($pml). Procmon may have failed to start."
}

# Export to CSV in a background job so a slow/huge export can't hang the script.
$job = Start-Job -ScriptBlock {
    param($pm, $pmlPath, $csvPath)
    & $pm /OpenLog $pmlPath /SaveAs $csvPath 2>$null | Out-Null
} -ArgumentList $ProcmonPath, $pml, $csv

$exportOk = $false
if (Wait-Job $job -Timeout $ExportTimeoutSeconds) {
    Receive-Job $job | Out-Null
    # /SaveAs can return before the file finishes flushing.
    for ($i=0; $i -lt 30 -and -not (Test-Path $csv); $i++) { Start-Sleep -Seconds 1 }
    $exportOk = Test-Path $csv
}
Remove-Job $job -Force -ErrorAction SilentlyContinue

if (-not $exportOk) {
    & $ProcmonPath /Terminate 2>$null | Out-Null   # kill the lingering export instance
    Write-Warning "CSV export did not finish within $ExportTimeoutSeconds s - the capture was too large."
    Write-Warning "Tip: re-run with a shorter -Seconds (e.g. 45), or use the no-admin watcher:"
    Write-Warning "     pwsh tools/Watch-NvidiaDns.ps1"
    if (-not $KeepPml -and (Test-Path $pml)) { Remove-Item $pml -Force -ErrorAction SilentlyContinue }
    exit 1
}

Write-Host "Parsing network events (this can take a while for large captures)..." -ForegroundColor Cyan
# Procmon writes its CSV as UTF-16. Import-Csv auto-detects the BOM, but we read
# line counts defensively below in case the export format changes.
$rows = Import-Csv $csv
$netAll = $rows | Where-Object { $_.Operation -like 'TCP*' -or $_.Operation -like 'UDP*' }
$net    = $netAll | Where-Object { $_.'Process Name' -match $nvRegex }

# Guard: if Procmon captured no network events at all, the Network event class was
# not enabled for this run. There is no CLI flag for it - it must be toggled in the
# Procmon UI. Tell the user clearly instead of silently reporting "no domains".
if (-not $netAll) {
    Write-Warning "This capture contains NO network events ($($rows.Count) total events captured)."
    Write-Warning "Procmon's Network event class was not enabled for this run, and it cannot be"
    Write-Warning "enabled from the command line. Either:"
    Write-Warning "  1) RECOMMENDED - use the no-admin watcher, which captures network directly:"
    Write-Warning "        pwsh tools/Watch-NvidiaDns.ps1 -Seconds 240"
    Write-Warning "  2) Or in Procmon: click the toolbar globe icon ('Show Network Activity') so it"
    Write-Warning "     stays enabled, then re-run this script."
    if (-not $KeepPml -and (Test-Path $pml)) { Remove-Item $pml -Force -ErrorAction SilentlyContinue }
    exit 1
}

# Procmon Path looks like:  SRC:port -> dest.host.name:port   (or ...:https)
$names = New-Object System.Collections.Generic.List[string]
$ips   = New-Object System.Collections.Generic.List[string]
foreach ($r in $net) {
    if ($r.Path -match '->\s*(.+?):[^:]+$') {
        $endpoint = $Matches[1].Trim()
        if ($endpoint -match '^\d{1,3}(\.\d{1,3}){3}$') { $ips.Add($endpoint) }
        else { $names.Add($endpoint.ToLower()) }
    }
}
$uniqueNames = $names | Sort-Object -Unique
$uniqueIps   = $ips   | Sort-Object -Unique

# helper: is an IPv4 inside any of the NVIDIA CIDRs?
# NOTE: builds the mask via arithmetic, not -shl. On uint32, `[uint32]::MaxValue
# -shl n` returns 0xFFFFFFFF in Windows PowerShell (wrong), which would match
# every address. `4294967296 - 2^(32-bits)` gives the correct mask.
function Test-InCidr {
    param([string]$Ip, [string[]]$Cidrs)
    $ipAddr = $null
    if (-not [System.Net.IPAddress]::TryParse($Ip, [ref]$ipAddr)) { return $false }
    if ($ipAddr.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { return $false }  # IPv4 only
    $b = $ipAddr.GetAddressBytes()
    $ipNum = ([uint32]$b[0]*16777216) + ([uint32]$b[1]*65536) + ([uint32]$b[2]*256) + [uint32]$b[3]
    foreach ($c in $Cidrs) {
        $parts = $c -split '/'; $bits = [int]$parts[1]
        if ($bits -le 0) { return $true }
        $nb = [System.Net.IPAddress]::Parse($parts[0]).GetAddressBytes()
        $netNum = ([uint32]$nb[0]*16777216) + ([uint32]$nb[1]*65536) + ([uint32]$nb[2]*256) + [uint32]$nb[3]
        $mask = [uint32](4294967296 - [math]::Pow(2, 32 - $bits))
        if (($ipNum -band $mask) -eq ($netNum -band $mask)) { return $true }
    }
    return $false
}

# Compare hostnames against the curated list
$csvPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'data\domains.csv'
$known = if (Test-Path $csvPath) { (Import-Csv $csvPath).domain } else { @() }
$newNames = $uniqueNames | Where-Object { $known -notcontains $_ }

# Write a combined endpoints report
$report = New-Object System.Collections.Generic.List[string]
$report.Add("# NVIDIA endpoints observed $stamp")
$report.Add("## hostnames"); $uniqueNames | ForEach-Object { $report.Add($_) }
$report.Add("## ips");       $uniqueIps   | ForEach-Object { $report.Add($_) }
$report | Set-Content -Path $txt -Encoding ASCII

Write-Host "`n================ RESULTS ================" -ForegroundColor Green
Write-Host "CSV       : $csv"
Write-Host "Endpoints : $txt"

Write-Host "`nHostnames contacted by NVIDIA processes ($($uniqueNames.Count)):" -ForegroundColor Cyan
if ($uniqueNames) {
    $uniqueNames | ForEach-Object {
        $tag = if ($known -contains $_) { '[known]' } else { '[NEW]  ' }
        Write-Host "  $tag $_"
    }
} else {
    Write-Host "  (none - the App likely used DNS-over-HTTPS; see IPs below)" -ForegroundColor DarkGray
}

Write-Host "`nIP endpoints contacted by NVIDIA processes ($($uniqueIps.Count)):" -ForegroundColor Cyan
$uniqueIps | ForEach-Object {
    $tag = if (Test-InCidr -Ip $_ -Cidrs $nvidiaCidrs) { '[NVIDIA-owned]' } else { '[other/CDN]   ' }
    Write-Host "  $tag $_"
}

if ($newNames) {
    Write-Host "`nNEW hostnames not in data/domains.csv ($($newNames.Count)) - consider adding (verify first!):" -ForegroundColor Yellow
    $newNames | ForEach-Object { Write-Host "  $_" }
    Write-Host "After adding verified rows to data/domains.csv, run: pwsh tools/Generate-Artifacts.ps1" -ForegroundColor Yellow
} else {
    Write-Host "`nNo new hostnames - the curated list already covers what was observed by name." -ForegroundColor Green
}
if ($uniqueIps | Where-Object { Test-InCidr -Ip $_ -Cidrs $nvidiaCidrs }) {
    Write-Host "`nNVIDIA-owned IPs were contacted directly (DoH). To block those, run:" -ForegroundColor Yellow
    Write-Host "  scripts\Block-NvidiaTelemetry.ps1 -Tier aggressive -BlockNvidiaIpRange" -ForegroundColor Yellow
}

if (-not $KeepPml -and (Test-Path $pml)) { Remove-Item $pml -Force -ErrorAction SilentlyContinue }
