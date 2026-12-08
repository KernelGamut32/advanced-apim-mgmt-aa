# Lab 5 - Alerting, autoscale, and an agent-assisted investigation

| | |
|---|---|
| **Day and slot** | Day 3, after Demo 3.B |
| **Time** | 180 minutes |
| **Format** | Instructor-guided. Alerts, action groups and agent work are yours alone. Autoscale and the load test change the shared gateway and are done once per pod by the pod driver. |
| **Works on** | Pod gateway `__GATEWAY__` (Standard v2, 2 units today), workspace `__WORKSPACE_WEST__` |
| **You keep** | Two action groups, three alert rules, an autoscale design, a Teams notifier, and a Bicep alert you can reuse |

## What you will build

The whole loop from the last slide of the day, on a gateway that is really under load while you build it.

```
load test ---> CPU Percentage of Gateway ---> static alert (Sev 3) --> Teams card
                     |
                     +--> autoscale adds a unit --> CPU drops --> cool-down --> scale-in
error burst --> Requests (5xx) -----------> dynamic alert (Sev 1) --> email and Teams
Day 1 forecast ---------------------------> log search alert -------> Teams card
fired alert --> observability agent investigates --> you judge the result
```

## The storm clock

Alerts and autoscale in this lab use 30-minute windows, so the load has to start before you build anything. In the first five minutes your pod driver starts a load test. From then on the gateway's CPU sits above 70 percent, and you are building your detection and response while the incident is already under way. That is the one change from the task order on the slide: **Task 6 starts first, is observed in the middle, and is reviewed at the end.**

| Minute | What happens on your pod gateway |
|---|---|
| 5 | Driver starts the load test |
| 8 to 10 | Load arrives; CPU climbs above 70 percent |
| about 35 to 40 | The 30-minute average passes 70 |
| after Task 2 | Your static alert fires within one evaluation (5 minutes) |
| after Task 5 | Autoscale starts a scale-out within a few minutes. When the new unit is in service, which can take 15 minutes or longer, CPU drops by about a third |
| about 85 | Driver stops the load test |
| about 60 minutes after the scale-out | Cool-down ends; scale-in follows once the 45-minute average is below 35 |

## Who does what

| Task | Who |
|---|---|
| 1, 2, 3, 4, 7, 8, 9 | Everyone, with the seat prefix `__SEAT__-` |
| 5, and the start and stop in Task 6 | Pod driver for Lab 5: **`__LAB5_DRIVER__`** |

All commands are in `starter/Lab5-Commands.ps1`. Open **three** PowerShell 7 terminals in `my-labs-__SEAT__/Lab-5`: terminal 1 for your work, terminal 2 for the gateway watch, terminal 3 for the error burst.

## Timing plan

| Step | What | Minutes | Running total |
|---|---|---|---|
| Task 6 (start) | Orientation, start the load test and the gateway watch | 7 | 7 |
| Task 1 | Two action groups and a Teams notifier | 20 | 27 |
| Task 2 | Static alert: CPU above 70 percent for 30 minutes | 10 | 37 |
| Task 3 | Dynamic alert on 5xx, then an error burst | 12 | 49 |
| Task 4 | Forecast alert | 16 | 65 |
| Task 5 | Autoscale with safe gaps (pod step) | 10 | 75 |
| Task 6 (observe) | Alert fired, unit added, load stopped | 10 | 85 |
| Task 7 | Azure Copilot, verified with the REST API | 25 | 110 |
| Task 8 | Observability agent investigation and your assessment | 25 | 135 |
| Task 9 | GitHub Copilot drafts a Bicep alert; you check and deploy it | 25 | 160 |
| Task 6 (review) | Scale-in and the whole timeline | 10 | 170 |
| | Debrief and buffer | 10 | 180 |

> **Falling behind?** `./checkpoint/Restore-Lab5.ps1 -Seat __SEAT__ -ThroughTask N` builds your action groups and alert rules up to task N (1 to 4). Do it before minute 40 if you can, so that your own alert is in place when the 30-minute average passes 70.

## Task 6 (start) - Start the storm clock (7 min)

1. **Everyone, terminal 1:** load your context.

   ```powershell
   ../common/Get-LabContext.ps1 -Seat __SEAT__
   ```

2. **Pod driver `__LAB5_DRIVER__`:** start the load test for your pod.

   ```powershell
   ../common/Start-PodLoadTest.ps1 -Seat $Lab.Seat
   ```

