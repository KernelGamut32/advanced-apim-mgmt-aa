#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 task 3: dynamic-threshold metric alert on 5xx responses, Sev 1.

.DESCRIPTION
    Signal      Requests, filtered to the dimension GatewayResponseCodeCategory = 5xx, aggregated as Total
    Threshold   Dynamic, medium sensitivity, greater than the upper bound
    Evaluation  every 5 minutes; fires when 2 of the last 4 five-minute periods are anomalous
    Notifies    <seat>-ag-sev1
    A dynamic threshold learns the gateway's own pattern from history, so one rule fits a busy gateway and a
    quiet one. It needs at least three days of metric history before it starts to evaluate.

.PARAMETER StaticThreshold
    Fallback for a gateway that is younger than three days: creates the same rule with a fixed threshold
    (total 5xx responses per five minutes) instead of a dynamic one.

.EXAMPLE
    ./New-ErrorRateAlert.ps1 -Seat s07
.EXAMPLE
    ./New-ErrorRateAlert.ps1 -Seat s07 -StaticThreshold 100
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateSet('Low', 'Medium', 'High')] [string] $Sensitivity = 'Medium',
    [ValidateRange(0, 100000)] [int] $StaticThreshold = 0
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$ruleName = '{0}-5xx-dynamic' -f $context.Seat
$actionGroupId = '/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/actionGroups/{2}-ag-sev1' -f $context.SubscriptionId, $context.PodResourceGroup, $context.Seat
if (-not (Test-AzResource -Url ('https://management.azure.com{0}?api-version=2023-01-01' -f $actionGroupId))) {
    throw ("Action group {0}-ag-sev1 does not exist yet. Complete Task 1 first." -f $context.Seat)
}

$rule = @{
    location   = 'global'
    tags       = @{ classSeat = $context.Seat; classLab = 'lab5' }
    properties = @{
        description         = ('5xx responses from {0} are anomalously high compared with this gateway''s own history.' -f $context.ApimName)
        severity            = 1
        enabled             = $true
        scopes              = @($context.ApimId)
        evaluationFrequency = 'PT5M'
        windowSize          = 'PT5M'
        criteria            = @{
            'odata.type' = 'Microsoft.Azure.Monitor.MultipleResourceMultipleMetricCriteria'
            allOf        = @(
                @{
                    name             = 'errors5xx'
                    criterionType    = 'DynamicThresholdCriterion'
                    metricNamespace  = 'Microsoft.ApiManagement/service'
                    metricName       = 'Requests'
                    dimensions       = @(@{ name = 'GatewayResponseCodeCategory'; operator = 'Include'; values = @('5xx') })
                    operator         = 'GreaterThan'
                    alertSensitivity = $Sensitivity
                    failingPeriods   = @{ numberOfEvaluationPeriods = 4; minFailingPeriodsToAlert = 2 }
                    timeAggregation  = 'Total'
                }
            )
        }
        autoMitigate        = $true
        actions             = @(@{ actionGroupId = $actionGroupId })
    }
}
$summary = 'dynamic threshold ({0}), 2 of 4 periods' -f $Sensitivity
if ($StaticThreshold -gt 0) {
    $rule.properties.criteria = @{
        'odata.type' = 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
        allOf        = @(
            @{
                name            = 'errors5xx'
                criterionType   = 'StaticThresholdCriterion'
                metricNamespace = 'Microsoft.ApiManagement/service'
                metricName      = 'Requests'
                dimensions      = @(@{ name = 'GatewayResponseCodeCategory'; operator = 'Include'; values = @('5xx') })
                operator        = 'GreaterThan'
                threshold       = $StaticThreshold
                timeAggregation = 'Total'
            }
        )
    }
    $summary = 'static threshold: more than {0} in five minutes' -f $StaticThreshold
}
$body = $rule | ConvertTo-Json -Depth 12
Write-Step ("Metric alert {0}" -f $ruleName)
$url = 'https://management.azure.com/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/metricAlerts/{2}?api-version=2018-03-01' -f $context.SubscriptionId, $context.PodResourceGroup, $ruleName
$result = Invoke-ArmRequest -Method put -Url $url -Body $body
Write-Good ("{0} saved: Requests where GatewayResponseCodeCategory = 5xx, {1}, Sev 1" -f $result.name, $summary)
