#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 5 task 7: ground truth for the Azure Copilot answer. Lists every backend and whether it has a circuit breaker rule.

.DESCRIPTION
    Reads the backends of your pod gateway through the management REST API.
    A pool has no breaker of its own: its member backends decide. Pools are listed for completeness.

.EXAMPLE
    ./Find-BackendsWithoutBreaker.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$url = 'https://management.azure.com{0}/backends?api-version=2024-05-01' -f $context.ApimId
$list = Invoke-ArmRequest -Method get -Url $url
$rows = @()
foreach ($backend in @($list.value)) {
    if ($null -eq $backend) {
        continue
    }
    $kind = 'Single'
    if ([string]$backend.properties.type -eq 'Pool') {
        $kind = 'Pool'
    }
    $rules = @($backend.properties.circuitBreaker.rules | Where-Object { $null -ne $_ })
    $breaker = 'NONE'
    if ($kind -eq 'Pool') {
        $breaker = 'n/a (members decide)'
    }
    elseif ($rules.Count -gt 0) {
        $rule = $rules[0]
        $condition = '{0} failures' -f $rule.failureCondition.count
        if ($null -ne $rule.failureCondition.percentage) {
            $condition = '{0} percent failures' -f $rule.failureCondition.percentage
        }
        $breaker = '{0} in {1}, trip {2}' -f $condition, $rule.failureCondition.interval, $rule.tripDuration
    }
    $rows += [pscustomobject]@{ Backend = [string]$backend.name; Kind = $kind; CircuitBreaker = $breaker; Url = [string]$backend.properties.url }
}
$missing = @($rows | Where-Object { $_.CircuitBreaker -eq 'NONE' })
Write-Step ("{0}: {1} backends, {2} single backends without a circuit breaker" -f $context.ApimName, $rows.Count, $missing.Count)
$rows | Sort-Object -Property 'Kind', 'Backend' | Format-Table -AutoSize -Wrap
Write-Info 'Compare this list with the Azure Copilot answer. Which backends did it miss, and which did it invent?'
