#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 2 checkpoint: saves the Lab 2 functions (fleet health, capacity forecast, volume anomalies, error trend) in the workspace for your seat.

.DESCRIPTION
    Use it if you could not finish Task 7. Lab 5 task 4 calls the capacity forecast function by name.
    Safe to run more than once; it overwrites only functions that carry your seat prefix.

.EXAMPLE
    ./Restore-Lab2.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$tokens = @{
    SEAT           = $context.Seat
    GATEWAY        = $context.ApimName
    WORKSPACE_WEST = $context.WorkspaceName
    WORKSPACE_EAST = $context.WorkspaceEastName
}

Write-Step ("Saving Lab 2 functions for {0} in {1}" -f $context.Seat, $context.WorkspaceName)
$files = @(Get-ChildItem -LiteralPath (Join-Path -Path $PSScriptRoot -ChildPath 'functions') -Filter '*.json')
foreach ($file in $files) {
    $body = Expand-Tokens -Text (Get-Content -Raw -LiteralPath $file.FullName) -Tokens $tokens -AllowUnresolved
    $searchId = 'class-{0}-{1}' -f $context.Seat, $file.BaseName.Replace('_', '-')
    $url = 'https://management.azure.com{0}/savedSearches/{1}?api-version=2020-08-01' -f $context.WorkspaceId, $searchId
    $null = Invoke-ArmRequest -Method put -Url $url -Body $body
    Write-Good ("{0}_{1}" -f $context.Seat, $file.BaseName)
}
Write-Info 'Functions can take a minute or two to appear in the Logs pane. Call one by name to confirm.'
