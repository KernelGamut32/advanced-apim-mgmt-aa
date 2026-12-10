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
$account = Assert-AzSession -SubscriptionId $plan.SubscriptionId

foreach ($pod in $plan.Pods) {
    Write-Step ("{0}: {1}" -f $pod.Id, $pod.Apim)
    $apimId = Get-ResourceId -SubscriptionId $account.id -ResourceGroup $pod.ResourceGroup -Provider 'Microsoft.ApiManagement/service' -Name $pod.Apim
    $url = 'https://management.azure.com{0}?api-version=2024-05-01' -f $apimId
    $gateway = Invoke-ArmRequest -Method get -Url $url
    $units = $gateway.sku.capacity
    $state = $gateway.properties.provisioningState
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
        $capacity = 2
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
        $capacity = 1
    }

    $update = @{ sku = @{ name = $gateway.sku.name; capacity = $capacity } }
    # APIM can reset custom TLS and protocol settings omitted from a PATCH.
    if ($null -ne $gateway.properties.customProperties) {
        $update.properties = @{ customProperties = $gateway.properties.customProperties }
    }
    $null = Invoke-ArmRequest -Method patch -Url $url -Body ($update | ConvertTo-Json -Depth 4 -Compress)
    Write-Good ("scale to {0} unit(s) requested. Allow 15 minutes or longer; run -Action Status to confirm." -f $capacity)
}
