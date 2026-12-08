#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 task 2: static metric alert. CPU Percentage of Gateway above 70 percent for 30 minutes, Sev 3.

.DESCRIPTION
    Standard v2 gateways report CPU Percentage of Gateway (CpuPercent_Gateway). The Capacity metric is for
    classic tiers and reads 0 on v2, so an alert on Capacity would never fire here.
    The rule is evaluated every 5 minutes over a 30-minute window and notifies <seat>-ag-sev3.

.EXAMPLE
    ./New-CpuAlert.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateRange(1, 100)] [int] $ThresholdPercent = 70
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$ruleName = '{0}-cpu-static' -f $context.Seat
$actionGroupId = '/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/actionGroups/{2}-ag-sev3' -f $context.SubscriptionId, $context.PodResourceGroup, $context.Seat
if (-not (Test-AzResource -Url ('https://management.azure.com{0}?api-version=2023-01-01' -f $actionGroupId))) {
    throw ("Action group {0}-ag-sev3 does not exist yet. Complete Task 1 first." -f $context.Seat)
}

$rule = @{
    location   = 'global'
    tags       = @{ classSeat = $context.Seat; classLab = 'lab5' }
    properties = @{
        description         = ('CPU Percentage of Gateway on {0} averaged above {1} percent for 30 minutes. Capacity is running out: check autoscale.' -f $context.ApimName, $ThresholdPercent)
        severity            = 3
        enabled             = $true
        scopes              = @($context.ApimId)
        evaluationFrequency = 'PT5M'
        windowSize          = 'PT30M'
        criteria            = @{
            'odata.type' = 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
            allOf        = @(
                @{
                    name            = 'cpu'
                    criterionType   = 'StaticThresholdCriterion'
                    metricNamespace = 'Microsoft.ApiManagement/service'
                    metricName      = 'CpuPercent_Gateway'
                    operator        = 'GreaterThan'
                    threshold       = $ThresholdPercent
                    timeAggregation = 'Average'
                }
            )
        }
        autoMitigate        = $true
        actions             = @(@{ actionGroupId = $actionGroupId })
    }
}
$body = $rule | ConvertTo-Json -Depth 12
Write-Step ("Metric alert {0}" -f $ruleName)
$url = 'https://management.azure.com/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/metricAlerts/{2}?api-version=2018-03-01' -f $context.SubscriptionId, $context.PodResourceGroup, $ruleName
$result = Invoke-ArmRequest -Method put -Url $url -Body $body
Write-Good ("{0} saved: average CpuPercent_Gateway above {1} over 30 minutes, checked every 5 minutes, Sev 3" -f $result.name, $ThresholdPercent)
