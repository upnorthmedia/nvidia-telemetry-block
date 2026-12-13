<#
.SYNOPSIS
    Regenerate everything in block\ and docs\domains.md from data\domains.csv.
.DESCRIPTION
    data\domains.csv is the single source of truth. Run this after editing it.
    Use -Check (CI mode) to verify committed artifacts are in sync without writing.
.EXAMPLE
    pwsh tools/Generate-Artifacts.ps1
.EXAMPLE
    pwsh tools/Generate-Artifacts.ps1 -Check
#>
[CmdletBinding()]
param([switch]$Check)

$ErrorActionPreference = 'Stop'
$root  = Split-Path $PSScriptRoot -Parent
$csv   = Join-Path $root 'data\domains.csv'
$rows  = Import-Csv $csv

$markerStart = '# >>> nvidia-telemetry-block'
$markerEnd   = '# <<< nvidia-telemetry-block <<<'

function Get-Tier { param($t) if ($t -eq 'safe') { @('safe') } else { @('safe','aggressive') } }

function Build-Hosts {
    param($tier)
    $rowset = $rows | Where-Object { (Get-Tier $tier) -contains $_.tier }
    $sb = New-Object System.Text.StringBuilder
    $title = $tier.ToUpper()
    [void]$sb.AppendLine("# nvidia-telemetry-block - hosts file ($title tier)")
    if ($tier -eq 'safe') {
        [void]$sb.AppendLine('# Blocks NVIDIA telemetry/analytics only. The NVIDIA App keeps working.')
    } else {
        [void]$sb.AppendLine('# Blocks telemetry/analytics PLUS login, activation, OTA updates and asset CDNs.')
        [void]$sb.AppendLine('# WARNING: this WILL break NVIDIA App sign-in, auto-updates, and some images.')
    }
    [void]$sb.AppendLine('# GENERATED FROM data/domains.csv - do not edit by hand.')
    [void]$sb.AppendLine('#')
    [void]$sb.AppendLine('# How to use (manual): copy the lines between the markers into')
    [void]$sb.AppendLine('#   C:\Windows\System32\drivers\etc\hosts   (Windows, edit as Administrator)')
    [void]$sb.AppendLine('#   /etc/hosts                              (Linux / macOS, edit with sudo)')
    [void]$sb.AppendLine('# then flush DNS:  Windows: ipconfig /flushdns')
    if ($tier -eq 'aggressive') {
        [void]$sb.AppendLine('#')
        [void]$sb.AppendLine('# Note: nvidia.com.edgesuite.net (shared Akamai CDN) is intentionally NOT')
        [void]$sb.AppendLine('# included - blocking it can break unrelated websites. See data/domains.csv.')
    }
    [void]$sb.AppendLine('#')
    [void]$sb.AppendLine("$markerStart (tier=$tier) >>>")
    foreach ($r in $rowset) {
        [void]$sb.AppendLine(('0.0.0.0 {0,-45} # {1} - {2}' -f $r.domain, $r.category, $r.notes))
    }
    [void]$sb.AppendLine($markerEnd)
    $sb.ToString()
}

function Build-Pihole {
    param($tier)
    $rowset = $rows | Where-Object { (Get-Tier $tier) -contains $_.tier }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("# nvidia-telemetry-block - Pi-hole / AdGuard exact-domain list ($($tier.ToUpper()) tier)")
    [void]$sb.AppendLine('# GENERATED FROM data/domains.csv - do not edit by hand.')
    foreach ($r in $rowset) { [void]$sb.AppendLine($r.domain) }
    $sb.ToString()
}

function Build-DomainsDoc {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# Blocked domains')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Generated from [`data/domains.csv`](../data/domains.csv). Do not edit by hand.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('| Domain | Tier | Category | Breaks function? | Notes |')
    [void]$sb.AppendLine('|---|---|---|---|---|')
    # Sort a copy: block lists keep CSV order. Ordinal comparison gives '-' and
    # '.' the same ordering on Windows and on the Linux CI runner.
    $orderedRows = @($rows)
    [Array]::Sort($orderedRows, [Comparison[object]]{
        param($a, $b)
        foreach ($key in 'tier', 'category', 'domain') {
            $order = [string]::CompareOrdinal($a.$key, $b.$key)
            if ($order -ne 0) { return $order }
        }
        return 0
    })
    foreach ($r in $orderedRows) {
        [void]$sb.AppendLine("| ``$($r.domain)`` | $($r.tier) | $($r.category) | $($r.breaks) | $($r.notes) |")
    }
    $sb.ToString()
}

$artifacts = @{
    (Join-Path $root 'block\hosts-safe.txt')        = Build-Hosts  'safe'
    (Join-Path $root 'block\hosts-aggressive.txt')  = Build-Hosts  'aggressive'
    (Join-Path $root 'block\pihole-safe.txt')       = Build-Pihole 'safe'
    (Join-Path $root 'block\pihole-aggressive.txt') = Build-Pihole 'aggressive'
    (Join-Path $root 'docs\domains.md')             = Build-DomainsDoc
}

$norm = { param($s) ($s -replace "`r`n","`n").TrimEnd("`n") }
$drift = @()
foreach ($path in $artifacts.Keys) {
    $new = & $norm $artifacts[$path]
    if ($Check) {
        $cur = if (Test-Path $path) { & $norm (Get-Content $path -Raw) } else { '' }
        if ($cur -ne $new) { $drift += $path }
    } else {
        $dir = Split-Path $path -Parent
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Set-Content -Path $path -Value $new -Encoding ASCII -NoNewline
        Add-Content -Path $path -Value '' -Encoding ASCII   # single trailing newline
        Write-Host "wrote $path"
    }
}

if ($Check) {
    if ($drift) {
        Write-Host "OUT OF SYNC with data/domains.csv:" -ForegroundColor Red
        $drift | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
        Write-Host "Run: pwsh tools/Generate-Artifacts.ps1" -ForegroundColor Yellow
        exit 1
    }
    Write-Host "All artifacts in sync with data/domains.csv." -ForegroundColor Green
}
