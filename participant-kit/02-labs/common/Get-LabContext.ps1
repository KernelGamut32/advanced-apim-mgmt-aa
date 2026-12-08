#Requires -Version 7.2
<#
.SYNOPSIS
    Loads everything you need for the labs into a $Lab variable. Run it once per terminal session.

.DESCRIPTION
    Finds your pod from your seat number by reading resource tags, then collects the names of your
    gateway, workspace, Key Vault, backends and identities, plus your personal subscription key.
    It also loads helper commands such as Invoke-GatewayRequest and Get-ServedCertificate.

    With -Personalize it copies the lab folders to my-labs-<seat> and fills in every placeholder
    (__SEAT__, __GATEWAY__, __WORKSPACE_WEST__ and so on), so starter and solution files run as they are.

.PARAMETER Seat
    Your seat, s01 to s15. The instructor uses s00. Inside your personalized folder (my-labs-s07)
    you can leave it out: the script reads the seat from the folder name.

.EXAMPLE
    ./common/Get-LabContext.ps1 -Seat s07 -Personalize
.EXAMPLE
    ./common/Get-LabContext.ps1 -Seat s07
    $Lab.GatewayUrl
.EXAMPLE
    ../common/Get-LabContext.ps1
    From my-labs-s07/Lab-3: loads the context for seat s07.
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [switch] $Personalize,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'ClassKit.psm1') -Force -Global

if ([string]::IsNullOrWhiteSpace($Seat)) {
    $folderSeat = Get-SeatFromFolder -Path $PSScriptRoot
    if ([string]::IsNullOrEmpty($folderSeat)) {
        throw 'Add your seat number, for example: ./common/Get-LabContext.ps1 -Seat s07 -Personalize'
    }
    $Seat = $folderSeat
}

$null = Assert-AzSession
Write-Step ("Finding the lab environment for seat {0}" -f $Seat.ToLowerInvariant())
$context = Get-PodContext -Seat $Seat
$global:Lab = $context

Write-Step 'Your lab environment (also available as $Lab)'
$show = [ordered]@{
    'Seat / pod'            = '{0} / {1}' -f $context.Seat, $context.Pod
    'Pod drivers'           = 'Lab 4: {0}   Lab 5: {1}' -f $context.Lab4Driver, $context.Lab5Driver
    'Pod resource group'    = $context.PodResourceGroup
    'Gateway (Standard v2)' = $context.ApimName
    'Gateway URL'           = $context.GatewayUrl
    'Your API'              = '{0}/{1}/echo' -f $context.GatewayUrl, $context.Seat
    'Classic gateway'       = $context.ClassicApimName
    'Workspace (West)'      = $context.WorkspaceName
    'Workspace (East)'      = $context.WorkspaceEastName
    'Key Vault'             = $context.KeyVaultName
    'Primary backend'       = $context.PrimaryBackendHost
    'Secondary backend'     = $context.SecondaryBackendHost
    'Gateway identity'      = '{0} (client id {1})' -f $context.GatewayIdentityName, $context.GatewayIdentityClientId
    'Backend audience'      = $context.EchoAudience
    'Custom domain'         = $context.CustomDomain
    'Alert identity'        = $context.AlertIdentityName
    'Load test'             = '{0} in {1}' -f $context.LoadTestId, $context.LoadTestResource
}
foreach ($label in $show.Keys) {
    Write-Host ('    {0,-24} {1}' -f $label, $show[$label])
}
if ([string]::IsNullOrWhiteSpace($context.SeatKey)) {
    Write-Problem 'Your subscription key could not be read. Tell the instructor before Lab 3.'
}
else {
    Write-Good 'Your subscription key is in $Lab.SeatKey'
}

if ($Personalize) {
    $labsRoot = Split-Path -Parent -Path $PSScriptRoot
    $target = Join-Path -Path $labsRoot -ChildPath ('my-labs-{0}' -f $context.Seat)
    Write-Step ("Personalizing lab files into {0}" -f $target)
    if (Test-Path -LiteralPath $target) {
        if (-not $Force) {
            Write-Problem 'That folder already exists and may contain your work. Nothing was changed. Add -Force to replace it.'
            return
        }
        Remove-Item -LiteralPath $target -Recurse -Force
    }
    $null = New-Item -ItemType Directory -Path $target
    $folders = @(Get-ChildItem -LiteralPath $labsRoot -Directory | Where-Object { $_.Name -like 'Lab-*' -or $_.Name -eq 'common' })
    foreach ($folder in $folders) {
        Copy-Item -LiteralPath $folder.FullName -Destination $target -Recurse
    }
    $changed = Expand-TokensInFolder -Path $target -Tokens (Get-LabTokens -Context $context)
    Write-Good ("{0} files personalized. Work in {1} from now on." -f $changed, $target)
}
