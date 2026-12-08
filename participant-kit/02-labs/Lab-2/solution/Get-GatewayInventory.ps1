#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 2 task 4: counts APIs, products and named values on every class gateway through the management API.

.DESCRIPTION
    Azure Resource Graph indexes the API Management service resource but not its child resources.
    This script lists them through Azure Resource Manager and prints one row per gateway.
    It is also a handy weekly configuration review for a real estate.

.EXAMPLE
    ./Get-GatewayInventory.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$services = @(Invoke-AzJson @('resource', 'list', '--resource-type', 'Microsoft.ApiManagement/service'))
$services = @($services | Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.tags.classKit) })
if ($services.Count -eq 0) {
    throw 'No class gateways are visible to your account.'
}

$rows = @()
foreach ($service in $services) {
    $base = 'https://management.azure.com{0}' -f $service.id
    $apis = Invoke-ArmRequest -Method get -Url ('{0}/apis?api-version=2024-05-01' -f $base)
    $products = Invoke-ArmRequest -Method get -Url ('{0}/products?api-version=2024-05-01' -f $base)
    $namedValues = Invoke-ArmRequest -Method get -Url ('{0}/namedValues?api-version=2024-05-01' -f $base)
    $backends = Invoke-ArmRequest -Method get -Url ('{0}/backends?api-version=2024-05-01' -f $base)
    $fromKeyVault = @($namedValues.value | Where-Object { $null -ne $_.properties.keyVault })
    $rows += [pscustomobject]@{
        Gateway             = $service.name
        Location            = $service.location
        Tier                = $service.sku.name
        Units               = $service.sku.capacity
        Apis                = @($apis.value).Count
        Products            = @($products.value).Count
        Backends            = @($backends.value).Count
        NamedValues         = @($namedValues.value).Count
        KeyVaultNamedValues = $fromKeyVault.Count
    }
}
$rows | Sort-Object -Property Gateway | Format-Table -AutoSize
