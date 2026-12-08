# Lab 5 - Prompts for tasks 7, 8 and 9

Copy the prompts from here. The rule for all three tasks is the one on the slide: **prompt well, verify always**.

## Task 7 - Azure Copilot (in the Azure portal)

Open your gateway `__GATEWAY__` in the portal first, then open Azure Copilot, so that the gateway is the context.

Prompt 1:

```text
Summarize the configuration of this API Management instance: service tier and number of units, custom domains, APIs, products and backends.
```

Prompt 2:

```text
Which backends in the API Management instance __GATEWAY__ do not have a circuit breaker rule configured? List them by name.
```

Prompt 3 (ask why):

```text
How did you determine that? Which API, query or tool did you use, and what could make the answer incomplete?
```

Optional: open **APIs > __SEAT__ Echo > Design**, open the policy code editor, select the `set-backend-service` line, right-click and choose **Explain**.

Then get the ground truth: `./solution/Find-BackendsWithoutBreaker.ps1 -Seat __SEAT__`

| Question | Your notes |
|---|---|
| What did the summary get right? | |
| Which backends did Copilot name as having no circuit breaker? | |
| Which backends does the REST API list with `NONE`? | |
| Missed or invented by Copilot | |

## Task 8 - Observability agent: two-sentence accuracy assessment

You caused the incident yourself (the error burst in task 3), so you know the true root cause. That makes you the right person to grade the investigation.

- Sentence 1: what the investigation got right, with the evidence it showed.
- Sentence 2: what it got wrong, missed or could not know, and what you would check to confirm.

```text
1.

2.
```

Things to look for: Did it identify the API and operation? Did it separate backend failures from gateway failures? Did it mention the load test, which was not the cause? Did it claim a root cause it has no evidence for?

## Task 9 - GitHub Copilot Chat (in Visual Studio Code)

Create an empty file `my-alert.bicep` in your `Lab-5` folder, open it, then give Copilot Chat this prompt:

```text
Write a Bicep file with targetScope 'resourceGroup' that deploys an Azure Monitor metric alert rule on an existing Azure API Management instance.

Parameters: apimName (string), seat (string), actionGroupId (string), thresholdMs (int, default 2000).

Requirements:
- Reference the API Management instance with the 'existing' keyword (Microsoft.ApiManagement/service@2024-05-01).
- Resource type Microsoft.Insights/metricAlerts@2018-03-01, location 'global', name '${seat}-backend-latency'.
- Severity 2, enabled, evaluationFrequency PT5M, windowSize PT15M, autoMitigate true.
- One static threshold criterion using odata.type Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria:
  metric BackendDuration in namespace Microsoft.ApiManagement/service, time aggregation Average, operator GreaterThan, threshold thresholdMs.
- Notify the action group in actionGroupId.
- Output the alert rule resource ID.

After the code, explain each property you set and say which values I should verify against the documentation.
```

Review checklist before you deploy:

| Check | Why |
|---|---|
| `location: 'global'` | Metric alert rules are global resources |
| `'odata.type'` is quoted and spelled exactly | It is a property name with a dot |
| `metricName: 'BackendDuration'` | Metric names are exact; an invented name deploys and never fires |
| `scopes` contains the gateway's resource ID | Use `apim.id`, not a string you typed |
| `az bicep build` reports no errors | The compiler checks types that Copilot cannot |
| `what-if` shows exactly one resource to create | Nothing else should change |

The reference solution is `solution/alert-backend-latency.bicep`.
