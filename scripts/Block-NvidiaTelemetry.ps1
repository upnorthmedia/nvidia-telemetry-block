<#
.SYNOPSIS
    Block NVIDIA telemetry on Windows (hosts file + firewall + disable-at-source).

.DESCRIPTION
    Reads the curated domain list from ..\data\domains.csv and applies up to three
    layers of blocking. Every change is tagged with a recognizable marker so it can
    be reversed cleanly with -Unblock (or Unblock-NvidiaTelemetry.ps1).

    Layers:
      Hosts        - sinkhole telemetry domains to 0.0.0.0 in the Windows hosts file.
      Firewall     - outbound block rules on NVIDIA telemetry executables (defeats
                     DNS-over-HTTPS and hard-coded IPs that the hosts file misses).
      DisableTasks - disable NVIDIA-owned telemetry scheduled tasks (and, in
                     aggressive mode, the auto-update task). Never touches Windows tasks.

    Tiers:
      safe         - telemetry / analytics only. The NVIDIA App keeps working.
      aggressive   - also blocks login, activation, OTA updates and asset CDNs.
                     This WILL break sign-in, auto-updates and some images.

.PARAMETER Tier
    'safe' or 'aggressive'. If omitted (and -Status/-Unblock not used) an interactive
    menu is shown.

.PARAMETER Methods
    Any of Hosts, Firewall, DisableTasks. Default: all three.

.PARAMETER Unblock
    Reverse every change this tool made (all tiers, all layers).

.PARAMETER Status
    Show what is currently applied and exit.

.PARAMETER EnableIFEO
    Also apply the Image-File-Execution-Options "debugger -> taskkill" trick to
    NvTelemetryContainer.exe (survives some driver updates). Off by default.

.PARAMETER BlockNvidiaIpRange
    Also add an outbound firewall rule blocking NVIDIA's own IP range (72.25.64.0/18).
    The NVIDIA App resolves telemetry over DNS-over-HTTPS, which bypasses the hosts
    file - blocking by IP defeats that. Broad: the /20 may also serve login/downloads,
    so this is opt-in. Removed by -Unblock like every other rule.

.PARAMETER DryRun
    Show what would change without changing anything.

.PARAMETER NoPrompt
    Don't pause/prompt; for unattended use.

.EXAMPLE
    .\Block-NvidiaTelemetry.ps1 -Tier safe

.EXAMPLE
    .\Block-NvidiaTelemetry.ps1 -Unblock
#>
[CmdletBinding()]
param(
    [ValidateSet('safe','aggressive')]
    [string]$Tier,

    [ValidateSet('Hosts','Firewall','DisableTasks')]
    [string[]]$Methods = @('Hosts','Firewall','DisableTasks'),

    [switch]$Unblock,
    [switch]$Status,
    [switch]$EnableIFEO,
    [switch]$BlockNvidiaIpRange,
    [switch]$DryRun,
    [switch]$NoPrompt
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------
$Script:HostsPath   = Join-Path $env:WINDIR 'System32\drivers\etc\hosts'
$Script:MarkerStart = '# >>> nvidia-telemetry-block'           # prefix; full line carries the tier
$Script:MarkerEnd   = '# <<< nvidia-telemetry-block <<<'
$Script:FwPrefix    = 'NvTelemetryBlock_'
$Script:CsvPath     = Join-Path (Split-Path $PSScriptRoot -Parent) 'data\domains.csv'
$Script:IfeoRoot    = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options'

# NVIDIA executables we may target with the firewall, by tier.
$Script:TelemetryExeNames  = @('NvTelemetryContainer.exe')                          # telemetry-specific
$Script:ContainerExeNames  = @('nvcontainer.exe','NVDisplay.Container.exe')         # host telemetry plugins (aggressive)
$Script:NvSearchRoots      = @(
    "$env:ProgramFiles\NVIDIA Corporation",
    "${env:ProgramFiles(x86)}\NVIDIA Corporation",
    "$env:ProgramData\NVIDIA Corporation"
) | Where-Object { $_ -and (Test-Path $_) }

# NVIDIA-owned IP range (ARIN NET-72-25-64-0-1 "NVIDIA-2", 72.25.64.0/18 =
# 72.25.64.0 - 72.25.127.255). The NVIDIA App resolves telemetry hosts
# (e.g. events.gfe.nvidia.com -> 72.25.64.32) over DNS-over-HTTPS, which bypasses
# the hosts file. Blocking this range by IP defeats DoH. OPT-IN only
# (-BlockNvidiaIpRange) because the /18 may also serve login/downloads.
$Script:NvidiaIpRanges = @('72.25.64.0/18')

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Write-Step  { param($m) Write-Host "  $m" -ForegroundColor Gray }
function Write-Ok    { param($m) Write-Host "  [ok] $m" -ForegroundColor Green }
function Write-Warn2 { param($m) Write-Host "  [!]  $m" -ForegroundColor Yellow }
function Write-Head  { param($m) Write-Host "`n$m" -ForegroundColor Cyan }

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator)
}

