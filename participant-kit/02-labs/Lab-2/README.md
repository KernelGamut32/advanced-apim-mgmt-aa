# Lab 2 - Multi-region fleet health query

| | |
|---|---|
| **Day and slot** | Day 1, after Demo 1.B |
| **Time** | 120 minutes |
| **Format** | Instructor-guided. Every learner at their own keyboard, in `my-labs-__SEAT__/Lab-2`. |
| **Works on** | Both regional workspaces, Azure Resource Graph, and the management API (all read-only) |
| **You keep** | A fleet health function, an anomaly query, a 48-hour forecast with a band, and a trend detector |

## What you will build

One table that covers every gateway in every region, with outliers flagged automatically. Then three ways of looking forward instead of backward: anomaly detection on request volume, a capacity forecast with an upper and lower band, and a detector for error rates that creep up day after day.

## Timing plan

| Task | What | Minutes | Running total |
|---|---|---|---|
| 1 | Fleet table with `union isfuzzy=true` | 15 | 15 |
| 2 | Outlier flag against the fleet median | 12 | 27 |
| 3 | Volume drops with `series_decompose_anomalies` | 20 | 47 |
| 4 | Configuration review with Resource Graph | 18 | 65 |
| 5 | 48-hour forecast with a derived band | 22 | 87 |
| 6 | Error rates that rise every day (`prev()`) | 15 | 102 |
| 7 | Save your functions | 10 | 112 |
| | Debrief | 8 | 120 |

> **Falling behind?** Run the query from `solution/` for the task you are on, read the result, and move on. `./checkpoint/Restore-Lab2.ps1 -Seat __SEAT__` saves all Lab 2 functions for you. Lab 5 turns the capacity forecast into an alert.

## Task 1 - Fleet table with union (15 min)

**Goal:** request volume, server error rate and p95 latency for every gateway, in one table.

1. Open the workspace `__WORKSPACE_WEST__` > **Logs** (KQL mode).
2. Open `starter/01-fleet-health.kql`. It queries only the local workspace. Change it to union both regional workspaces.

   ```kusto
   union isfuzzy=true
       workspace("__WORKSPACE_WEST__").ApiManagementGatewayLogs,
       workspace("__WORKSPACE_EAST__").ApiManagementGatewayLogs
   | where TimeGenerated > ago(4h)
   | parse _ResourceId with * "/service/" Gateway
   | summarize
       Requests = count(),
       Errors = countif(ResponseCode >= 500),
       p95 = percentile(TotalTime, 95)
       by Gateway, Region
   | extend ErrorRatePct = round(100.0 * Errors / Requests, 2)
   | project Gateway, Region, Requests, ErrorRatePct, p95
   | order by Region asc, Gateway asc
   ```

3. Break it on purpose: change the East workspace name to one that does not exist and run again. Then remove `isfuzzy=true` and run once more. Restore the query afterwards.

**Expected result:** five rows: one East US gateway and four West US 2 gateways, with similar request counts. With a bad workspace name and `isfuzzy=true` you still get the four West rows. Without `isfuzzy=true` the whole query fails.

> **Debrief point:** `isfuzzy=true` means a missing or unreachable leg does not kill a fleet query during an incident, which is exactly when a workspace is most likely to be unreachable. The price: a leg can go missing silently, so always check the row count.

## Task 2 - Outlier flag (12 min)

**Goal:** let the query tell you which gateway is out of line.

1. Wrap the Task 1 summary in `materialize()` and bind it with `let fleet = ...;`.
2. Compute the fleet median p95 as a scalar: `let fleetMedianP95 = toscalar(fleet | summarize percentile(p95, 50));`
3. Add `Ratio` (gateway p95 divided by the median) and `Outlier` (`Ratio > 1.5`). The finished query is `solution/02-fleet-outliers.kql`.

**Expected result:** the East US classic gateway `__CLASSIC_GATEWAY__` is flagged, with a ratio between about 1.7 and 2.0. The four West US 2 gateways sit close to 1.0.

> **Debrief point:** a fixed threshold (p95 above 800 ms) would need tuning for every API mix. Comparing each gateway with the fleet median needs none. Use the median, not the mean: one bad gateway drags a mean toward itself.

## Task 3 - Volume drops (20 min)

**Goal:** find a period where a region's request volume dropped well below its own normal pattern.

