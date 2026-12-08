# 00-setup - Environment automation and instructor runbook

Everything the instructor needs to build, check, operate and remove the lab environment for **Advanced Azure API Management: Operations, Troubleshooting and AIOps** (Alaska Airlines delivery). All scripts are PowerShell 7 with the Azure CLI, are safe to rerun, and read one file: `class.config.json`.

> **Read this first.** These scripts were validated without access to an Azure subscription: Azure CLI arguments were checked by the real CLI parser, KQL by the Kusto language service, PowerShell and Bicep by syntax parsers, and the traffic generator and load script were run locally. Nothing has been executed against Azure. Plan one full dry run on the real tenant before class and work through the **First-run verification list** at the end of this file.

## What gets built

The design follows `APIM_15_Student_Cost_Estimate.xlsx` (recommended hybrid: 3 student pods of 5, 1 instructor pod, 10-day lifetime).

| Scope | Resources |
|---|---|
| Shared (`rg-<prefix>-shared`) | 1 classic Standard gateway (East US); 2 Log Analytics workspaces (West US 2 and East US); 1 Azure Load Testing resource with one test per pod; 1 Azure Monitor workspace (for agent issues, no fixed cost) |
| Each pod (`rg-<prefix>-hub`, `-pod1` to `-pod3`) | 1 Standard v2 gateway (West US 2); 1 Key Vault with an Event Grid system topic; 2 Flex Consumption echo Function Apps (West US 2 and East US) with 2 storage accounts; 1 Application Insights; 2 managed identities (gateway, alerts) |
| Hub pod only | The fleet's shared backends and the traffic generator (a timer function in the hub's East US Function App) |
| DNS | One CNAME per pod in your Azure DNS zone: `<pod>.<zone>` to the pod gateway |
| Microsoft Entra ID | One app registration for the echo API (backends accept only tokens from the gateway identities) |

Every gateway carries the same fleet: five APIs (Flight Status, Loyalty, Booking, Baggage, Check-in), three products, five subscriptions, a two-region backend pool, and three planted faults that the labs find. The generator sends realistic traffic to all five gateways around the clock and plays four scripted stories keyed to the class start time.

## Prerequisites

| Item | Detail |
|---|---|
| Azure subscription | Commercial cloud. You need **Owner** (the scripts create role assignments) and permission to create an app registration |
| Azure DNS zone | A public zone you control, hosted in Azure DNS, for example `apimlab.yourdomain.com`. Standard v2 custom domains need a publicly resolvable CNAME |
| Teams | A class channel and a Workflows webhook URL ("Post to a channel when a webhook request is received"). The Logic Apps post adaptive cards to it |
| Learner accounts | One Microsoft Entra account per learner in the subscription's tenant (member or guest), mapped to seats `s01` to `s15` |
| GitHub Copilot | One Copilot Business seat per person (Lab 5 task 9), and an additional-usage budget with a stop |
| Azure Copilot and the observability agent | Azure Copilot available to the learners; if the observability agent's autonomous operations are enabled in the tenant, exclude this subscription so that only deliberate investigations are billed |
| Your workstation | PowerShell 7.4 or later, Azure CLI 2.90.0 or later with the Bicep CLI (`az bicep install`), Git optional. Microsoft recommends 2.90.0 or later because older Key Vault API versions retire on 27 February 2027. The `load` extension installs itself on first use |
| Cost guardrail | In Cost Management create a budget for the subscription with alerts at 50, 75 and 90 percent of the Azure estimate. Budgets notify; they do not stop resources |

## Configure

```powershell
Copy-Item ./class.config.sample.json ./class.config.json
```

| Setting | Meaning |
|---|---|
| `subscriptionId` | The training subscription |
| `resourceGroup` | Optional. The name of an existing resource group that receives every class resource (single resource group mode, for operators who cannot create resource groups). Leave it out or empty for the standard one-group-per-pod layout |
| `prefix`, `suffix` | Names are `<type>-<prefix>-<pod>-<suffix>`. Leave `suffix` empty to have one generated and saved in `class.state.json` |
| `primaryLocation`, `secondaryLocation` | `westus2` and `eastus`, as costed |
| `dnsZoneName`, `dnsZoneResourceGroup` | Your Azure DNS zone and its resource group |
| `classDay1StartUtc` | The real start of Day 1 in UTC. The scripted incidents are timed from it |
| `teamsWebhookUrl` | The Teams Workflows webhook. Stored as a Key Vault secret in every pod |
| `loadTest` | Users, pacing and CPU work per request for the autoscale exercises. Calibrate during the dry run |
| `pods` | Keep `hub` with seat `s00`. Each pod's seat list defines its members; the first seat is the pod driver in Lab 4 and the second in Lab 5 |
| `seatUsers` | Sign-in name or object ID per seat |

