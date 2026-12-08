#Requires -Version 7.2
<#
.SYNOPSIS
    Builds the complete lab environment for the Advanced APIM class.

.DESCRIPTION
    Matches the costed design in APIM_15_Student_Cost_Estimate.xlsx:
      * 1 classic Standard gateway (East US), shared, instructor controlled
      * 4 Standard v2 gateways (West US 2): hub (instructor) plus pod1 to pod3
      * 2 regional Log Analytics workspaces, 1 Application Insights per pod
      * per pod: Key Vault, 2 Flex Consumption echo Function Apps, 2 storage accounts
      * 1 shared Azure Load Testing resource with one test per pod
      * 1 Event Grid system topic per pod Key Vault, 1 Azure Monitor workspace for agent issues (no fixed cost)

    The script is safe to rerun. Each phase checks what exists and only fills gaps.
    Run the whole thing at least 5 days before Day 1 so that Log Analytics holds
    4 complete days of history (Lab 2 needs it).

.PARAMETER ConfigPath
    Path to class.config.json (copy class.config.sample.json and edit it).

.PARAMETER Phase
    One or more of: All, Core, Backends, Wait, Configure, Seats, Dns, Generator, LoadTest, Agent.

.EXAMPLE
    ./Deploy-ClassEnvironment.ps1
.EXAMPLE
    ./Deploy-ClassEnvironment.ps1 -Phase Configure, Seats
#>
[CmdletBinding()]
param(
    [string] $ConfigPath = (Join-Path -Path $PSScriptRoot -ChildPath 'class.config.json'),
    [ValidateSet('All', 'Core', 'Backends', 'Wait', 'Configure', 'Seats', 'Dns', 'Generator', 'LoadTest', 'Agent')]
    [string[]] $Phase = @('All')
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'modules/ClassKit.psm1') -Force

$plan = Get-ClassPlan -ConfigPath $ConfigPath
$account = Assert-AzSession -SubscriptionId $plan.SubscriptionId
$sub = $plan.SubscriptionId
$tenantId = [string]$account.tenantId
$arm = 'https://management.azure.com'
$payloads = Join-Path -Path $PSScriptRoot -ChildPath 'payloads'

function Test-Phase {
    param([string] $Name)
    return ($Phase -contains 'All' -or $Phase -contains $Name)
}

function Get-GatewayId {
    param([string] $ResourceGroup, [string] $Name)
    return (Get-ResourceId -SubscriptionId $sub -ResourceGroup $ResourceGroup -Provider 'Microsoft.ApiManagement/service' -Name $Name)
}

function Get-LocationDisplayName {
    param([string] $Location)
    $all = Invoke-AzJson @('account', 'list-locations')
    $match = @($all | Where-Object { $_.name -eq $Location })
    if ($match.Count -gt 0) {
        return [string]$match[0].displayName
    }
    return $Location
}

# The list of gateways is used by several phases.
$gateways = @()
$gateways += [ordered]@{
    Name = $plan.ClassicApim; ResourceGroup = $plan.ResourceGroupShared; Kind = 'classic'; Sku = 'Standard'
    Location = $plan.SecondaryLocation; Identity = $plan.ClassicIdentity; IdentityResourceGroup = $plan.ResourceGroupShared
    Workspace = $plan.WorkspaceSecondary; AppInsights = $plan.Hub.AppInsights; AppInsightsResourceGroup = $plan.Hub.ResourceGroup
    KeyVault = ''; Pod = $null
}
foreach ($pod in $plan.Pods) {
    $gateways += [ordered]@{
        Name = $pod.Apim; ResourceGroup = $pod.ResourceGroup; Kind = 'v2'; Sku = 'StandardV2'
        Location = $plan.PrimaryLocation; Identity = $pod.GatewayIdentity; IdentityResourceGroup = $pod.ResourceGroup
        Workspace = $plan.WorkspacePrimary; AppInsights = $pod.AppInsights; AppInsightsResourceGroup = $pod.ResourceGroup
        KeyVault = $pod.KeyVault; Pod = $pod
    }
}

Write-Step ("Class kit '{0}' with suffix '{1}' in subscription {2}" -f $plan.Prefix, $plan.Suffix, $sub)
Write-Info ("Gateways: {0}" -f (($gateways | ForEach-Object { $_.Name }) -join ', '))