1. Run `solution/03b-volume-anomalies-chart.kql` first and look at the chart. Find the dip by eye.
2. Open `starter/03-volume-anomalies.kql`. It builds the series. Add the decomposition and keep only the drops.

   ```kusto
   let lookback = 4d;
   let step = 15m;
   let threshold = 2.5;
   union isfuzzy=true
       workspace("__WORKSPACE_WEST__").ApiManagementGatewayLogs,
       workspace("__WORKSPACE_EAST__").ApiManagementGatewayLogs
   | where TimeGenerated > ago(lookback)
   | make-series Requests = count() default = 0
       on TimeGenerated from bin(ago(lookback), step) to bin(now(), step) step step
       by Region
   | extend (Flags, Score, Baseline) = series_decompose_anomalies(Requests, threshold, -1, 'linefit')
   | mv-expand TimeGenerated to typeof(datetime), Requests to typeof(long), Flags to typeof(double), Score to typeof(double), Baseline to typeof(double)
   | where Flags == -1
   | project TimeGenerated, Region, Requests, ExpectedAbout = round(Baseline, 0), Score = round(Score, 2)
   | order by TimeGenerated asc
   ```

3. Change `threshold` to 1.5 (the default) and count the rows. Then try 3.0. Settle on a value that leaves only the real event.

**Expected result:** a cluster of consecutive 15-minute bins for **West US 2** during the night before class, where requests fell to a small fraction of the expected value. East US shows no drop at that time. At 1.5 you also get scattered single-bin flags that are just noise.

> **Debrief point:** `Flags` is +1 for a spike, -1 for a drop. The threshold is a Tukey fence multiplier on the residual, not a number of standard deviations. The series must end on a complete bin (`bin(now(), step)`), or the half-filled last bin looks like a drop every time you run the query.

## Task 4 - Configuration review (18 min)

**Goal:** tier, units and key settings for every gateway, plus counts of what is deployed on each.

1. In the portal search for **Resource Graph Explorer**. Paste `solution/04-config-review.arg.kql` and run it.

   ```kusto
   resources
   | where type =~ "microsoft.apimanagement/service"
   | project
       Gateway = name,
       Location = location,
       Tier = tostring(sku.name),
       Units = toint(sku.capacity),
       State = tostring(properties.provisioningState),
       Identity = tostring(identity.type),
       PublicNetworkAccess = tostring(properties.publicNetworkAccess),
       CustomDomains = array_length(properties.hostnameConfigurations) - 1,
       Kit = tostring(tags.classKit)
   | where isnotempty(Kit)
   | order by Gateway asc
   ```

2. Resource Graph indexes the service resource, not its APIs, products or named values. Get those counts from the management API with the provided script:

   ```powershell
   ./solution/Get-GatewayInventory.ps1
   ```

3. Back in Log Analytics, run `solution/04b-config-with-traffic.kql`. It joins Resource Graph (`arg("")`) with gateway logs to put configuration and observed traffic side by side.

**Expected result:** five gateways: one `Standard` in East US and four `StandardV2` in West US 2, all at 1 unit. The inventory shows the same five fleet APIs everywhere, extra lab APIs on the v2 gateways, and one Key Vault-backed named value on each v2 gateway and none on the classic one.

> **Debrief point:** three sources, three jobs. Resource Graph answers "what is deployed and how is it sized" across subscriptions in seconds. The management API answers "what is configured inside". Gateway logs answer "what is actually used". A weekly review should read all three.

## Task 5 - 48-hour forecast with a band (22 min)

**Goal:** project a capacity signal two days ahead and put an honest uncertainty band around it.

1. Open `starter/05-capacity-forecast.kql`. The series already extends 48 hours into the future. Add the forecast, then the band.

   ```kusto
   let history = 4d;
   let horizon = 48h;
   let step = 1h;
   let pts = toint(horizon / step);
   AzureMetrics
   | where TimeGenerated > ago(history)
   | where ResourceProvider == "MICROSOFT.APIMANAGEMENT" and MetricName == "CpuPercent_Gateway"
   | where Resource =~ "__GATEWAY__"
   | make-series y = avg(Average) default = 0
       on TimeGenerated from bin(ago(history), step) to now() + horizon step step
       by Resource
   | extend forecast = series_decompose_forecast(y, pts, -1, 'linefit')
   | extend resid = series_subtract(array_slice(y, 0, -(pts + 1)), array_slice(forecast, 0, -(pts + 1)))
   | extend sd = todouble(series_stats_dynamic(resid).stdev)
   | extend upper = series_add(forecast, repeat(2 * sd, array_length(forecast)))
   | extend lower = series_subtract(forecast, repeat(2 * sd, array_length(forecast)))
   | project TimeGenerated, y, forecast, upper, lower, Resource
   | render timechart
   ```

