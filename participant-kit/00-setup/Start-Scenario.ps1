#Requires -Version 7.2
<#
.SYNOPSIS
    Instructor switches for live demos: start an incident, break a backend, simulate a bad deployment.

.DESCRIPTION
    LoyaltySlow    Demo 1.A. The generator makes the loyalty balance lookup slow (1.8 to 3.2 s backend time)
                   on every Standard v2 gateway for -Minutes. Takes effect within about 2 minutes.
    ClearScenario  Stops a LoyaltySlow run early.
    ChaosDown      Demo 2.A. The hub primary echo backend answers 503 for the 'failover' scope only.
                   Fleet traffic is not affected.
    ChaosOff       Ends ChaosDown.
    BadDeployment  Demo 3.B. Repoints the hub gateway's primary fleet backend at a host name that does not
                   exist, the way a careless release might. About half of the hub gateway's fleet calls then
                   fail with 500 BackendConnectionFailure. The change is written to the Activity Log.
    FixDeployment  Restores the correct backend URL.

.EXAMPLE
    ./Start-Scenario.ps1 -Name LoyaltySlow -Minutes 30
.EXAMPLE
    ./Start-Scenario.ps1 -Name BadDeployment
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateSet('LoyaltySlow', 'ClearScenario', 'ChaosDown', 'ChaosOff', 'BadDeployment', 'FixDeployment')]
    [string] $Name,
    [ValidateRange(5, 240)] [int] $Minutes = 25,
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'class.config.json')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'modules/ClassKit.psm1') -Force

$plan = Get-ClassPlan -ConfigPath $ConfigPath
$null = Assert-AzSession -SubscriptionId $plan.SubscriptionId
$hub = $plan.Hub
$arm = 'https://management.azure.com'

function Set-FunctionSettings {
    param([string] $AppName, [hashtable] $Values)
    $settings = @()
    foreach ($key in $Values.Keys) {
        $settings += @{ name = $key; value = [string]$Values[$key]; slotSetting = $false }
    }
    $file = New-KitTempFile -Content (ConvertTo-Json -InputObject $settings -Depth 4)
    try {
        Invoke-Az @('functionapp', 'config', 'appsettings', 'set', '--name', $AppName, '--resource-group', $hub.ResourceGroup, '--settings', ('@{0}' -f $file), '--output', 'none')
    }
    finally {
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    }
}

$nowUtc = [datetime]::UtcNow
$stamp = $nowUtc.ToString('yyyy-MM-ddTHH:mm:ssZ')
$backendId = 'fleet-{0}' -f $plan.PrimaryCode
$hubApimId = Get-ResourceId -SubscriptionId $plan.SubscriptionId -ResourceGroup $hub.ResourceGroup -Provider 'Microsoft.ApiManagement/service' -Name $hub.Apim
$backendUrl = '{0}{1}/backends/{2}?api-version=2024-05-01' -f $arm, $hubApimId, $backendId

switch ($Name) {
    'LoyaltySlow' {
        $override = @{ name = 'loyalty-slow'; startUtc = $stamp; minutes = $Minutes } | ConvertTo-Json -Compress
        Set-FunctionSettings -AppName $hub.FuncSecondary -Values @{ SCENARIO_OVERRIDE = $override }
        Write-Good ("Loyalty slowdown started at {0} UTC for {1} minutes on all Standard v2 gateways." -f $nowUtc.ToString('HH:mm'), $Minutes)
        Write-Info 'Gateway logs show it about 3 to 5 minutes after the first slow requests.'
    }
    'ClearScenario' {
        Set-FunctionSettings -AppName $hub.FuncSecondary -Values @{ SCENARIO_OVERRIDE = '' }
        Write-Good 'Scenario override cleared.'
    }
    'ChaosDown' {
        Set-FunctionSettings -AppName $hub.FuncPrimary -Values @{ CHAOS_MODE = 'down'; CHAOS_SCOPES = 'failover' }
        Write-Good ("{0} now answers 503 for /api/failover/* (allow up to 60 seconds for the app to restart)." -f $hub.FuncPrimary)
    }
    'ChaosOff' {
        Set-FunctionSettings -AppName $hub.FuncPrimary -Values @{ CHAOS_MODE = 'off'; CHAOS_SCOPES = '' }
        Write-Good ("{0} is healthy again." -f $hub.FuncPrimary)
    }
    'BadDeployment' {
        $primaryHost = Invoke-AzTsv @('functionapp', 'show', '--name', $hub.FuncPrimary, '--resource-group', $hub.ResourceGroup, '--query', 'defaultHostName || properties.defaultHostName')
        $badHost = $primaryHost.Replace('.azurewebsites.net', '-staging.azurewebsites.net')
        $body = @{
            properties = @{
                title       = 'Fleet backend {0}' -f $plan.PrimaryCode
                description = 'Release 2026.12.3: switch to the staging slot for validation.'
                url         = 'https://{0}/api/fleet' -f $badHost
                protocol    = 'http'
            }
        } | ConvertTo-Json -Depth 5
        $null = Invoke-ArmRequest -Method put -Url $backendUrl -Body $body
        Write-Good ("Backend {0} on {1} now points at {2} (which does not exist)." -f $backendId, $hub.Apim, $badHost)
        Write-Info ("Changed at {0} UTC. Expect the 5xx alert within about 10 minutes." -f $nowUtc.ToString('HH:mm'))
    }
    'FixDeployment' {
        $primaryHost = Invoke-AzTsv @('functionapp', 'show', '--name', $hub.FuncPrimary, '--resource-group', $hub.ResourceGroup, '--query', 'defaultHostName || properties.defaultHostName')
        $body = @{
            properties = @{
                title       = 'Fleet backend {0}' -f $plan.PrimaryCode
                description = 'Shared fleet backend in the primary region (hub pod Function App).'
                url         = 'https://{0}/api/fleet' -f $primaryHost
                protocol    = 'http'
            }
        } | ConvertTo-Json -Depth 5
        $null = Invoke-ArmRequest -Method put -Url $backendUrl -Body $body
        Write-Good ("Backend {0} restored to {1}." -f $backendId, $primaryHost)
    }
}
