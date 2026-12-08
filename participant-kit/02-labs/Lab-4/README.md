# Lab 4 - Build the cert-never-expires pipeline

| | |
|---|---|
| **Day and slot** | Day 2, after Demo 2.B |
| **Time** | 100 minutes |
| **Format** | Instructor-guided. Five tasks are yours alone. Two change the shared gateway and are done once per pod by the pod driver. |
| **Works on** | Pod Key Vault `__KEYVAULT__`, pod gateway `__GATEWAY__`, custom domain `__CUSTOM_DOMAIN__` |
| **You keep** | A certificate policy, a fleet expiry query, an alert rule, and an event-driven Teams notification |

## What you will build

A certificate that renews itself, a gateway that follows it without anyone uploading a PFX, and two independent safety nets that tell you when either of those stops working: a scheduled alert that polls, and an event that pushes.

```
Key Vault certificate (auto-renew at 30 days)
      |  referenced by secret ID, no version
      v
API Management custom domain  <--- sync job follows new versions
      |
      +--> Resource Graph query --> log search alert (polls every 5 minutes)
Key Vault events --> Event Grid --> Logic App --> Teams card (pushes at once)
```

## Who does what

Your pod shares one gateway and one Key Vault, so two steps happen once per pod.

| Task | Who | Why |
|---|---|---|
| 1, 4, 5, 6, 7 | Everyone, with the seat prefix `__SEAT__-` | Certificates, queries, alert rules, Logic Apps and event subscriptions are separate objects |
| 2, 3 | Pod driver for Lab 4: **`__LAB4_DRIVER__`** | One identity, one custom domain per gateway |

If you are not the driver, watch the driver's shared screen for tasks 2 and 3, then run the **Everyone: verify** commands yourself.

All commands are in `starter/Lab4-Commands.ps1`. Open a PowerShell 7 terminal in `my-labs-__SEAT__/Lab-4`.

## Timing plan

| Task | What | Minutes | Running total |
|---|---|---|---|
| | Orientation | 3 | 3 |
| 1 | Contacts and a self-renewing certificate | 12 | 15 |
| 2 | Give the gateway identity access (pod step) | 8 | 23 |
| 3 | Bind the custom domain by Key Vault reference (pod step) | 17 | 40 |
| 4 | Fleet certificate inventory in Resource Graph | 12 | 52 |
| 5 | Alert below the auto-renew trigger | 13 | 65 |
| 6 | Event Grid to Logic App to Teams | 17 | 82 |
| 7 | Prove it: test certificate and alert fire drill | 12 | 94 |
| | Debrief and buffer | 6 | 100 |

> **Falling behind?** `./checkpoint/Restore-Lab4.ps1 -Seat __SEAT__ -ThroughTask N` runs the solution for your own tasks up to task N (1, 5, 6 or 7). Pod steps 2 and 3 stay with the driver; a driver who is behind adds `-IncludePodSteps`.

## Task 1 - Contacts and a self-renewing certificate (12 min)

**Goal:** a certificate whose renewal is Key Vault's job, and a contact who hears about it.

1. Load your context and two shortcuts.

   ```powershell
   ../common/Get-LabContext.ps1 -Seat __SEAT__
   $me = az account show --query user.name --output tsv
   $cert = '{0}-gateway-tls' -f $Lab.Seat
   ```

2. Add yourself as a certificate contact, then list the contacts.

   ```powershell
   az keyvault certificate contact add --vault-name $Lab.KeyVaultName --email $me --output none
   az keyvault certificate contact list --vault-name $Lab.KeyVaultName --query "contactList[].emailAddress" --output tsv
   ```

   You see your pod-mates' addresses too. Contacts belong to the vault, not to a certificate. If your own address is missing, a pod-mate saved the list at the same moment: run the `add` line again.

3. Open `starter/cert-policy.json`. It is a complete, valid policy, but its lifetime action only emails the contacts at 80 percent of lifetime. Change the `lifetimeActions` block so that Key Vault renews the certificate **30 days before expiry**:

   ```json
   "lifetimeActions": [
     {
       "action": { "actionType": "AutoRenew" },
       "trigger": { "daysBeforeExpiry": 30 }
     }
   ]
   ```

4. Create the certificate from your policy file and check what Key Vault stored.

   ```powershell
   az keyvault certificate create --vault-name $Lab.KeyVaultName --name $cert --policy '@starter/cert-policy.json' --query status --output tsv
   az keyvault certificate show --vault-name $Lab.KeyVaultName --name $cert --query "{expires:attributes.expires, action:policy.lifetimeActions[0].action.actionType, daysBeforeExpiry:policy.lifetimeActions[0].trigger.daysBeforeExpiry, months:policy.x509CertificateProperties.validityInMonths}" --output table
   ```

