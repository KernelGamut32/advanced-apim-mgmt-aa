#Requires -Version 7.2
# Lab 4 command sheet.
# Do NOT run this whole file. Select the lines for the step you are on and press F8 in VS Code,
# or paste them into your PowerShell 7 terminal. Work from the folder my-labs-<seat>/Lab-4.
throw 'Run one block at a time: select the lines and press F8.'

# ---------------------------------------------------------------------------
# Once per terminal: load your lab context and two shortcuts
# ---------------------------------------------------------------------------
../common/Get-LabContext.ps1                 # reads your seat from the folder name my-labs-sNN
$me = az account show --query user.name --output tsv
$cert = '{0}-gateway-tls' -f $Lab.Seat

# ---------------------------------------------------------------------------
# Task 1 - Certificate contacts and a self-renewing certificate
# ---------------------------------------------------------------------------
az keyvault certificate contact add --vault-name $Lab.KeyVaultName --email $me --output none
az keyvault certificate contact list --vault-name $Lab.KeyVaultName --query "contactList[].emailAddress" --output tsv

# After you have edited starter/cert-policy.json (AutoRenew, 30 days before expiry):
az keyvault certificate create --vault-name $Lab.KeyVaultName --name $cert --policy '@starter/cert-policy.json' --query status --output tsv

# Check what Key Vault stored.
az keyvault certificate show --vault-name $Lab.KeyVaultName --name $cert --query "{expires:attributes.expires, action:policy.lifetimeActions[0].action.actionType, daysBeforeExpiry:policy.lifetimeActions[0].trigger.daysBeforeExpiry, months:policy.x509CertificateProperties.validityInMonths}" --output table

# ---------------------------------------------------------------------------
# Task 2 - POD DRIVER ONLY: give the gateway identity access to the vault
# ---------------------------------------------------------------------------
az role assignment create --role 'Key Vault Secrets User' --assignee-object-id $Lab.GatewayIdentityPrincipalId --assignee-principal-type ServicePrincipal --scope $Lab.KeyVaultId --output none

# Everyone: verify. One row means the gateway identity can read secrets in the whole vault.
az role assignment list --assignee-object-id $Lab.GatewayIdentityPrincipalId --scope $Lab.KeyVaultId --query "[].roleDefinitionName" --output tsv

# ---------------------------------------------------------------------------
# Task 3 - POD DRIVER ONLY (if the portal path is not used): bind the custom domain
# ---------------------------------------------------------------------------
./solution/Set-GatewayCustomDomain.ps1 -Seat $Lab.Seat

# Everyone: verify. Three thumbprints must match.
../common/Compare-ServedCertificate.ps1 -Seat $Lab.Seat

# Everyone: call your API through the custom domain. The certificate is self-signed, so validation is skipped here.
Invoke-GatewayRequest -Url ('https://{0}/{1}/echo/ok' -f $Lab.CustomDomain, $Lab.Seat) -SubscriptionKey $Lab.SeatKey -SkipCertificateCheck | Format-List 'Status', 'Region'

# ---------------------------------------------------------------------------
# Task 4 - Fleet certificate inventory from Azure Resource Graph
# ---------------------------------------------------------------------------
Invoke-ResourceGraphQuery -QueryFile ./starter/04-cert-expiry.arg.kql -SubscriptionId $Lab.SubscriptionId | Format-Table -AutoSize

# ---------------------------------------------------------------------------
# Task 5 - Log search alert below the auto-renew trigger
# ---------------------------------------------------------------------------
./solution/New-CertExpiryAlert.ps1 -Seat $Lab.Seat

# ---------------------------------------------------------------------------
# Task 6 - Event Grid to Logic App to Teams
# ---------------------------------------------------------------------------
./solution/Deploy-CertNotifier.ps1 -Seat $Lab.Seat
./solution/New-CertEventSubscription.ps1 -Seat $Lab.Seat

# ---------------------------------------------------------------------------
# Task 7 - Prove it
# ---------------------------------------------------------------------------
# 7a. Start the alert fire drill first: its clock runs while you do 7b.
./solution/New-CertExpiryAlert.ps1 -Seat $Lab.Seat -ThresholdDays 400

# 7b. A short-lived certificate. Watch the class Teams channel.
az keyvault certificate create --vault-name $Lab.KeyVaultName --name ('{0}-shortlived' -f $Lab.Seat) --policy '@solution/cert-policy-shortlived.json' --query status --output tsv

# 7c. After the alert has fired: put the threshold back.
./solution/New-CertExpiryAlert.ps1 -Seat $Lab.Seat
