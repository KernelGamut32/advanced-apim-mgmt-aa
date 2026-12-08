# Lab 1 - Build your KQL diagnostic toolkit

| | |
|---|---|
| **Day and slot** | Day 1, after Demo 1.A |
| **Time** | 120 minutes |
| **Format** | Instructor-guided. The instructor runs each task on the hub pod; you run it at your own keyboard. |
| **Works on** | The shared training workspace `__WORKSPACE_WEST__` (read and query) |
| **You keep** | Seven tested queries and four saved functions named with your seat prefix |

## What you will build

Eight queries against `ApiManagementGatewayLogs` that answer the questions every APIM incident starts with: how slow, where is the time going, who returned the error, who is being throttled, and is the configuration the same everywhere. You then save four of them as workspace functions so they become a toolkit, not a one-off.

## The environment in one picture

Five gateways form the training fleet. All five host the same five airline APIs (`flight-status`, `loyalty`, `booking`, `baggage`, `checkin`), and a generator sends them realistic traffic around the clock.

| Gateway | Tier | Region | Logs go to |
|---|---|---|---|
| `__CLASSIC_GATEWAY__` | Standard (classic) | East US | `__WORKSPACE_EAST__` |
| hub gateway (instructor) | Standard v2 | West US 2 | `__WORKSPACE_WEST__` |
| pod1, pod2, pod3 gateways | Standard v2 | West US 2 | `__WORKSPACE_WEST__` |

The data has several faults planted in it. Each task below finds one. Do not look ahead: finding them from the data is the point.

## Timing plan

| Task | What | Minutes | Running total |
|---|---|---|---|
| 0 | Sign in and load your lab context | 10 | 10 |
| 1 | Verify gateway logs are flowing | 8 | 18 |
| 2 | Latency percentiles by API | 12 | 30 |
| 3 | Gateway overhead | 12 | 42 |
| 4 | Failures API Management produced | 14 | 56 |
| 5 | Throttled subscriptions | 12 | 68 |
| 6 | Top 10 operations, three ways | 18 | 86 |
| 7 | Backend drift across regions | 14 | 100 |
| 8 | Save four functions | 12 | 112 |
| | Debrief | 8 | 120 |

> **Falling behind?** Every task has a finished query in `solution/`. Paste it, run it, read the result, and rejoin the group. If you miss Task 8, run `./checkpoint/Restore-Lab1.ps1 -Seat __SEAT__` at the end; it saves all four functions for you.

## Task 0 - Sign in and load your lab context (10 min)

**Goal:** one terminal that knows your seat, your pod and your resource names.

1. Open a PowerShell 7 terminal (`pwsh`) in the `02-labs` folder of the course kit.
2. Sign in and select the training subscription the instructor gave you.

   ```powershell
   az login
   az account set --subscription "<training subscription name or id>"
   ```

3. Load your context and create your personal copy of the lab files. Use your own seat number.

   ```powershell
   ./common/Get-LabContext.ps1 -Seat __SEAT__ -Personalize
   ```

4. Read the table it prints. Note your **Gateway**, **Workspace (West)** and **Workspace (East)** names.
5. From now on work in the new `my-labs-__SEAT__` folder. Every placeholder in those files is already replaced with your real names.

**Expected result:** a table of your resources and the line `Your subscription key is in $Lab.SeatKey`.

> **If it fails:** `No class resource groups are visible` means you are in the wrong subscription (`az account show`). `Seat ... was not found` means the seat number is mistyped.

## Task 1 - Verify gateway logs are flowing (8 min)

**Goal:** prove the data source before trusting any conclusion built on it.

1. In the Azure portal open your gateway `__GATEWAY__`, then **Monitoring > Diagnostic settings**. Open the setting `to-log-analytics`.
2. Confirm three things: the **GatewayLogs** category is selected, **AllMetrics** is selected, and the destination table is **Resource specific**.
3. Open the Log Analytics workspace `__WORKSPACE_WEST__`, then **Logs**. Close the query hub if it opens. In the mode drop-down at the top right of the editor choose **KQL mode**.
4. Run `starter/01-verify-logs.kql`:

   ```kusto
   ApiManagementGatewayLogs
   | where TimeGenerated > ago(15m)
   | parse _ResourceId with * "/service/" Gateway
   | summarize Requests = count(), Latest = max(TimeGenerated) by Gateway, Region
   | order by Gateway asc
   ```

**Expected result:** four rows, one per Standard v2 gateway, Region `West US 2`, each with a few hundred requests and a `Latest` time within the last five minutes.

> **Debrief point:** *Resource specific* mode writes typed columns to `ApiManagementGatewayLogs`. *Azure diagnostics* mode would have sent everything to the shared `AzureDiagnostics` table with generic column names. The East US gateway is missing here because it logs to the other regional workspace. You bring the two together in Task 7.

