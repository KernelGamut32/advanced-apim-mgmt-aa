#Requires -Version 7.2
<#
.SYNOPSIS
    A flight recorder for your pod gateway: CPU now, the 30-minute average that alerts and autoscale use, and the unit count.

.DESCRIPTION
    Prints one line per minute. Run it in a second terminal and leave it running during Lab 5.
      cpu now       the latest one-minute value of CPU Percentage of Gateway (metrics lag by 1 to 3 minutes)
      avg 30 min    the number your static alert and the scale-out rule compare with 70
      avg 45 min    the number the scale-in rule compares with 35
      units         the gateway's current scale units
    A note appears when a threshold is crossed or the unit count changes. Stop with Ctrl+C.

.PARAMETER Seat
    Your seat. Inside your personalized folder (my-labs-s07) you can leave it out.

.EXAMPLE
    ../common/Watch-Gateway.ps1 -Seat s07
.EXAMPLE
    ../common/Watch-Gateway.ps1
    From my-labs-s07/Lab-5: watches the gateway of seat s07's pod.
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateRange(1, 240)] [int] $Minutes = 180
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'ClassKit.psm1') -Force

if ([string]::IsNullOrWhiteSpace($Seat)) {
    $folderSeat = Get-SeatFromFolder -Path $PSScriptRoot
    if ([string]::IsNullOrEmpty($folderSeat)) {
        throw 'Add your seat number, for example: ../common/Watch-Gateway.ps1 -Seat s07'
    }
    $Seat = $folderSeat
}

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
Write-Step ("Watching {0} for {1} minutes (Ctrl+C to stop)" -f $context.ApimName, $Minutes)
Write-Host ('    {0,-9} {1,8} {2,11} {3,11} {4,6}  {5}' -f 'time', 'cpu now', 'avg 30 min', 'avg 45 min', 'units', 'note')

$end = (Get-Date).AddMinutes($Minutes)
$lastUnits = $null
$wasAbove = $false
$wasBelow = $false
while ((Get-Date) -lt $end) {
    $loopStart = Get-Date
    $note = ''
    try {
        $points = @(Get-GatewayMetric -ResourceId $context.ApimId -Metric 'CpuPercent_Gateway' -Minutes 45 | Sort-Object -Property 'Time')
        $now = 0.0
        $avg30 = 0.0
        $avg45 = 0.0
        if ($points.Count -gt 0) {
            $now = [double]$points[-1].Value
            $avg45 = [math]::Round((($points | Measure-Object -Property 'Value' -Average).Average), 1)
            $recent = @($points | Select-Object -Last 30)
            $avg30 = [math]::Round((($recent | Measure-Object -Property 'Value' -Average).Average), 1)
        }
        $service = Invoke-AzJson @('apim', 'show', '--name', $context.ApimName, '--resource-group', $context.PodResourceGroup)
        $units = [int]$service.sku.capacity
        if ($null -ne $lastUnits -and $units -ne $lastUnits) {
            $note = 'UNITS CHANGED {0} -> {1}' -f $lastUnits, $units
        }
        elseif ([string]$service.provisioningState -ne 'Succeeded') {
            $note = 'gateway state: {0}' -f $service.provisioningState
        }
        elseif ($avg30 -gt 70 -and -not $wasAbove) {
            $note = '30-minute average is above 70: static alert and scale-out conditions are met'
        }
        elseif ($points.Count -ge 40 -and $avg45 -lt 35 -and $wasAbove -and -not $wasBelow) {
            $note = '45-minute average is below 35: scale-in condition is met (cool-down may still apply)'
            $wasBelow = $true
        }
        if ($avg30 -gt 70) {
            $wasAbove = $true
        }
        $lastUnits = $units
        Write-Host ('    {0,-9} {1,8:N1} {2,11:N1} {3,11:N1} {4,6}  {5}' -f (Get-Date).ToString('HH:mm:ss'), $now, $avg30, $avg45, $units, $note)
    }
    catch {
        Write-Host ('    {0,-9} read failed: {1}' -f (Get-Date).ToString('HH:mm:ss'), $_.Exception.Message)
    }
    $elapsed = ((Get-Date) - $loopStart).TotalSeconds
    if ($elapsed -lt 60) {
        Start-Sleep -Seconds ([int](60 - $elapsed))
    }
}
