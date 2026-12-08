#Requires -Version 7.2
<#
.SYNOPSIS
    Grants each learner the Azure roles the labs need. Safe to rerun.

.DESCRIPTION
    Reads seatUsers from class.config.json (user principal names or object IDs).
    Requires an operator who can create role assignments (Owner or User Access Administrator).

    Role                                   Scope                     Needed for
    Reader                                 shared and hub groups     fleet queries, config review, classic metrics
    Contributor                            own pod group             backends, policies, alerts, autoscale, Logic Apps
    Log Analytics Contributor              primary workspace         saving KQL functions (Labs 1 and 2)
    Key Vault Certificates Officer         pod Key Vault             creating certificates (Lab 4)
    Key Vault Secrets User                 pod Key Vault             reading the Teams webhook secret
    Role Based Access Control Administrator pod Key Vault            Lab 4 task 2 (grant the gateway identity access)
    Monitoring Contributor                 Azure Monitor workspace   saving agent investigations as issues (Lab 5 task 8)
    Load Test Contributor                  load testing resource     running the pod load test (Lab 5)

.EXAMPLE
    ./Set-SeatAccess.ps1
#>
[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'class.config.json')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'modules/ClassKit.psm1') -Force

$plan = Get-ClassPlan -ConfigPath $ConfigPath
$null = Assert-AzSession -SubscriptionId $plan.SubscriptionId
$sub = $plan.SubscriptionId

function Grant-Role {
    param([string] $Role, [string] $ObjectId, [string] $Scope)
    Invoke-Az @(
        'role', 'assignment', 'create', '--role', $Role, '--assignee-object-id', $ObjectId,
        '--assignee-principal-type', 'User', '--scope', $Scope, '--output', 'none'
    )
}

$sharedScope = '/subscriptions/{0}/resourceGroups/{1}' -f $sub, $plan.ResourceGroupShared
$hubScope = '/subscriptions/{0}/resourceGroups/{1}' -f $sub, $plan.Hub.ResourceGroup
$workspaceScope = Get-ResourceId -SubscriptionId $sub -ResourceGroup $plan.ResourceGroupShared -Provider 'Microsoft.OperationalInsights/workspaces' -Name $plan.WorkspacePrimary
$loadTestScope = Get-ResourceId -SubscriptionId $sub -ResourceGroup $plan.ResourceGroupShared -Provider 'Microsoft.LoadTestService/loadTests' -Name $plan.LoadTestResource

$monitorWorkspaceScope = Get-ResourceId -SubscriptionId $sub -ResourceGroup $plan.ResourceGroupShared -Provider 'Microsoft.Monitor/accounts' -Name $plan.MonitorWorkspace
$hasMonitorWorkspace = Test-AzCommand @('monitor', 'account', 'show', '--name', $plan.MonitorWorkspace, '--resource-group', $plan.ResourceGroupShared)

$granted = 0
$skipped = 0
foreach ($pod in $plan.Pods) {
    Write-Step ("Access for {0}" -f $pod.Id)
    $podScope = '/subscriptions/{0}/resourceGroups/{1}' -f $sub, $pod.ResourceGroup
    $vaultScope = Get-ResourceId -SubscriptionId $sub -ResourceGroup $pod.ResourceGroup -Provider 'Microsoft.KeyVault/vaults' -Name $pod.KeyVault
    foreach ($seat in $pod.Seats) {
        $user = [string]$plan.Config.seatUsers.$seat
        if ([string]::IsNullOrWhiteSpace($user)) {
            Write-Problem ("{0}: no user in seatUsers, skipped" -f $seat)
            $skipped++
            continue
        }
        $objectId = $user
        if ($user -notmatch '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') {
            $objectId = Invoke-AzTsv @('ad', 'user', 'show', '--id', $user, '--query', 'id') -AllowFailure
            if ([string]::IsNullOrWhiteSpace($objectId)) {
                Write-Problem ("{0}: user '{1}' was not found in this tenant, skipped" -f $seat, $user)
                $skipped++
                continue
            }
        }
        # In single resource group mode the shared and hub scopes are the same group.
        foreach ($readScope in @(@($sharedScope, $hubScope) | Select-Object -Unique)) {
            Grant-Role -Role 'Reader' -ObjectId $objectId -Scope $readScope
        }
        Grant-Role -Role 'Contributor' -ObjectId $objectId -Scope $podScope
        Grant-Role -Role 'Log Analytics Contributor' -ObjectId $objectId -Scope $workspaceScope
        Grant-Role -Role 'Key Vault Certificates Officer' -ObjectId $objectId -Scope $vaultScope
        Grant-Role -Role 'Key Vault Secrets User' -ObjectId $objectId -Scope $vaultScope
        Grant-Role -Role 'Role Based Access Control Administrator' -ObjectId $objectId -Scope $vaultScope
        Grant-Role -Role 'Load Test Contributor' -ObjectId $objectId -Scope $loadTestScope
        if ($hasMonitorWorkspace) {
            # Saving an observability agent investigation as an issue needs a role on the Azure Monitor workspace.
            Grant-Role -Role 'Monitoring Contributor' -ObjectId $objectId -Scope $monitorWorkspaceScope
        }
        Write-Good ("{0}: {1}" -f $seat, $user)
        $granted++
    }
}

Write-Step 'Summary'
Write-Info ("{0} seats granted, {1} skipped" -f $granted, $skipped)
Write-Info 'Role assignments can take a few minutes to take effect. Learners should sign out and in again if a portal blade still shows no access.'
