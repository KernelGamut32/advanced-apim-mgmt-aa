#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 4 task 5: creates (or updates) your log search alert rule for custom domain certificate expiry.

.DESCRIPTION
    The rule runs an Azure Resource Graph query from a Log Analytics scope, so it needs a managed identity:
    the pod's alert identity, which has Reader on the class resource groups.
    -ThresholdDays is the number of days below which a certificate alerts. Keep it below the auto-renew
    trigger (30) in normal operation. For the fire drill in task 7, raise it above the certificate's
    remaining lifetime, watch the alert fire, then set it back.

.EXAMPLE
    ./New-CertExpiryAlert.ps1 -Seat s07
.EXAMPLE
    ./New-CertExpiryAlert.ps1 -Seat s07 -ThresholdDays 400
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateRange(1, 1000)] [int] $ThresholdDays = 30,
    [string] $ActionGroupId
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$ruleName = '{0}-cert-expiry' -f $context.Seat

$queryFile = Join-Path -Path $PSScriptRoot -ChildPath '05-cert-expiry-alert.kql'
$query = Get-Content -Raw -LiteralPath $queryFile
$query = [regex]::Replace($query, 'let thresholdDays = \d+;', ('let thresholdDays = {0};' -f $ThresholdDays))

$identityId = $context.AlertIdentityId
$actionGroups = @()
if (-not [string]::IsNullOrWhiteSpace($ActionGroupId)) {
    $actionGroups = @($ActionGroupId)
}
$rule = @{
    location   = $context.Location
    kind       = 'LogAlert'
    identity   = @{ type = 'UserAssigned'; userAssignedIdentities = @{ $identityId = @{} } }
    tags       = @{ classSeat = $context.Seat; classLab = 'lab4' }
    properties = @{
        displayName         = $ruleName
        description         = ('A custom domain certificate has fewer than {0} days left. Auto-renew or the gateway sync is not working.' -f $ThresholdDays)
        severity            = 2
        enabled             = $true
        scopes              = @($context.WorkspaceId)
        evaluationFrequency = 'PT5M'
        windowSize          = 'PT5M'
        criteria            = @{
            allOf = @(
                @{
                    query           = $query
                    timeAggregation = 'Count'
                    operator        = 'GreaterThan'
                    threshold       = 0
                    dimensions      = @(@{ name = 'HostName'; operator = 'Include'; values = @('*') })
                    failingPeriods  = @{ numberOfEvaluationPeriods = 1; minFailingPeriodsToAlert = 1 }
                }
            )
        }
        autoMitigate        = $true
        actions             = @{ actionGroups = @($actionGroups) }
    }
}
$body = $rule | ConvertTo-Json -Depth 12

Write-Step ("Alert rule {0} (threshold: fewer than {1} days)" -f $ruleName, $ThresholdDays)
$url = 'https://management.azure.com/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/scheduledQueryRules/{2}?api-version=2023-12-01' -f $context.SubscriptionId, $context.PodResourceGroup, $ruleName
$result = Invoke-ArmRequest -Method put -Url $url -Body $body
Write-Good ("{0} saved. Identity: {1}. Evaluated every 5 minutes." -f $result.name, $context.AlertIdentityName)
if ($ThresholdDays -gt 30) {
    Write-Info 'Fire drill threshold. Watch Monitor > Alerts for 5 to 10 minutes, then run this script again without -ThresholdDays.'
}