**Expected result:** `completed`, then one row: expiry 12 months from today, action `AutoRenew`, `daysBeforeExpiry` 30.

> **If the action still says EmailContacts:** you created the certificate before saving the file. Fix the file, then run the `create` line again. It adds a new version with the corrected policy.

> **Debrief point:** a certificate has exactly one lifetime action: auto-renew **or** email, at a percentage of lifetime **or** a number of days. Self-signed and integrated-CA certificates can auto-renew; certificates from other CAs cannot. Days-based triggers must shrink as public certificate lifetimes shrink; percentage triggers adjust on their own.

## Task 2 - Give the gateway identity access (pod step, 8 min)

**Goal:** the gateway's managed identity may read certificates from the vault, and nothing else may.

1. **Everyone:** see what the identity can reach today.

   ```powershell
   az role assignment list --assignee-object-id $Lab.GatewayIdentityPrincipalId --scope $Lab.KeyVaultId --query "[].roleDefinitionName" --output tsv
   ```

   No rows. The identity has access to a single secret (a partner API key) and nothing at vault level.

2. **Pod driver `__LAB4_DRIVER__`:** assign the role.

   ```powershell
   az role assignment create --role 'Key Vault Secrets User' --assignee-object-id $Lab.GatewayIdentityPrincipalId --assignee-principal-type ServicePrincipal --scope $Lab.KeyVaultId --output none
   ```

   Portal alternative: Key Vault `__KEYVAULT__` > **Access control (IAM)** > **Add** > **Add role assignment** > role **Key Vault Secrets User** > **Managed identity** > `__GATEWAY_IDENTITY_NAME__`.

3. **Everyone:** run the command from step 1 again.

**Expected result:** one row, `Key Vault Secrets User`.

> **Debrief point:** the role is Secrets User, not a certificates role, because API Management fetches the certificate with its private key through the vault's secret endpoint. On a vault that still uses access policies the equivalent is **Get** on secrets. The role is granted to the identity's principal (object) ID; the gateway later presents the identity by its client ID. Two IDs, one identity.

## Task 3 - Bind the custom domain by Key Vault reference (pod step, 17 min)

**Goal:** `https://__CUSTOM_DOMAIN__` served by the gateway with the driver's certificate, with no PFX file anywhere.

The class setup already created the DNS CNAME from `__CUSTOM_DOMAIN__` to `__GATEWAY_HOST__`. The v2 tiers need that record to exist before a custom domain can be added.

1. **Pod driver `__LAB4_DRIVER__`**, in the portal: open `__GATEWAY__` > **Custom domains** > **+ Add**.

   | Field | Value |
   |---|---|
   | Type | Gateway |
   | Hostname | `__CUSTOM_DOMAIN__` |
   | Certificate | Key Vault, then **Select** |
   | Key vault | `__KEYVAULT__` |
   | Certificate | `__LAB4_DRIVER__-gateway-tls` |
   | Client identity | `__GATEWAY_IDENTITY_NAME__` |

   Select **Add**, then **Save**. The gateway shows an update in progress for several minutes and keeps serving traffic on its default host name the whole time.

   Script alternative (same result): `./solution/Set-GatewayCustomDomain.ps1 -Seat __LAB4_DRIVER__`

2. **Everyone, while the update runs:** go on to Task 4. Come back here when the driver reports that the update has finished.
3. **Everyone:** verify with three thumbprints, then call your own API through the new host name.

   ```powershell
   ../common/Compare-ServedCertificate.ps1 -Seat $Lab.Seat
   Invoke-GatewayRequest -Url ('https://{0}/{1}/echo/ok' -f $Lab.CustomDomain, $Lab.Seat) -SubscriptionKey $Lab.SeatKey -SkipCertificateCheck | Format-List 'Status', 'Region'
   ```

**Expected result:** the Key Vault, gateway and served thumbprints match, and your API answers 200 on `__CUSTOM_DOMAIN__`.

> **If the save fails with a Key Vault error:** Task 2 has not taken effect yet. Wait two minutes and save again. On the Custom domains page, **View sync logs** shows the exact reason.

> **Why `-SkipCertificateCheck`?** The lab certificate is self-signed, so no client trusts it. That is fine for a lab and wrong for production, where the certificate comes from a CA your callers trust.

> **Debrief point:** the binding stores the certificate's secret identifier **without a version**. That one detail is what makes rotation hands-free: a sync job picks up each new version. Microsoft Learn says the sync can take several hours; **Sync certificates** on this page starts it immediately.

## Task 4 - Fleet certificate inventory in Resource Graph (12 min)

**Goal:** one query that lists every API Management custom domain certificate you can see, soonest expiry first.

