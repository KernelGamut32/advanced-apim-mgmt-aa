#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 task 5 (pod-level step): configures autoscale on the pod gateway with safe gaps.

.DESCRIPTION
    Scale out   average CPU Percentage of Gateway above 70 percent over 30 minutes: add 1 unit
    Scale in    average CPU Percentage of Gateway below 35 percent over 45 minutes: remove 1 unit
    Cool-down   60 minutes after any scale action
    Limits      minimum 2, maximum 6, default 2
    The gap between 70 and 35, the longer scale-in window and the cool-down are what prevent flapping:
    after a scale-out from 2 to 3 units the same load reads about two thirds as high, which must still
    be above the scale-in threshold.
    -Remove deletes the autoscale setting. Deleting it does not change the unit count.

.EXAMPLE
    ./Set-PodAutoscale.ps1 -Seat s02
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [switch] $Remove,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
if (-not (Test-PodDriver -Context $context -Lab 5 -Force:$Force)) {
    return
}

# A resource can have only one autoscale setting. Reuse the existing one if the portal already created it.
$existing = @(Invoke-AzJson @('monitor', 'autoscale', 'list', '--resource-group', $context.PodResourceGroup) | Where-Object { $null -ne $_ -and [string]$_.targetResourceUri -eq $context.ApimId })
$settingName = '{0}-autoscale' -f $context.Pod
if ($existing.Count -gt 0) {
    $settingName = [string]$existing[0].name
}
$url = 'https://management.azure.com/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/autoscalesettings/{2}?api-version=2022-10-01' -f $context.SubscriptionId, $context.PodResourceGroup, $settingName

if ($Remove) {
    if ($existing.Count -eq 0) {
        Write-Info 'No autoscale setting exists for the pod gateway.'
        return
    }
    $null = Invoke-ArmRequest -Method delete -Url $url
    Write-Good ("Autoscale setting {0} deleted. The unit count stays where it is." -f $settingName)
    return
}

function New-ScaleRule {
    param([string] $Operator, [int] $Threshold, [string] $Window, [string] $Direction)
    return @{
        metricTrigger = @{
            metricName        = 'CpuPercent_Gateway'
            metricResourceUri = $context.ApimId
            timeGrain         = 'PT1M'
            statistic         = 'Average'
            timeWindow        = $Window
            timeAggregation   = 'Average'
            operator          = $Operator
            threshold         = $Threshold
        }
        scaleAction   = @{ direction = $Direction; type = 'ChangeCount'; value = '1'; cooldown = 'PT60M' }
    }
}

$setting = @{
    location   = $context.Location
    tags       = @{ classPod = $context.Pod; classLab = 'lab5' }
    properties = @{
        enabled           = $true
        targetResourceUri = $context.ApimId
        profiles          = @(
            @{
                name     = 'Default'
                capacity = @{ minimum = '2'; maximum = '6'; default = '2' }
                rules    = @(
                    (New-ScaleRule -Operator 'GreaterThan' -Threshold 70 -Window 'PT30M' -Direction 'Increase'),
                    (New-ScaleRule -Operator 'LessThan' -Threshold 35 -Window 'PT45M' -Direction 'Decrease')
                )
            }
        )
    }
}
$body = $setting | ConvertTo-Json -Depth 12
Write-Step ("Autoscale setting {0} on {1}" -f $settingName, $context.ApimName)
$null = Invoke-ArmRequest -Method put -Url $url -Body $body
Write-Good 'Saved: out above 70 percent for 30 minutes, in below 35 percent for 45 minutes, cool-down 60 minutes, units 2 to 6.'
$units = Invoke-AzTsv @('apim', 'show', '--name', $context.ApimName, '--resource-group', $context.PodResourceGroup, '--query', 'sku.capacity')
Write-Info ("Units right now: {0}" -f $units)
