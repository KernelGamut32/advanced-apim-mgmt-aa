#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 task 4: log search alert that fires when the capacity forecast reaches the limit within 24 hours.

.DESCRIPTION
    Uses 04-forecast-alert.kql. Two settings matter and are easy to miss in the portal:
      Override query time range = 2 days   without it the query would only see one evaluation window of data
      Measure = table rows, greater than 0 the query returns a row only when the band crosses the limit
    -Limit is the CPU percentage the forecast band must reach. 75 is the real value.
    For a test, pass a low value such as 5, watch the alert fire, then run the script again with the default.
    Notifies <seat>-ag-sev3 (Teams only): a forecast is a planning signal, not a page.

.EXAMPLE
    ./New-ForecastAlert.ps1 -Seat s07 -Limit 5
.EXAMPLE
    ./New-ForecastAlert.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateRange(1, 100)] [int] $Limit = 75
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$ruleName = '{0}-capacity-forecast' -f $context.Seat
$actionGroupId = '/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/actionGroups/{2}-ag-sev3' -f $context.SubscriptionId, $context.PodResourceGroup, $context.Seat
if (-not (Test-AzResource -Url ('https://management.azure.com{0}?api-version=2023-01-01' -f $actionGroupId))) {
    throw ("Action group {0}-ag-sev3 does not exist yet. Complete Task 1 first." -f $context.Seat)
}

$queryFile = Join-Path -Path $PSScriptRoot -ChildPath '04-forecast-alert.kql'
$query = Expand-Tokens -Text (Get-Content -Raw -LiteralPath $queryFile) -Tokens @{ GATEWAY = $context.ApimName } -AllowUnresolved
$query = [regex]::Replace($query, 'let limit = [0-9.]+;', ('let limit = {0}.0;' -f $Limit))

$rule = @{
    location   = $context.Location
    kind       = 'LogAlert'
    tags       = @{ classSeat = $context.Seat; classLab = 'lab5' }
    properties = @{
        displayName            = $ruleName
        description            = ('The 24-hour CPU forecast band for {0} reaches {1} percent. Plan capacity before the load arrives.' -f $context.ApimName, $Limit)
        severity               = 2
        enabled                = $true
        scopes                 = @($context.WorkspaceId)
        evaluationFrequency    = 'PT5M'
        windowSize             = 'PT5M'
        overrideQueryTimeRange = 'P2D'
        criteria               = @{
            allOf = @(
                @{
                    query           = $query
                    timeAggregation = 'Count'
                    operator        = 'GreaterThan'
                    threshold       = 0
                    failingPeriods  = @{ numberOfEvaluationPeriods = 1; minFailingPeriodsToAlert = 1 }
                }
            )
        }
        autoMitigate           = $true
        actions                = @{ actionGroups = @($actionGroupId) }
    }
}
$body = $rule | ConvertTo-Json -Depth 12
Write-Step ("Log search alert {0} (limit {1} percent)" -f $ruleName, $Limit)
$url = 'https://management.azure.com/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/scheduledQueryRules/{2}?api-version=2023-12-01' -f $context.SubscriptionId, $context.PodResourceGroup, $ruleName
$result = Invoke-ArmRequest -Method put -Url $url -Body $body
Write-Good ("{0} saved: evaluated every 5 minutes over 2 days of data, Sev 2, notifies {1}-ag-sev3" -f $result.name, $context.Seat)
if ($Limit -lt 75) {
    Write-Info 'Test limit. After the Teams card arrives, run this script again without -Limit to restore 75.'
}
else {
    Write-Info 'In production a forecast only needs to run about once an hour. Five minutes keeps the class moving.'
}