3. **Everyone, terminal 2:** start the gateway watch and leave it running for the whole lab.

   ```powershell
   ../common/Watch-Gateway.ps1 -Seat __SEAT__
   ```

**Expected result:** one line per minute. For the first few minutes CPU stays low while Azure Load Testing prepares its engine, then `cpu now` rises above 70 and `avg 30 min` starts to climb. `units` shows 2.

> **What is the load?** Paced calls to `GET /loadtest/cpu`, an operation that burns gateway CPU inside a policy expression and calls no backend. It returns 200 every time, so it raises CPU without raising errors. That keeps your two alerts independent.

## Task 1 - Two action groups and a Teams notifier (20 min)

**Goal:** route by severity. Sev 1 reaches a person. Sev 3 informs the team.

| Action group | Notifies |
|---|---|
| `__SEAT__-ag-sev1` | Email to you, an optional voice call, and a Teams card through your Logic App |
| `__SEAT__-ag-sev3` | Teams card through your Logic App only |

1. Deploy your Logic App. It accepts the common alert schema and posts an adaptive card to the class Teams channel.

   ```powershell
   ./solution/Deploy-AlertNotifier.ps1 -Seat $Lab.Seat
   ```

2. Create the Sev 1 group in the portal: **Monitor** > **Alerts** > **Action groups** > **Create**.

   | Tab | Field | Value |
   |---|---|---|
   | Basics | Resource group | `__POD_RG__` |
   | Basics | Region | Global |
   | Basics | Action group name | `__SEAT__-ag-sev1` |
   | Basics | Display name | `__SEAT__-sev1` |
   | Notifications | Notification type | Email/SMS message/Push/Voice |
   | Notifications | Name | `email-me` |
   | Notifications | Email | an address you can read right now |
   | Notifications | Voice (optional) | country code and your number |
   | Actions | Action type | Logic App |
   | Actions | Name | `teams-card` |
   | Actions | Logic App | `__ALERT_NOTIFIER__` in `__POD_RG__` |
   | Actions | Enable the common alert schema | Yes |

   Select **Review + create**, then **Create**.

3. Create the Sev 3 group with the script.

   ```powershell
   ./solution/New-ActionGroups.ps1 -Seat $Lab.Seat -Only Sev3
   ```

4. Test the Sev 1 group: open `__SEAT__-ag-sev1` > **Test** > choose any sample type > **Test**.

**Expected result:** an email saying you were added to an action group, then a test alert email, and a card in the class Teams channel with your seat on it.

> **Short on time?** `./solution/New-ActionGroups.ps1 -Seat $Lab.Seat` creates both groups. Add `-VoiceNumber` with your number if you want the call.

> **Debrief point:** an action group is the routing table, kept separate from the rules so that many rules share one decision about who is told. Voice is for the severity that must wake someone; every lower severity should cost attention in proportion. The common alert schema is what lets one Logic App serve metric, log search and activity log alerts.

## Task 2 - Static alert on gateway CPU (10 min)

**Goal:** tell the team when the gateway has been short of capacity for a sustained period.

Choose one path.

**Portal path:** open `__GATEWAY__` > **Monitoring** > **Alerts** > **Create** > **Alert rule**.

| Tab | Field | Value |
|---|---|---|
| Condition | Signal name | CPU Percentage of Gateway |
| Condition | Threshold | Static |
| Condition | Aggregation type | Average |
| Condition | Operator | Greater than |
| Condition | Threshold value | 70 |
| Condition | Check every | 5 minutes |
| Condition | Lookback period | 30 minutes |
| Actions | Action groups | `__SEAT__-ag-sev3` |
| Details | Resource group | `__POD_RG__` |
| Details | Severity | 3 - Informational |
| Details | Alert rule name | `__SEAT__-cpu-static` |

**Script path:**

```powershell
./solution/New-CpuAlert.ps1 -Seat $Lab.Seat
```

**Expected result:** the rule exists. Watch terminal 2: when `avg 30 min` passes 70, your rule fires at its next evaluation and a Sev 3 card with your seat arrives in Teams. If the average is already above 70 when you save the rule, it fires within about five minutes.

> **Why not the Capacity metric?** Capacity belongs to the classic tiers and reads 0 on v2. A rule on Capacity deploys without complaint on this gateway and never fires. On v2 use CPU Percentage of Gateway or Memory Percentage of Gateway.

