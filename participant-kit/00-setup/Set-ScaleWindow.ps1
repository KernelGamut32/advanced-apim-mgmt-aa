#Requires -Version 7.2
<#
.SYNOPSIS
    Opens or closes the budgeted scale window on the Standard v2 gateways.

.DESCRIPTION
    The cost estimate budgets extra v2 units for a 24-hour window only. Outside it every
    gateway must sit at one unit with no autoscale setting.

    Open    Day 3 morning, about 2 hours before class. Scales each v2 gateway to 2 units so that
            the Lab 5 autoscale setting (minimum 2) does not trigger an immediate scale operation.
    Close   End of Day 3. Deletes every autoscale setting in the pod resource groups, then requests
            one unit. Turning autoscale off alone does not scale in.
    Status  Shows units and autoscale settings per gateway.

.EXAMPLE
    ./Set-ScaleWindow.ps1 -Action Open
.EXAMPLE
    ./Set-ScaleWindow.ps1 -Action Close
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('Open', 'Close', 'Status')] [string] $Action,
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'class.config.json')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'modules/ClassKit.psm1') -Force

$plan = Get-ClassPlan -ConfigPath $ConfigPath
$null = Assert-AzSession -SubscriptionId $plan.SubscriptionId

foreach ($pod in $plan.Pods) {
    Write-Step ("{0}: {1}" -f $pod.Id, $pod.Apim)
    $units = Invoke-AzTsv @('apim', 'show', '--name', $pod.Apim, '--resource-group', $pod.ResourceGroup, '--query', 'sku.capacity')
    $state = Invoke-AzTsv @('apim', 'show', '--name', $pod.Apim, '--resource-group', $pod.ResourceGroup, '--query', 'provisioningState')
    $autoscale = @(Invoke-AzJson @('monitor', 'autoscale', 'list', '--resource-group', $pod.ResourceGroup))
    # Only this pod's gateway: in single resource group mode the group holds every pod's settings.
    $autoscaleNames = @($autoscale | Where-Object { $null -ne $_ -and [string]$_.targetResourceUri -like ('*/{0}' -f $pod.Apim) } | ForEach-Object { [string]$_.name })
    Write-Info ("units: {0}   state: {1}   autoscale settings: {2}" -f $units, $state, $autoscaleNames.Count)

    if ($Action -eq 'Status') {
        continue
    }
    if ($state -ne 'Succeeded') {
        Write-Problem 'The gateway is busy with another operation. Rerun this script in 10 minutes.'
        continue
    }

    if ($Action -eq 'Open') {
        if ([int]$units -ge 2) {
            Write-Good 'already at 2 units or more'
            continue
        }
        Invoke-Az @('apim', 'update', '--name', $pod.Apim, '--resource-group', $pod.ResourceGroup, '--sku-capacity', '2', '--no-wait', '--output', 'none')
        Write-Good 'scale to 2 units requested (allow 15 minutes or longer)'
    }

    if ($Action -eq 'Close') {
        foreach ($name in $autoscaleNames) {
            Invoke-Az @('monitor', 'autoscale', 'delete', '--name', $name, '--resource-group', $pod.ResourceGroup, '--output', 'none')
            Write-Good ("autoscale setting deleted: {0}" -f $name)
        }
        if ([int]$units -le 1) {
            Write-Good 'already at 1 unit'
            continue
        }
        Invoke-Az @('apim', 'update', '--name', $pod.Apim, '--resource-group', $pod.ResourceGroup, '--sku-capacity', '1', '--no-wait', '--output', 'none')
        Write-Good 'scale to 1 unit requested. Run -Action Status later to confirm it completed.'
    }
}
