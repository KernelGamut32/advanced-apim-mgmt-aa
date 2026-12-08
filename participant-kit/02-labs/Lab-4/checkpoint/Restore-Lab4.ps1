#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 4 checkpoint: brings your seat to the state after a given task by running the solution scripts in order.

.DESCRIPTION
    Per-seat steps (always run, up to -ThroughTask):
      1  certificate contact and your certificate <seat>-gateway-tls (12 months, auto-renew 30 days before expiry)
      5  your alert rule <seat>-cert-expiry (threshold 30 days)
      6  your Logic App logic-<seat>-certs and your event subscription <seat>-cert-events
      7  your short-lived test certificate <seat>-shortlived
    Pod-level steps (only with -IncludePodSteps, and only for the pod driver unless -Force is added):
      2  Key Vault Secrets User for the gateway identity
      3  custom domain bound to <seat>-gateway-tls

.EXAMPLE
    ./Restore-Lab4.ps1 -Seat s07 -ThroughTask 6
.EXAMPLE
    ./Restore-Lab4.ps1 -Seat s06 -ThroughTask 3 -IncludePodSteps
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [ValidateRange(1, 7)] [int] $ThroughTask = 7,
    [switch] $IncludePodSteps,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
$solution = Join-Path -Path $PSScriptRoot -ChildPath '../solution'
$certificateName = '{0}-gateway-tls' -f $context.Seat

function New-LabCertificate {
    param([string] $Name, [string] $PolicyFile)
    $exists = Test-AzCommand @('keyvault', 'certificate', 'show', '--vault-name', $context.KeyVaultName, '--name', $Name)
    if ($exists) {
        Write-Good ("certificate {0} already exists" -f $Name)
        return
    }
    $policy = Expand-Tokens -Text (Get-Content -Raw -LiteralPath $PolicyFile) -Tokens @{ CUSTOM_DOMAIN = $context.CustomDomain } -AllowUnresolved
    $policyFileResolved = New-KitTempFile -Content $policy
    try {
        Invoke-Az @('keyvault', 'certificate', 'create', '--vault-name', $context.KeyVaultName, '--name', $Name, '--policy', ('@{0}' -f $policyFileResolved), '--output', 'none')
    }
    finally {
        Remove-Item -LiteralPath $policyFileResolved -Force -ErrorAction SilentlyContinue
    }
    Write-Good ("certificate {0} created" -f $Name)
}

Write-Step ("Lab 4 checkpoint for {0}: through task {1}" -f $context.Seat, $ThroughTask)

# Task 1
$me = Invoke-AzTsv @('account', 'show', '--query', 'user.name')
if ($me -like '*@*') {
    Invoke-Az @('keyvault', 'certificate', 'contact', 'add', '--vault-name', $context.KeyVaultName, '--email', $me, '--output', 'none') -AllowFailure
}
New-LabCertificate -Name $certificateName -PolicyFile (Join-Path -Path $solution -ChildPath 'cert-policy.json')

# Tasks 2 and 3 (pod-level)
if ($ThroughTask -ge 2 -and $IncludePodSteps) {
    & (Join-Path -Path $solution -ChildPath 'Grant-GatewayVaultAccess.ps1') -Seat $context.Seat -Force:$Force
}
if ($ThroughTask -ge 3 -and $IncludePodSteps) {
    Write-Info 'Waiting 60 seconds for the role assignment to take effect'
    Start-Sleep -Seconds 60
    & (Join-Path -Path $solution -ChildPath 'Set-GatewayCustomDomain.ps1') -Seat $context.Seat -Force:$Force
}
if ($ThroughTask -ge 2 -and -not $IncludePodSteps) {
    Write-Info 'Pod-level steps (tasks 2 and 3) were skipped. Your pod driver runs them, or add -IncludePodSteps.'
}

# Task 5
if ($ThroughTask -ge 5) {
    & (Join-Path -Path $solution -ChildPath 'New-CertExpiryAlert.ps1') -Seat $context.Seat
}

# Task 6
if ($ThroughTask -ge 6) {
    & (Join-Path -Path $solution -ChildPath 'Deploy-CertNotifier.ps1') -Seat $context.Seat
    & (Join-Path -Path $solution -ChildPath 'New-CertEventSubscription.ps1') -Seat $context.Seat
}

# Task 7
if ($ThroughTask -ge 7) {
    New-LabCertificate -Name ('{0}-shortlived' -f $context.Seat) -PolicyFile (Join-Path -Path $solution -ChildPath 'cert-policy-shortlived.json')
    Write-Info 'A Teams card for the short-lived certificate should arrive within a minute or two.'
}
Write-Good 'Checkpoint complete.'
