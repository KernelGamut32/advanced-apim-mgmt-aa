#Requires -Version 7.2
<#
.SYNOPSIS
    Lab 4 task 3 (pod-level step): binds the pod custom domain to a Key Vault certificate on the gateway.

.DESCRIPTION
    Reads the gateway's current host name list, adds (or replaces) the custom gateway host name with a
    reference to the certificate's SECRET identifier, and sends the list back. The reference carries no
    version, so the gateway follows new certificate versions on its own.
    The gateway keeps serving traffic on its default host name while the change is applied.

.PARAMETER CertificateName
    Key Vault certificate to bind. Default: <seat>-gateway-tls.

.EXAMPLE
    ./Set-GatewayCustomDomain.ps1 -Seat s01
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [string] $CertificateName,
    [ValidateRange(1, 60)] [int] $WaitMinutes = 20,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../common/ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat
if (-not (Test-PodDriver -Context $context -Lab 4 -Force:$Force)) {
    return
}
if ([string]::IsNullOrWhiteSpace($CertificateName)) {
    $CertificateName = '{0}-gateway-tls' -f $context.Seat
}

Write-Step ("Certificate {0} in {1}" -f $CertificateName, $context.KeyVaultName)
$enabled = Invoke-AzTsv @('keyvault', 'certificate', 'show', '--vault-name', $context.KeyVaultName, '--name', $CertificateName, '--query', 'attributes.enabled')
if ($enabled -ne 'true') {
    throw ("Certificate {0} was not found or is not enabled. Complete Task 1 first." -f $CertificateName)
}
# No version in the identifier: that is what lets the gateway pick up renewed versions.
$secretId = '{0}/secrets/{1}' -f $context.KeyVaultUri, $CertificateName
Write-Good ("Key Vault reference: {0}" -f $secretId)

Write-Step ("Reading host names on {0}" -f $context.ApimName)
$serviceUrl = 'https://management.azure.com{0}?api-version=2024-05-01' -f $context.ApimId
$service = Invoke-ArmRequest -Method get -Url $serviceUrl
$hostNames = @()
foreach ($entry in @($service.properties.hostnameConfigurations)) {
    if ($null -eq $entry -or [string]$entry.hostName -eq $context.CustomDomain) {
        continue
    }
    $kept = [ordered]@{
        type                       = [string]$entry.type
        hostName                   = [string]$entry.hostName
        negotiateClientCertificate = [bool]$entry.negotiateClientCertificate
        defaultSslBinding          = [bool]$entry.defaultSslBinding
        certificateSource          = [string]$entry.certificateSource
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$entry.keyVaultId)) {
        $kept['keyVaultId'] = [string]$entry.keyVaultId
        $kept['identityClientId'] = [string]$entry.identityClientId
    }
    $hostNames += $kept
    Write-Info ("keeping {0} ({1})" -f $entry.hostName, $entry.certificateSource)
}
$hostNames += [ordered]@{
    type                       = 'Proxy'
    hostName                   = $context.CustomDomain
    keyVaultId                 = $secretId
    identityClientId           = $context.GatewayIdentityClientId
    negotiateClientCertificate = $false
    defaultSslBinding          = $false
    certificateSource          = 'KeyVault'
}
Write-Info ("adding  {0} (KeyVault, identity {1})" -f $context.CustomDomain, $context.GatewayIdentityName)

Write-Step 'Applying the host name configuration'
$body = @{ properties = @{ hostnameConfigurations = @($hostNames) } } | ConvertTo-Json -Depth 10
$null = Invoke-ArmRequest -Method patch -Url $serviceUrl -Body $body
$deadline = (Get-Date).AddMinutes($WaitMinutes)
$state = 'Updating'
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 20
    $state = Invoke-AzTsv @('apim', 'show', '--name', $context.ApimName, '--resource-group', $context.PodResourceGroup, '--query', 'provisioningState')
    Write-Info ("{0:HH:mm:ss}  gateway state: {1}" -f (Get-Date), $state)
    if ($state -eq 'Succeeded' -or $state -eq 'Failed') {
        break
    }
}
if ($state -ne 'Succeeded') {
    throw ("The gateway did not reach Succeeded (state: {0}). In the portal open Custom domains and select View sync logs for the cause. The usual one is a missing Key Vault Secrets User role." -f $state)
}

Write-Step 'Verify: which certificate does the custom domain serve?'
try {
    $served = Get-ServedCertificate -HostName $context.CustomDomain
    $served | Format-List 'HostName', 'Subject', 'Thumbprint', 'NotAfter', 'DaysToExpiry'
    Write-Good ("https://{0} is live. The certificate is self-signed, so browsers and curl will warn; that is expected in the lab." -f $context.CustomDomain)
}
catch {
    Write-Problem ("Could not connect to {0} yet: {1}" -f $context.CustomDomain, $_.Exception.Message)
    Write-Info 'DNS or the binding may need another minute. Run ../common/Compare-ServedCertificate.ps1 again shortly.'
}
