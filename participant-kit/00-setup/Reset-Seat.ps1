#Requires -Version 7.2
<#
.SYNOPSIS
    Puts one seat's Lab 3 resources back to the starter state. With -IncludeLabs45 it also removes
    what the seat built in Lab 4 and Lab 5.

.DESCRIPTION
    Restores the starter policy on the seat API (hard-coded URL, no credentials), then deletes
    the seat's pool and backends. Use it when a learner wants to redo Lab 3 or before reusing
    the environment for another class.

    -IncludeLabs45 additionally deletes the seat's alert rules, action groups, Logic Apps, Event Grid
    subscription and lab certificates. Pod-level settings (role assignment, custom domain, autoscale)
    are not touched: they belong to the pod, not to a seat.

.EXAMPLE
    ./Reset-Seat.ps1 -Seat s07
.EXAMPLE
    ./Reset-Seat.ps1 -Seat s07 -IncludeLabs45
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^s[0-9]{2}$')] [string] $Seat,
    [switch] $IncludeLabs45,
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'class.config.json')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'modules/ClassKit.psm1') -Force

$plan = Get-ClassPlan -ConfigPath $ConfigPath
$null = Assert-AzSession -SubscriptionId $plan.SubscriptionId
$arm = 'https://management.azure.com'
$seatKey = $Seat.ToLowerInvariant()

$pod = @($plan.Pods | Where-Object { $_.Seats -contains $seatKey })
if ($pod.Count -eq 0) {
    throw ("Seat {0} is not in class.config.json." -f $seatKey)
}
$pod = $pod[0]
$apimId = Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $pod.ResourceGroup -Provider 'Microsoft.ApiManagement/service' -Name $pod.Apim

Write-Step ("Reset {0} on {1}" -f $seatKey, $pod.Apim)
$podPrimaryHost = Invoke-AzTsv @('functionapp', 'show', '--name', $pod.FuncPrimary, '--resource-group', $pod.ResourceGroup, '--query', 'defaultHostName || properties.defaultHostName')
$tokens = @{ APIM_ID = $apimId; SEAT = $seatKey; POD_PRIMARY_HOST = $podPrimaryHost }
$manifest = Join-Path -Path $PSScriptRoot -ChildPath 'payloads/apim/seat/manifest.json'
Invoke-ApimManifest -ApimId $apimId -ManifestPath $manifest -Tokens $tokens -GatewayKind 'v2'

# Pools first (they reference the single backends), then the single backends.
$listUrl = '{0}{1}/backends?api-version=2024-05-01' -f $arm, $apimId
$backends = Invoke-ArmRequest -Method get -Url $listUrl
$mine = @($backends.value | Where-Object { $_.name -like ('{0}-*' -f $seatKey) })
$ordered = @($mine | Where-Object { $_.properties.type -eq 'Pool' }) + @($mine | Where-Object { $_.properties.type -ne 'Pool' })
foreach ($backend in $ordered) {
    $url = '{0}{1}/backends/{2}?api-version=2024-05-01' -f $arm, $apimId, $backend.name
    Invoke-Az @('rest', '--method', 'delete', '--url', $url, '--headers', 'If-Match=*', '--output', 'none') -AllowFailure
    if ($LASTEXITCODE -eq 0) {
        Write-Good ("deleted backend {0}" -f $backend.name)
    }
    else {
        Write-Problem ("could not delete backend {0}" -f $backend.name)
    }
}
Write-Good ("{0} is back in the Lab 3 starter state" -f $seatKey)

if ($IncludeLabs45) {
    Write-Step ("Remove Lab 4 and Lab 5 resources of {0}" -f $seatKey)
    $subscriptionName = '{0}-cert-events' -f $seatKey
    $topicId = Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $pod.ResourceGroup -Provider 'Microsoft.EventGrid/systemTopics' -Name $pod.SystemTopic
    $null = Invoke-ArmRequest -Method delete -Url ('{0}{1}/eventSubscriptions/{2}?api-version=2022-06-15' -f $arm, $topicId, $subscriptionName) -AllowFailure

    $types = @('microsoft.insights/scheduledqueryrules', 'microsoft.insights/metricalerts', 'microsoft.insights/actiongroups', 'microsoft.logic/workflows')
    $resources = @(Invoke-AzJson @('resource', 'list', '--resource-group', $pod.ResourceGroup) | Where-Object { $null -ne $_ })
    $seatResources = @($resources | Where-Object {
            $types -contains ([string]$_.type).ToLowerInvariant() -and (
                ([string]$_.name) -like ('{0}-*' -f $seatKey) -or ([string]$_.name) -like ('logic-{0}-*' -f $seatKey))
        })
    # Rules first, then the action groups and Logic Apps they point to.
    $ordered = @($seatResources | Where-Object { ([string]$_.type) -match 'scheduledqueryrules|metricalerts' }) + @($seatResources | Where-Object { ([string]$_.type) -notmatch 'scheduledqueryrules|metricalerts' })
    foreach ($resource in $ordered) {
        Invoke-Az @('resource', 'delete', '--ids', [string]$resource.id, '--output', 'none') -AllowFailure
        Write-Good ("deleted {0}" -f $resource.name)
    }
    foreach ($certificate in @(('{0}-gateway-tls' -f $seatKey), ('{0}-shortlived' -f $seatKey))) {
        if (Test-AzCommand @('keyvault', 'certificate', 'show', '--vault-name', $pod.KeyVault, '--name', $certificate)) {
            $binding = Invoke-AzTsv @('apim', 'show', '--name', $pod.Apim, '--resource-group', $pod.ResourceGroup, '--query', 'hostnameConfigurations[].keyVaultId') -AllowFailure
            if ([string]$binding -like ('*/secrets/{0}*' -f $certificate)) {
                Write-Problem ("certificate {0} is bound to the pod custom domain and was kept" -f $certificate)
                continue
            }
            Invoke-Az @('keyvault', 'certificate', 'delete', '--vault-name', $pod.KeyVault, '--name', $certificate, '--output', 'none') -AllowFailure
            Write-Good ("deleted certificate {0}" -f $certificate)
        }
    }
    Write-Good ("{0}: Lab 4 and Lab 5 resources removed" -f $seatKey)
}
