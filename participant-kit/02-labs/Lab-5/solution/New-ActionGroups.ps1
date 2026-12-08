#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 task 1, part 2: creates your two action groups, routed by severity.

.DESCRIPTION
    <seat>-ag-sev1   pages a human: email, optional voice call, and a Teams card through your Logic App
    <seat>-ag-sev3   informs the team: Teams card only
    Both use the common alert schema, so the Logic App receives the same payload shape from every alert type.
    Run Deploy-AlertNotifier.ps1 first.

.PARAMETER Email
    Address for Sev 1 email. Default: the account you are signed in with. Use an address you can read right now.

.PARAMETER VoiceNumber
    Optional. Digits only, without the country code. Adds a voice call to Sev 1.

.EXAMPLE
    ./New-ActionGroups.ps1 -Seat s07
.EXAMPLE
    ./New-ActionGroups.ps1 -Seat s07 -Only Sev3
.EXAMPLE
    ./New-ActionGroups.ps1 -Seat s07 -VoiceCountryCode 1 -VoiceNumber 2065550100
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateSet('Both', 'Sev1', 'Sev3')] [string] $Only = 'Both',
    [string] $Email,
    [ValidatePattern('^[0-9]{1,3}$')] [string] $VoiceCountryCode = '1',
    [ValidatePattern('^[0-9]{6,14}$')] [string] $VoiceNumber
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
if ([string]::IsNullOrWhiteSpace($Email)) {
    $Email = Invoke-AzTsv @('account', 'show', '--query', 'user.name')
}
if ($Email -notlike '*@*') {
    throw 'No email address could be determined. Pass one with -Email.'
}

$logicAppId = '/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Logic/workflows/{2}' -f $context.SubscriptionId, $context.PodResourceGroup, $context.AlertNotifierName
Write-Step ("Reading the trigger URL of {0}" -f $context.AlertNotifierName)
$callbackUrl = Get-LogicAppCallbackUrl -ResourceId $logicAppId
$teamsReceiver = @{ name = 'teams-card'; resourceId = $logicAppId; callbackUrl = $callbackUrl; useCommonAlertSchema = $true }
$base = 'https://management.azure.com/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/actionGroups' -f $context.SubscriptionId, $context.PodResourceGroup

if ($Only -ne 'Sev3') {
    $name = '{0}-ag-sev1' -f $context.Seat
    $properties = @{
        groupShortName    = ('{0}-sev1' -f $context.Seat)
        enabled           = $true
        emailReceivers    = @(@{ name = 'email-me'; emailAddress = $Email; useCommonAlertSchema = $true })
        logicAppReceivers = @($teamsReceiver)
    }
    if (-not [string]::IsNullOrWhiteSpace($VoiceNumber)) {
        $properties['voiceReceivers'] = @(@{ name = 'call-me'; countryCode = $VoiceCountryCode; phoneNumber = $VoiceNumber })
    }
    $body = @{ location = 'Global'; tags = @{ classSeat = $context.Seat; classLab = 'lab5' }; properties = $properties } | ConvertTo-Json -Depth 8
    Write-Step ("Action group {0}" -f $name)
    $null = Invoke-ArmRequest -Method put -Url ('{0}/{1}?api-version=2023-01-01' -f $base, $name) -Body $body
    $voiceNote = 'no voice call'
    if (-not [string]::IsNullOrWhiteSpace($VoiceNumber)) {
        $voiceNote = 'voice call to +{0} {1}' -f $VoiceCountryCode, $VoiceNumber
    }
    Write-Good ("{0}: email to {1}, {2}, Teams card" -f $name, $Email, $voiceNote)
}

if ($Only -ne 'Sev1') {
    $name = '{0}-ag-sev3' -f $context.Seat
    $properties = @{
        groupShortName    = ('{0}-sev3' -f $context.Seat)
        enabled           = $true
        logicAppReceivers = @($teamsReceiver)
    }
    $body = @{ location = 'Global'; tags = @{ classSeat = $context.Seat; classLab = 'lab5' }; properties = $properties } | ConvertTo-Json -Depth 8
    Write-Step ("Action group {0}" -f $name)
    $null = Invoke-ArmRequest -Method put -Url ('{0}/{1}?api-version=2023-01-01' -f $base, $name) -Body $body
    Write-Good ("{0}: Teams card only" -f $name)
}
Write-Info 'Test either group in the portal: Monitor > Alerts > Action groups > select the group > Test.'