2. Change `'linefit'` to `'avg'` and run again. Compare the right-hand end of the forecast line.
3. Run `solution/05c-volume-forecast.kql`. It is the same technique on request volume, where the daily cycle and the growth are easier to see.
4. Optional: `solution/05b-capacity-forecast-classic.kql` runs the forecast on the classic gateway's **Capacity** metric.

**Expected result:** four days of history followed by 48 forecast points and a band. The training gateways are lightly loaded, so CPU is low and fairly flat. The volume forecast shows a clear daily wave that climbs a little each day; with `'avg'` the climb disappears.

> **Debrief point:** `series_decompose_forecast` returns one series and no confidence bounds. The band here is forecast plus or minus two standard deviations of the residuals in the training window. Standard v2 gateways report **CPU Percentage of Gateway**; the **Capacity** metric exists only for classic tiers and reads 0 on v2.

## Task 6 - Error rates that rise every day (15 min)

**Goal:** catch a slow leak: an API whose error rate has gone up on each of the last four complete days.

1. Open `starter/06-error-trend.kql`. It produces one row per API per day. Add `prev()` to compare each day with the one before.

   ```kusto
   FleetGatewayLogs
   | where TimeGenerated between (startofday(ago(4d)) .. startofday(now()))
   | where ApiId in ("flight-status", "loyalty", "booking", "baggage", "checkin")
   | summarize Requests = count(), Errors = countif(ResponseCode >= 500) by ApiId, Day = bin(TimeGenerated, 1d)
   | extend ErrorRatePct = round(100.0 * Errors / Requests, 3)
   | order by ApiId asc, Day asc
   | extend PrevApi = prev(ApiId), PrevRate = prev(ErrorRatePct)
   | extend Rose = iff(ApiId == PrevApi and ErrorRatePct > PrevRate, 1, 0)
   | summarize Days = count(), RisingSteps = sum(Rose), DailyErrorRatePct = make_list(ErrorRatePct) by ApiId
   | where Days == 4 and RisingSteps == 3
   ```

**Expected result:** one row, `baggage`, with four daily error rates that each exceed the one before (roughly 1 percent climbing toward 4 percent).

> **Debrief point:** no single day looks alarming, and a threshold alert at 5 percent would still be silent. `prev()` needs a sorted row set, which is why `order by` comes first. Four daily values give three comparisons; all three must be increases.

## Task 7 - Save your functions (10 min)

Save these with **Save > Save as function**, category `APIM Class`. Each body file begins with a one-sentence comment that describes it.

| Function name | Body file |
|---|---|
| `__SEAT___apim_fleet_health` | `solution/functions/apim_fleet_health.kql` |
| `__SEAT___apim_capacity_forecast` | `solution/functions/apim_capacity_forecast.kql` |
| `__SEAT___apim_volume_anomalies` | `solution/functions/apim_volume_anomalies.kql` |
| `__SEAT___apim_error_trend` | `solution/functions/apim_error_trend.kql` |

Test one: `__SEAT___apim_fleet_health | where Outlier`.

> **Good to know:** these functions use `workspace()`, so call them from this workspace. Cross-workspace queries cannot call a function that itself contains cross-workspace expressions, and they cannot call parameterized functions.

## Stretch goal

Create a log search alert rule from `solution/stretch-forecast-alert.kql` that fires when the upper band of the forecast exceeds 75 percent within the next 24 hours. An alert rule reads at most two days of data, so this query uses a 2-day history and does not call your 4-day function; set **Override query time range** to 2 days on the rule. To test it, set `limit` below today's CPU, confirm the alert fires, then restore 75. You build this properly in Lab 5.

## What to remember

- One query, every gateway: `union isfuzzy=true` over `workspace()` references.
- Compare with the fleet median to find outliers without hand-tuned thresholds.
- Anomaly flags: +1 spike, -1 drop. End the series on a complete bin.
- A forecast needs a band. Build it from the residuals.
- Slow leaks hide under thresholds. Compare each day with the previous one.