# ---------------------------------------------------------------------------
# Phase Core: resource groups, workspaces, identities, gateways, vaults
# ---------------------------------------------------------------------------
if (Test-Phase 'Core') {
    Write-Step 'Core: resource providers'
    $providers = @(
        'Microsoft.ApiManagement', 'Microsoft.Web', 'Microsoft.App', 'Microsoft.Storage', 'Microsoft.KeyVault',
        'Microsoft.OperationalInsights', 'Microsoft.Insights', 'Microsoft.AlertsManagement', 'Microsoft.ManagedIdentity',
        'Microsoft.EventGrid', 'Microsoft.Logic', 'Microsoft.LoadTestService', 'Microsoft.Network', 'Microsoft.ResourceGraph'
    )
    $unregistered = @()
    foreach ($namespace in $providers) {
        $state = Invoke-AzTsv @('provider', 'show', '--namespace', $namespace, '--query', 'registrationState') -AllowFailure
        if ($state -eq 'Registered') {
            continue
        }
        Invoke-Az @('provider', 'register', '--namespace', $namespace, '--output', 'none') -AllowFailure
        if ($LASTEXITCODE -ne 0) {
            $unregistered += $namespace
        }
    }
    if ($unregistered.Count -gt 0) {
        Write-Problem ("could not register providers (need subscription-scope rights): {0}" -f ($unregistered -join ', '))
        Write-Problem 'ask a subscription Owner/Contributor to register them, then rerun if later phases fail'
    }
    else {
        Write-Good 'providers registered (registration finishes in the background)'
    }

    Write-Step 'Core: resource groups'
    if ($plan.SingleResourceGroup) {
        # Single resource group mode: use the existing group as is (it may sit in another
        # region) and only merge the class tags onto it. Pod discovery for the labs runs
        # off the classPod/classSeats tags on the gateways instead of group tags.
        if (-not (Test-AzCommand @('group', 'show', '--name', $plan.ResourceGroupShared))) {
            Invoke-Az @('group', 'create', '--name', $plan.ResourceGroupShared, '--location', $plan.PrimaryLocation, '--output', 'none')
        }
        $groupId = '/subscriptions/{0}/resourceGroups/{1}' -f $sub, $plan.ResourceGroupShared
        Invoke-Az @(
            'tag', 'update', '--resource-id', $groupId, '--operation', 'Merge', '--tags',
            ('classKit={0}' -f $plan.Prefix), 'classRole=shared', ('classDnsZone={0}' -f $plan.DnsZone),
            '--output', 'none'
        )
        Write-Good ("single resource group mode: everything goes into {0}" -f $plan.ResourceGroupShared)
    }
    else {
        Invoke-Az @(
            'group', 'create', '--name', $plan.ResourceGroupShared, '--location', $plan.PrimaryLocation,
            '--tags', ('classKit={0}' -f $plan.Prefix), 'classRole=shared', ('classDnsZone={0}' -f $plan.DnsZone),
            '--output', 'none'
        )
        foreach ($pod in $plan.Pods) {
            Invoke-Az @(
                'group', 'create', '--name', $pod.ResourceGroup, '--location', $plan.PrimaryLocation,
                '--tags', ('classKit={0}' -f $plan.Prefix), 'classRole=pod', ('classPod={0}' -f $pod.Id),
                ('classSeats={0}' -f ($pod.Seats -join '.')),
                '--output', 'none'
            )
        }
        Write-Good 'resource groups ready'
    }

    Write-Step 'Core: Log Analytics workspaces (one per region)'
    Invoke-Az @(
        'monitor', 'log-analytics', 'workspace', 'create', '--resource-group', $plan.ResourceGroupShared,
        '--workspace-name', $plan.WorkspacePrimary, '--location', $plan.PrimaryLocation, '--retention-time', '30',
        '--tags', 'classRegionRole=primary', '--output', 'none'
    )
    Invoke-Az @(
        'monitor', 'log-analytics', 'workspace', 'create', '--resource-group', $plan.ResourceGroupShared,
        '--workspace-name', $plan.WorkspaceSecondary, '--location', $plan.SecondaryLocation, '--retention-time', '30',
        '--tags', 'classRegionRole=secondary', '--output', 'none'
    )
    Write-Good 'workspaces ready'

    Write-Step 'Core: managed identities'
    Invoke-Az @(
        'identity', 'create', '--name', $plan.ClassicIdentity, '--resource-group', $plan.ResourceGroupShared,
        '--location', $plan.SecondaryLocation, '--tags', 'classIdentityRole=gateway', '--output', 'none'
    )
    foreach ($pod in $plan.Pods) {
        Invoke-Az @(
            'identity', 'create', '--name', $pod.GatewayIdentity, '--resource-group', $pod.ResourceGroup,
            '--location', $plan.PrimaryLocation, '--tags', 'classIdentityRole=gateway', '--output', 'none'
        )
        Invoke-Az @(
            'identity', 'create', '--name', $pod.AlertIdentity, '--resource-group', $pod.ResourceGroup,
            '--location', $plan.PrimaryLocation, '--tags', 'classIdentityRole=alerts', '--output', 'none'
        )
        # The alert identity runs Azure Resource Graph queries inside log search alert rules (Lab 4 task 5).
        $alertIdentity = Invoke-AzJson @('identity', 'show', '--name', $pod.AlertIdentity, '--resource-group', $pod.ResourceGroup)
        $podScope = '/subscriptions/{0}/resourceGroups/{1}' -f $sub, $pod.ResourceGroup
        $sharedScope = '/subscriptions/{0}/resourceGroups/{1}' -f $sub, $plan.ResourceGroupShared
        $hubScope = '/subscriptions/{0}/resourceGroups/{1}' -f $sub, $plan.Hub.ResourceGroup
        # Fleet-wide certificate view: the Resource Graph alert must see every class gateway,
        # not only the pod's own. In single resource group mode all three scopes are the same.
        $readerScopes = @(@($podScope, $sharedScope, $hubScope) | Select-Object -Unique)
        Invoke-WithRetry -What 'alert identity role assignment' -Action {
            foreach ($readScope in $readerScopes) {
                Invoke-Az @(
                    'role', 'assignment', 'create', '--role', 'Reader', '--assignee-object-id', $alertIdentity.principalId,
                    '--assignee-principal-type', 'ServicePrincipal', '--scope', $readScope, '--output', 'none'
                )
            }
            Invoke-Az @(
                'role', 'assignment', 'create', '--role', 'Log Analytics Reader', '--assignee-object-id', $alertIdentity.principalId,
                '--assignee-principal-type', 'ServicePrincipal', '--scope', $sharedScope, '--output', 'none'
            )
        }
    }
    Write-Good 'identities ready'

    Write-Step 'Core: API Management gateways (creation continues in the background)'
    foreach ($gateway in $gateways) {
        if (Test-AzCommand @('apim', 'show', '--name', $gateway.Name, '--resource-group', $gateway.ResourceGroup)) {
            Write-Info ("{0} already exists" -f $gateway.Name)
            continue
        }
        $identityId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $gateway.IdentityResourceGroup -Provider 'Microsoft.ManagedIdentity/userAssignedIdentities' -Name $gateway.Identity
        # classPod/classSeats on the pod gateways let the labs map a seat to its pod
        # even when every pod shares one resource group.
        $gatewayTags = @{ classKit = $plan.Prefix; classGatewayKind = $gateway.Kind }
        if ($null -ne $gateway.Pod) {
            $gatewayTags['classPod'] = $gateway.Pod.Id
            $gatewayTags['classSeats'] = ($gateway.Pod.Seats -join '.')
        }
        $body = @{
            location   = $gateway.Location
            sku        = @{ name = $gateway.Sku; capacity = 1 }
            identity   = @{ type = 'SystemAssigned, UserAssigned'; userAssignedIdentities = @{ $identityId = @{} } }
            properties = @{ publisherEmail = [string]$plan.Config.publisherEmail; publisherName = [string]$plan.Config.publisherName }
            tags       = $gatewayTags
        } | ConvertTo-Json -Depth 8
        $url = '{0}{1}?api-version=2024-05-01' -f $arm, (Get-GatewayId -ResourceGroup $gateway.ResourceGroup -Name $gateway.Name)
        $null = Invoke-ArmRequest -Method put -Url $url -Body $body
        Write-Info ("{0} ({1}) creation started" -f $gateway.Name, $gateway.Sku)
    }

    Write-Step 'Core: Key Vaults, secrets and Application Insights'
    $me = Invoke-AzTsv @('ad', 'signed-in-user', 'show', '--query', 'id')
    foreach ($pod in $plan.Pods) {
        if (-not (Test-AzCommand @('keyvault', 'show', '--name', $pod.KeyVault))) {
            Invoke-Az @(
                'keyvault', 'create', '--name', $pod.KeyVault, '--resource-group', $pod.ResourceGroup,
                '--location', $plan.PrimaryLocation, '--enable-rbac-authorization', 'true', '--retention-days', '7',
                '--output', 'none'
            )
        }
        $vaultId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $pod.ResourceGroup -Provider 'Microsoft.KeyVault/vaults' -Name $pod.KeyVault
        Invoke-Az @(
            'role', 'assignment', 'create', '--role', 'Key Vault Administrator', '--assignee-object-id', $me,
            '--assignee-principal-type', 'User', '--scope', $vaultId, '--output', 'none'
        )
        $gatewayIdentity = Invoke-AzJson @('identity', 'show', '--name', $pod.GatewayIdentity, '--resource-group', $pod.ResourceGroup)

        # Secrets are written from files so that special characters never touch the command line.
        $feedKeyFile = New-KitTempFile -Content ([guid]::NewGuid().ToString('N')) -Extension '.txt'
        $webhookValue = [string]$plan.Config.teamsWebhookUrl
        if ([string]::IsNullOrWhiteSpace($webhookValue)) {
            $webhookValue = 'https://example.invalid/teams-webhook-not-configured'
        }
        $webhookFile = New-KitTempFile -Content $webhookValue -Extension '.txt'
        try {
            Invoke-WithRetry -What 'Key Vault data access' -Attempts 15 -Action {
                Invoke-Az @('keyvault', 'secret', 'set', '--vault-name', $pod.KeyVault, '--name', 'partner-feed-api-key', '--file', $feedKeyFile, '--encoding', 'utf-8', '--output', 'none')
                Invoke-Az @('keyvault', 'secret', 'set', '--vault-name', $pod.KeyVault, '--name', 'teams-webhook-url', '--file', $webhookFile, '--encoding', 'utf-8', '--output', 'none')
            }
        }
        finally {
            Remove-Item -LiteralPath $feedKeyFile, $webhookFile -Force -ErrorAction SilentlyContinue
        }

        # The gateway identity may read ONE secret (the partner feed key behind a named value).
        # Vault-wide access is deliberately not granted here: learners grant it in Lab 4 task 2,
        # and the instructor grants it on the hub during Demo 2.B.
        $feedSecretScope = '{0}/secrets/partner-feed-api-key' -f $vaultId
        Invoke-WithRetry -What 'gateway identity role assignment' -Action {
            Invoke-Az @(
                'role', 'assignment', 'create', '--role', 'Key Vault Secrets User', '--assignee-object-id', $gatewayIdentity.principalId,
                '--assignee-principal-type', 'ServicePrincipal', '--scope', $feedSecretScope, '--output', 'none'
            )
        }

        # One Event Grid system topic per vault, created up front so that five learners
        # adding event subscriptions at the same moment cannot race to create it (Lab 4 task 6).
        if (-not (Test-AzCommand @('eventgrid', 'system-topic', 'show', '--name', $pod.SystemTopic, '--resource-group', $pod.ResourceGroup))) {
            Invoke-Az @(
                'eventgrid', 'system-topic', 'create', '--name', $pod.SystemTopic, '--resource-group', $pod.ResourceGroup,
                '--location', $plan.PrimaryLocation, '--topic-type', 'Microsoft.KeyVault.vaults', '--source', $vaultId, '--output', 'none'
            )
        }

        $workspaceId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $plan.ResourceGroupShared -Provider 'Microsoft.OperationalInsights/workspaces' -Name $plan.WorkspacePrimary
        $appInsightsId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $pod.ResourceGroup -Provider 'Microsoft.Insights/components' -Name $pod.AppInsights
        $appInsightsBody = @{
            location   = $plan.PrimaryLocation
            kind       = 'web'
            properties = @{ Application_Type = 'web'; WorkspaceResourceId = $workspaceId }
        } | ConvertTo-Json -Depth 5
        $null = Invoke-ArmRequest -Method put -Url ('{0}{1}?api-version=2020-02-02' -f $arm, $appInsightsId) -Body $appInsightsBody
        Write-Good ("{0}: vault, secrets and Application Insights ready" -f $pod.Id)
    }

    Write-Step 'Core: Azure Load Testing resource'
    $loadTestId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $plan.ResourceGroupShared -Provider 'Microsoft.LoadTestService/loadTests' -Name $plan.LoadTestResource
    $loadTestBody = @{ location = $plan.PrimaryLocation; properties = @{ description = 'Advanced APIM class' } } | ConvertTo-Json -Depth 4
    $null = Invoke-ArmRequest -Method put -Url ('{0}{1}?api-version=2022-12-01' -f $arm, $loadTestId) -Body $loadTestBody
    # Azure Load Testing has its own data-plane roles. Subscription Owner alone cannot create or run tests.
    Invoke-Az @(
        'role', 'assignment', 'create', '--role', 'Load Test Owner', '--assignee-object-id', $me,
        '--assignee-principal-type', 'User', '--scope', $loadTestId, '--output', 'none'
    )
    Write-Good $plan.LoadTestResource
}