## Task 2 - Latency percentiles by API (12 min)

**Goal:** see how slow each API is, and why an average would have hidden it.

1. Open `starter/02-latency-percentiles.kql`. It returns only p50.
2. Add p90, p95 and p99, keep the 5-minute bins, and render a time chart.

   ```kusto
   ApiManagementGatewayLogs
   | where TimeGenerated > ago(1h)
   | summarize
       p50 = percentile(TotalTime, 50),
       p90 = percentile(TotalTime, 90),
       p95 = percentile(TotalTime, 95),
       p99 = percentile(TotalTime, 99)
       by ApiId, bin(TimeGenerated, 5m)
   | render timechart
   ```

3. In the chart, use the Y-axis control to show one percentile at a time. Compare p50 with p99 for `booking`.
4. If every line is flat, change `ago(1h)` to `ago(4h)`. One API had an incident this morning.

**Expected result:** `booking` is the slowest API at every percentile. `loyalty` shows a block of 5-minute bins where p90 and above jump to around 2 to 3 seconds: this morning's incident from Demo 1.A.

> **Debrief point:** p50 tells you what a typical caller saw. p99 tells you what your unluckiest 1 in 100 callers saw. During the loyalty incident the p50 of the whole API barely moved, because only one operation was affected.

## Task 3 - Gateway overhead (12 min)

**Goal:** separate time spent in the backend from time spent inside API Management.

1. Open `starter/03-overhead.kql` and complete the `summarize` so that it returns `avgTotalTime`, `avgBackendTime` and `apimOverhead` (TotalTime minus BackendTime) per API.

   ```kusto
   ApiManagementGatewayLogs
   | where TimeGenerated > ago(1h)
   | where isnotempty(BackendUrl)
   | summarize
       Requests = count(),
       avgTotalTime = round(avg(TotalTime), 1),
       avgBackendTime = round(avg(BackendTime), 1),
       apimOverhead = round(avg(TotalTime - BackendTime), 1)
       by ApiId
   | order by apimOverhead desc
   ```

2. Find the API whose backend is fast but whose overhead is large.
3. In the portal open your gateway, **APIs > Check-in > All operations**, and open the inbound policy in the code editor. Find what runs before the backend is called.

**Expected result:** every API has an overhead of a few milliseconds except `checkin`, at roughly 300 ms. Its policy makes a `send-request` call (a seat entitlement lookup) before forwarding. That time is part of `TotalTime` but not `BackendTime`.

> **Debrief point:** this is the APIM-internal class of latency problem. The backend team would have been paged for nothing. `TotalTime - BackendTime` is the first number to compute in any latency triage.

## Task 4 - Failures API Management produced (14 min)

**Goal:** list the errors the gateway raised itself, as opposed to errors it passed through from a backend.

1. Open `starter/04-apim-sourced-failures.kql`. The filter is the important part:

   ```kusto
   ApiManagementGatewayLogs
   | where TimeGenerated > ago(4h)
   | where IsRequestSuccess == false
       and (isnull(BackendResponseCode) or BackendResponseCode < 400)
       and ResponseCode >= 400
   | summarize Failures = count(), Apis = make_set(ApiId, 10) by LastErrorSource, LastErrorReason, ResponseCode
   | order by Failures desc
   ```

2. For each row decide: is this a fault, or the gateway doing its job?
3. Pick the row with ResponseCode 500. Add `| where ResponseCode == 500 | project TimeGenerated, ApiId, OperationId, TotalTime, BackendTime, LastErrorMessage | take 20` in place of the `summarize` to see individual requests.

**Expected result:** several rows. Two are throttling by design (429 from a rate-limit policy, 403 from a quota policy). Two are callers with a missing or wrong subscription key (401). One is a wrong path (404). One is a real fault: `booking` requests that ended with a gateway-raised 500 after about 3,000 ms, because the Booking policy gives the backend a 3-second timeout.

> **Debrief point:** `LastErrorSource` names the policy or pipeline step that raised the error. A 403 from `quota` is not an authorization problem, and a 429 from `rate-limit` is not an outage.

## Task 5 - Throttled subscriptions (12 min)

**Goal:** show which callers are throttled, by which mechanism, and with what rhythm.

1. Open `starter/05-throttling.kql` and add the second `countif` for quota blocks.

   ```kusto
   ApiManagementGatewayLogs
   | where TimeGenerated > ago(4h)
   | summarize
       RateLimited429 = countif(ResponseCode == 429),
       QuotaBlocked403 = countif(ResponseCode == 403 and LastErrorSource startswith "quota"),
       Requests = count()
       by ApimSubscriptionId, bin(TimeGenerated, 5m)
   | where RateLimited429 > 0 or QuotaBlocked403 > 0
   | order by TimeGenerated desc, ApimSubscriptionId asc
   ```