1. In the portal open **Resource Graph Explorer**. Paste `starter/04-cert-expiry.arg.kql` and run it. You get one row per host name, including the built-in `azure-api.net` names.
2. Complete the three TODOs: keep only rows with a certificate expiry, compute `DaysUntilExpiry`, and sort ascending. The finished query:

   ```kusto
   resources
   | where type =~ 'microsoft.apimanagement/service'
   | mv-expand hostname = properties.hostnameConfigurations
   | where isnotempty(hostname.certificate.expiry)
   | extend Expiry = todatetime(hostname.certificate.expiry)
   | extend DaysUntilExpiry = datetime_diff('day', Expiry, now())
   | project Gateway = name, ResourceGroup = resourceGroup, HostName = tostring(hostname.hostName),
       HostType = tostring(hostname.type), CertificateSource = tostring(hostname.certificateSource),
       KeyVaultSecretId = tostring(hostname.keyVaultId), Thumbprint = tostring(hostname.certificate.thumbprint),
       Expiry, DaysUntilExpiry
   | order by DaysUntilExpiry asc
   ```

3. Read the `KeyVaultSecretId` column. Does any identifier end in a version?

**Expected result:** a row for the instructor gateway's custom domain from Demo 2.B, and a row for `__CUSTOM_DOMAIN__` once Task 3 has finished (allow a minute or two for Resource Graph to catch up). `DaysUntilExpiry` is about 365 for your pod. No identifier carries a version.

> **Debrief point:** this covers custom domain certificates. Client and CA certificates live in separate `/certificates` child resources and need their own check. Resource Graph answers across subscriptions in one call, which is why it scales to a fleet where a per-gateway script does not.

## Task 5 - Alert below the auto-renew trigger (13 min)

**Goal:** a scheduled alert that stays silent while renewal works and fires when it does not.

1. In the portal open workspace `__WORKSPACE_WEST__` > **Logs**. Paste `starter/05-cert-expiry-alert.kql` and run it: it lists every custom domain certificate. Complete the two TODOs so that it returns only certificates with fewer than `thresholdDays` left. With the threshold at 30 it now returns **no rows**. That is the healthy state.
2. Create your alert rule from the finished query.

   ```powershell
   ./solution/New-CertExpiryAlert.ps1 -Seat $Lab.Seat
   ```

3. In the portal open **Monitor** > **Alerts** > **Alert rules** and open `__SEAT__-cert-expiry`. Find three things: the scope (the workspace), the identity (`__ALERT_IDENTITY_NAME__`), and the evaluation frequency (5 minutes).

**Expected result:** an enabled rule, severity 2, that has not fired.

> **Why 30?** The certificate renews itself 30 days before expiry. A healthy certificate therefore never has fewer than 30 days left, so any row below 30 means renewal or the gateway sync has failed. An earlier warning, say at 60 days, would fire on every healthy certificate every year. Set the alert **below** the renewal trigger.

> **Debrief point:** a log search alert that reads Resource Graph must run as a managed identity, and that identity needs Reader on whatever the query should see. `arg("")` is the bridge from a log query to Resource Graph, and `mv-expand` needs an explicit `limit` inside an alert.

## Task 6 - Event Grid to Logic App to Teams (17 min)

**Goal:** Key Vault tells you about certificate changes the moment they happen.

1. Deploy the Logic App skeleton. It is an ARM template, `starter/cert-notifier.logicapp.json`.

   ```powershell
   ./solution/Deploy-CertNotifier.ps1 -Seat $Lab.Seat
   ```

2. In the portal open `__CERT_NOTIFIER__` > **Logic app designer** and read its steps:

   | Step | What it does |
   |---|---|
   | When an HTTP request is received | The webhook that Event Grid calls |
   | Is this the Event Grid handshake | Event Grid first sends a validation event; the true branch echoes the validation code |
   | Acknowledge event | Answers 200 at once so that Event Grid does not retry |
   | Days until expiry | Converts the event's `EXP` value (seconds since 1970) to whole days from now |
   | Post card to Teams | One HTTP POST to the class Teams webhook, with inputs hidden from the run history |

3. Subscribe your Logic App to the vault's certificate events.

   ```powershell
   ./solution/New-CertEventSubscription.ps1 -Seat $Lab.Seat
   ```

   The script sends this filter. Read it before you run it:

   ```json
   {
     "subjectBeginsWith": "__SEAT__-",
     "includedEventTypes": [
       "Microsoft.KeyVault.CertificateNewVersionCreated",
       "Microsoft.KeyVault.CertificateNearExpiry",
       "Microsoft.KeyVault.CertificateExpired"
     ]
   }
   ```

4. In the portal open `__KEYVAULT__` > **Events** > **Event Subscriptions** and find `__SEAT__-cert-events`. Then open your Logic App's **Run history**: there is one run already.

**Expected result:** the subscription is active, and the first run took the handshake branch.

