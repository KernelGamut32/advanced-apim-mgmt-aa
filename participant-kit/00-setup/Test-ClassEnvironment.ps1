#Requires -Version 7.2
<#
.SYNOPSIS
    Preflight check for the class environment. Run it after deployment, the evening before each
    class day, and each morning (-Quick).

.DESCRIPTION
    Exercises the same paths the demos and labs use and prints one line per check.
    Exit code 0 means every check passed. Any [!!] line needs attention before class.

.PARAMETER Quick
    Skips the slower checks (history depth, load test definitions).

.PARAMETER SendTeamsTest
    Posts a test card to the Teams webhook stored in the hub Key Vault.

.EXAMPLE
    ./Test-ClassEnvironment.ps1
.EXAMPLE
    ./Test-ClassEnvironment.ps1 -Quick -SendTeamsTest
#>
[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'class.config.json'),
    [switch] $Quick,
    [switch] $SendTeamsTest
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'modules/ClassKit.psm1') -Force

$plan = Get-ClassPlan -ConfigPath $ConfigPath
$null = Assert-AzSession -SubscriptionId $plan.SubscriptionId
$sub = $plan.SubscriptionId
$payloads = Join-Path -Path $PSScriptRoot -ChildPath 'payloads'
$script:failures = 0
$script:passes = 0

function Add-Check {
    param([bool] $Ok, [string] $Message)
    if ($Ok) {
        $script:passes++
        Write-Good $Message
    }
    else {
        $script:failures++
        Write-Problem $Message
    }
}

function Invoke-Check {
    # Runs one check and turns an exception into a failed check instead of stopping the script.
    param([string] $What, [scriptblock] $Action)
    try {
        & $Action
    }
    catch {
        Add-Check -Ok $false -Message ("{0}: {1}" -f $What, $_.Exception.Message)
    }
}

$gateways = @(@{ Name = $plan.ClassicApim; ResourceGroup = $plan.ResourceGroupShared; Sku = 'Standard' })
foreach ($pod in $plan.Pods) {
    $gateways += @{ Name = $pod.Apim; ResourceGroup = $pod.ResourceGroup; Sku = 'StandardV2' }
}

Write-Step 'Gateways'
foreach ($gateway in $gateways) {
    Invoke-Check -What $gateway.Name -Action {
        $info = Invoke-AzJson @('apim', 'show', '--name', $gateway.Name, '--resource-group', $gateway.ResourceGroup)
        $ok = ($info.provisioningState -eq 'Succeeded' -and $info.sku.name -eq $gateway.Sku)
        Add-Check -Ok $ok -Message ("{0}: {1}, {2}, {3} unit(s)" -f $gateway.Name, $info.provisioningState, $info.sku.name, $info.sku.capacity)
    }
}

Write-Step 'Echo backends reject anonymous callers (Microsoft Entra authentication is on)'
foreach ($pod in $plan.Pods) {
    foreach ($appName in @($pod.FuncPrimary, $pod.FuncSecondary)) {
        Invoke-Check -What $appName -Action {
            $hostName = Invoke-AzTsv @('functionapp', 'show', '--name', $appName, '--resource-group', $pod.ResourceGroup, '--query', 'defaultHostName || properties.defaultHostName')
            $response = Invoke-GatewayRequest -Url ('https://{0}/api/fleet/ok' -f $hostName)
            Add-Check -Ok ($response.Status -eq 401) -Message ("{0}: anonymous call returned {1} (expected 401)" -f $appName, $response.Status)
        }
    }
}

Write-Step 'Fleet APIs answer through every gateway'
foreach ($gateway in $gateways) {
    Invoke-Check -What $gateway.Name -Action {
        $apimId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $gateway.ResourceGroup -Provider 'Microsoft.ApiManagement/service' -Name $gateway.Name
        $key = Get-ApimSubscriptionKey -ApimId $apimId -SubscriptionName 'web-app'
        $base = 'https://{0}.azure-api.net' -f $gateway.Name
        $flight = Invoke-GatewayRequest -Url ('{0}/flight-status/flights/AS123' -f $base) -SubscriptionKey $key
        Add-Check -Ok ($flight.Status -eq 200) -Message ("{0}: flight-status returned {1} from backend region '{2}'" -f $gateway.Name, $flight.Status, $flight.Region)
        $checkin = Invoke-GatewayRequest -Url ('{0}/checkin/checkins' -f $base) -SubscriptionKey $key -Method 'POST'
        Add-Check -Ok ($checkin.Status -eq 200) -Message ("{0}: checkin returned {1}" -f $gateway.Name, $checkin.Status)
        $noKey = Invoke-GatewayRequest -Url ('{0}/loyalty/members/MP100001/balance' -f $base)
        Add-Check -Ok ($noKey.Status -eq 401) -Message ("{0}: call without a key returned {1} (expected 401)" -f $gateway.Name, $noKey.Status)
    }
}