## Timeline

| When | Command (from `00-setup`) | Notes |
|---|---|---|
| Day 1 minus 5 days, or earlier | `./Deploy-ClassEnvironment.ps1` | Allow 60 to 90 minutes; the classic gateway is the slow part. Lab 2 needs 4 complete days of history and dynamic-threshold alerts need 3 |
| Same day | `./Set-SeatAccess.ps1` | Grants each learner the roles listed in the script header |
| Same day | `./Test-ClassEnvironment.ps1 -SendTeamsTest` | Every line should be green. A test card appears in the channel |
| Day 1 minus 3 to 1 | Dry run with seat `s00` (see below) | Calibrate the load test; work through the first-run list |
| Evening before each day | `./Test-ClassEnvironment.ps1` | |
| Each morning | `./Invoke-DailyRunbook.ps1 -Action Open` then `./Test-ClassEnvironment.ps1 -Quick` | Re-enables the alert rules that were disabled overnight |
| End of Day 1 | `./Invoke-DailyRunbook.ps1 -Action Close`; then prepare Demo 2.B (see its script) | The hub custom domain binding takes several minutes, so do it the evening before |
| End of Day 2 | `./Invoke-DailyRunbook.ps1 -Action Close`; then prepare Demo 3.A (see its script) | Hub Logic App and action groups |
| Day 3, two hours before class | `./Set-ScaleWindow.ps1 -Action Open` | All v2 gateways to 2 units. This opens the budgeted 24-hour scale window |
| End of Day 3 | `./Invoke-DailyRunbook.ps1 -Action Close -ScaleDown` | Stops load tests, disables learner alert rules, deletes autoscale settings, returns to 1 unit |
| Within the 10-day lifetime | `./Remove-ClassEnvironment.ps1 -Purge` | Deletes everything, including soft-deleted vaults, DNS records and the app registration |

### During class

| Moment | Command |
|---|---|
| Demo 1.A needs the incident on demand | `./Start-Scenario.ps1 -Name LoyaltySlow -Minutes 30` |
| Demo 2.A: take the primary region down, and back | `./Start-Scenario.ps1 -Name ChaosDown`, then `-Name ChaosOff` |
| Demo 3.A minus 20 minutes | `../02-labs/my-labs-s00/common/Start-PodLoadTest.ps1 -Seat s00` |
| Demo 3.B minus 12 minutes | `./Start-Scenario.ps1 -Name BadDeployment`; after the demo `-Name FixDeployment` |
| A learner wants to redo Lab 3 | `./Reset-Seat.ps1 -Seat s07` |
| A learner wants a clean slate for Labs 3 to 5 | `./Reset-Seat.ps1 -Seat s07 -IncludeLabs45` |
| A learner changed seats or joined late | Edit `seatUsers`, then `./Set-SeatAccess.ps1` |

## Script reference

| Script | Purpose |
|---|---|
| `Deploy-ClassEnvironment.ps1 [-Phase ...]` | Builds everything. Phases: Core, Backends, Wait, Configure, Seats, Dns, Generator, LoadTest, Agent. Rerun a single phase after changing the matching part of the config |
| `Set-SeatAccess.ps1` | Role assignments for learners |
| `Test-ClassEnvironment.ps1 [-Quick] [-SendTeamsTest]` | Preflight: gateways, authentication, fleet APIs, seat APIs, DNS, log arrival, generator, secrets, lab prerequisites, load tests |
| `Start-Scenario.ps1 -Name ...` | Live switches for the demos |
| `Set-ScaleWindow.ps1 -Action Open, Close or Status` | The budgeted scale window |
| `Invoke-DailyRunbook.ps1 -Action Open or Close [-ScaleDown]` | Start-of-day and end-of-day cost and noise control |
| `Reset-Seat.ps1 -Seat sNN [-IncludeLabs45]` | Returns one seat to its starting state |
| `Remove-ClassEnvironment.ps1 [-Purge]` | Teardown |
| `modules/ClassKit.psm1` | Shared functions. A copy ships in `02-labs/common` so that learners do not need this folder |
| `echo-backend/` | The echo service and traffic generator (Python, Azure Functions v2 model), with unit tests |
| `loadtest/locustfile.py` | The paced CPU load used by Azure Load Testing |
| `payloads/` | Declarative manifests and policies applied to the gateways |

