#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 3 task 5: sets your pool to round-robin with session affinity through the management API.

.DESCRIPTION
    Session affinity is a property of the pool: pool.sessionAffinity.sessionId { source: 'cookie', name }.
    It needs a preview API version (2025-03-01-preview at the time of writing).
    Use -Mode Priority to put the pool back to priority mode without affinity.

.EXAMPLE
    ./Set-PoolAffinity.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateSet('RoundRobinWithAffinity', 'Priority')] [string] $Mode = 'RoundRobinWithAffinity'
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$file = 'pool-roundrobin-affinity.json'
$apiVersion = '2025-03-01-preview'
if ($Mode -eq 'Priority') {
    $file = 'pool-priority.json'
    $apiVersion = '2024-05-01'
}
$template = Get-Content -Raw -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath $file)
$body = Expand-Tokens -Text $template -Tokens @{ APIM_ID = $context.ApimId; SEAT = $context.Seat } -AllowUnresolved
$url = 'https://management.azure.com{0}/backends/{1}-echo-pool?api-version={2}' -f $context.ApimId, $context.Seat, $apiVersion
$result = Invoke-ArmRequest -Method put -Url $url -Body $body
Write-Good ("pool {0} updated: {1}" -f $result.name, $Mode)
$result.properties.pool | ConvertTo-Json -Depth 8
