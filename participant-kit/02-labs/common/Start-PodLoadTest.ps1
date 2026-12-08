#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 task 6 and Demo 3.A (pod-level step): starts, stops or shows the Azure Load Testing run for your pod gateway.

.DESCRIPTION
    Each pod has one prepared test, <pod>-autoscale, in the shared Azure Load Testing resource. It sends paced
    requests to GET /loadtest/cpu, an operation that burns gateway CPU in a policy expression and calls no
    backend. The load is steady and produces no 5xx, so the only thing that moves is CPU Percentage of Gateway.

    Start    starts a new run and returns at once. The load reaches the gateway after 2 to 5 minutes,
             while Azure Load Testing prepares its engine.
    Stop     stops every run of your pod's test that is still active.
    Status   lists the most recent runs.

.EXAMPLE
    ../common/Start-PodLoadTest.ps1 -Seat s02
.EXAMPLE
    ../common/Start-PodLoadTest.ps1 -Seat s02 -Action Stop
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateSet('Start', 'Stop', 'Status')] [string] $Action = 'Start',
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
if ([string]::IsNullOrWhiteSpace($context.LoadTestResource)) {
    throw 'The Azure Load Testing resource is not visible to your account. Ask the instructor to rerun Set-SeatAccess.ps1.'
}
if ($Action -ne 'Status' -and -not (Test-PodDriver -Context $context -Lab 5 -Force:$Force)) {
    return
}
Invoke-Az @('config', 'set', 'extension.use_dynamic_install=yes_without_prompt', '--output', 'none')
$common = @('--load-test-resource', $context.LoadTestResource, '--resource-group', $context.SharedResourceGroup)
$finished = @('DONE', 'CANCELLED', 'FAILED')

$runs = @(Invoke-AzJson (@('load', 'test-run', 'list') + $common + @('--test-id', $context.LoadTestId)) -AllowFailure | Where-Object { $null -ne $_ })
$active = @($runs | Where-Object { $finished -notcontains ([string]$_.status).ToUpperInvariant() })

switch ($Action) {
    'Status' {
        Write-Step ("Runs of test {0}" -f $context.LoadTestId)
        $runs | Sort-Object -Property 'startDateTime' -Descending | Select-Object -First 5 -Property 'testRunId', 'status', 'startDateTime', 'endDateTime' | Format-Table -AutoSize
    }
    'Stop' {
        if ($active.Count -eq 0) {
            Write-Info 'No active run to stop.'
        }
        foreach ($run in $active) {
            Invoke-Az (@('load', 'test-run', 'stop') + $common + @('--test-run-id', [string]$run.testRunId, '--yes', '--output', 'none'))
            Write-Good ("stop requested for {0}" -f $run.testRunId)
        }
        Write-Info 'CPU falls within a few minutes. Scale-in needs 45 quiet minutes and the 60-minute cool-down to pass.'
    }
    'Start' {
        if ($active.Count -gt 0) {
            Write-Problem ("A run is already active: {0} ({1}). Nothing was started." -f $active[0].testRunId, $active[0].status)
            return
        }
        $runId = '{0}-{1}' -f $context.Pod, (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
        Write-Step ("Starting load test run {0}" -f $runId)
        Invoke-Az (@('load', 'test-run', 'create') + $common + @(
                '--test-id', $context.LoadTestId, '--test-run-id', $runId,
                '--display-name', ('{0} started by {1}' -f $context.Pod, $context.Seat),
                '--description', 'Lab 5 autoscale exercise', '--no-wait', '--output', 'none'
            ))
        Write-Good 'Run accepted. Load reaches the gateway in 2 to 5 minutes and then holds steady.'
        Write-Info 'Watch it: ../common/Watch-Gateway.ps1 -Seat <your seat>   (any pod member, in a second terminal)'
        Write-Info ("Portal: Azure Load Testing > {0} > Tests > {1}" -f $context.LoadTestResource, $context.LoadTestId)
    }
}