# The hosts file is occasionally held open by another process (Defender real-time
# scan, the DNS Client service, an open editor), causing an intermittent
# "being used by another process" IOException. Retry a few times with a short
# backoff instead of failing the whole revert/apply on a transient lock.
function Invoke-WithRetry {
    param(
        [Parameter(Mandatory)] [scriptblock]$Action,
        [string]$What   = 'file operation',
        [int]$Retries   = 6,
        [int]$DelayMs   = 400
    )
    for ($attempt = 1; ; $attempt++) {
        try { & $Action; return }
        catch [System.IO.IOException] {
            if ($attempt -ge $Retries) {
                throw "Gave up on $What after $Retries attempts - the hosts file is locked by " +
                      "another process. Close any editor with hosts open, pause antivirus, and retry. " +
                      "($($_.Exception.Message))"
            }
            Write-Warn2 "$What locked (attempt $attempt/$Retries) - retrying in $($DelayMs)ms..."
            Start-Sleep -Milliseconds $DelayMs
        }
    }
}

function Get-Domains {
    param([ValidateSet('safe','aggressive')] [string]$ForTier)
    if (-not (Test-Path $Script:CsvPath)) { throw "Cannot find domain list: $Script:CsvPath" }
    $rows = Import-Csv $Script:CsvPath
    $wanted = if ($ForTier -eq 'safe') { @('safe') } else { @('safe','aggressive') }
    $rows | Where-Object { $wanted -contains $_.tier }   # 'optional' is never auto-applied
}

function Find-NvExes {
    param([string[]]$Names)
    # NOTE: do NOT use Get-ChildItem -Filter here. On Windows -Filter also matches
    # 8.3 short names, so "NvTelemetryContainer.exe" spuriously matches nvcontainer.exe,
    # "NVIDIA App.exe", etc. We recurse once and match the long file name exactly.
    $found = @()
    foreach ($root in $Script:NvSearchRoots) {
        $found += Get-ChildItem -Path $root -Recurse -File -ErrorAction SilentlyContinue |
                  Where-Object { $Names -contains $_.Name } |
                  # Skip update-cache / staging copies - those are never executed from there.
                  Where-Object { $_.FullName -notmatch 'UpdateFramework|ota-artifacts|\\Installer2\\|\\Temp\\' } |
                  Select-Object -ExpandProperty FullName
    }
    $found | Sort-Object -Unique
}

# ---------------------------------------------------------------------------
# Layer 1: hosts file
# ---------------------------------------------------------------------------
function Remove-HostsBlock {
    if (-not (Test-Path $Script:HostsPath)) { return }
    $lines = Get-Content $Script:HostsPath
    $out = New-Object System.Collections.Generic.List[string]
    $inBlock = $false
    foreach ($line in $lines) {
        if ($line -like "$($Script:MarkerStart)*") { $inBlock = $true; continue }
        if ($inBlock -and $line.Trim() -eq $Script:MarkerEnd) { $inBlock = $false; continue }
        if (-not $inBlock) { $out.Add($line) }
    }
    # trim a trailing blank line we may have introduced
    while ($out.Count -gt 0 -and $out[$out.Count-1].Trim() -eq '') { $out.RemoveAt($out.Count-1) }
    if (-not $DryRun) {
        Invoke-WithRetry -What 'writing hosts file' -Action {
            Set-Content -Path $Script:HostsPath -Value $out -Encoding ASCII
        }
    }
}

