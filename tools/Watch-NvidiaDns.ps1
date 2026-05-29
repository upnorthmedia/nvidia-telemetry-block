<#
.SYNOPSIS
    No-admin, no-install live watch of NVIDIA network activity. (Recommended quick tool.)

.DESCRIPTION
    Polls the Windows DNS client cache and live TCP connections owned by NVIDIA
    processes, accumulating every NVIDIA hostname and endpoint IP seen over the run.
    Needs NO administrator rights and NO extra tools - the lightweight alternative
    to the Procmon capture (tools/Capture-NvidiaTraffic.ps1).

    Note: the modern NVIDIA App is Chromium/CEF based and resolves telemetry over
    DNS-over-HTTPS, so many connections appear only as IP addresses (no hostname in
    the OS cache). This script reports those IPs and flags the ones inside NVIDIA's
    own IP range, so you can see DoH traffic the hosts file would miss.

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

$nameRegex   = 'nvidia|geforce|nvgs|omtrdc|commune|nvidiagrid|gfe'
$procRegex   = 'nv|nvidia|geforce'
$nvidiaCidrs = @('72.25.64.0/18')   # ARIN NET-72-25-64-0-1 "NVIDIA-2"

$seenNames = New-Object System.Collections.Generic.HashSet[string]
$seenConns = New-Object System.Collections.Generic.HashSet[string]
$seenIps   = New-Object System.Collections.Generic.HashSet[string]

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
            $proc  = (Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).ProcessName
            $key   = "$proc|${raddr}:$rport"
            if ($seenConns.Add($key)) {
                [void]$seenIps.Add($raddr)
                # try to name the remote IP (DNS cache first, then reverse lookup)
                $name = (Get-DnsClientCache -ErrorAction SilentlyContinue | Where-Object { $_.Data -eq $raddr } | Select-Object -First 1).Entry
                if (-not $name) { try { $name = [System.Net.Dns]::GetHostEntry($raddr).HostName } catch { $name = '' } }
                $own = if (Test-InCidr -Ip $raddr -Cidrs $nvidiaCidrs) { '*NVIDIA-IP*' } else { '' }
                Write-Host ("  [conn] {0,-14} -> {1}:{2}  {3} {4}" -f $proc, $raddr, $rport, $name, $own) -ForegroundColor Cyan
            }
        }

    Start-Sleep -Seconds $IntervalSeconds
}

Write-Host "`n================ SUMMARY ================" -ForegroundColor Green
Write-Host "NVIDIA hostnames resolved via OS DNS ($($seenNames.Count)):" -ForegroundColor Cyan
if ($seenNames.Count) { ($seenNames | Sort-Object) | ForEach-Object { Write-Host "  $_" } }
else { Write-Host "  (none - the App likely used DNS-over-HTTPS; see IPs below)" -ForegroundColor DarkGray }

Write-Host "`nEndpoint IPs contacted by NVIDIA processes ($($seenIps.Count)):" -ForegroundColor Cyan
($seenIps | Sort-Object) | ForEach-Object {
    $tag = if (Test-InCidr -Ip $_ -Cidrs $nvidiaCidrs) { '[NVIDIA-owned]' } else { '[other/CDN]   ' }
    Write-Host "  $tag $_"
}

Write-Host "`nDistinct NVIDIA process -> endpoint connections:" -ForegroundColor Cyan
($seenConns | Sort-Object) | ForEach-Object { Write-Host "  $_" }

# Flag anything not in the curated list
$csvPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'data\domains.csv'
if (Test-Path $csvPath) {
    $known = (Import-Csv $csvPath).domain
    $new = $seenNames | Where-Object { $known -notcontains $_ }
    if ($new) {
        Write-Host "`nNEW names not in data/domains.csv (verify before adding):" -ForegroundColor Yellow
        $new | ForEach-Object { Write-Host "  $_" }
    } else {
        Write-Host "`nAll observed names are already in data/domains.csv." -ForegroundColor Green
    }
}
if ($seenIps | Where-Object { Test-InCidr -Ip $_ -Cidrs $nvidiaCidrs }) {
    Write-Host "`nNVIDIA-owned IPs were contacted directly (DoH bypasses the hosts file)." -ForegroundColor Yellow
    Write-Host "To block those, run:" -ForegroundColor Yellow
    Write-Host "  scripts\Block-NvidiaTelemetry.ps1 -Tier aggressive -BlockNvidiaIpRange" -ForegroundColor Yellow
}
