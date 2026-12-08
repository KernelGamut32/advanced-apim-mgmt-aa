#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 3 task 8: compliance check that flags every backend whose URL uses http instead of https.

.DESCRIPTION
    Suitable as a recurring check in a pipeline: exit code 1 when anything is flagged.

.EXAMPLE
    ./Find-InsecureBackends.ps1 -Seat s07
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
$all = @($list.value)
$flagged = @($all | Where-Object { [string]$_.properties.url -like 'http://*' })

Write-Step ("{0}: {1} backends checked, {2} flagged" -f $context.ApimName, $all.Count, $flagged.Count)
$flagged | ForEach-Object {
    [pscustomobject]@{ Backend = $_.name; Url = $_.properties.url; Description = $_.properties.description }
} | Format-Table -AutoSize -Wrap

if ($flagged.Count -gt 0) {
    exit 1
}
exit 0
