#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 3 checkpoint: brings your seat's backends, pool and API policy to the state after a given task.

.DESCRIPTION
    -ThroughTask 1  two named backends; your API uses the primary
    -ThroughTask 2  round-robin pool
    -ThroughTask 3  priority pool (primary 1, secondary 2)
    -ThroughTask 4  circuit breaker on the primary (3 failures in 1 minute, trip 2 minutes)
    -ThroughTask 5  round-robin pool with session affinity
    -ThroughTask 7  breaker failure count raised to 5 (the end state of the lab; this is the default)

    The checkpoint requests the managed identity token in the API policy. That is equivalent to the
    credential you set on the Backend resource in the portal, and it can be scripted with documented APIs.

.EXAMPLE
    ./Restore-Lab3.ps1 -Seat s07 -ThroughTask 4
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateSet(1, 2, 3, 4, 5, 7)] [int] $ThroughTask = 7
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$tokens = @{
    APIM_ID                    = $context.ApimId
    SEAT                       = $context.Seat
    PRIMARY_BACKEND_HOST       = $context.PrimaryBackendHost
    SECONDARY_BACKEND_HOST     = $context.SecondaryBackendHost
    ECHO_AUDIENCE              = $context.EchoAudience
    GATEWAY_IDENTITY_CLIENT_ID = $context.GatewayIdentityClientId
}

Write-Step ("Lab 3 checkpoint for {0}: state after task {1}" -f $context.Seat, $ThroughTask)
$manifest = Join-Path -Path $PSScriptRoot -ChildPath ('state-after-task{0}.json' -f $ThroughTask)
Invoke-ApimManifest -ApimId $context.ApimId -ManifestPath $manifest -Tokens $tokens -GatewayKind 'v2'

Write-Step 'Verify'
Start-Sleep -Seconds 5
$url = '{0}/{1}/echo/ok' -f $context.GatewayUrl, $context.Seat
$response = Invoke-GatewayRequest -Url $url -SubscriptionKey $context.SeatKey
if ($response.Status -eq 200) {
    Write-Good ("{0} returned 200 from backend region '{1}'" -f $url, $response.Region)
}
else {
    Write-Problem ("{0} returned {1}. Policy changes can take up to a minute to reach the gateway; try the call again." -f $url, $response.Status)
}
