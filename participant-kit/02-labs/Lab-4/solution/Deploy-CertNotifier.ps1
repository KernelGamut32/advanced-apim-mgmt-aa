#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 4 task 6, part 1: deploys your Logic App skeleton that turns Key Vault certificate events into Teams cards.

.DESCRIPTION
    Deploys cert-notifier.logicapp.json (an ARM template) to your pod resource group as logic-<seat>-certs.
    The Teams webhook URL is read from the pod Key Vault and passed as a secure parameter through a
    temporary parameters file, so it never appears on a command line or in the deployment history.

.EXAMPLE
    ./Deploy-CertNotifier.ps1 -Seat s07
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
    Write-Problem 'No Teams webhook is configured for this class. The Logic App will deploy and receive events, but its Teams step will fail.'
    $webhook = 'https://example.invalid/teams-webhook-not-configured'
}

$template = Join-Path -Path $PSScriptRoot -ChildPath 'cert-notifier.logicapp.json'
$parameters = @{
    '$schema'      = 'https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#'
    contentVersion = '1.0.0.0'
    parameters     = @{
        logicAppName    = @{ value = $context.CertNotifierName }
        seat            = @{ value = $context.Seat }
        teamsWebhookUrl = @{ value = $webhook }
    }
} | ConvertTo-Json -Depth 6
$parameterFile = New-KitTempFile -Content $parameters

Write-Step ("Deploying {0} to {1}" -f $context.CertNotifierName, $context.PodResourceGroup)
try {
    Invoke-Az @(
        'deployment', 'group', 'create', '--resource-group', $context.PodResourceGroup,
        '--name', ('cert-notifier-{0}' -f $context.Seat), '--template-file', $template,
        '--parameters', ('@{0}' -f $parameterFile), '--output', 'none'
    )
}
finally {
    Remove-Item -LiteralPath $parameterFile -Force -ErrorAction SilentlyContinue
}
$logicAppId = '/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Logic/workflows/{2}' -f $context.SubscriptionId, $context.PodResourceGroup, $context.CertNotifierName
Write-Good ("{0} deployed" -f $context.CertNotifierName)
Write-Info 'Open it in the portal (Logic app designer) and read the four steps: handshake check, acknowledge, days until expiry, post to Teams.'
Write-Info ("Resource ID: {0}" -f $logicAppId)