2. Replace the last two lines with `| render timechart` and look at the two shapes.

**Expected result:** `partner-northwind` shows short 429 bursts several times an hour. `partner-fabrikam` shows 403s that begin around 35 to 40 minutes past each hour and stop on the hour: it uses up an hourly quota of 300 calls and is blocked until the window resets.

> **Debrief point:** the two partners need different conversations. One needs client-side backoff. The other needs a bigger quota or fewer calls. A dashboard that counted only 429s would have missed the second partner completely.

## Task 6 - Top 10 operations, three ways (18 min)

**Goal:** one query that ranks operations by volume, by error rate and by p99 latency, side by side.

1. Open `starter/06-top-operations.kql`. The per-operation summary is written for you inside `materialize()`. Read it first.
2. Complete the two missing rankings (`byErrorRate` and `byP99`) by following the pattern of `byVolume`.
3. Join the three rankings on `Rank`. The finished query is in `solution/06-top-operations.kql`.

**Expected result:** three columns of ten ranked operations. `flight-status/get-flight` leads by volume. `baggage/get-bag` leads by error rate. `booking/create-reservation` leads by p99.

> **Debrief point:** `materialize()` evaluates the summary once and the three rankings reuse the cached result. Without it the workspace would scan four hours of logs three times. `let` gives each stage a name, which is what makes a 20-line query readable.

## Task 7 - Backend drift across regions (14 min)

**Goal:** find an API that reaches a different set of backend hosts depending on the region of the gateway.

1. You need both regions in one query. The workspace has a provided function, `FleetGatewayLogs`, that unions the two regional workspaces. Run `FleetGatewayLogs | summarize count() by Region` to see both regions.
2. Open `starter/07-backend-drift.kql`. It extracts the backend host. Complete it: build the set of hosts per API and region, then keep the APIs whose sets differ.

   ```kusto
   FleetGatewayLogs
   | where TimeGenerated > ago(24h) and isnotempty(BackendUrl)
   | where ApiId in ("flight-status", "loyalty", "booking", "baggage", "checkin")
   | extend BackendHost = tolower(tostring(parse_url(BackendUrl).Host))
   | summarize Hosts = make_set(BackendHost) by ApiId, Region
   | extend HostKey = tostring(array_sort_asc(Hosts))
   | summarize
       Regions = dcount(Region),
       Variants = dcount(HostKey),
       Detail = make_bag(bag_pack(Region, Hosts))
       by ApiId
   | where Regions > 1 and Variants > 1
   ```

3. Expand the `Detail` column of the row that comes back.

**Expected result:** one row, `flight-status`. From East US it reaches two backend hosts (a load-balanced pool). From West US 2 it reaches only one. Someone pointed the West US 2 copies of that API at a single backend and bypassed the pool.

> **Debrief point:** compare the host, not the whole `BackendUrl`. The URL carries the request path, so nearly every URL is unique. Use the `Region` column, not `_ResourceId`: in a multi-region Premium deployment every region shares one resource ID.

## Task 8 - Save four functions (12 min)

**Goal:** turn four queries into named, reusable workspace functions.

1. Paste the body from `solution/functions/apim_latency_breakdown.kql` into the editor. Notice it has no time filter: the caller's time range applies.
2. Select **Save > Save as function**. Function name: `__SEAT___apim_latency_breakdown`. Legacy category: `APIM Class`. Save.
3. Repeat for the other three:

   | Function name | Body file |
   |---|---|
   | `__SEAT___apim_error_top` | `solution/functions/apim_error_top.kql` |
   | `__SEAT___apim_throttle_summary` | `solution/functions/apim_throttle_summary.kql` |
   | `__SEAT___apim_backend_drift` | `solution/functions/apim_backend_drift.kql` |

4. Open a new query tab and call one: `__SEAT___apim_latency_breakdown | where p99 > 500`.

**Expected result:** all four functions return rows when called by name. They are listed under **Functions > Workspace functions** in the left pane (it can take a minute or two to appear).

> **Why the seat prefix?** All 15 learners share this workspace. Without a prefix you would overwrite each other's functions.

## Stretch goal

Build an Azure Workbook with three tabs (Latency, Errors, Throttling), each driven by one of your functions. Then open **Edit > Advanced Editor**, copy the **Gallery Template** JSON, and save it as `apim-toolkit.workbook` so it can go into source control.

## What to remember

- Start every latency question with `TotalTime - BackendTime`.
- `BackendResponseCode` empty or below 400 with a failing `ResponseCode` means API Management raised the error. `LastErrorSource` says which step.
- 429 is a rate limit. A quota block is 403.
- Compare backend hosts by region to find drift.
- A query you will run twice belongs in a function.
