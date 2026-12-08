#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 task 3: produces a burst of 5xx responses on your own API so that your dynamic alert has something to detect.

.DESCRIPTION
    Calls GET /<seat>/echo/fail at a steady rate. Every call returns 500 from your echo backend, which the
    gateway counts under GatewayResponseCodeCategory = 5xx. Run it in a second terminal; it prints one line
    per minute. A dynamic alert needs 2 anomalous five-minute periods, so the default run is 12 minutes.

.EXAMPLE
    ./Send-ErrorBurst.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateRange(1, 30)] [int] $Minutes = 12,
    [ValidateRange(1, 5)] [int] $RequestsPerSecond = 2
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
if ([string]::IsNullOrWhiteSpace($context.SeatKey)) {
    throw 'Your subscription key could not be read. Ask the instructor.'
}
$url = '{0}/{1}/echo/fail' -f $context.GatewayUrl, $context.Seat
$headers = @{ 'Ocp-Apim-Subscription-Key' = $context.SeatKey }
$end = (Get-Date).AddMinutes($Minutes)
$sent = 0
$errors = 0
$minuteMark = (Get-Date).AddMinutes(1)

Write-Step ("Error burst on {0}: {1} requests per second for {2} minutes" -f $url, $RequestsPerSecond, $Minutes)
while ((Get-Date) -lt $end) {
    $tick = Get-Date
    for ($i = 0; $i -lt $RequestsPerSecond; $i++) {
        try {
            $response = Invoke-WebRequest -Uri $url -Headers $headers -SkipHttpErrorCheck -TimeoutSec 15
            $sent++
            if ([int]$response.StatusCode -ge 500) {
                $errors++
            }
        }
        catch {
            $sent++
        }
    }
    if ((Get-Date) -ge $minuteMark) {
        Write-Info ("{0:HH:mm:ss}  sent {1}, of which 5xx {2}" -f (Get-Date), $sent, $errors)
        $minuteMark = (Get-Date).AddMinutes(1)
    }
    $elapsedMs = ((Get-Date) - $tick).TotalMilliseconds
    if ($elapsedMs -lt 1000) {
        Start-Sleep -Milliseconds ([int](1000 - $elapsedMs))
    }
}
Write-Good ("Burst finished: {0} requests, {1} answered with 5xx. Your Sev 1 alert should have fired by now." -f $sent, $errors)
