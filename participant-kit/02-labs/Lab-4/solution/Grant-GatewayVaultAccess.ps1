#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 4 task 2 (pod-level step): gives the gateway's managed identity the Key Vault Secrets User role on the pod vault.

.DESCRIPTION
    API Management reads a Key Vault certificate through its SECRET endpoint (that is where the private key lives),
    so the role it needs is Key Vault Secrets User, not a certificates role.
    The script is safe to run twice: it checks for an existing assignment first.
    -Remove deletes the assignment again (used in Demo 2.B to show the cached-certificate failure mode).

.EXAMPLE
    ./Grant-GatewayVaultAccess.ps1 -Seat s01
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [switch] $Remove,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
if (-not (Test-PodDriver -Context $context -Lab 4 -Force:$Force)) {
    return
}

$role = 'Key Vault Secrets User'
Write-Step ("{0} on {1} for {2}" -f $role, $context.KeyVaultName, $context.GatewayIdentityName)
$existing = @(Invoke-AzJson @(
        'role', 'assignment', 'list', '--assignee-object-id', $context.GatewayIdentityPrincipalId,
        '--scope', $context.KeyVaultId, '--role', $role
    ) | Where-Object { $null -ne $_ })

if ($Remove) {
    if ($existing.Count -eq 0) {
        Write-Info 'No vault-level assignment exists. Nothing to remove.'
        return
    }
    foreach ($assignment in $existing) {
        Invoke-Az @('role', 'assignment', 'delete', '--ids', [string]$assignment.id, '--output', 'none')
    }
    Write-Good 'Role assignment removed. The gateway keeps serving its cached certificate; the next sync will fail.'
    return
}

if ($existing.Count -gt 0) {
    Write-Good 'The assignment already exists.'
}
else {
    Invoke-Az @(
        'role', 'assignment', 'create', '--role', $role, '--assignee-object-id', $context.GatewayIdentityPrincipalId,
        '--assignee-principal-type', 'ServicePrincipal', '--scope', $context.KeyVaultId, '--output', 'none'
    )
    Write-Good 'Role assigned. Azure RBAC changes can take a few minutes to take effect.'
}
Write-Info ("Identity principal (object) ID: {0}" -f $context.GatewayIdentityPrincipalId)
Write-Info ("Identity client ID:             {0}" -f $context.GatewayIdentityClientId)
