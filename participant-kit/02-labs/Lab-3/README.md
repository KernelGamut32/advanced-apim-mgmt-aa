# Lab 3 - Backend pool, circuit breaker, and management API

| | |
|---|---|
| **Day and slot** | Day 2, after Demo 2.A |
| **Time** | 140 minutes |
| **Format** | Instructor-guided. Every learner builds their own backends, pool and breaker on the pod gateway. |
| **Works on** | Your pod gateway `__GATEWAY__`. Everything you create starts with your seat prefix `__SEAT__-`. |
| **You keep** | A working failover pool, a tested circuit breaker, and three scripts for the management API |

## What you will build

You start with an API whose backend URL is hard-coded and which sends no credentials. By the end it calls a load-balanced pool of two regional backends, authenticates with a managed identity, fails over automatically when the primary breaks, and can pin a session to one backend. Then you change it through the management REST API without touching the portal.

## Your starting point

| Item | Value |
|---|---|
| Your API | `__SEAT__ Echo`, at `__GATEWAY_URL__/__SEAT__/echo` |
| Operations | `GET /ok`, `GET /fail`, `GET /slow`, `GET /whoami` |
| Primary backend (West US 2) | `https://__PRIMARY_BACKEND_HOST__/api/__SEAT__` |
| Secondary backend (East US) | `https://__SECONDARY_BACKEND_HOST__/api/__SEAT__` |
| Gateway identity | `__GATEWAY_IDENTITY_NAME__` (user-assigned) |
| Backend audience (Resource ID) | `__ECHO_AUDIENCE__` |

Both backends are echo services. Every response says which region served it, in the body and in the `x-echo-region` header. `/fail` always returns 500. The backends accept only tokens issued to your pod's gateway identity.

All test commands for this lab are in `starter/Lab3-Commands.ps1`. Open it in VS Code, select the lines for the step you are on, and press F8.

## Timing plan

| Task | What | Minutes | Running total |
|---|---|---|---|
| | Orientation | 5 | 5 |
| 1 | Two Backend resources with a managed identity | 20 | 25 |
| 2 | Round-robin pool | 12 | 37 |
| 3 | Priority pool | 10 | 47 |
| 4 | Circuit breaker and forced failover | 25 | 72 |
| 5 | Session affinity | 18 | 90 |
| 6 | Read your backends through the REST API | 12 | 102 |
| 7 | Change the breaker through the REST API | 15 | 117 |
| 8 | Compliance check for plain-http backends | 10 | 127 |
| | Debrief and buffer | 13 | 140 |

> **Falling behind?** `./checkpoint/Restore-Lab3.ps1 -Seat __SEAT__ -ThroughTask N` puts your seat in the state it should be in after task N (1, 2, 3, 4, 5 or 7). Run it, then rejoin at the next task.

## Task 1 - Two Backend resources with a managed identity (20 min)

**Goal:** replace the hard-coded URL with named Backend resources that authenticate to the backend with the gateway's managed identity.

1. Open a PowerShell 7 terminal in `my-labs-__SEAT__/Lab-3` and load your context: `../common/Get-LabContext.ps1 -Seat __SEAT__`
2. Call your API as it is now (first block of `Lab3-Commands.ps1`).

   ```powershell
   $api = '{0}/{1}/echo' -f $Lab.GatewayUrl, $Lab.Seat
   Invoke-GatewayRequest -Url "$api/ok" -SubscriptionKey $Lab.SeatKey | Format-List 'Status', 'Region', 'Body'
   ```

   You get **401**. The gateway reached the backend, but sent no credentials.

3. In the portal open `__GATEWAY__`, then **APIs > Backends > + Create new backend**.

   | Field | Value |
   |---|---|
   | Name | `__SEAT__-echo-primary` |
   | Backend hosting type | Custom URL |
   | Runtime URL | `https://__PRIMARY_BACKEND_HOST__/api/__SEAT__` |
   | Authorization credentials | **Managed identity** tab > **Enable** |
   | Client identity | `__GATEWAY_IDENTITY_NAME__` |
   | Resource ID | `__ECHO_AUDIENCE__` |

   Select **Create**.