> **Debrief point:** 30 minutes is deliberate. API Management capacity changes take time, so alert on sustained pressure and let short spikes pass.

## Task 3 - Dynamic alert on 5xx, then an error burst (12 min)

**Goal:** page a person when the gateway returns far more server errors than is normal for this gateway.

1. Create the rule.

   ```powershell
   ./solution/New-ErrorRateAlert.ps1 -Seat $Lab.Seat
   ```

2. In the portal open **Monitor** > **Alerts** > **Alert rules** > `__SEAT__-5xx-dynamic` and look at its condition. Find the signal (**Requests**), the dimension filter (**Gateway Response Code Category = 5xx**), the threshold type (**Dynamic**, medium sensitivity) and the preview chart with the learned band.
3. **Terminal 3:** load your context and start an error burst on your own API. It runs for 12 minutes; leave it and go on to Task 4.

   ```powershell
   ../common/Get-LabContext.ps1 -Seat __SEAT__
   ./solution/Send-ErrorBurst.ps1 -Seat $Lab.Seat
   ```

**Expected result:** 10 to 15 minutes after the burst starts, a Sev 1 email and a Sev 1 Teams card arrive. The rule needs two anomalous five-minute periods out of four, which is why it does not react to the first minute.

> **Portal path for step 1:** same start as Task 2, with signal **Requests**, **Split by dimensions**: Gateway Response Code Category = 5xx, threshold **Dynamic**, aggregation **Total**, operator **Greater than**, sensitivity **Medium**, check every 5 minutes, lookback 5 minutes, and under advanced options 2 violations in an evaluation period of 20 minutes. Severity 1, action group `__SEAT__-ag-sev1`, name `__SEAT__-5xx-dynamic`.

> **Debrief point:** a static 5xx threshold is either too loud on a busy gateway or deaf on a quiet one. A dynamic threshold learns each gateway's own pattern, so one rule definition serves a fleet. It needs history: at least three days and 30 samples of the metric before it evaluates at all, and about three weeks to learn weekly patterns. Use the request metric with the response code dimension; the old per-outcome request metrics are deprecated.

## Task 4 - Forecast alert (16 min)

**Goal:** be told before capacity runs out, using the forecast from Day 1.

1. In the portal open `__WORKSPACE_WEST__` > **Logs**. Paste `starter/04-forecast-alert.kql` and run it. It returns the forecast peak for the next 24 hours. Complete the two TODOs so that it returns a row only when the top of the band is above `limit`.
2. Run `solution/04b-forecast-chart.kql` to see what the alert sees: two days of hourly CPU, the forecast, and the upper band.
3. Create the rule with a **test** limit, so that you see it fire today.

   ```powershell
   ./solution/New-ForecastAlert.ps1 -Seat $Lab.Seat -Limit 5
   ```

4. When the Teams card for `__SEAT__-capacity-forecast` has arrived (5 to 10 minutes; go on to Task 5 meanwhile), restore the real limit.

   ```powershell
   ./solution/New-ForecastAlert.ps1 -Seat $Lab.Seat
   ```

**Expected result:** a Sev 2 card for your forecast rule, then a resolved card after you restore 75.

> **Two things the Day 1 query needed before it could be an alert.** First, a log search alert reads at most two days of data, whatever the query asks for. The Day 1 function reads four days, and inside an alert it would be cut to two without any warning and return a different forecast. So the alert query uses two days and says so. Second, the rule's **Override query time range** must be set to 2 days; left alone, the query would only see one five-minute window.

> **If it still fires at 75:** look at the chart. Your own load test has bent the trend line upward. A forecast alert reacts to tests, deployments and one-off spikes, which is why it is a planning signal for the team and not a page.

## Task 5 - Autoscale with safe gaps (pod step, 10 min)

**Goal:** let the gateway add capacity by itself, without flapping.

| Setting | Value |
|---|---|
| Scale out | CPU Percentage of Gateway, average above 70 for 30 minutes: add 1 unit, cool-down 60 minutes |
| Scale in | CPU Percentage of Gateway, average below 35 for 45 minutes: remove 1 unit, cool-down 60 minutes |
| Instance limits | minimum 2, maximum 6, default 2 |

1. **Pod driver `__LAB5_DRIVER__`**, portal path: `__GATEWAY__` > **Deployment + infrastructure** > **Scale out (auto-scale)** > **Custom autoscale**. In the default scale condition select **Scale based on a metric**, then **Add a rule** twice with the values above, set the instance limits, and select **Save**.

   Script path: `./solution/Set-PodAutoscale.ps1 -Seat __LAB5_DRIVER__`