# ---------------------------------------------------------------------------
# Phase Backends: app registration, storage, Function Apps, code, authentication
# ---------------------------------------------------------------------------
if (Test-Phase 'Backends') {
    Write-Step 'Backends: Microsoft Entra app registration for the echo API'
    $echoAppId = Invoke-AzTsv @('ad', 'app', 'list', '--display-name', $plan.EchoAppName, '--query', '[0].appId')
    if ([string]::IsNullOrWhiteSpace($echoAppId)) {
        $echoAppId = Invoke-AzTsv @(
            'ad', 'app', 'create', '--display-name', $plan.EchoAppName, '--sign-in-audience', 'AzureADMyOrg',
            '--requested-access-token-version', '2', '--query', 'appId'
        )
        Start-Sleep -Seconds 15
    }
    Invoke-Az @('ad', 'app', 'update', '--id', $echoAppId, '--identifier-uris', ('api://{0}' -f $echoAppId), '--output', 'none')
    if (-not (Test-AzCommand @('ad', 'sp', 'show', '--id', $echoAppId))) {
        Invoke-Az @('ad', 'sp', 'create', '--id', $echoAppId, '--output', 'none')
    }
    $plan.State['echoAppId'] = $echoAppId
    Save-ClassState -StatePath $plan.StatePath -State $plan.State
    $sharedGroupId = '/subscriptions/{0}/resourceGroups/{1}' -f $sub, $plan.ResourceGroupShared
    Invoke-Az @('tag', 'update', '--resource-id', $sharedGroupId, '--operation', 'Merge', '--tags', ('classEchoAppId={0}' -f $echoAppId), '--output', 'none')
    Write-Good ("api://{0}" -f $echoAppId)

    Write-Step 'Backends: package the echo Function App code'
    $source = Join-Path -Path $PSScriptRoot -ChildPath 'echo-backend'
    $stage = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ('aa-echo-{0}' -f ([guid]::NewGuid().ToString('N')))
    $null = New-Item -ItemType Directory -Path $stage
    foreach ($file in @('function_app.py', 'simcore.py', 'host.json', 'requirements.txt')) {
        Copy-Item -LiteralPath (Join-Path -Path $source -ChildPath $file) -Destination $stage
    }
    $zip = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'aa-echo-backend.zip'
    if (Test-Path -LiteralPath $zip) {
        Remove-Item -LiteralPath $zip -Force
    }
    Compress-Archive -Path (Join-Path -Path $stage -ChildPath '*') -DestinationPath $zip
    Write-Good $zip

    # Which managed identities may call which backends:
    #   hub Function Apps are the fleet backends, so every gateway identity is allowed.
    #   pod Function Apps accept only their own pod's gateway identity.
    $principalByPod = @{}
    foreach ($pod in $plan.Pods) {
        $identity = Invoke-AzJson @('identity', 'show', '--name', $pod.GatewayIdentity, '--resource-group', $pod.ResourceGroup)
        $principalByPod[$pod.Id] = [string]$identity.principalId
    }
    $classicIdentity = Invoke-AzJson @('identity', 'show', '--name', $plan.ClassicIdentity, '--resource-group', $plan.ResourceGroupShared)
    $allPrincipals = @([string]$classicIdentity.principalId) + @($principalByPod.Values)

    $primaryDisplay = Get-LocationDisplayName -Location $plan.PrimaryLocation
    $secondaryDisplay = Get-LocationDisplayName -Location $plan.SecondaryLocation

    foreach ($pod in $plan.Pods) {
        Write-Step ("Backends: {0}" -f $pod.Id)
        $appInsightsId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $pod.ResourceGroup -Provider 'Microsoft.Insights/components' -Name $pod.AppInsights
        $appInsights = Invoke-ArmRequest -Method get -Url ('{0}{1}?api-version=2020-02-02' -f $arm, $appInsightsId)
        $apps = @(
            @{ Name = $pod.FuncPrimary; Storage = $pod.StoragePrimary; Location = $plan.PrimaryLocation; Role = 'primary'; Region = $primaryDisplay },
            @{ Name = $pod.FuncSecondary; Storage = $pod.StorageSecondary; Location = $plan.SecondaryLocation; Role = 'secondary'; Region = $secondaryDisplay }
        )
        foreach ($app in $apps) {
            if (-not (Test-AzCommand @('storage', 'account', 'show', '--name', $app.Storage, '--resource-group', $pod.ResourceGroup))) {
                Invoke-Az @(
                    'storage', 'account', 'create', '--name', $app.Storage, '--resource-group', $pod.ResourceGroup,
                    '--location', $app.Location, '--sku', 'Standard_LRS', '--kind', 'StorageV2',
                    '--allow-blob-public-access', 'false', '--min-tls-version', 'TLS1_2', '--output', 'none'
                )
            }
            if (-not (Test-AzCommand @('functionapp', 'show', '--name', $app.Name, '--resource-group', $pod.ResourceGroup))) {
                Invoke-Az @(
                    'functionapp', 'create', '--name', $app.Name, '--resource-group', $pod.ResourceGroup,
                    '--storage-account', $app.Storage, '--flexconsumption-location', $app.Location,
                    '--runtime', 'python', '--runtime-version', '3.12', '--instance-memory', '512',
                    '--maximum-instance-count', '40', '--disable-app-insights', 'true',
                    '--tags', ('classRegionRole={0}' -f $app.Role), '--output', 'none'
                )
            }

            $settings = @(
                @{ name = 'ECHO_REGION'; value = $app.Region; slotSetting = $false },
                @{ name = 'CHAOS_MODE'; value = 'off'; slotSetting = $false },
                @{ name = 'CHAOS_SCOPES'; value = ''; slotSetting = $false },
                @{ name = 'APPLICATIONINSIGHTS_CONNECTION_STRING'; value = [string]$appInsights.properties.ConnectionString; slotSetting = $false }
            )
            $settingsFile = New-KitTempFile -Content (ConvertTo-Json -InputObject $settings -Depth 4)
            try {
                Invoke-Az @('functionapp', 'config', 'appsettings', 'set', '--name', $app.Name, '--resource-group', $pod.ResourceGroup, '--settings', ('@{0}' -f $settingsFile), '--output', 'none')
            }
            finally {
                Remove-Item -LiteralPath $settingsFile -Force -ErrorAction SilentlyContinue
            }

            Invoke-WithRetry -What ("code deployment to {0}" -f $app.Name) -Attempts 3 -DelaySeconds 30 -Action {
                Invoke-Az @(
                    'functionapp', 'deployment', 'source', 'config-zip', '--name', $app.Name, '--resource-group', $pod.ResourceGroup,
                    '--src', $zip, '--build-remote', 'true', '--output', 'none'
                )
            }

            $allowed = @($principalByPod[$pod.Id])
            if ($pod.IsHub) {
                $allowed = $allPrincipals
            }
            $authBody = @{
                properties = @{
                    platform          = @{ enabled = $true; runtimeVersion = '~1' }
                    globalValidation  = @{ requireAuthentication = $true; unauthenticatedClientAction = 'Return401' }
                    identityProviders = @{
                        azureActiveDirectory = @{
                            enabled      = $true
                            registration = @{
                                openIdIssuer = ('https://login.microsoftonline.com/{0}/v2.0' -f $tenantId)
                                clientId     = $echoAppId
                            }
                            validation   = @{
                                allowedAudiences           = @(('api://{0}' -f $echoAppId), $echoAppId)
                                defaultAuthorizationPolicy = @{ allowedPrincipals = @{ identities = @($allowed) } }
                            }
                        }
                    }
                    login             = @{ tokenStore = @{ enabled = $false } }
                    httpSettings      = @{ requireHttps = $true }
                }
            } | ConvertTo-Json -Depth 12
            $siteId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $pod.ResourceGroup -Provider 'Microsoft.Web/sites' -Name $app.Name
            $null = Invoke-ArmRequest -Method put -Url ('{0}{1}/config/authsettingsV2?api-version=2023-12-01' -f $arm, $siteId) -Body $authBody
            Write-Good ("{0} ({1}) deployed and protected by Microsoft Entra authentication" -f $app.Name, $app.Region)
        }
    }
    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}

