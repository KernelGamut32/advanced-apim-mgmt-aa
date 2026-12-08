#Requires -Version 7.2
# Lab 5 command sheet.
# Do NOT run this whole file. Select the lines for the step you are on and press F8 in VS Code,
# or paste them into your PowerShell 7 terminal. Work from the folder my-labs-<seat>/Lab-5.
# You need three terminals in this lab: 1 = your work, 2 = the gateway watch, 3 = the error burst.
throw 'Run one block at a time: select the lines and press F8.'

# ---------------------------------------------------------------------------
# Terminal 1, once: load your lab context
# ---------------------------------------------------------------------------
../common/Get-LabContext.ps1                 # reads your seat from the folder name my-labs-sNN

# ---------------------------------------------------------------------------
# Task 6 (start) - POD DRIVER ONLY: start the load test now
# ---------------------------------------------------------------------------
../common/Start-PodLoadTest.ps1 -Seat $Lab.Seat

# Terminal 2, everyone: start the gateway watch and leave it running
../common/Watch-Gateway.ps1                  # reads your seat from the folder name my-labs-sNN

# ---------------------------------------------------------------------------
# Task 1 - Action groups
# ---------------------------------------------------------------------------
./solution/Deploy-AlertNotifier.ps1 -Seat $Lab.Seat

# After you have created <seat>-ag-sev1 in the portal:
./solution/New-ActionGroups.ps1 -Seat $Lab.Seat -Only Sev3

# Script path for both groups (instead of the portal):
./solution/New-ActionGroups.ps1 -Seat $Lab.Seat

# ---------------------------------------------------------------------------
# Task 2 - Static alert: CPU Percentage of Gateway above 70 percent for 30 minutes (script path)
# ---------------------------------------------------------------------------
./solution/New-CpuAlert.ps1 -Seat $Lab.Seat

# ---------------------------------------------------------------------------
# Task 3 - Dynamic alert on 5xx
# ---------------------------------------------------------------------------
./solution/New-ErrorRateAlert.ps1 -Seat $Lab.Seat

# Terminal 3: load your context, then start a 12-minute burst of 5xx on your own API
../common/Get-LabContext.ps1                 # reads your seat from the folder name my-labs-sNN
./solution/Send-ErrorBurst.ps1 -Seat $Lab.Seat

# ---------------------------------------------------------------------------
# Task 4 - Forecast alert
# ---------------------------------------------------------------------------
./solution/New-ForecastAlert.ps1 -Seat $Lab.Seat -Limit 5      # test limit: fires
./solution/New-ForecastAlert.ps1 -Seat $Lab.Seat               # real limit: 75

# ---------------------------------------------------------------------------
# Task 5 - POD DRIVER ONLY: autoscale (script path)
# ---------------------------------------------------------------------------
./solution/Set-PodAutoscale.ps1 -Seat $Lab.Seat

# Everyone: verify
az monitor autoscale list --resource-group $Lab.PodResourceGroup --query "[].{name:name, enabled:enabled, minimum:profiles[0].capacity.minimum, maximum:profiles[0].capacity.maximum, rules:length(profiles[0].rules)}" --output table

# ---------------------------------------------------------------------------
# Task 6 (observe) - POD DRIVER ONLY: stop the load once your pod has seen the alert and the added unit
# ---------------------------------------------------------------------------
../common/Start-PodLoadTest.ps1 -Seat $Lab.Seat -Action Stop

# ---------------------------------------------------------------------------
# Task 7 - Verify the Azure Copilot answer against the REST API
# ---------------------------------------------------------------------------
./solution/Find-BackendsWithoutBreaker.ps1 -Seat $Lab.Seat

# ---------------------------------------------------------------------------
# Task 9 - Check, preview and deploy the Bicep file GitHub Copilot drafted
# ---------------------------------------------------------------------------
$sev3 = '/subscriptions/{0}/resourceGroups/{1}/providers/Microsoft.Insights/actionGroups/{2}-ag-sev3' -f $Lab.SubscriptionId, $Lab.PodResourceGroup, $Lab.Seat
az bicep build --file ./my-alert.bicep --stdout
az deployment group what-if --resource-group $Lab.PodResourceGroup --template-file ./my-alert.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) actionGroupId=$sev3
az deployment group create --resource-group $Lab.PodResourceGroup --template-file ./my-alert.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) actionGroupId=$sev3 --query properties.provisioningState --output tsv

# ---------------------------------------------------------------------------
# Task 6 (review) - The whole afternoon as one timeline
# ---------------------------------------------------------------------------
az monitor activity-log list --resource-group $Lab.PodResourceGroup --offset 4h --max-events 100 --query "[].{time:eventTimestamp, operation:operationName.localizedValue, status:status.value, caller:caller}" --output table
az apim show --name $Lab.ApimName --resource-group $Lab.PodResourceGroup --query "{units:sku.capacity, state:provisioningState}" --output table
