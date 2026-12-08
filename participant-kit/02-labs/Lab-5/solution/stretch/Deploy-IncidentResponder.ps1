#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 stretch: deploys a Sev 1 incident responder Logic App and adds it to your Sev 1 action group.

.DESCRIPTION
    On a Sev 1 alert the Logic App
      1. reads the gateway's tier, units and state from Azure Resource Manager,
      2. queries the last 15 minutes of ApiManagementGatewayLogs for the top failing operations,
      3. posts one incident card to Teams with both.
    It authenticates with the pod's alert identity (a user-assigned managed identity that already has Reader
    on the class resource groups and Log Analytics Reader on the workspaces), so no secrets are stored.
    A webhook card cannot carry a file attachment, so the log window travels inside the card as compact JSON.
    For the complete raw window, write it to a storage blob in the Logic App and link to it from the card.

.EXAMPLE
    ./Deploy-IncidentResponder.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$logicAppName = 'logic-{0}-incident' -f $context.Seat
$webhook = [string]$context.TeamsWebhookUrl
if ([string]::IsNullOrWhiteSpace($webhook)) {
    $webhook = 'https://example.invalid/teams-webhook-not-configured'
}

$template = Join-Path -Path $PSScriptRoot -ChildPath 'incident-responder.logicapp.json'
$parameters = @{
    '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion = '1.0.0.0'
    parameters     = @{
        logicAppName        = @{ value = $logicAppName }
        seat                = @{ value = $context.Seat }
        teamsWebhookUrl     = @{ value = $webhook }
        apimId              = @{ value = $context.ApimId }
        workspaceCustomerId = @{ value = $context.WorkspaceCustomerId }
        alertIdentityId     = @{ value = $context.AlertIdentityId }
    }
} | ConvertTo-Json -Depth 6
$parameterFile = New-KitTempFile -Content $parameters

Write-Step ("Deploying {0}" -f $logicAppName)
try {
    Invoke-Az @(
        'deployment', 'group', 'create', '--resource-group', $context.PodResourceGroup,
        '--name', ('incident-responder-{0}' -f $context.Seat), '--template-file', $template,
        '--parameters', ('@{0}' -f $parameterFile), '--output', 'none'
    )
}
finally {
    Remove-Item -LiteralPath $parameterFile -Force -ErrorAction SilentlyContinue
}
Write-Good ("{0} deployed, running as {1}" -f $logicAppName, $context.AlertIdentityName)

Write-Step ("Adding it to {0}-ag-sev1" -f $context.Seat)
$logicAppId = '/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Logic/workflows/{2}' -f $context.SubscriptionId, $context.PodResourceGroup, $logicAppName
$callbackUrl = Get-LogicAppCallbackUrl -ResourceId $logicAppId
$groupUrl = 'https://management.azure.com/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/actionGroups/{2}-ag-sev1?api-version=2023-01-01' -f $context.SubscriptionId, $context.PodResourceGroup, $context.Seat
$group = Invoke-ArmRequest -Method get -Url $groupUrl
$receivers = @($group.properties.logicAppReceivers | Where-Object { $null -ne $_ -and [string]$_.name -ne 'incident-card' })
$receivers += [pscustomobject]@{ name = 'incident-card'; resourceId = $logicAppId; callbackUrl = $callbackUrl; useCommonAlertSchema = $true }
$group.properties.logicAppReceivers = @($receivers)
$body = @{ location = 'Global'; tags = $group.tags; properties = $group.properties } | ConvertTo-Json -Depth 10
$null = Invoke-ArmRequest -Method put -Url $groupUrl -Body $body
Write-Good 'Your Sev 1 action group now sends two cards: the alert card and the incident card.'
Write-Info 'Test it: Monitor > Alerts > Action groups > your Sev 1 group > Test.'