# ---------------------------------------------------------------------------
# Phase Wait: gateways must be active before they can be configured
# ---------------------------------------------------------------------------
if (Test-Phase 'Wait') {
    Write-Step 'Wait: gateway activation (classic Standard commonly takes 30 to 45 minutes)'
    $deadline = (Get-Date).AddMinutes(120)
    $pending = @($gateways | ForEach-Object { $_.Name })
    while ($pending.Count -gt 0) {
        $still = @()
        foreach ($gateway in $gateways) {
            if ($pending -notcontains $gateway.Name) {
                continue
            }
            $state = Invoke-AzTsv @('apim', 'show', '--name', $gateway.Name, '--resource-group', $gateway.ResourceGroup, '--query', 'provisioningState') -AllowFailure
            if ($state -eq 'Succeeded') {
                Write-Good ("{0} is active" -f $gateway.Name)
            }
            elseif ($state -eq 'Failed') {
                throw ("{0} failed to provision. Open it in the portal for the reason." -f $gateway.Name)
            }
            else {
                $still += $gateway.Name
            }
        }
        $pending = $still
        if ($pending.Count -gt 0) {
            if ((Get-Date) -gt $deadline) {
                throw ("Timed out waiting for: {0}" -f ($pending -join ', '))
            }
            Write-Info ("waiting for: {0}" -f ($pending -join ', '))
            Start-Sleep -Seconds 60
        }
    }
}