Write-Step 'Seat starter APIs and the load test API'
foreach ($pod in $plan.Pods) {
    Invoke-Check -What $pod.Id -Action {
        $apimId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $pod.ResourceGroup -Provider 'Microsoft.ApiManagement/service' -Name $pod.Apim
        $base = 'https://{0}.azure-api.net' -f $pod.Apim
        foreach ($seat in $pod.Seats) {
            $key = Get-ApimSubscriptionKey -ApimId $apimId -SubscriptionName $seat
            $response = Invoke-GatewayRequest -Url ('{0}/{1}/echo/ok' -f $base, $seat) -SubscriptionKey $key
            $state = 'unexpected'
            if ($response.Status -eq 401) {
                $state = 'starter state (backend rejects the call until Lab 3 adds credentials)'
            }
            if ($response.Status -eq 200) {
                $state = 'already configured'
            }
            Add-Check -Ok ($response.Status -eq 401 -or $response.Status -eq 200) -Message ("{0}: {1} - {2}" -f $seat, $response.Status, $state)
        }
        $loadKey = Get-ApimSubscriptionKey -ApimId $apimId -SubscriptionName 'loadtest'
        $cpu = Invoke-GatewayRequest -Url ('{0}/loadtest/cpu?work=1' -f $base) -SubscriptionKey $loadKey
        Add-Check -Ok ($cpu.Status -eq 200) -Message ("{0}: loadtest/cpu returned {1}" -f $pod.Id, $cpu.Status)
    }
}

Write-Step 'Custom domain DNS records (Lab 4 and Demo 2.B)'
foreach ($pod in $plan.Pods) {
    Invoke-Check -What $pod.CustomHost -Action {
        $addresses = [System.Net.Dns]::GetHostAddresses($pod.CustomHost)
        Add-Check -Ok ($addresses.Count -gt 0) -Message ("{0} resolves publicly" -f $pod.CustomHost)
    }
}

Write-Step 'Gateway logs are arriving in both workspaces'
$expected = @{}
$expected[$plan.WorkspacePrimary] = @($plan.Pods | ForEach-Object { $_.Apim })
$expected[$plan.WorkspaceSecondary] = @($plan.ClassicApim)
foreach ($workspaceName in @($plan.WorkspacePrimary, $plan.WorkspaceSecondary)) {
    Invoke-Check -What $workspaceName -Action {
        $customerId = Invoke-AzTsv @('monitor', 'log-analytics', 'workspace', 'show', '--resource-group', $plan.ResourceGroupShared, '--workspace-name', $workspaceName, '--query', 'customerId')
        $rows = @(Invoke-LogQuery -QueryFile (Join-Path -Path $payloads -ChildPath 'monitor/preflight-recent-volume.kql') -WorkspaceCustomerId $customerId)
        foreach ($name in $expected[$workspaceName]) {
            $row = @($rows | Where-Object { $_.Gateway -eq $name.ToLowerInvariant() -or $_.Gateway -eq $name })
            $count = 0
            if ($row.Count -gt 0) {
                $count = [int]$row[0].Requests
            }
            Add-Check -Ok ($count -gt 0) -Message ("{0}: {1} gateway log rows from {2} in the last 30 minutes" -f $workspaceName, $count, $name)
        }
        if (-not $Quick) {
            $history = @(Invoke-LogQuery -QueryFile (Join-Path -Path $payloads -ChildPath 'monitor/preflight-history.kql') -WorkspaceCustomerId $customerId)
            if ($history.Count -gt 0) {
                $days = [int]$history[0].DaysWithData
                Add-Check -Ok ($days -ge 5) -Message ("{0}: data on {1} calendar days, earliest {2} (Lab 2 needs 4 complete days, so 5 or more here)" -f $workspaceName, $days, $history[0].Earliest)
            }
        }
    }
}

