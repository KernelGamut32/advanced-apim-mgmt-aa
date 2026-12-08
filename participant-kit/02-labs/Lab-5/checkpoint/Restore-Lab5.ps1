#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 checkpoint: brings your seat to the state after a given task by running the solution scripts in order.

.DESCRIPTION
    Per-seat steps (always run, up to -ThroughTask):
      1  Logic App logic-<seat>-alerts and action groups <seat>-ag-sev1 and <seat>-ag-sev3
      2  static alert  <seat>-cpu-static
      3  dynamic alert <seat>-5xx-dynamic
      4  forecast alert <seat>-capacity-forecast (limit 75)
    Pod-level step (only with -IncludePodSteps, and only for the pod driver unless -Force is added):
      5  autoscale on the pod gateway
    Tasks 6 to 9 are observation, Copilot and agent work. There is nothing to restore for them.

.EXAMPLE
    ./Restore-Lab5.ps1 -Seat s07 -ThroughTask 3
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateRange(1, 5)] [int] $ThroughTask = 5,
    [switch] $IncludePodSteps,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$solution = Join-Path -Path $PSScriptRoot -ChildPath '../solution'
Write-Step ("Lab 5 checkpoint for {0}: through task {1}" -f $context.Seat, $ThroughTask)

& (Join-Path -Path $solution -ChildPath 'Deploy-AlertNotifier.ps1') -Seat $context.Seat
& (Join-Path -Path $solution -ChildPath 'New-ActionGroups.ps1') -Seat $context.Seat
if ($ThroughTask -ge 2) {
    & (Join-Path -Path $solution -ChildPath 'New-CpuAlert.ps1') -Seat $context.Seat
}
if ($ThroughTask -ge 3) {
    & (Join-Path -Path $solution -ChildPath 'New-ErrorRateAlert.ps1') -Seat $context.Seat
}
if ($ThroughTask -ge 4) {
    & (Join-Path -Path $solution -ChildPath 'New-ForecastAlert.ps1') -Seat $context.Seat
}
if ($ThroughTask -ge 5) {
    if ($IncludePodSteps) {
        & (Join-Path -Path $solution -ChildPath 'Set-PodAutoscale.ps1') -Seat $context.Seat -Force:$Force
    }
    else {
        Write-Info 'The pod-level step (task 5, autoscale) was skipped. Your pod driver runs it, or add -IncludePodSteps.'
    }
}
Write-Good 'Checkpoint complete.'
