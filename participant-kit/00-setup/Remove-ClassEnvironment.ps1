#Requires -Version 7.2
<#
.SYNOPSIS
    Deletes every chargeable resource the class kit created. Run it promptly after the course.

.DESCRIPTION
    1. Deletes the pod, hub and shared resource groups. In single resource group mode
       (config "resourceGroup") the group is kept and the class resources inside it are
       deleted one by one instead.
    2. Removes the pod CNAME records from the DNS zone (the zone itself is left alone).
    3. Deletes the echo API app registration.
    4. With -Purge, waits for the deletions and purges soft-deleted API Management services
       and Key Vaults so the names can be reused and nothing lingers.

    You must type the kit prefix to confirm.

.EXAMPLE
    ./Remove-ClassEnvironment.ps1
.EXAMPLE
    ./Remove-ClassEnvironment.ps1 -Purge
#>
[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'class.config.json'),
    [switch] $Purge
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'modules/ClassKit.psm1') -Force

$plan = Get-ClassPlan -ConfigPath $ConfigPath
$null = Assert-AzSession -SubscriptionId $plan.SubscriptionId

$groups = @(@($plan.Pods | ForEach-Object { $_.ResourceGroup }) + @($plan.ResourceGroupShared) | Select-Object -Unique)
Write-Step 'This will permanently delete:'
if ($plan.SingleResourceGroup) {
    Write-Info ("every class resource inside {0} (the group itself and non-class resources are kept)" -f $plan.ResourceGroupShared)
}
else {
    foreach ($group in $groups) {
        Write-Info $group
    }
}
$answer = Read-Host -Prompt ("Type the kit prefix ({0}) to confirm" -f $plan.Prefix)
if ($answer -ne $plan.Prefix) {
    Write-Problem 'Confirmation did not match. Nothing was deleted.'
    return
}

if ($plan.SingleResourceGroup) {
    # Single resource group mode: the group is shared with resources outside the class
    # (for example the DNS zone), so the class resources are deleted one by one.
    $rg = $plan.ResourceGroupShared

    Write-Step ("Delete learner-created alerting resources in {0}" -f $rg)
    $sweepTypes = @(
        'microsoft.insights/metricalerts', 'microsoft.insights/scheduledqueryrules',
        'microsoft.insights/autoscalesettings', 'microsoft.insights/actiongroups', 'microsoft.logic/workflows'
    )
    $seatPatterns = @()
    foreach ($pod in $plan.Pods) {
        foreach ($seat in $pod.Seats) {
            $seatPatterns += ('{0}-*' -f $seat)
            $seatPatterns += ('logic-{0}-*' -f $seat)
        }
    }
    $resources = @(Invoke-AzJson @('resource', 'list', '--resource-group', $rg) | Where-Object { $null -ne $_ })
    $sweep = @($resources | Where-Object {
            $type = ([string]$_.type).ToLowerInvariant()
            if ($sweepTypes -notcontains $type) {
                return $false
            }
            $name = [string]$_.name
            if ($name -like ('*{0}*' -f $plan.Prefix)) {
                return $true
            }
            foreach ($pattern in $seatPatterns) {
                if ($name -like $pattern) {
                    return $true
                }
            }
            return $false
        })
    # Autoscale settings may carry any name; match them through their target gateway instead.
    $autoscale = @(Invoke-AzJson @('monitor', 'autoscale', 'list', '--resource-group', $rg) -AllowFailure | Where-Object {
            $null -ne $_ -and [string]$_.targetResourceUri -like ('*{0}*' -f $plan.Prefix) -and ($sweep | ForEach-Object { [string]$_.id }) -notcontains [string]$_.id
        })
    # Alert rules first, then the autoscale settings, action groups and Logic Apps they use.
    $ordered = @($sweep | Where-Object { ([string]$_.type) -match 'metricalerts|scheduledqueryrules' })
    $ordered += @($autoscale)
    $ordered += @($sweep | Where-Object { ([string]$_.type) -notmatch 'metricalerts|scheduledqueryrules' })
    foreach ($resource in $ordered) {
        Invoke-Az @('resource', 'delete', '--ids', [string]$resource.id, '--output', 'none') -AllowFailure
        Write-Good ("deleted {0}" -f $resource.name)
    }

    Write-Step ("Delete the class resources in {0} (API Management deletion takes several minutes each)" -f $rg)
    $coreIds = @()
    foreach ($pod in $plan.Pods) {
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.Web/sites' -Name $pod.FuncPrimary
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.Web/sites' -Name $pod.FuncSecondary
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.ApiManagement/service' -Name $pod.Apim
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.EventGrid/systemTopics' -Name $pod.SystemTopic
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.KeyVault/vaults' -Name $pod.KeyVault
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.Insights/components' -Name $pod.AppInsights
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.ManagedIdentity/userAssignedIdentities' -Name $pod.GatewayIdentity
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.ManagedIdentity/userAssignedIdentities' -Name $pod.AlertIdentity
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.Storage/storageAccounts' -Name $pod.StoragePrimary
        $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.Storage/storageAccounts' -Name $pod.StorageSecondary
    }
    $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.ApiManagement/service' -Name $plan.ClassicApim
    $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.ManagedIdentity/userAssignedIdentities' -Name $plan.ClassicIdentity
    $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.OperationalInsights/workspaces' -Name $plan.WorkspacePrimary
    $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.OperationalInsights/workspaces' -Name $plan.WorkspaceSecondary
    $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.LoadTestService/loadTests' -Name $plan.LoadTestResource
    $coreIds += Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $rg -Provider 'Microsoft.Monitor/accounts' -Name $plan.MonitorWorkspace
    foreach ($id in $coreIds) {
        if (-not (Test-AzCommand @('resource', 'show', '--ids', $id))) {
            continue
        }
        Invoke-Az @('resource', 'delete', '--ids', $id, '--output', 'none') -AllowFailure
        if ($LASTEXITCODE -eq 0) {
            Write-Good ("deleted {0}" -f ($id -split '/')[-1])
        }
        else {
            Write-Problem ("could not delete {0}; delete it in the portal" -f $id)
        }
    }
    Write-Problem ("review {0} in the portal afterwards: empty App Service plans left over from the Function Apps can be removed by hand" -f $rg)
}
else {
    Write-Step 'Delete resource groups'
    foreach ($group in $groups) {
        if (Test-AzCommand @('group', 'show', '--name', $group)) {
            Invoke-Az @('group', 'delete', '--name', $group, '--yes', '--no-wait', '--output', 'none')
            Write-Good ("deletion started: {0}" -f $group)
        }
        else {
            Write-Info ("not found: {0}" -f $group)
        }
    }
}