2. **Everyone:** verify.

   ```powershell
   az monitor autoscale list --resource-group $Lab.PodResourceGroup --query "[].{name:name, enabled:enabled, minimum:profiles[0].capacity.minimum, maximum:profiles[0].capacity.maximum, rules:length(profiles[0].rules)}" --output table
   ```

**Expected result:** one enabled setting, minimum 2, maximum 6, 2 rules. Because the 30-minute average is already above 70, autoscale acts within a few minutes: terminal 2 shows `UNITS CHANGED 2 -> 3` and the gateway updating. The scale operation itself can take 15 minutes or longer; CPU drops when the new unit is in service.

> **Why 70 and 35?** Check the arithmetic before you trust any pair of thresholds. At 2 units and 85 percent, adding a unit brings the same load to about 57 percent: below 70, so no second scale-out, and above 35, so no immediate scale-in. A scale-in threshold of 60 would have removed the unit again and started a loop. The longer scale-in window and the cool-down add time on top of the gap.

> **Debrief point:** the maximum is a cost control, not a performance setting. It is what stands between a traffic flood and an unlimited bill. In a multi-region deployment only the primary region's units autoscale.

## Task 6 (observe) - Alert fired, unit added (10 min)

1. **Everyone:** read terminal 2 from the top. Find the minute the 30-minute average passed 70, and the minute the units changed.
2. Find your Sev 3 card for `__SEAT__-cpu-static` in Teams, and the fired alert under **Monitor** > **Alerts**.
3. In the portal open `__GATEWAY__` > **Scale out (auto-scale)** > **Run history** and find the scale-out.
4. **Pod driver `__LAB5_DRIVER__`**, once your pod has seen the alert and the added unit: stop the load.

   ```powershell
   ../common/Start-PodLoadTest.ps1 -Seat $Lab.Seat -Action Stop
   ```

**Expected result:** once the new unit is in service, `cpu now` settles at roughly two thirds of its earlier value. After the stop it falls to a few percent. The units stay at 3: the cool-down has an hour to run.

> **If the scale-out has not finished yet:** leave the load running and go on to Task 7. The driver stops the load as soon as terminal 2 shows the gateway back in the Succeeded state with 3 units. The test ends by itself after 90 minutes.

## Task 7 - Azure Copilot, verified with the REST API (25 min)

**Goal:** use Azure Copilot for what it is good at, and prove its answer before you rely on it.

The prompts are in `starter/copilot-prompts.md`.

1. In the portal open `__GATEWAY__`, then open **Copilot** from the portal header. Ask prompt 1: a summary of the instance configuration. Check three facts in it against the Overview page.
2. Ask prompt 2: which backends have no circuit breaker rule.
3. Ask prompt 3: how it determined that.
4. Get the ground truth from the management REST API.

   ```powershell
   ./solution/Find-BackendsWithoutBreaker.ps1 -Seat $Lab.Seat
   ```

5. Fill in the comparison table in `copilot-prompts.md`: what Copilot missed, and what it invented.
6. Optional: open **APIs** > **__SEAT__ Echo** > **Design**, open the policy code editor, select the `set-backend-service` line, right-click and choose **Explain**.

**Expected result:** the script lists every backend with its breaker rule or `NONE`. From Lab 3 your own primary has a rule and your secondary does not. Copilot's answer may be complete, partial or wrong; the point is that you now know which.

> **Debrief point:** Copilot answers from what it can query, and backends are child resources that are not in Azure Resource Graph. Ask it how it got an answer. Anything you would act on, verify against the management API, the gateway logs or the documentation.

## Task 8 - Observability agent investigation (25 min)

**Goal:** run a deep investigation on a real alert and grade it.

1. In the portal open **Monitor** > **Alerts** and open your `__SEAT__-5xx-dynamic` alert from Task 3. It may already show as resolved; that is fine.
2. Select **Investigate**. Read the plan the agent shows, then let it run. It takes several minutes.
3. Read the findings. Then write your two-sentence accuracy assessment in `starter/copilot-prompts.md`. You caused this incident yourself, so you know the true root cause: calls to the `fail` operation of your own API.
4. Share your two sentences in the class chat.