4. Create the second backend the same way: name `__SEAT__-echo-secondary`, runtime URL `https://__SECONDARY_BACKEND_HOST__/api/__SEAT__`, same identity and Resource ID.
5. Point your API at the primary. Open **APIs > __SEAT__ Echo > All operations**, and in **Inbound processing** open the code editor. Replace the `set-backend-service` line so the inbound section reads:

   ```xml
   <inbound>
       <base />
       <set-backend-service backend-id="__SEAT__-echo-primary" />
   </inbound>
   ```

   Save. (The full policy is in `solution/policy-task1-single-backend.xml`.)

6. Call `/whoami` and compare the caller with your gateway identity.

   ```powershell
   Invoke-GatewayRequest -Url "$api/whoami" -SubscriptionKey $Lab.SeatKey | Select-Object -ExpandProperty Body
   $Lab.GatewayIdentityClientId
   ```

**Expected result:** status 200, `"region": "West US 2"`, and a `caller` block whose `appId` equals your gateway identity's client ID. The backend is telling you which identity called it.

> **If you still get 401:** wait 30 seconds for the policy to reach the gateway and retry. If the Managed identity tab is not offered in your portal, request the token in policy instead: use `solution/policy-with-identity-in-policy.xml`, which adds one `authentication-managed-identity` line and achieves the same result.

> **Debrief point:** the policy now names a backend instead of containing a URL. Change the URL or the credential once, on the Backend resource, and every API that references it follows. And there is no secret to rotate or leak.

## Task 2 - Round-robin pool (12 min)

**Goal:** spread calls across both regions.

1. On the **Backends** page select the **Load balancer** tab, then **+ Create new pool**.

   | Field | Value |
   |---|---|
   | Name | `__SEAT__-echo-pool` |
   | Add backends to pool | `__SEAT__-echo-primary` and `__SEAT__-echo-secondary` |
   | Backend weight and priority | leave the defaults (equal) |

2. Change your API policy to `backend-id="__SEAT__-echo-pool"` and save.
3. Send ten calls and count which region answered.

   ```powershell
   1..10 | ForEach-Object { (Invoke-GatewayRequest -Url "$api/ok" -SubscriptionKey $Lab.SeatKey).Region } | Group-Object -NoElement
   ```

**Expected result:** roughly five calls served by `West US 2` and five by `East US`.

> **Debrief point:** the split is approximate, not exact. Each gateway instance balances on its own and instances do not share state. If a call returns 401 after you switch to the pool, use `solution/policy-with-identity-in-policy.xml`.

## Task 3 - Priority pool (10 min)

**Goal:** keep traffic in the primary region and hold the secondary in reserve.

1. Edit `__SEAT__-echo-pool`. Select **Customize weight and priority** and set the primary to priority **1** and the secondary to priority **2**. Save.
2. Rerun the ten-call test from Task 2.

**Expected result:** all ten calls served by `West US 2`.

> **Debrief point:** a lower-priority group gets traffic only when every backend in the higher group is unavailable, and "unavailable" means its circuit breaker has tripped. Without a breaker the secondary would never be used, no matter how badly the primary fails. That is the next task.

## Task 4 - Circuit breaker and forced failover (25 min)

**Goal:** make the primary trip, watch traffic move to the secondary, then watch it come back.

1. On the **Backends** page open `__SEAT__-echo-primary`, then **Settings > Circuit breaker settings > Add new**.

   | Field | Value |
   |---|---|
   | Rule name | `__SEAT__Breaker` |
   | Failure count | 3 |
   | Failure interval | 1 minute |
   | Failure status code range | 500 - 599 |
   | Trip duration | 2 minutes |
   | Check 'Retry-After' header in HTTP response | False |