function Apply-Hosts {
    param([string]$ForTier)
    Write-Head 'Hosts file'
    $domains = Get-Domains -ForTier $ForTier
    if (-not $DryRun) {
        $stamp  = (Get-Date).ToString('yyyyMMdd-HHmmss')
        $backup = "$($Script:HostsPath).bak.$stamp"
        Invoke-WithRetry -What 'backing up hosts file' -Action {
            Copy-Item $Script:HostsPath $backup -Force
        }
        Write-Step "Backed up hosts -> $backup"
    }
    Remove-HostsBlock   # idempotent: clear any previous block first

    $block = New-Object System.Collections.Generic.List[string]
    $block.Add('')
    $block.Add("$($Script:MarkerStart) (tier=$ForTier) >>>")
    foreach ($d in $domains) {
        $block.Add(('0.0.0.0 {0,-45} # {1} - {2}' -f $d.domain, $d.category, $d.notes))
    }
    $block.Add($Script:MarkerEnd)

    if ($DryRun) {
        Write-Step "[dry-run] would add $($domains.Count) entries:"
        $domains | ForEach-Object { Write-Step "  0.0.0.0 $($_.domain)" }
    } else {
        Invoke-WithRetry -What 'writing hosts file' -Action {
            Add-Content -Path $Script:HostsPath -Value $block -Encoding ASCII
        }
        ipconfig /flushdns | Out-Null
        Write-Ok "Sinkholed $($domains.Count) domains (tier=$ForTier) and flushed DNS."
    }
}

# ---------------------------------------------------------------------------
# Layer 2: Windows Firewall (block by executable)
# ---------------------------------------------------------------------------
function Remove-Firewall {
    param([switch]$Quiet)
    if (-not $Quiet) { Write-Head 'Firewall rules' }
    $rules = Get-NetFirewallRule -DisplayName "$($Script:FwPrefix)*" -ErrorAction SilentlyContinue
    if (-not $rules) { if (-not $Quiet) { Write-Step 'No nvidia-telemetry-block firewall rules present.' }; return }
    if ($DryRun) { Write-Step "[dry-run] would remove $($rules.Count) firewall rule(s)."; return }
    $rules | Remove-NetFirewallRule
    Write-Ok "Removed $($rules.Count) firewall rule(s)."
}

function Apply-Firewall {
    param([string]$ForTier)
    Write-Head 'Firewall rules'
    Remove-Firewall -Quiet   # idempotent

    # --- block by executable ---
    $targets = @()
    $targets += Find-NvExes -Names $Script:TelemetryExeNames
    if ($ForTier -eq 'aggressive') { $targets += Find-NvExes -Names $Script:ContainerExeNames }
    $targets = $targets | Sort-Object -Unique

    if (-not $targets) {
        Write-Warn2 'No standalone NVIDIA telemetry executable found (modern NVIDIA App runs'
        Write-Warn2 'telemetry as a plugin inside nvcontainer.exe). The hosts layer covers this.'
        if ($ForTier -eq 'safe') {
            Write-Warn2 'Safe tier deliberately does NOT firewall nvcontainer.exe (it carries'
            Write-Warn2 'legitimate functions). Use the aggressive tier to block it.'
        }
    }
    foreach ($exe in $targets) {
        $name = "$($Script:FwPrefix)$(Split-Path $exe -Leaf)"
        if ($DryRun) { Write-Step "[dry-run] would block outbound: $exe"; continue }
        New-NetFirewallRule -DisplayName $name -Direction Outbound -Action Block `
            -Program $exe -Profile Any -Enabled True `
            -Description 'nvidia-telemetry-block: outbound block on NVIDIA telemetry executable' | Out-Null
        Write-Ok "Blocked outbound: $exe"
    }

    # --- block by IP range (defeats DNS-over-HTTPS) ---
    # The NVIDIA App resolves telemetry over DoH, so the hosts file never sees it.
    # Blocking NVIDIA's own IP range by address stops that traffic regardless of DNS.
    # Opt-in only: the /20 may also serve login/downloads, so we don't apply it by default.
    if ($BlockNvidiaIpRange) {
        $name = "$($Script:FwPrefix)IpRange"
        if ($DryRun) {
            Write-Step "[dry-run] would block outbound to NVIDIA IP range(s): $($Script:NvidiaIpRanges -join ', ')"
        } else {
            New-NetFirewallRule -DisplayName $name -Direction Outbound -Action Block `
                -RemoteAddress $Script:NvidiaIpRanges -Profile Any -Enabled True `
                -Description 'nvidia-telemetry-block: outbound block on NVIDIA-owned IP range (defeats DoH)' | Out-Null
            Write-Ok "Blocked outbound to NVIDIA IP range(s): $($Script:NvidiaIpRanges -join ', ')"
            Write-Warn2 'IP-range block is broad - if NVIDIA App sign-in or downloads break, re-run with -Unblock.'
        }
    } elseif ($ForTier -eq 'aggressive') {
        Write-Step "Tip: add -BlockNvidiaIpRange to also block NVIDIA's IP range $($Script:NvidiaIpRanges -join ', ') (defeats DoH)."
    }
}