If a reset previously stopped with an Azure CLI `Unexpected UTF-8 BOM` or `UnicodeEncodeError` while applying a policy, the policy request may already have succeeded. With the updated shared module, rerun the reset to finish the remaining steps. Manifest updates do not parse the unused response body, which can be XML for policies; failed requests still stop the reset. `-IncludeLabs45` also removes the seat's Lab 4 and Lab 5 resources as described above.

## Dry run with the instructor seat

```powershell
cd ../02-labs
./common/Test-Workstation.ps1 -Seat s00 -Fix
./common/Get-LabContext.ps1 -Seat s00 -Personalize
cd ../01-demos
./Initialize-Demos.ps1
```

Then run each lab's checkpoint for `s00` and each demo once. Afterwards put the hub back:

```powershell
cd ../00-setup
./Reset-Seat.ps1 -Seat s00 -IncludeLabs45
./Start-Scenario.ps1 -Name ChaosOff
./Start-Scenario.ps1 -Name FixDeployment
./Set-ScaleWindow.ps1 -Action Close
```

**Load calibration.** Open the scale window, start the hub test (`Start-PodLoadTest.ps1 -Seat s00`), and watch `Watch-Gateway.ps1 -Seat s00` for ten minutes. `cpu now` should settle between 80 and 90 percent at 2 units. Adjust `loadTest.workUnits` (CPU per request) or `loadTest.users` (requests per second), run `./Deploy-ClassEnvironment.ps1 -Phase LoadTest`, and repeat.

## Budget alignment

| Workbook line | How the kit stays inside it |
|---|---|
| APIM instances and hours | 1 classic and 4 v2, as costed. Deploy 5 days before, remove within 10 days |
| v2 extra units | Only between `Set-ScaleWindow -Action Open` and `-Action Close`: 2 units, autoscale to at most 6. Close it the same evening |
| Telemetry (40 GB) | About 22 requests a minute per gateway from the generator; Application Insights sampling at 50 percent; no request or response bodies logged |
| Functions (2M GB-seconds) | Echo apps at 512 MB. The hub pair runs almost continuously for the generator (about 864,000 GB-seconds over 10 days); pod pairs only when called |
| Load Testing (300 VUH per pod, 200 reserve) | 40 virtual users for at most 90 minutes is 60 VUH per run |
| Agent investigations (2 per person) | Lab 5 task 8 asks for one; the second is the retry allowance |
| Logic Apps (10 USD reserve) | Two small Consumption workflows per learner instead of one per pod. Consumption is billed per action, so the total is cents |
| Alert rules (5 USD per pod) | Rules are per learner (about 25 per pod) instead of 6 per pod. `Invoke-DailyRunbook -Action Close` disables them overnight; at list prices the class total stays under the 20 USD reserve |
| Notifications (10 USD) | Voice is optional in Lab 5 and limited to one test call per learner |

Two deviations from the workbook's wording, neither of which changes the estimate: Logic Apps and alert rules are per seat so that every learner builds their own, and the hub's Function Apps carry the generator.

## Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| Deploy stops in Core with an authorization error | You are not Owner, or a policy blocks a resource type or region. Fix and rerun; finished steps are skipped |
| Deploy stops in Wait | A gateway is still activating. Rerun `-Phase Wait` later, then the remaining phases: `-Phase Configure, Seats, Dns, Generator, LoadTest, Agent` |
| Fleet APIs return 401 through the gateway | Echo authentication. Check the app registration's Application ID URI (`api://<appId>`), token version 2, and the `authsettingsV2` allowed identities; rerun `-Phase Backends` |
| Fleet APIs return 403 | The calling identity is not in the Function App's allowed list. Rerun `-Phase Backends` |
| Preflight says no logs in a workspace | Diagnostic settings need up to 15 minutes after creation. If still empty, rerun `-Phase Configure` |
| No history for Lab 2 | The generator is disabled or `classDay1StartUtc` is in the wrong format. `-Phase Generator` rewrites its settings |
| A learner sees no resources | `Set-SeatAccess.ps1` was not run after a config change, or the learner is signed in to another tenant |
| `Get-LabContext` cannot read the subscription key | The Seats phase did not run for that pod. `-Phase Seats` |
| Custom domain binding fails | The CNAME is missing (`-Phase Dns`) or the gateway identity lacks Key Vault Secrets User on the vault (Lab 4 task 2) |
| Dynamic alert never fires | The gateway is younger than 3 days. Use `New-ErrorRateAlert.ps1 -StaticThreshold 100` |
| CPU does not reach 70 percent under load | Calibration (above) |
| Teams cards do not arrive | The webhook secret is the placeholder. Set `teamsWebhookUrl`, rerun `-Phase Core`, and redeploy the learners' Logic Apps (their lab scripts read the secret) |

