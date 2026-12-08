#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 task 1, part 1: deploys your Logic App that turns Azure Monitor alerts into Teams cards.

.DESCRIPTION
    Deploys alert-notifier.logicapp.json (an ARM template) to your pod resource group as logic-<seat>-alerts.
    Its trigger accepts the common alert schema, so one Logic App serves metric, log search and activity log alerts.
    The Teams webhook URL is read from the pod Key Vault and passed as a secure parameter through a temporary file.

.EXAMPLE
    ./Deploy-AlertNotifier.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$webhook = [string]$context.TeamsWebhookUrl
if ([string]::IsNullOrWhiteSpace($webhook) -or $webhook -like '*example.invalid*') {
    Write-Problem 'No Teams webhook is configured for this class. The Logic App will deploy and receive alerts, but its Teams step will fail.'
    $webhook = 'https://example.invalid/teams-webhook-not-configured'
}

$template = Join-Path -Path $PSScriptRoot -ChildPath 'alert-notifier.logicapp.json'
$parameters = @{
    '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion = '1.0.0.0'
    parameters     = @{
        logicAppName    = @{ value = $context.AlertNotifierName }
        seat            = @{ value = $context.Seat }
        teamsWebhookUrl = @{ value = $webhook }
    }
} | ConvertTo-Json -Depth 6
$parameterFile = New-KitTempFile -Content $parameters

Write-Step ("Deploying {0} to {1}" -f $context.AlertNotifierName, $context.PodResourceGroup)
try {
    Invoke-Az @(
        'deployment', 'group', 'create', '--resource-group', $context.PodResourceGroup,
        '--name', ('alert-notifier-{0}' -f $context.Seat), '--template-file', $template,
        '--parameters', ('@{0}' -f $parameterFile), '--output', 'none'
    )
}
finally {
    Remove-Item -LiteralPath $parameterFile -Force -ErrorAction SilentlyContinue
}
Write-Good ("{0} deployed" -f $context.AlertNotifierName)