Write-Step 'Telemetry generator and secrets'
Invoke-Check -What 'generator' -Action {
    $settings = @(Invoke-AzJson @('functionapp', 'config', 'appsettings', 'list', '--name', $plan.Hub.FuncSecondary, '--resource-group', $plan.Hub.ResourceGroup))
    $enabled = @($settings | Where-Object { $_.name -eq 'TRAFFIC_ENABLED' })
    $t0 = @($settings | Where-Object { $_.name -eq 'CLASS_T0_UTC' })
    Add-Check -Ok ($enabled.Count -gt 0 -and $enabled[0].value -eq 'true') -Message 'generator is enabled in the hub secondary Function App'
    Add-Check -Ok ($t0.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace([string]$t0[0].value)) -Message ("class start for scripted incidents: {0}" -f $(if ($t0.Count -gt 0) { $t0[0].value } else { 'not set' }))
}
foreach ($pod in $plan.Pods) {
    Invoke-Check -What $pod.KeyVault -Action {
        $webhook = Invoke-AzTsv @('keyvault', 'secret', 'show', '--vault-name', $pod.KeyVault, '--name', 'teams-webhook-url', '--query', 'value')
        Add-Check -Ok ($webhook -like 'https://*' -and $webhook -notlike '*example.invalid*') -Message ("{0}: Teams webhook secret is configured" -f $pod.KeyVault)
    }
}

Write-Step 'Lab 4 and Lab 5 prerequisites'
foreach ($pod in $plan.Pods) {
    Invoke-Check -What $pod.Id -Action {
        $topicOk = Test-AzCommand @('eventgrid', 'system-topic', 'show', '--name', $pod.SystemTopic, '--resource-group', $pod.ResourceGroup)
        Add-Check -Ok $topicOk -Message ("{0}: Key Vault system topic {1} exists (Lab 4 task 6)" -f $pod.Id, $pod.SystemTopic)
        $info = Invoke-AzJson @('apim', 'show', '--name', $pod.Apim, '--resource-group', $pod.ResourceGroup)
        $ageDays = [math]::Round(([datetime]::UtcNow - ([datetime]$info.createdAtUtc).ToUniversalTime()).TotalDays, 1)
        Add-Check -Ok ($ageDays -ge 3) -Message ("{0}: gateway is {1} days old (dynamic-threshold alerts need 3 days of metric history; Lab 5 task 3)" -f $pod.Id, $ageDays)
        $autoscale = @(Invoke-AzJson @('monitor', 'autoscale', 'list', '--resource-group', $pod.ResourceGroup) | Where-Object { $null -ne $_ -and [string]$_.targetResourceUri -like ('*/{0}' -f $pod.Apim) })
        Write-Info ("{0}: {1} unit(s), {2} autoscale setting(s). Day 3 needs 2 units before class: ./Set-ScaleWindow.ps1 -Action Open" -f $pod.Id, $info.sku.capacity, $autoscale.Count)
    }
}
Invoke-Check -What 'Azure Monitor workspace' -Action {
    $hasWorkspace = Test-AzCommand @('monitor', 'account', 'show', '--name', $plan.MonitorWorkspace, '--resource-group', $plan.ResourceGroupShared)
    if ($hasWorkspace) {
        Write-Good ("{0} exists: agent investigations can be saved as issues" -f $plan.MonitorWorkspace)
    }
    else {
        Write-Info 'No Azure Monitor workspace (optional). Investigations still run; the portal asks for a workspace when one is saved as an issue.'
    }
}

if (-not $Quick) {
    Write-Step 'Load test definitions'
    foreach ($pod in $plan.Pods) {
        $exists = Test-AzCommand @('load', 'test', 'show', '--load-test-resource', $plan.LoadTestResource, '--resource-group', $plan.ResourceGroupShared, '--test-id', $pod.LoadTestId)
        Add-Check -Ok $exists -Message ("load test {0} exists" -f $pod.LoadTestId)
    }
}

if ($SendTeamsTest) {
    Write-Step 'Teams test card'
    Invoke-Check -What 'Teams webhook' -Action {
        $webhook = Invoke-AzTsv @('keyvault', 'secret', 'show', '--vault-name', $plan.Hub.KeyVault, '--name', 'teams-webhook-url', '--query', 'value')
        $card = Get-Content -Raw -LiteralPath (Join-Path -Path $payloads -ChildPath 'monitor/teams-test-card.json')
        $null = Invoke-RestMethod -Method Post -Uri $webhook -ContentType 'application/json' -Body $card
        Add-Check -Ok $true -Message 'test card posted; confirm that it appeared in the class channel'
    }
}

Write-Step 'Summary'
Write-Info ("{0} checks passed, {1} need attention" -f $script:passes, $script:failures)
if ($script:failures -gt 0) {
    Write-Info 'See the troubleshooting table in 00-setup/README.md and the troubleshooting section of the Instructor Guide.'
    exit 1
}
exit 0
