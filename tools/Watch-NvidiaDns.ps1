<#
.SYNOPSIS
    No-admin, no-install live watch of NVIDIA network activity.

.DESCRIPTION
    Polls the Windows DNS client cache and live TCP connections owned by NVIDIA
    processes, accumulating every NVIDIA hostname/endpoint seen over the run.
    Needs NO administrator rights and NO extra tools - a lightweight alternative
    to the Procmon capture (tools/Capture-NvidiaTraffic.ps1).

    While it runs, EXERCISE the NVIDIA App (open it, sign in, browse tabs, open
    the overlay) to provoke telemetry.

.PARAMETER Seconds
    Total time to watch. Default 240 (4 minutes).

.PARAMETER IntervalSeconds
    Poll interval. Default 5.

.EXAMPLE
    .\Watch-NvidiaDns.ps1 -Seconds 300
#>
[CmdletBinding()]
param(
    [int]$Seconds = 240,
    [int]$IntervalSeconds = 5
)

$nameRegex = 'nvidia|geforce|nvgs|omtrdc|commune|nvidiagrid|gfe'
$procRegex = 'nv|nvidia|geforce'

$seenNames = New-Object System.Collections.Generic.HashSet[string]
$seenConns = New-Object System.Collections.Generic.HashSet[string]

Write-Host "Watching NVIDIA network activity for $Seconds s (poll every $IntervalSeconds s)..." -ForegroundColor Cyan
Write-Host ">> Use the NVIDIA App now: open it, sign in, click around, open overlay (Alt+Z)." -ForegroundColor Yellow

$deadline = (Get-Date).AddSeconds($Seconds)
while ((Get-Date) -lt $deadline) {
    # 1) DNS cache entries for NVIDIA names
    Get-DnsClientCache -ErrorAction SilentlyContinue |
        Where-Object { $_.Entry -match $nameRegex } |
        ForEach-Object {
            if ($seenNames.Add($_.Entry.ToLower())) {
                Write-Host ("  [dns]  {0}  -> {1}" -f $_.Entry, $_.Data) -ForegroundColor Green
            }
        }

    # 2) Live outbound connections owned by NVIDIA processes
    $nvIds = (Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match $procRegex }).Id
    Get-NetTCPConnection -ErrorAction SilentlyContinue |
        Where-Object { $nvIds -contains $_.OwningProcess -and $_.RemoteAddress -notin '127.0.0.1','::1','0.0.0.0','::' } |
        ForEach-Object {
            $raddr = $_.RemoteAddress; $rport = $_.RemotePort
            $proc = (Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).ProcessName
            $key  = "$proc|${raddr}:$rport"
            if ($seenConns.Add($key)) {
                # try to name the remote IP (DNS cache first, then reverse lookup)
                $name = (Get-DnsClientCache -ErrorAction SilentlyContinue | Where-Object { $_.Data -eq $raddr } | Select-Object -First 1).Entry
                if (-not $name) { try { $name = [System.Net.Dns]::GetHostEntry($raddr).HostName } catch { $name = '' } }
                Write-Host ("  [conn] {0,-14} -> {1}:{2}  {3}" -f $proc, $raddr, $rport, $name) -ForegroundColor Cyan
            }
        }

    Start-Sleep -Seconds $IntervalSeconds
}

Write-Host "`n================ SUMMARY ================" -ForegroundColor Green
Write-Host "NVIDIA hostnames resolved (DNS cache):" -ForegroundColor Cyan
($seenNames | Sort-Object) | ForEach-Object { Write-Host "  $_" }
Write-Host "`nDistinct NVIDIA process -> endpoint connections:" -ForegroundColor Cyan
($seenConns | Sort-Object) | ForEach-Object { Write-Host "  $_" }

# Flag anything not in the curated list
$csvPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'data\domains.csv'
if (Test-Path $csvPath) {
    $known = (Import-Csv $csvPath).domain
    $new = $seenNames | Where-Object { $known -notcontains $_ }
    if ($new) {
        Write-Host "`nNEW names not in data/domains.csv:" -ForegroundColor Yellow
        $new | Sort-Object | ForEach-Object { Write-Host "  $_" }
    } else {
        Write-Host "`nAll observed names are already in data/domains.csv." -ForegroundColor Green
    }
}