# ---------------------------------------------------------------------------
# Phase Configure: diagnostics and API Management configuration on every gateway
# ---------------------------------------------------------------------------
if (Test-Phase 'Configure') {
    $echoAppId = [string]$plan.State['echoAppId']
    if ([string]::IsNullOrWhiteSpace($echoAppId)) {
        throw 'The echo app registration id is missing from class.state.json. Run the Backends phase first.'
    }
    $hubPrimaryHost = Invoke-AzTsv @('functionapp', 'show', '--name', $plan.Hub.FuncPrimary, '--resource-group', $plan.Hub.ResourceGroup, '--query', 'defaultHostName || properties.defaultHostName')
    $hubSecondaryHost = Invoke-AzTsv @('functionapp', 'show', '--name', $plan.Hub.FuncSecondary, '--resource-group', $plan.Hub.ResourceGroup, '--query', 'defaultHostName || properties.defaultHostName')
    $logsFile = Join-Path -Path $payloads -ChildPath 'monitor/diagnostic-logs.json'
    $metricsFile = Join-Path -Path $payloads -ChildPath 'monitor/diagnostic-metrics.json'

    foreach ($gateway in $gateways) {
        Write-Step ("Configure: {0} ({1})" -f $gateway.Name, $gateway.Kind)
        $apimId = Get-GatewayId -ResourceGroup $gateway.ResourceGroup -Name $gateway.Name
        $workspaceId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $plan.ResourceGroupShared -Provider 'Microsoft.OperationalInsights/workspaces' -Name $gateway.Workspace
        Invoke-Az @(
            'monitor', 'diagnostic-settings', 'create', '--name', 'to-log-analytics', '--resource', $apimId,
            '--workspace', $workspaceId, '--export-to-resource-specific', 'true',
            '--logs', ('@{0}' -f $logsFile), '--metrics', ('@{0}' -f $metricsFile), '--output', 'none'
        )
        Write-Good 'diagnostic setting: GatewayLogs and AllMetrics to the regional workspace (resource-specific tables)'

        $identity = Invoke-AzJson @('identity', 'show', '--name', $gateway.Identity, '--resource-group', $gateway.IdentityResourceGroup)
        $appInsightsId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $gateway.AppInsightsResourceGroup -Provider 'Microsoft.Insights/components' -Name $gateway.AppInsights
        $appInsights = Invoke-ArmRequest -Method get -Url ('{0}{1}?api-version=2020-02-02' -f $arm, $appInsightsId)
        $flightStatusBackend = 'fleet-pool'
        if ($gateway.Kind -eq 'v2') {
            # Designed configuration drift: West US 2 gateways bypass the pool for Flight Status.
            $flightStatusBackend = 'fleet-{0}' -f $plan.PrimaryCode
        }
        $vaultUri = 'https://not-used.invalid'
        if (-not [string]::IsNullOrWhiteSpace($gateway.KeyVault)) {
            $vaultUri = 'https://{0}.vault.azure.net' -f $gateway.KeyVault
        }
        $tokens = @{
            APIM_ID                       = $apimId
            PRI                           = $plan.PrimaryCode
            SEC                           = $plan.SecondaryCode
            FLEET_PRIMARY_HOST            = $hubPrimaryHost
            FLEET_SECONDARY_HOST          = $hubSecondaryHost
            ECHO_AUDIENCE                 = 'api://{0}' -f $echoAppId
            GATEWAY_IDENTITY_CLIENT_ID    = [string]$identity.clientId
            FLIGHT_STATUS_BACKEND         = $flightStatusBackend
            APPINSIGHTS_ID                = $appInsightsId
            APPINSIGHTS_CONNECTION_STRING = [string]$appInsights.properties.ConnectionString
            KEYVAULT_URI                  = $vaultUri
        }
        Invoke-ApimManifest -ApimId $apimId -ManifestPath (Join-Path -Path $payloads -ChildPath 'apim/fleet/manifest.json') -Tokens $tokens -GatewayKind $gateway.Kind
        if ($gateway.Kind -eq 'v2') {
            Invoke-ApimManifest -ApimId $apimId -ManifestPath (Join-Path -Path $payloads -ChildPath 'apim/loadtest/manifest.json') -Tokens @{ APIM_ID = $apimId } -GatewayKind 'v2'
        }
    }

    Write-Step 'Configure: shared workspace function FleetGatewayLogs'
    $primaryWorkspaceId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $plan.ResourceGroupShared -Provider 'Microsoft.OperationalInsights/workspaces' -Name $plan.WorkspacePrimary
    $secondaryWorkspaceId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $plan.ResourceGroupShared -Provider 'Microsoft.OperationalInsights/workspaces' -Name $plan.WorkspaceSecondary
    $functionTemplate = Get-Content -Raw -LiteralPath (Join-Path -Path $payloads -ChildPath 'monitor/function-FleetGatewayLogs.json')
    $functionBody = Expand-Tokens -Text $functionTemplate -Tokens @{ WORKSPACE_PRIMARY_ID = $primaryWorkspaceId; WORKSPACE_SECONDARY_ID = $secondaryWorkspaceId }
    $null = Invoke-ArmRequest -Method put -Url ('{0}{1}/savedSearches/class-fleetgatewaylogs?api-version=2020-08-01' -f $arm, $primaryWorkspaceId) -Body $functionBody
    Write-Good 'FleetGatewayLogs saved in the primary workspace'

    # Optional: send the subscription Activity Log to the primary workspace (AzureActivity table, no ingestion charge).
    # Demo 3.B and Lab 4 use it to correlate "who changed what" with the gateway logs. Needs rights at subscription scope.
    Write-Step 'Configure: subscription Activity Log to the primary workspace (optional)'
    $activityBody = @{
        properties = @{
            workspaceId = $primaryWorkspaceId
            logs        = @(
                @{ category = 'Administrative'; enabled = $true },
                @{ category = 'Alert'; enabled = $true },
                @{ category = 'Autoscale'; enabled = $true },
                @{ category = 'Policy'; enabled = $true }
            )
        }
    } | ConvertTo-Json -Depth 6
    $activityUrl = '{0}/subscriptions/{1}/providers/Microsoft.Insights/diagnosticSettings/{2}?api-version=2021-05-01-preview' -f $arm, $sub, $plan.ActivityLogSetting
    $activityResult = Invoke-ArmRequest -Method put -Url $activityUrl -Body $activityBody -AllowFailure
    if ($null -ne $activityResult) {
        Write-Good ("{0}: Administrative, Alert, Autoscale and Policy categories" -f $plan.ActivityLogSetting)
    }
    else {
        Write-Problem 'Could not create the subscription diagnostic setting (it needs Owner or Monitoring Contributor on the subscription, and a subscription can hold only 5).'
        Write-Info 'Nothing depends on it except the optional AzureActivity queries. The portal Activity log works either way.'
    }
}

