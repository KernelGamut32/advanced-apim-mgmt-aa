#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 3 tasks 6 and 7: changes the circuit breaker failure count using only the management REST API.

.DESCRIPTION
    Shows the full pattern you should use for any scripted change to API Management:
      1. get a Microsoft Entra token for Azure Resource Manager
      2. GET the entity and keep its ETag
      3. PATCH only the property you are changing, with If-Match set to that ETag
      4. GET again to verify
    If someone else changed the backend between steps 2 and 3, the PATCH fails with 412
    instead of silently overwriting their change.

.EXAMPLE
    ./Update-BreakerRule.ps1 -Seat s07 -FailureCount 5
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateRange(1, 100)] [int] $FailureCount = 5
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat

Write-Step '1. Token for Azure Resource Manager'
$token = Invoke-AzTsv @('account', 'get-access-token', '--resource', 'https://management.azure.com', '--query', 'accessToken')
$headers = @{ Authorization = ('Bearer {0}' -f $token) }
Write-Good 'token acquired (Microsoft Entra ID, your own identity and RBAC apply)'

Write-Step '2. GET the backend and its ETag'
$url = 'https://management.azure.com{0}/backends/{1}-echo-primary?api-version=2024-05-01' -f $context.ApimId, $context.Seat
$current = Invoke-RestMethod -Method Get -Uri $url -Headers $headers -ResponseHeadersVariable responseHeaders
$etag = [string]($responseHeaders['ETag'] | Select-Object -First 1)
$rules = @($current.properties.circuitBreaker.rules)
if ($rules.Count -eq 0 -or $null -eq $rules[0]) {
    throw 'The primary backend has no circuit breaker rule yet. Complete Task 4 first (or run the Lab 3 checkpoint with -ThroughTask 4).'
}
$before = $rules[0].failureCondition.count
Write-Info ("rule '{0}': failure count {1}, ETag {2}" -f $rules[0].name, $before, $etag)

Write-Step '3. PATCH the rule with If-Match'
$rules[0].failureCondition.count = $FailureCount
$patch = @{ properties = @{ circuitBreaker = @{ rules = @($rules) } } } | ConvertTo-Json -Depth 20
$patchHeaders = @{ Authorization = ('Bearer {0}' -f $token); 'If-Match' = $etag }
$null = Invoke-RestMethod -Method Patch -Uri $url -Headers $patchHeaders -ContentType 'application/json' -Body $patch
Write-Good 'PATCH accepted'

Write-Step '4. GET again to verify'
$after = Invoke-RestMethod -Method Get -Uri $url -Headers $headers
$now = @($after.properties.circuitBreaker.rules)[0].failureCondition.count
Write-Good ("failure count was {0}, is now {1}. Confirm it in the portal under Backends > your primary > Circuit breaker settings." -f $before, $now)