# ---------------------------------------------------------------------------
# Layer 3: disable-at-source (NVIDIA-owned scheduled tasks + optional IFEO)
# ---------------------------------------------------------------------------
function Get-NvTelemetryTasks {
    param([string]$ForTier)
    # ONLY NVIDIA-owned tasks. Match the NVIDIA task folder or legacy NvTm* names.
    # Never match \Microsoft\Windows\* (e.g. SustainabilityTelemetry, PolicyConverter).
    $nv = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
        $_.TaskPath -like '\NVIDIA*' -or $_.TaskName -like 'NvTm*'
    }
    # In aggressive mode also stop the NVIDIA auto-update task (aligns with blocking OTA).
    $match = $nv | Where-Object {
        ($_.TaskName -like 'NvTm*' -or $_.TaskName -match 'Telemetry') -or
        ($ForTier -eq 'aggressive' -and ($_.TaskName -like '*SelfUpdate*' -or $_.TaskName -like '*Update*'))
    }
    $match | Sort-Object { "$($_.TaskPath)$($_.TaskName)" } -Unique
}

function Set-NvTasks {
    param([string]$ForTier, [ValidateSet('Disable','Enable')] [string]$Action)
    Write-Head 'NVIDIA scheduled tasks'
    $tasks = if ($Action -eq 'Disable') { Get-NvTelemetryTasks -ForTier $ForTier }
             else { Get-ScheduledTask | Where-Object { $_.TaskPath -like '\NVIDIA*' -or $_.TaskName -like 'NvTm*' } }
    if (-not $tasks) { Write-Step 'No matching NVIDIA telemetry/update tasks found.'; return }
    foreach ($t in $tasks) {
        $full = "$($t.TaskPath)$($t.TaskName)"
        if ($DryRun) { Write-Step "[dry-run] would ${Action}: $full"; continue }
        try {
            if ($Action -eq 'Disable') { Disable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath | Out-Null }
            else                       { Enable-ScheduledTask  -TaskName $t.TaskName -TaskPath $t.TaskPath | Out-Null }
            Write-Ok "${Action}d: $full"
        } catch { Write-Warn2 "Could not $Action $full ($($_.Exception.Message))" }
    }
}

function Set-Ifeo {
    param([ValidateSet('Add','Remove')] [string]$Action)
    $exe = 'NvTelemetryContainer.exe'
    $key = Join-Path $Script:IfeoRoot $exe
    if ($Action -eq 'Add') {
        if ($DryRun) { Write-Step "[dry-run] would add IFEO debugger for $exe"; return }
        if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
        Set-ItemProperty -Path $key -Name 'Debugger' -Value "$env:WINDIR\System32\taskkill.exe" -Type String
        Write-Ok "IFEO debugger trick applied to $exe (will not start even after updates)."
    } else {
        if (Test-Path $key) {
            if ($DryRun) { Write-Step "[dry-run] would remove IFEO debugger for $exe"; return }
            Remove-Item -Path $key -Recurse -Force
            Write-Ok "Removed IFEO debugger for $exe."
        } else { Write-Step "No IFEO entry for $exe." }
    }
}

# ---------------------------------------------------------------------------
# Status
# ---------------------------------------------------------------------------
function Show-Status {
    Write-Head '=== nvidia-telemetry-block status ==='

    Write-Head 'Hosts file'
    $applied = $false
    if (Test-Path $Script:HostsPath) {
        $hl = Get-Content $Script:HostsPath
        $start = $hl | Where-Object { $_ -like "$($Script:MarkerStart)*" } | Select-Object -First 1
        if ($start) {
            $applied = $true
            $count = ($hl | Where-Object { $_ -match '^\s*0\.0\.0\.0\s' -and $_ -match 'nvidia|geforce|nvgs|omtrdc|commune' }).Count
            Write-Ok "Active: $start  (~$count entries)"
        }
    }
    if (-not $applied) { Write-Step 'Not applied.' }

    Write-Head 'Firewall rules'
    $rules = Get-NetFirewallRule -DisplayName "$($Script:FwPrefix)*" -ErrorAction SilentlyContinue
    if ($rules) { $rules | ForEach-Object { Write-Ok $_.DisplayName } } else { Write-Step 'None.' }

    Write-Head 'NVIDIA scheduled tasks (NVIDIA-owned only)'
    $nv = Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -like '\NVIDIA*' -or $_.TaskName -like 'NvTm*' }
    if ($nv) { $nv | ForEach-Object { Write-Step ("{0,-9} {1}{2}" -f $_.State, $_.TaskPath, $_.TaskName) } }
    else     { Write-Step 'None found.' }

    Write-Head 'IFEO'
    if (Test-Path (Join-Path $Script:IfeoRoot 'NvTelemetryContainer.exe')) { Write-Ok 'Applied to NvTelemetryContainer.exe.' }
    else { Write-Step 'Not applied.' }
    Write-Host ''
}