# ---------------------------------------------------------------------------
# Phase Seats: one starter API and subscription per learner
# ---------------------------------------------------------------------------
if (Test-Phase 'Seats') {
    foreach ($pod in $plan.Pods) {
        Write-Step ("Seats: {0}" -f $pod.Id)
        $apimId = Get-GatewayId -ResourceGroup $pod.ResourceGroup -Name $pod.Apim
        # Keep the seat map on the gateway current (reruns, seat changes, existing gateways).
        Invoke-Az @(
            'tag', 'update', '--resource-id', $apimId, '--operation', 'Merge', '--tags',
            ('classPod={0}' -f $pod.Id), ('classSeats={0}' -f ($pod.Seats -join '.')), '--output', 'none'
        )
        $podPrimaryHost = Invoke-AzTsv @('functionapp', 'show', '--name', $pod.FuncPrimary, '--resource-group', $pod.ResourceGroup, '--query', 'defaultHostName || properties.defaultHostName')
        foreach ($seat in $pod.Seats) {
            $apiUrl = '{0}{1}/apis/{2}-echo?api-version=2024-05-01' -f $arm, $apimId, $seat
            if (Test-AzResource -Url $apiUrl) {
                Write-Info ("{0}: starter API already exists (use Reset-Seat.ps1 to put it back to the starter state)" -f $seat)
                continue
            }
            $tokens = @{ APIM_ID = $apimId; SEAT = $seat; POD_PRIMARY_HOST = $podPrimaryHost }
            Invoke-ApimManifest -ApimId $apimId -ManifestPath (Join-Path -Path $payloads -ChildPath 'apim/seat/manifest.json') -Tokens $tokens -GatewayKind 'v2'
        }
    }
}

