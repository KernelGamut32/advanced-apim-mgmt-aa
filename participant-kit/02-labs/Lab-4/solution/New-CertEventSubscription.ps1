#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 4 task 6, part 2: subscribes your Logic App to certificate events from the pod Key Vault.

.DESCRIPTION
    Creates the event subscription <seat>-cert-events on the vault's Event Grid system topic.
      Event types   CertificateNewVersionCreated, CertificateNearExpiry, CertificateExpired
      Filter        subject begins with "<seat>-", so you only receive events for your own certificates
      Endpoint      your Logic App's HTTP trigger (a webhook)
    Event Grid proves that the endpoint is yours by sending a validation event first. The Logic App's first
    step answers it. Only then does the subscription become active.

    Key Vault raises events only for versions created AFTER a subscription exists. Subscribe first, then
    create the test certificate.

.EXAMPLE
    ./New-CertEventSubscription.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
if ([string]::IsNullOrWhiteSpace($context.SystemTopicId)) {
    throw 'The Key Vault system topic was not found in your pod resource group. Ask the instructor to run Deploy-ClassEnvironment.ps1 -Phase Core.'
}
$logicAppId = '/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Logic/workflows/{2}' -f $context.SubscriptionId, $context.PodResourceGroup, $context.CertNotifierName

Write-Step ("Reading the trigger URL of {0}" -f $context.CertNotifierName)
$callbackUrl = Get-LogicAppCallbackUrl -ResourceId $logicAppId
Write-Good 'Callback URL received (it contains a signature, so it is not printed)'

$subscriptionName = '{0}-cert-events' -f $context.Seat
$body = @{
    properties = @{
        destination         = @{
            endpointType = 'WebHook'
            properties   = @{ endpointUrl = $callbackUrl; maxEventsPerBatch = 1; preferredBatchSizeInKilobytes = 64 }
        }
        filter              = @{
            subjectBeginsWith  = ('{0}-' -f $context.Seat)
            includedEventTypes = @(
                'Microsoft.KeyVault.CertificateNewVersionCreated',
                'Microsoft.KeyVault.CertificateNearExpiry',
                'Microsoft.KeyVault.CertificateExpired'
            )
        }
        eventDeliverySchema = 'EventGridSchema'
        retryPolicy         = @{ maxDeliveryAttempts = 5; eventTimeToLiveInMinutes = 60 }
    }
} | ConvertTo-Json -Depth 8

Write-Step ("Creating event subscription {0} on {1}" -f $subscriptionName, $context.SystemTopicName)
$url = 'https://management.azure.com{0}/eventSubscriptions/{1}?api-version=2022-06-15' -f $context.SystemTopicId, $subscriptionName
$null = Invoke-ArmRequest -Method put -Url $url -Body $body
$state = 'Creating'
for ($attempt = 1; $attempt -le 18; $attempt++) {
    Start-Sleep -Seconds 5
    $current = Invoke-ArmRequest -Method get -Url $url -AllowFailure
    if ($null -ne $current) {
        $state = [string]$current.properties.provisioningState
    }
    if ($state -eq 'Succeeded' -or $state -eq 'Failed') {
        break
    }
}
if ($state -ne 'Succeeded') {
    throw ("The event subscription is in state '{0}'. Open the Logic App's run history: the validation run must show the 'Answer the handshake' step as succeeded." -f $state)
}
Write-Good ("{0} is active. The handshake is the first run in your Logic App's run history." -f $subscriptionName)