2. Force failures. `/fail` returns 500 from whichever backend serves it. Watch the **served by** column.

   ```powershell
   1..12 | ForEach-Object {
       $r = Invoke-GatewayRequest -Url "$api/fail" -SubscriptionKey $Lab.SeatKey
       '{0:HH:mm:ss}  status {1}  served by {2}' -f (Get-Date), $r.Status, $r.Region
   }
   ```

3. Now send a healthy call. Which region answers?

   ```powershell
   Invoke-GatewayRequest -Url "$api/ok" -SubscriptionKey $Lab.SeatKey | Format-List 'Status', 'Region'
   ```

4. Wait two minutes and repeat step 3.
5. After another minute or two, confirm it in the gateway logs. In `__WORKSPACE_WEST__` run `solution/confirm-failover-summary.kql`:

   ```kusto
   ApiManagementGatewayLogs
   | where TimeGenerated > ago(30m) and ApiId == "__SEAT__-echo"
   | extend BackendHost = tostring(parse_url(BackendUrl).Host)
   | summarize Requests = count(), Failures = countif(ResponseCode >= 500) by bin(TimeGenerated, 1m), BackendId, BackendHost
   | order by TimeGenerated asc
   ```

**Expected result:** the first few `/fail` calls are served by West US 2. After roughly three failures the remaining calls are served by **East US**: the primary's circuit is open and the pool has failed over. The healthy call in step 3 returns 200 from East US. Two minutes later it returns 200 from West US 2 again. The log query shows the same story per minute by `BackendId` and backend host.

> **Why "roughly" three?** Breaker rules are approximate for the same reason load balancing is: gateway instances count failures separately. Design thresholds with that in mind.

> **Debrief point:** when the trip duration ends the circuit resets and traffic resumes to the backend. Microsoft Learn describes no half-open probing state, so expect real traffic to be the test. The example on Microsoft Learn uses 1 hour for both the failure interval and the trip duration, which is far too long for most APIs. Choose both values deliberately.

## Task 5 - Session affinity (18 min)

**Goal:** keep one client's requests on one backend, even in a round-robin pool.

1. Put the pool back to round-robin and turn on session affinity. Either edit the pool in the portal (equal priority, then enable the session affinity option, also shown as session awareness), or run:

   ```powershell
   ./solution/Set-PoolAffinity.ps1 -Seat $Lab.Seat
   ```

2. Make one call and look at the cookie the gateway returns.

   ```powershell
   $headers = @{ 'Ocp-Apim-Subscription-Key' = $Lab.SeatKey }
   $first = Invoke-WebRequest -Uri "$api/ok" -Headers $headers -SessionVariable session
   $first.Headers['Set-Cookie']
   $first.Headers['x-echo-region']
   ```

3. Replay that cookie on 50 requests. The `$session` object stored it and sends it back each time, which is what a real client has to do.

   ```powershell
   1..50 | ForEach-Object { (Invoke-WebRequest -Uri "$api/ok" -Headers $headers -WebSession $session).Headers['x-echo-region'] } | Group-Object -NoElement
   ```

4. Control test: ten requests with no cookie.

   ```powershell
   1..10 | ForEach-Object { (Invoke-GatewayRequest -Url "$api/ok" -SubscriptionKey $Lab.SeatKey).Region } | Group-Object -NoElement
   ```

5. Confirm in the logs with `solution/confirm-affinity.kql` (allow a few minutes).

**Expected result:** all 50 replayed requests are served by one region. The ten requests without the cookie are split across both.

> **Debrief point:** the gateway issues the session cookie; the client must store it and send it back. A client that drops cookies gets no affinity. That is why Task 3 had to be undone first: in priority mode all 50 requests would have landed on the primary whether affinity worked or not, and the test would have proved nothing.

