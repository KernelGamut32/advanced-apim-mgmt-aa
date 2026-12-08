#Requires -Version 7.2
<#
.SYNOPSIS
    End-of-day and start-of-day controls from the budget companion's delivery runbook.

.DESCRIPTION
    Close   Stops running load tests, clears demo scenarios, disables the alert rules learners
            created (so nothing evaluates or notifies overnight) and records what it disabled.
            Add -ScaleDown on Day 3 to close the scale window as well.
    Open    Re-enables exactly the rules that Close disabled.

.EXAMPLE
    ./Invoke-DailyRunbook.ps1 -Action Close
.EXAMPLE
    ./Invoke-DailyRunbook.ps1 -Action Close -ScaleDown
.EXAMPLE
    ./Invoke-DailyRunbook.ps1 -Action Open
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [ValidateSet('Open', 'Close')] [string] $Action,
    [switch] $ScaleDown,
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'class.config.json')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'modules/ClassKit.psm1') -Force

$plan = Get-ClassPlan -ConfigPath $ConfigPath
$null = Assert-AzSession -SubscriptionId $plan.SubscriptionId
$recordPath = Join-Path -Path (Split-Path -Parent -Path $plan.ConfigPath) -ChildPath 'class.disabled-rules.json'

if ($Action -eq 'Close') {
    Write-Step 'Stop load tests that are still running'
    $active = @('ACCEPTED', 'NOTSTARTED', 'PROVISIONING', 'PROVISIONED', 'CONFIGURING', 'CONFIGURED', 'EXECUTING')
    foreach ($pod in $plan.Pods) {
        $runs = @(Invoke-AzJson @(
                'load', 'test-run', 'list', '--load-test-resource', $plan.LoadTestResource,
                '--resource-group', $plan.ResourceGroupShared, '--test-id', $pod.LoadTestId
            ) -AllowFailure)
        foreach ($run in $runs) {
            if ($null -eq $run) {
                continue
            }
            if ($active -contains [string]$run.status) {
                Invoke-Az @(
                    'load', 'test-run', 'stop', '--load-test-resource', $plan.LoadTestResource,
                    '--resource-group', $plan.ResourceGroupShared, '--test-run-id', [string]$run.testRunId, '--yes', '--output', 'none'
                )
                Write-Good ("stopped {0}" -f $run.testRunId)
            }
        }
    }

    Write-Step 'Clear demo scenarios'
    & (Join-Path -Path $PSScriptRoot -ChildPath 'Start-Scenario.ps1') -Name ClearScenario -ConfigPath $plan.ConfigPath
    & (Join-Path -Path $PSScriptRoot -ChildPath 'Start-Scenario.ps1') -Name ChaosOff -ConfigPath $plan.ConfigPath

    Write-Step 'Disable alert rules in the pod resource groups'
    $disabled = @()
    $podGroups = @(@($plan.Pods | ForEach-Object { $_.ResourceGroup }) | Select-Object -Unique)
    foreach ($group in $podGroups) {
        foreach ($type in @('Microsoft.Insights/metricAlerts', 'Microsoft.Insights/scheduledQueryRules')) {
            $rules = @(Invoke-AzJson @('resource', 'list', '--resource-group', $group, '--resource-type', $type))
            foreach ($rule in $rules) {
                if ($null -eq $rule) {
                    continue
                }
                $details = Invoke-AzJson @('resource', 'show', '--ids', [string]$rule.id)
                # In single resource group mode the group can hold rules that are not part of
                # the class; only rules that point at class resources (prefix in the scope) count.
                $scopes = @($details.properties.scopes)
                $isClassRule = @($scopes | Where-Object { [string]$_ -like ('*{0}*' -f $plan.Prefix) }).Count -gt 0
                if (-not $isClassRule) {
                    continue
                }
                if ([bool]$details.properties.enabled) {
                    Invoke-Az @('resource', 'update', '--ids', [string]$rule.id, '--set', 'properties.enabled=false', '--output', 'none')
                    $disabled += [string]$rule.id
                    Write-Good ("disabled {0}" -f $rule.name)
                }
            }
        }
    }
    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($recordPath, (ConvertTo-Json -InputObject $disabled -Depth 3), $encoding)
    Write-Info ("{0} rules disabled and recorded in {1}" -f $disabled.Count, $recordPath)

    if ($ScaleDown) {
        & (Join-Path -Path $PSScriptRoot -ChildPath 'Set-ScaleWindow.ps1') -Action Close -ConfigPath $plan.ConfigPath
    }
    else {
        & (Join-Path -Path $PSScriptRoot -ChildPath 'Set-ScaleWindow.ps1') -Action Status -ConfigPath $plan.ConfigPath
    }
}

if ($Action -eq 'Open') {
    Write-Step 'Re-enable the alert rules that were disabled at close'
    if (-not (Test-Path -LiteralPath $recordPath)) {
        Write-Info 'No record of disabled rules was found. Nothing to re-enable.'
    }
    else {
        $ids = @(Get-Content -Raw -LiteralPath $recordPath | ConvertFrom-Json)
        foreach ($id in $ids) {
            if ([string]::IsNullOrWhiteSpace([string]$id)) {
                continue
            }
            Invoke-Az @('resource', 'update', '--ids', [string]$id, '--set', 'properties.enabled=true', '--output', 'none') -AllowFailure
            if ($LASTEXITCODE -eq 0) {
                Write-Good ("enabled {0}" -f ([string]$id).Split('/')[-1])
            }
            else {
                Write-Problem ("could not enable {0} (it may have been deleted)" -f ([string]$id).Split('/')[-1])
            }
        }
        Remove-Item -LiteralPath $recordPath -Force
    }
    Write-Info 'Next: ./Test-ClassEnvironment.ps1 -Quick'
}