## First-run verification list

Confirm these on the real tenant during the dry run. Each has a fallback in the lab or demo it affects.

| Area | What to confirm | If it differs |
|---|---|---|
| Bicep | `az bicep build` succeeds for `01-demos/assets/demo-2a/failover-pool.bicep`, `02-labs/Lab-3/solution/*.bicep` and `02-labs/Lab-5/solution/alert-backend-latency.bicep` | Fix the reported line; the templates were syntax-checked but not compiled |
| Lab 3 task 1 | A pool honors the managed identity set on its member backends | Use `02-labs/Lab-3/solution/policy-with-identity-in-policy.xml` (the checkpoints already do) |
| Lab 3 tasks 4 and 5 | What `BackendId` shows for pool traffic (pool or member) | The confirmation queries also show the backend host, which always distinguishes the regions |
| Lab 3 task 5 | The portal label for session affinity on a pool | `Set-PoolAffinity.ps1` |
| Demo 2.A | A percentage-based breaker rule deploys and trips | `usePercentageRule=false` |
| Echo authentication | Gateway calls return 200, anonymous calls 401 | Troubleshooting table above |
| Demo 2.B and Lab 4 | Time to bind a custom domain on Standard v2; how long **Sync certificates** takes | Bind the evening before; adjust the Lab 4 task 3 time |
| Lab 4 task 4 | `hostnameConfigurations[].certificate.expiry` is present in Resource Graph for Key Vault certificates | The alert and query filter on that field; if it is named differently, change it in `04-cert-expiry.arg.kql` and `05-cert-expiry-alert.kql` |
| Lab 4 task 6 | The Event Grid subscription reaches `Succeeded` (the Logic App answers the validation handshake) | Check the Logic App run history; the handshake is its first branch |
| Lab 4 task 7 | Which event arrives for a one-month certificate (new version, near expiry, or both) | The card handles both |
| Lab 4 stretch | The Azure Policy alias used in `policy-rule.json` exists | Step 1 of the stretch lists the aliases |
| Lab 5 | CPU at 2 units under load; minutes from saving autoscale to the added unit | Calibration; adjust the storm clock table in the Lab 5 guide if needed |
| Lab 5 task 4 | The forecast rule accepts `overrideQueryTimeRange` of 2 days and fires with `-Limit 5` | Create the rule in the portal with **Override query time range** set to 2 days |
| Lab 5 task 8 and Demo 3.B | **Investigate** is available on alerts in this tenant; saving an issue works with the Azure Monitor workspace from the Agent phase | Fallbacks in the demo script; the association can be made in the portal |
| `az load` | The extension's `test create`, `test-run create`, `list` and `stop` accept the arguments used | They follow the published reference; adjust in `Deploy-ClassEnvironment.ps1` (LoadTest phase) and `Start-PodLoadTest.ps1` |
| Classic gateway | New classic instances may include a default Echo API and Starter and Unlimited products | Inventory counts in Lab 2 are higher by those items |

## Rerunning the labs alone after class

`class.config.solo.sample.json` builds the smallest environment that runs every lab: the classic gateway plus one v2 gateway (the hub pod) with you as seat `s00`. You are then both pod drivers. At the planning rates in the cost workbook the two gateways cost about 47 USD a day (0.95 and 1.00 USD an hour), plus a few dollars of consumption and the scale window on the day you run Lab 5. Labs 1 and 2 need the generator to have run for 4 days first; Labs 3 to 5 can start as soon as the preflight is green, except the dynamic alert in Lab 5, which needs 3 days of metric history (or `-StaticThreshold`). Remove the environment when you finish.