Write-Step 'Remove subscription-level settings'
$arm = 'https://management.azure.com'
$activityUrl = '{0}/subscriptions/{1}/providers/Microsoft.Insights/diagnosticSettings/{2}?api-version=2021-05-01-preview' -f $arm, $plan.SubscriptionId, $plan.ActivityLogSetting
$null = Invoke-ArmRequest -Method delete -Url $activityUrl -AllowFailure
$associationUrl = '{0}/subscriptions/{1}/providers/Microsoft.Monitor/settings/default?api-version=2025-06-03-preview' -f $arm, $plan.SubscriptionId
$association = Invoke-ArmRequest -Method get -Url $associationUrl -AllowFailure
if ($null -ne $association -and [string]$association.properties.defaultAzureMonitorWorkspace -like ('*/{0}' -f $plan.MonitorWorkspace)) {
    $null = Invoke-ArmRequest -Method delete -Url $associationUrl -AllowFailure
}
Write-Good 'Activity Log diagnostic setting and Azure Monitor workspace association removed (if they existed)'

Write-Step 'Remove DNS records'
if (Test-AzCommand @('network', 'dns', 'zone', 'show', '--name', $plan.DnsZone, '--resource-group', $plan.DnsZoneResourceGroup)) {
    foreach ($pod in $plan.Pods) {
        Invoke-Az @(
            'network', 'dns', 'record-set', 'cname', 'delete', '--resource-group', $plan.DnsZoneResourceGroup,
            '--zone-name', $plan.DnsZone, '--name', $pod.Id, '--yes', '--output', 'none'
        ) -AllowFailure
    }
    Write-Good 'CNAME records removed'
}

Write-Step 'Delete the echo API app registration'
$echoAppId = Invoke-AzTsv @('ad', 'app', 'list', '--display-name', $plan.EchoAppName, '--query', '[0].appId')
if (-not [string]::IsNullOrWhiteSpace($echoAppId)) {
    Invoke-Az @('ad', 'app', 'delete', '--id', $echoAppId, '--output', 'none')
    Write-Good $plan.EchoAppName
}

if ($Purge) {
    if (-not $plan.SingleResourceGroup) {
        Write-Step 'Wait for resource group deletion (this can take 30 minutes or longer)'
        $deadline = (Get-Date).AddMinutes(90)
        while ((Get-Date) -lt $deadline) {
            $left = @($groups | Where-Object { Test-AzCommand @('group', 'show', '--name', $_) })
            if ($left.Count -eq 0) {
                break
            }
            Write-Info ("still deleting: {0}" -f ($left -join ', '))
            Start-Sleep -Seconds 60
        }
    }

    Write-Step 'Purge soft-deleted services and vaults'
    Invoke-Az @('apim', 'deletedservice', 'purge', '--service-name', $plan.ClassicApim, '--location', $plan.SecondaryLocation, '--output', 'none') -AllowFailure
    foreach ($pod in $plan.Pods) {
        Invoke-Az @('apim', 'deletedservice', 'purge', '--service-name', $pod.Apim, '--location', $plan.PrimaryLocation, '--output', 'none') -AllowFailure
        Invoke-Az @('keyvault', 'purge', '--name', $pod.KeyVault, '--location', $plan.PrimaryLocation, '--output', 'none') -AllowFailure
    }
    Write-Good 'purge requests sent'
}

Write-Step 'Final check'
Write-Info 'In the portal, open Cost Management and All resources, filter by tag classKit, and confirm nothing remains.'
Write-Info 'Remove the GitHub Copilot Business seats assigned for the class before the next billing cycle.'
