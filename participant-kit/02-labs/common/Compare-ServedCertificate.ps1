#Requires -Version 7.2
<#
.SYNOPSIS
    "Verify, every time": compares the certificate in Key Vault, the one API Management reports, and the one actually served.

.DESCRIPTION
    Three thumbprints, three places:
      Key Vault   the current version of the certificate the custom domain references
      Gateway     what the API Management resource says it has loaded (management API)
      Served      what a TLS client receives on the custom domain right now
    After a rotation all three must match. If Key Vault is newer than the other two, the sync has not
    happened yet (or cannot happen: check the identity's role and the sync logs).

.EXAMPLE
    ../common/Compare-ServedCertificate.ps1 -Seat s07
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'ClassKit.psm1') -Force

$null = Assert-AzSession
$context = Get-PodContext -Seat $Seat

$serviceUrl = 'https://management.azure.com{0}?api-version=2024-05-01' -f $context.ApimId
$service = Invoke-ArmRequest -Method get -Url $serviceUrl
$binding = @($service.properties.hostnameConfigurations | Where-Object { $null -ne $_ -and [string]$_.hostName -eq $context.CustomDomain })
if ($binding.Count -eq 0) {
    Write-Problem ("{0} has no custom domain {1} yet (Lab 4 task 3)." -f $context.ApimName, $context.CustomDomain)
    return
}
$entry = $binding[0]
$secretId = [string]$entry.keyVaultId
$certificateName = ''
if ($secretId -match '/secrets/([^/]+)') {
    $certificateName = $Matches[1]
}

$rows = @()
if (-not [string]::IsNullOrWhiteSpace($certificateName)) {
    $cer = Invoke-AzTsv @('keyvault', 'certificate', 'show', '--vault-name', $context.KeyVaultName, '--name', $certificateName, '--query', 'cer') -AllowFailure
    if (-not [string]::IsNullOrWhiteSpace($cer)) {
        $vaultCert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new([System.Convert]::FromBase64String($cer))
        $rows += [pscustomobject]@{ Where = 'Key Vault (current version)'; Thumbprint = $vaultCert.Thumbprint; Expires = $vaultCert.NotAfter.ToUniversalTime() }
    }
    else {
        Write-Problem ("Could not read certificate {0} from {1}." -f $certificateName, $context.KeyVaultName)
    }
}
$reported = $entry.certificate
if ($null -ne $reported) {
    $rows += [pscustomobject]@{ Where = 'Gateway (management API)'; Thumbprint = ([string]$reported.thumbprint).ToUpperInvariant(); Expires = ([datetime]$reported.expiry).ToUniversalTime() }
}
try {
    $served = Get-ServedCertificate -HostName $context.CustomDomain
    $rows += [pscustomobject]@{ Where = ('Served on {0}' -f $context.CustomDomain); Thumbprint = $served.Thumbprint; Expires = $served.NotAfter }
}
catch {
    Write-Problem ("TLS probe to {0} failed: {1}" -f $context.CustomDomain, $_.Exception.Message)
}

Write-Step ("Certificate '{0}' behind {1}" -f $certificateName, $context.CustomDomain)
$rows | Format-Table -AutoSize
$distinct = @($rows | ForEach-Object { $_.Thumbprint } | Sort-Object -Unique)
if ($rows.Count -ge 2 -and $distinct.Count -eq 1) {
    Write-Good 'All thumbprints match.'
}
elseif ($rows.Count -ge 2) {
    Write-Problem 'Thumbprints differ. If you just rotated, run Sync certificates on the Custom domains page and compare again.'
}
