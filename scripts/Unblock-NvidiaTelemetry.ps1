<#
.SYNOPSIS
    Revert every change made by Block-NvidiaTelemetry.ps1 (hosts, firewall, tasks, IFEO).
.DESCRIPTION
    Thin wrapper around Block-NvidiaTelemetry.ps1 -Unblock so users have an obvious
    "undo" entry point. Pass -DryRun to preview.
#>
[CmdletBinding()]
param([switch]$DryRun)

$main = Join-Path $PSScriptRoot 'Block-NvidiaTelemetry.ps1'
if (-not (Test-Path $main)) { throw "Cannot find Block-NvidiaTelemetry.ps1 next to this script." }
& $main -Unblock -DryRun:$DryRun