## Task 6 - Read your backends through the REST API (12 min)

**Goal:** authenticate to Azure Resource Manager with a Microsoft Entra token and read your configuration as JSON.

1. Get a token and list the backends on your gateway.

   ```powershell
   $token = az account get-access-token --resource https://management.azure.com --query accessToken --output tsv
   $armHeaders = @{ Authorization = "Bearer $token" }
   $url = 'https://management.azure.com{0}/backends?api-version=2024-05-01' -f $Lab.ApimId
   $backends = Invoke-RestMethod -Method Get -Uri $url -Headers $armHeaders
   $backends.value | Where-Object { $_.name -like ('{0}-*' -f $Lab.Seat) } | ConvertTo-Json -Depth 12
   ```

2. In the output find three things: the `circuitBreaker.rules` block on your primary, the `pool.services` list on your pool, and the `credentials` block on your backends.

**Expected result:** three JSON objects, one per backend, showing exactly what the portal stored.

> **Debrief point:** the endpoint is `management.azure.com` and the token comes from Microsoft Entra ID, so your own identity and Azure RBAC decide what you can do. The old direct management endpoint with SAS tokens was retired in March 2025 and never existed on v2 tiers.

## Task 7 - Change the breaker through the REST API (15 min)

**Goal:** raise the failure count from 3 to 5 without the portal, safely.

1. Open `solution/Update-BreakerRule.ps1` and read its four steps: token, GET with ETag, PATCH with `If-Match`, GET to verify.
2. Run it.

   ```powershell
   ./solution/Update-BreakerRule.ps1 -Seat $Lab.Seat -FailureCount 5
   ```

3. In the portal open your primary backend's circuit breaker settings and confirm the failure count is 5.

**Expected result:** the script prints the old count (3), the new count (5) and the ETag it used. The portal shows 5.

> **Debrief point:** `If-Match` with the ETag is optimistic concurrency. If a colleague changed the backend between your GET and your PATCH, the PATCH fails with 412 instead of overwriting their work. PATCH sends only the property being changed, so nothing else on the backend is disturbed.

## Task 8 - Compliance check for plain-http backends (10 min)

**Goal:** a repeatable check that flags any backend whose URL scheme is `http`.

1. Run the check.

   ```powershell
   ./solution/Find-InsecureBackends.ps1 -Seat $Lab.Seat
   ```

2. If you use Az PowerShell and are signed in with `Connect-AzAccount`, the same check is:

   ```powershell
   $apimContext = New-AzApiManagementContext -ResourceGroupName $Lab.PodResourceGroup -ServiceName $Lab.ApimName
   Get-AzApiManagementBackend -Context $apimContext | Where-Object { $_.Url -like 'http://*' } | Select-Object 'BackendId', 'Url'
   ```

**Expected result:** one backend is flagged: `legacy-partner-feed`, left over from a migration. No API references it, which is exactly why nobody noticed.

> **Debrief point:** this is a one-off script today. Tomorrow you see how the same question becomes a scheduled alert. One-off production edits outside source control create drift; checks like this are how you find it.

## Stretch goal

`solution/stretch/` holds a Bicep module (`modules/backend-pool.bicep`) and a `main.bicep` that calls it once each for dev, test and prod with different region pairs as parameters. Deploy it to your pod gateway, then change one stage's failure count in `main.bicep` and redeploy.

```powershell
az deployment group create --resource-group $Lab.PodResourceGroup --template-file ./solution/stretch/main.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) primaryHost=$($Lab.PrimaryBackendHost) secondaryHost=$($Lab.SecondaryBackendHost)
```

## What to remember

- Policies should name a backend, never contain a URL.
- A priority pool fails over only when a circuit breaker trips. No breaker, no failover.
- Breaker counts and load balancing are approximate across gateway instances.
- Session affinity needs a client that replays the cookie.
- Script changes with a token, an ETag and `If-Match`.