> **Portal alternative for step 3:** `__KEYVAULT__` > **Events** > **+ Event Subscription**. Event schema **Event Grid Schema**; event types as above; endpoint type **Web Hook**; endpoint: the **Workflow URL** from your Logic App's Overview page; on the **Filters** tab enable subject filtering with **Subject Begins With** `__SEAT__-`.

> **Debrief point:** the event subject is the certificate name, which is why a prefix filter gives each of you a private stream from a shared vault. Two limits to remember: the near-expiry event fires 30 days before expiry and that number cannot be changed, and Key Vault raises events only for versions created after a subscription exists.

## Task 7 - Prove it (12 min)

**Goal:** see both safety nets work, without touching the certificate the gateway is serving.

1. Start the alert fire drill. Raising the threshold above your certificate's remaining lifetime makes the healthy certificate look overdue. The rule is evaluated every 5 minutes, so start this first.

   ```powershell
   ./solution/New-CertExpiryAlert.ps1 -Seat $Lab.Seat -ThresholdDays 400
   ```

2. Create a short-lived certificate: one month, the shortest validity Key Vault issues.

   ```powershell
   az keyvault certificate create --vault-name $Lab.KeyVaultName --name ('{0}-shortlived' -f $Lab.Seat) --policy '@solution/cert-policy-shortlived.json' --query status --output tsv
   ```

3. Watch the class Teams channel. Within a minute or two a card arrives for `__SEAT__-shortlived`.
4. Open **Monitor** > **Alerts**. Within 5 to 10 minutes of step 1, `__SEAT__-cert-expiry` shows as fired, once per host name the alert identity can see.
5. Put the threshold back. The alert resolves at the next evaluation.

   ```powershell
   ./solution/New-CertExpiryAlert.ps1 -Seat $Lab.Seat
   ```

**Expected result:** a Teams card that says **CertificateNewVersionCreated**, about 30 days until expiry, and **Inside the 30-day window** in red. A fired alert for your rule, then a resolved one.

> **Which event did you get?** The card is for the new version. Because this certificate was born inside the 30-day window, Key Vault may send a second card, **CertificateNearExpiry**, later: the timing of that event is Key Vault's, not yours. In production the near-expiry event is the one that matters; the Logic App treats both the same way.

> **Why not bind the short-lived certificate to the gateway?** That would test the alert end to end, and it would also put a soon-to-expire certificate on a shared gateway. Moving the threshold tests the same rule without creating the problem it is meant to detect. Use the same technique in production.

> **Debrief point:** polling and pushing fail differently. The alert notices any gateway whose served certificate is running out, whatever the cause, but only every few minutes and only where the identity can read. The event is instant but only knows about Key Vault. Keep both.

## Stretch goal - Azure Policy guardrail

Deny any API Management custom domain that carries an uploaded certificate instead of a Key Vault reference. The files are in `solution/stretch/`. Policy definitions and assignments need the **Resource Policy Contributor** role, which class seats do not have, so do this with the instructor on the instructor resource group, or after class in your own subscription.

1. Confirm the property aliases that the rule relies on. This is the first step of writing any custom policy.

   ```powershell
   $aliases = az provider show --namespace Microsoft.ApiManagement --expand resourceTypes/aliases --query "resourceTypes[].aliases[].name" --output json | ConvertFrom-Json
   $aliases | Where-Object { $_ -like '*hostnameConfigurations*' }
   ```

2. Create the definition, then assign it to one resource group.

   ```powershell
   az policy definition create --name class-apim-keyvault-domains --display-name 'API Management custom domains must reference Key Vault' --mode All --rules '@solution/stretch/policy-rule.json' --params '@solution/stretch/policy-parameters.json'
   az policy assignment create --name class-apim-keyvault-domains --policy class-apim-keyvault-domains --resource-group $Lab.HubResourceGroup
   ```

3. Test it without changing anything. `validate` evaluates policy; it does not deploy.

   ```powershell
   az deployment group validate --resource-group $Lab.HubResourceGroup --template-file ./solution/stretch/noncompliant-domain.json --parameters apimName=NAME-OF-THE-GATEWAY-IN-THAT-GROUP
   ```

**Expected result:** validation fails with `RequestDisallowedByPolicy` and names your assignment. Remove the assignment afterwards: `az policy assignment delete --name class-apim-keyvault-domains --resource-group $Lab.HubResourceGroup`

## What to remember

- Reference certificates from Key Vault without a version. Never upload a PFX to a gateway.
- One lifetime action per certificate; prefer triggers that survive shorter lifetimes.
- Alert below the renewal trigger, so that healthy certificates stay silent.
- After every rotation compare three thumbprints: Key Vault, gateway, served.
- Poll and push. Each catches what the other misses.