# ---------------------------------------------------------------------------
# Phase Dns: one CNAME per pod for the Lab 4 custom domain
# ---------------------------------------------------------------------------
if (Test-Phase 'Dns') {
    Write-Step ("Dns: CNAME records in {0}" -f $plan.DnsZone)
    if (-not (Test-AzCommand @('network', 'dns', 'zone', 'show', '--name', $plan.DnsZone, '--resource-group', $plan.DnsZoneResourceGroup))) {
        Write-Problem ("DNS zone {0} was not found in resource group {1}. Create and delegate the zone, then rerun -Phase Dns." -f $plan.DnsZone, $plan.DnsZoneResourceGroup)
    }
    else {
        foreach ($pod in $plan.Pods) {
            Invoke-Az @(
                'network', 'dns', 'record-set', 'cname', 'set-record', '--resource-group', $plan.DnsZoneResourceGroup,
                '--zone-name', $plan.DnsZone, '--record-set-name', $pod.Id, '--cname', ('{0}.azure-api.net' -f $pod.Apim),
                '--ttl', '300', '--output', 'none'
            )
            Write-Good ("{0} -> {1}.azure-api.net" -f $pod.CustomHost, $pod.Apim)
        }
    }
}

# ---------------------------------------------------------------------------
# Phase Generator: give the telemetry generator its targets and start it
# ---------------------------------------------------------------------------
if (Test-Phase 'Generator') {
    Write-Step 'Generator: collecting gateway URLs and subscription keys'
    $targets = @()
    foreach ($gateway in $gateways) {
        $apimId = Get-GatewayId -ResourceGroup $gateway.ResourceGroup -Name $gateway.Name
        $keys = @{}
        foreach ($subscriptionName in @('web-app', 'mobile-app', 'kiosk', 'partner-northwind', 'partner-fabrikam')) {
            $keys[$subscriptionName] = Get-ApimSubscriptionKey -ApimId $apimId -SubscriptionName $subscriptionName
        }
        $targets += @{
            name = $gateway.Name
            url  = 'https://{0}.azure-api.net' -f $gateway.Name
            kind = $gateway.Kind
            keys = $keys
        }
    }
    $settings = @(
        @{ name = 'TRAFFIC_ENABLED'; value = 'true'; slotSetting = $false },
        @{ name = 'TRAFFIC_TARGETS'; value = (ConvertTo-Json -InputObject $targets -Depth 6 -Compress); slotSetting = $false },
        @{ name = 'CLASS_T0_UTC'; value = $plan.ClassStartUtc; slotSetting = $false },
        @{ name = 'SCENARIO_OVERRIDE'; value = ''; slotSetting = $false }
    )
    $settingsFile = New-KitTempFile -Content (ConvertTo-Json -InputObject $settings -Depth 4)
    try {
        Invoke-Az @('functionapp', 'config', 'appsettings', 'set', '--name', $plan.Hub.FuncSecondary, '--resource-group', $plan.Hub.ResourceGroup, '--settings', ('@{0}' -f $settingsFile), '--output', 'none')
    }
    finally {
        Remove-Item -LiteralPath $settingsFile -Force -ErrorAction SilentlyContinue
    }
    Write-Good ("generator running in {0}; it calls {1} gateways every minute" -f $plan.Hub.FuncSecondary, $targets.Count)
    if ([string]::IsNullOrWhiteSpace($plan.ClassStartUtc)) {
        Write-Problem 'classDay1StartUtc is empty, so the scripted incidents for Day 1 are not scheduled. Set it and rerun -Phase Generator.'
    }
    else {
        Write-Info ("scripted incidents are scheduled around class start {0}" -f $plan.ClassStartUtc)
    }
}