**Expected result:** a report with findings, supporting signals and suggested next steps, and your own verdict on it.

> **If Investigate is not available in your tenant:** the rollout is gradual. Work with a pod-mate whose tenant view has it, or assess the investigation the instructor ran in Demo 3.B.

> **Things to know before you judge it:** deep investigations are optimized for applications on AKS, Application Insights and virtual machines; API Management is not on that list, so expect less depth here. Results are temporary unless they are saved as an Azure Monitor issue. Each investigation is billed in Azure Agent Credits, so run one, not five.

> **Debrief point:** agents propose; humans approve. The agent is fastest at the part people are slowest at: gathering and correlating signals. It has no way to know what you intended, and it will state a likely cause with more confidence than its evidence supports. Your job is the judgment.

## Task 9 - GitHub Copilot drafts a Bicep alert (25 min)

**Goal:** turn a sentence into infrastructure as code, then check it like a reviewer.

1. In Visual Studio Code create an empty file `my-alert.bicep` in your `Lab-5` folder. Open GitHub Copilot Chat and give it the Task 9 prompt from `starter/copilot-prompts.md`. Put the result in the file.
2. Go through the review checklist in `copilot-prompts.md`.
3. Compile, preview, deploy.

   ```powershell
   $sev3 = '/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/actionGroups/{2}-ag-sev3' -f $Lab.SubscriptionId, $Lab.PodResourceGroup, $Lab.Seat
   az bicep build --file ./my-alert.bicep --stdout
   az deployment group what-if --resource-group $Lab.PodResourceGroup --template-file ./my-alert.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) actionGroupId=$sev3
   az deployment group create --resource-group $Lab.PodResourceGroup --template-file ./my-alert.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) actionGroupId=$sev3 --query properties.provisioningState --output tsv
   ```

**Expected result:** `what-if` shows one resource to create, `__SEAT__-backend-latency`, and the deployment prints `Succeeded`.

> **If the build fails:** paste the compiler error back to Copilot and ask it to fix that error only. If you run out of time, deploy `solution/alert-backend-latency.bicep` with the same three commands and compare it with your draft afterwards.

> **Debrief point:** the compiler and `what-if` are your first two reviewers, and they cost nothing. The mistake they cannot catch is a metric name that is spelled plausibly and does not exist: the rule deploys and stays silent forever. Check names against the metrics reference.

## Task 6 (review) - Scale-in and the whole timeline (10 min)

1. Read the end of terminal 2. Has the 45-minute average fallen below 35? Have the units gone back to 2?
2. Print the afternoon as one timeline and find your own actions in it.

   ```powershell
   az monitor activity-log list --resource-group $Lab.PodResourceGroup --offset 4h --max-events 100 --query "[].{time:eventTimestamp, operation:operationName.localizedValue, status:status.value, caller:caller}" --output table
   az apim show --name $Lab.ApimName --resource-group $Lab.PodResourceGroup --query "{units:sku.capacity, state:provisioningState}" --output table
   ```

3. In Teams, find the resolved cards for your alerts.

**Expected result:** autoscale entries for the scale-out and, if the cool-down has passed, the scale-in. If the scale-in has not happened yet, work out when it will: 60 minutes after the scale-out, provided the 45-minute average is below 35.

> **Debrief point:** autoscale is honest about time. From the first minute of load to an added unit took more than half an hour, by design. If your traffic can double in five minutes, autoscale is the safety net, and the forecast alert from Task 4 is how you get ahead of it.

## Stretch goal - Sev 1 incident responder

`solution/stretch/Deploy-IncidentResponder.ps1 -Seat __SEAT__` deploys a second Logic App and adds it to your Sev 1 action group. On a Sev 1 alert it reads the gateway's tier, units and state from Azure Resource Manager, queries the last 15 minutes of `ApiManagementGatewayLogs` for the top failing operations, and posts both as one incident card. It signs in with the pod's alert identity, so it stores no secrets. Open it in the designer, then use **Test** on your Sev 1 action group to see the card.

## What to remember

- Route by severity with action groups; keep routing out of the rules.
- On v2, alert and scale on CPU Percentage of Gateway. Capacity reads 0.
- Static thresholds for capacity, dynamic thresholds for error rates, a forecast for planning.
- Check autoscale thresholds with arithmetic: after a scale-out the load must land between the two.
- An alert query sees two days at most. Adapt the query; do not assume.
- Agents propose; humans approve. Verify anything you would act on.