# ---------------------------------------------------------------------------
# Orchestration
# ---------------------------------------------------------------------------
function Invoke-Block {
    param([string]$ForTier)
    Write-Host "`nApplying blocking (tier=$ForTier, methods=$($Methods -join ', '))..." -ForegroundColor White
    if ($DryRun) { Write-Warn2 'DRY RUN - no changes will be made.' }
    if ($Methods -contains 'Hosts')        { Apply-Hosts    -ForTier $ForTier }
    if ($Methods -contains 'Firewall')     { Apply-Firewall -ForTier $ForTier }
    if ($Methods -contains 'DisableTasks') { Set-NvTasks    -ForTier $ForTier -Action Disable }
    if ($EnableIFEO)                       { Set-Ifeo -Action Add }
    Write-Host "`nDone. Run with -Status to review, or -Unblock to revert." -ForegroundColor White
}

function Invoke-Unblock {
    Write-Host "`nReverting all nvidia-telemetry-block changes..." -ForegroundColor White
    if ($DryRun) { Write-Warn2 'DRY RUN - no changes will be made.' }
    Write-Head 'Hosts file'
    if (-not $DryRun) { Remove-HostsBlock; ipconfig /flushdns | Out-Null; Write-Ok 'Removed hosts block and flushed DNS.' }
    else { Write-Step '[dry-run] would remove hosts block.' }
    Remove-Firewall
    Set-NvTasks -ForTier 'aggressive' -Action Enable
    Set-Ifeo -Action Remove
    Write-Host "`nRevert complete." -ForegroundColor White
}

function Show-Menu {
    while ($true) {
        Write-Host ''
        Write-Host '======================================' -ForegroundColor Cyan
        Write-Host '   NVIDIA Telemetry Blocker'           -ForegroundColor Cyan
        Write-Host '======================================' -ForegroundColor Cyan
        Write-Host ' 1) Block SAFE     (recommended) - telemetry only, app keeps working'
        Write-Host ' 2) Block AGGRESSIVE             - max privacy, may break login/updates/images'
        Write-Host ' 3) Undo everything (restore)'
        Write-Host ' 4) Show current status'
        Write-Host ' 5) Exit'
        Write-Host ("Layers that will be applied: {0}" -f ($Methods -join ', ')) -ForegroundColor Gray
        $choice = Read-Host 'Choose'
        switch ($choice) {
            '1' { Invoke-Block -ForTier 'safe';       if (-not $NoPrompt) { Read-Host 'Press Enter' } }
            '2' {
                Write-Warn2 'Aggressive mode breaks NVIDIA App sign-in, auto-updates and some images.'
                $c = Read-Host 'Type YES to continue'
                if ($c -eq 'YES') { Invoke-Block -ForTier 'aggressive' } else { Write-Step 'Cancelled.' }
                if (-not $NoPrompt) { Read-Host 'Press Enter' }
            }
            '3' { Invoke-Unblock; if (-not $NoPrompt) { Read-Host 'Press Enter' } }
            '4' { Show-Status;    if (-not $NoPrompt) { Read-Host 'Press Enter' } }
            '5' { return }
            default { Write-Warn2 'Enter 1-5.' }
        }
    }
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------
if (-not (Test-Admin) -and -not $DryRun -and -not $Status) {
    Write-Warn2 'This script needs Administrator rights to edit the hosts file, firewall and tasks.'
    Write-Warn2 'Right-click Run-Blocker.bat and "Run as administrator", or run from an elevated PowerShell.'
    exit 1
}

if ($Status)        { Show-Status; return }
if ($Unblock)       { Invoke-Unblock; return }
if ($Tier)          { Invoke-Block -ForTier $Tier; return }
Show-Menu