# ---------------------------------------------------------------------------
# Phase LoadTest: one Azure Load Testing test per Standard v2 gateway
# ---------------------------------------------------------------------------
if (Test-Phase 'LoadTest') {
    Write-Step 'LoadTest: tests in the shared Azure Load Testing resource'
    Invoke-Az @('config', 'set', 'extension.use_dynamic_install=yes_without_prompt', '--output', 'none')
    $locustFile = Join-Path -Path $PSScriptRoot -ChildPath 'loadtest/locustfile.py'
    $users = [string]$plan.Config.loadTest.users
    $pacing = [string]$plan.Config.loadTest.pacingSeconds
    $work = [string]$plan.Config.loadTest.workUnits
    $runTime = [string]$plan.Config.loadTest.runTimeSeconds
    foreach ($pod in $plan.Pods) {
        $apimId = Get-GatewayId -ResourceGroup $pod.ResourceGroup -Name $pod.Apim
        $key = Get-ApimSubscriptionKey -ApimId $apimId -SubscriptionName 'loadtest'
        $common = @(
            '--load-test-resource', $plan.LoadTestResource, '--resource-group', $plan.ResourceGroupShared,
            '--test-id', $pod.LoadTestId
        )
        $definition = @(
            '--display-name', ('{0} autoscale load' -f $pod.Id),
            '--description', 'Paced CPU load on the pod gateway for Demo 3.A and Lab 5',
            '--test-plan', $locustFile, '--engine-instances', '1',
            '--env', ('LOCUST_HOST=https://{0}.azure-api.net' -f $pod.Apim), ('LOCUST_USERS={0}' -f $users),
            'LOCUST_SPAWN_RATE=4', ('LOCUST_RUN_TIME={0}' -f $runTime), ('WORK_UNITS={0}' -f $work),
            ('PACING_SECONDS={0}' -f $pacing), ('APIM_KEY={0}' -f $key)
        )
        if (Test-AzCommand (@('load', 'test', 'show') + $common)) {
            Invoke-Az (@('load', 'test', 'update') + $common + $definition + @('--output', 'none'))
        }
        else {
            Invoke-Az (@('load', 'test', 'create') + $common + $definition + @('--test-type', 'Locust', '--output', 'none'))
        }
        Write-Good ("test {0}: {1} users, pacing {2}s, work {3}, run time {4}s" -f $pod.LoadTestId, $users, $pacing, $work, $runTime)
    }
}

# ---------------------------------------------------------------------------
# Phase Agent: Azure Monitor workspace for observability agent issues (Demo 3.B, Lab 5 task 8)
# ---------------------------------------------------------------------------
if (Test-Phase 'Agent') {
    # Running an investigation needs nothing. SAVING one as an Azure Monitor issue needs the subscription
    # to be associated with an Azure Monitor workspace. Creating the workspace costs nothing until metrics
    # are sent to it, and the class sends none. Every step here is optional and non-fatal: the portal offers
    # to create the association the first time someone saves an issue.
    Write-Step 'Agent: Azure Monitor workspace for investigation issues (optional)'
    $monitorWorkspaceId = Get-ResourceId -SubscriptionId $sub -ResourceGroup $plan.ResourceGroupShared -Provider 'Microsoft.Monitor/accounts' -Name $plan.MonitorWorkspace
    if (-not (Test-AzCommand @('monitor', 'account', 'show', '--name', $plan.MonitorWorkspace, '--resource-group', $plan.ResourceGroupShared))) {
        Invoke-Az @(
            'monitor', 'account', 'create', '--name', $plan.MonitorWorkspace, '--resource-group', $plan.ResourceGroupShared,
            '--location', $plan.SecondaryLocation, '--output', 'none'
        ) -AllowFailure
    }
    if (Test-AzCommand @('monitor', 'account', 'show', '--name', $plan.MonitorWorkspace, '--resource-group', $plan.ResourceGroupShared)) {
        Write-Good $plan.MonitorWorkspace
        $associationBody = @{ properties = @{ defaultAzureMonitorWorkspace = $monitorWorkspaceId } } | ConvertTo-Json -Depth 4
        $associationUrl = '{0}/subscriptions/{1}/providers/Microsoft.Monitor/settings/default?api-version=2025-06-03-preview' -f $arm, $sub
        $association = Invoke-ArmRequest -Method put -Url $associationUrl -Body $associationBody -AllowFailure
        if ($null -ne $association) {
            Write-Good 'subscription associated with the workspace for Azure Monitor issues'
        }
        else {
            Write-Problem 'The association call was not accepted (the API is in preview and may have changed).'
            Write-Info 'Do it in the portal instead: open any fired alert, select Investigate, and choose this workspace when the portal asks for one.'
        }
    }
    else {
        Write-Problem 'The Azure Monitor workspace could not be created. Investigations still run; saving them as issues will ask for a workspace in the portal.'
    }
}

Write-Step 'Done'
Write-Info 'Next: ./Set-SeatAccess.ps1 to grant learner access, then ./Test-ClassEnvironment.ps1 to verify everything.'
