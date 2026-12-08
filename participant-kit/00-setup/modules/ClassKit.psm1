#Requires -Version 7.2
<#
.SYNOPSIS
    Shared helpers for the Advanced APIM class kit (setup, labs, checkpoints).

.DESCRIPTION
    Design rules used throughout the kit:
      * Every Azure call goes through the Azure CLI (az), passed as an argument
        array. No JSON, KQL or XML is ever typed on a command line.
      * Request bodies are static files with __TOKEN__ placeholders. A helper
        replaces the tokens, writes a temp file and passes it as --body @file.
      * Every helper throws on a non-zero az exit code, so scripts stop at the
        first real error instead of continuing in a half-built state.
#>

Set-Variable -Name ArmBase -Value 'https://management.azure.com' -Option Constant -Scope Script
Set-Variable -Name ApimApiVersion -Value '2024-05-01' -Option Constant -Scope Script

# Some ARM responses (notably API Management policy endpoints) start with a UTF-8
# byte order mark. When az falls back to printing such a response as plain text,
# Python crashes with UnicodeEncodeError on consoles whose code page cannot encode
# U+FEFF (for example cp1252), which turns a successful request into a failure.
# Forcing UTF-8 for Python I/O keeps az alive in that case.
if ([string]::IsNullOrEmpty($env:PYTHONIOENCODING)) {
    $env:PYTHONIOENCODING = 'utf-8'
}

function Write-Step {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string] $Message)
    Write-Host ''
    Write-Host ("==> {0}" -f $Message) -ForegroundColor Cyan
}

function Write-Info {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string] $Message)
    Write-Host ("    {0}" -f $Message)
}

function Write-Good {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string] $Message)
    Write-Host ("    [ok] {0}" -f $Message) -ForegroundColor Green
}

function Write-Problem {
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string] $Message)
    Write-Host ("    [!!] {0}" -f $Message) -ForegroundColor Yellow
}

function Invoke-Az {
    <#
    .SYNOPSIS
        Runs az with an argument array and returns its raw output. Throws on failure.
    .EXAMPLE
        Invoke-Az @('group', 'show', '--name', $rg, '--output', 'none')
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)] [string[]] $ArgumentList,
        [switch] $AllowFailure
    )
    $output = & az @ArgumentList
    $code = $LASTEXITCODE
    if ($code -ne 0 -and -not $AllowFailure) {
        throw ("az {0} failed with exit code {1}" -f ($ArgumentList -join ' '), $code)
    }
    return $output
}

function Invoke-AzJson {
    <#
    .SYNOPSIS
        Runs az, forces JSON output and returns the parsed object.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)] [string[]] $ArgumentList,
        [switch] $AllowFailure
    )
    $all = $ArgumentList + @('--output', 'json')
    $text = Invoke-Az -ArgumentList $all -AllowFailure:$AllowFailure
    if ($LASTEXITCODE -ne 0) {
        return $null
    }
    $joined = ($text | Out-String).Trim()
    # Strip a leading UTF-8 byte order mark that APIM policy responses carry.
    # Depending on the console code page it surfaces as U+FEFF or as "ï»¿".
    $joined = $joined -replace '^(\uFEFF|\u00EF\u00BB\u00BF)', ''
    if ([string]::IsNullOrWhiteSpace($joined)) {
        return $null
    }
    return ($joined | ConvertFrom-Json)
}

function Invoke-AzTsv {
    <#
    .SYNOPSIS
        Runs az with TSV output and returns a trimmed string (empty when no value).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)] [string[]] $ArgumentList,
        [switch] $AllowFailure
    )
    $all = $ArgumentList + @('--output', 'tsv')
    $text = Invoke-Az -ArgumentList $all -AllowFailure:$AllowFailure
    if ($LASTEXITCODE -ne 0) {
        return ''
    }
    return (($text | Out-String).Trim())
}

function Test-AzResource {
    <#
    .SYNOPSIS
        Returns $true when a GET on the ARM URL succeeds.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Url)
    $responseFile = New-KitTempFile -Content ''
    try {
        $null = & az rest --method get --url $Url --output-file $responseFile --output none 2>$null
        return ($LASTEXITCODE -eq 0)
    }
    finally {
        Remove-Item -LiteralPath $responseFile -Force
    }
}

function Test-AzCommand {
    <#
    .SYNOPSIS
        Runs az quietly and returns $true when it exits with code 0. Used for existence checks.
    .EXAMPLE
        if (-not (Test-AzCommand @('keyvault', 'show', '--name', $name))) { ... }
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, Position = 0)] [string[]] $ArgumentList)
    $all = $ArgumentList + @('--output', 'none')
    $null = & az @all 2>$null
    return ($LASTEXITCODE -eq 0)
}

function Invoke-WithRetry {
    <#
    .SYNOPSIS
        Runs a script block until it succeeds or the attempts run out. Used for role assignment propagation.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [scriptblock] $Action,
        [int] $Attempts = 10,
        [int] $DelaySeconds = 20,
        [string] $What = 'operation'
    )
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        try {
            return (& $Action)
        }
        catch {
            if ($attempt -eq $Attempts) {
                throw
            }
            Write-Info ("{0} not ready yet (attempt {1} of {2}); waiting {3} seconds" -f $What, $attempt, $Attempts, $DelaySeconds)
            Start-Sleep -Seconds $DelaySeconds
        }
    }
}

function Assert-AzSession {
    <#
    .SYNOPSIS
        Checks the Azure CLI, signs in state and selects the subscription.
    #>
    [CmdletBinding()]
    param([string] $SubscriptionId)

    if (-not (Get-Command -Name az -ErrorAction SilentlyContinue)) {
        throw 'Azure CLI (az) was not found on PATH. Install Azure CLI 2.90 or later.'
    }
    $versionInfo = Invoke-AzJson @('version')
    $version = [string]$versionInfo.'azure-cli'
    Write-Info ("Azure CLI version {0}" -f $version)
    $parts = $version.Split('.')
    if ($parts.Count -ge 2) {
        $major = [int]$parts[0]
        $minor = [int]$parts[1]
        if ($major -lt 2 -or ($major -eq 2 -and $minor -lt 90)) {
            Write-Problem 'Azure CLI 2.90 or later is recommended for this class. Run: az upgrade'
        }
    }
    $account = Invoke-AzJson @('account', 'show') -AllowFailure
    if ($null -eq $account) {
        throw 'You are not signed in. Run: az login'
    }
    if (-not [string]::IsNullOrWhiteSpace($SubscriptionId)) {
        Invoke-Az @('account', 'set', '--subscription', $SubscriptionId) | Out-Null
        $account = Invoke-AzJson @('account', 'show')
    }
    Write-Info ("Signed in as {0}, subscription {1} ({2})" -f $account.user.name, $account.name, $account.id)
    return $account
}

function Expand-Tokens {
    <#
    .SYNOPSIS
        Replaces __NAME__ placeholders in text. Fails if any placeholder is left.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Text,
        [Parameter(Mandatory)] [hashtable] $Tokens,
        [switch] $AllowUnresolved
    )
    $result = $Text
    foreach ($key in $Tokens.Keys) {
        $placeholder = '__{0}__' -f $key
        $result = $result.Replace($placeholder, [string]$Tokens[$key])
    }
    if (-not $AllowUnresolved) {
        $left = [regex]::Matches($result, '__[A-Z][A-Z0-9_]*__')
        if ($left.Count -gt 0) {
            $names = ($left | ForEach-Object { $_.Value } | Sort-Object -Unique) -join ', '
            throw ("Unresolved placeholders: {0}" -f $names)
        }
    }
    return $result
}

function New-KitTempFile {
    <#
    .SYNOPSIS
        Writes text to a new temp file as UTF-8 without a byte order mark.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Content,
        [string] $Extension = '.json'
    )
    $name = 'classkit-{0}{1}' -f ([guid]::NewGuid().ToString('N')), $Extension
    $path = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath $name
    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($path, $Content, $encoding)
    return $path
}

function Invoke-ArmRequest {
    <#
    .SYNOPSIS
        Sends one ARM request through az rest. The body, if any, travels in a temp file.
    .OUTPUTS
        Parsed JSON response, or $null when the response has no body or is discarded.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateSet('get', 'put', 'post', 'patch', 'delete')] [string] $Method,
        [Parameter(Mandatory)] [string] $Url,
        [string] $Body,
        [switch] $AllowFailure,
        [switch] $DiscardResponse
    )
    $azArgs = @('rest', '--method', $Method, '--url', $Url)
    $tempFile = $null
    $responseFile = $null
    try {
        if (-not [string]::IsNullOrEmpty($Body)) {
            $tempFile = New-KitTempFile -Content $Body
            $azArgs += @('--body', ('@{0}' -f $tempFile), '--headers', 'Content-Type=application/json')
        }
        # Avoid az rest decoding and printing BOM-prefixed JSON using the console code page.
        $responseFile = New-KitTempFile -Content ''
        $azArgs += @('--output-file', $responseFile, '--output', 'none')
        $null = Invoke-Az -ArgumentList $azArgs -AllowFailure:$AllowFailure
        if ($LASTEXITCODE -ne 0 -or $DiscardResponse) {
            return $null
        }
        $response = [System.IO.File]::ReadAllText($responseFile, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($response)) {
            return $null
        }
        return ($response | ConvertFrom-Json -ErrorAction Stop)
    }
    finally {
        if ($null -ne $tempFile -and (Test-Path -LiteralPath $tempFile)) {
            Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
        }
        if ($null -ne $responseFile -and (Test-Path -LiteralPath $responseFile)) {
            Remove-Item -LiteralPath $responseFile -Force
        }
    }
}

function Wait-ArmResource {
    <#
    .SYNOPSIS
        Polls an ARM URL until a GET succeeds. Used after PUTs that may be asynchronous.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Url,
        [int] $TimeoutSeconds = 120
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-AzResource -Url $Url) {
            return $true
        }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Invoke-ApimManifest {
    <#
    .SYNOPSIS
        Applies an ordered list of API Management REST operations from a manifest file.

    .DESCRIPTION
        A manifest is JSON: { "items": [ { name, path, apiVersion, body | policyFile, only, optional } ] }.
          path        resource path under the API Management service, for example /backends/fleet-eus
          body        JSON body for a PUT
          policyFile  XML file (relative to the manifest) sent as a rawxml policy
          only        'classic' or 'v2' to apply the item to one gateway kind
          optional    true to warn instead of stopping when the item fails
          noWait      true for links that have no GET operation (product to API)
        Tokens (__NAME__) are replaced in the manifest and in policy files.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $ApimId,
        [Parameter(Mandatory)] [string] $ManifestPath,
        [Parameter(Mandatory)] [hashtable] $Tokens,
        [ValidateSet('classic', 'v2')] [string] $GatewayKind = 'v2'
    )
    $manifestDir = Split-Path -Parent -Path $ManifestPath
    $raw = Get-Content -Raw -LiteralPath $ManifestPath
    $manifest = (Expand-Tokens -Text $raw -Tokens $Tokens) | ConvertFrom-Json
    $applied = 0
    foreach ($item in $manifest.items) {
        $names = $item.PSObject.Properties.Name
        if ($names -contains 'only') {
            if ($item.only -ne $GatewayKind) {
                continue
            }
        }
        $apiVersion = $script:ApimApiVersion
        if ($names -contains 'apiVersion') {
            $apiVersion = $item.apiVersion
        }
        $optional = $false
        if ($names -contains 'optional') {
            $optional = [bool]$item.optional
        }
        $noWait = $false
        if ($names -contains 'noWait') {
            $noWait = [bool]$item.noWait
        }
        $url = '{0}{1}{2}?api-version={3}' -f $script:ArmBase, $ApimId, $item.path, $apiVersion

        $body = ''
        if ($names -contains 'policyFile') {
            $policyPath = Join-Path -Path $manifestDir -ChildPath $item.policyFile
            $xml = Expand-Tokens -Text (Get-Content -Raw -LiteralPath $policyPath) -Tokens $Tokens
            $body = @{ properties = @{ format = 'rawxml'; value = $xml } } | ConvertTo-Json -Depth 10
        }
        elseif ($names -contains 'body' -and $null -ne $item.body) {
            $body = $item.body | ConvertTo-Json -Depth 40
        }

        Write-Info ("apply {0}" -f $item.name)
        $null = Invoke-ArmRequest -Method put -Url $url -Body $body -AllowFailure -DiscardResponse
        $ok = ($LASTEXITCODE -eq 0)
        if ($ok -and -not $noWait) {
            # Some PUTs are accepted asynchronously. Confirm the entity is readable before moving on.
            $ok = Wait-ArmResource -Url $url -TimeoutSeconds 120
        }
        if (-not $ok) {
            if ($optional) {
                Write-Problem ("optional item failed and was skipped: {0}" -f $item.name)
                continue
            }
            throw ("Manifest item failed: {0} ({1})" -f $item.name, $item.path)
        }
        $applied++
    }
    Write-Good ("{0} items applied from {1}" -f $applied, (Split-Path -Leaf -Path $ManifestPath))
}

function Get-ApimSubscriptionKey {
    <#
    .SYNOPSIS
        Returns the primary key of an API Management subscription.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $ApimId,
        [Parameter(Mandatory)] [string] $SubscriptionName
    )
    $url = '{0}{1}/subscriptions/{2}/listSecrets?api-version={3}' -f $script:ArmBase, $ApimId, $SubscriptionName, $script:ApimApiVersion
    $secrets = Invoke-ArmRequest -Method post -Url $url
    return $secrets.primaryKey
}

function Invoke-ResourceGraphQuery {
    <#
    .SYNOPSIS
        Runs an Azure Resource Graph query from a .kql file and returns the rows.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $QueryFile,
        [Parameter(Mandatory)] [string] $SubscriptionId
    )
    $query = Get-Content -Raw -LiteralPath $QueryFile
    $body = @{ subscriptions = @($SubscriptionId); query = $query } | ConvertTo-Json -Depth 5
    $url = '{0}/providers/Microsoft.ResourceGraph/resources?api-version=2022-10-01' -f $script:ArmBase
    $result = Invoke-ArmRequest -Method post -Url $url -Body $body
    return $result.data
}

function Invoke-LogQuery {
    <#
    .SYNOPSIS
        Runs a Log Analytics query from a .kql file and returns rows as objects.
    .PARAMETER WorkspaceCustomerId
        The workspace GUID (customerId), not the ARM resource ID.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $QueryFile,
        [Parameter(Mandatory)] [string] $WorkspaceCustomerId,
        [hashtable] $Tokens = @{}
    )
    $query = Expand-Tokens -Text (Get-Content -Raw -LiteralPath $QueryFile) -Tokens $Tokens -AllowUnresolved
    $body = @{ query = $query } | ConvertTo-Json -Depth 5
    $tempFile = New-KitTempFile -Content $body
    try {
        $url = 'https://api.loganalytics.io/v1/workspaces/{0}/query' -f $WorkspaceCustomerId
        $azArgs = @(
            'rest', '--method', 'post', '--url', $url,
            '--resource', 'https://api.loganalytics.io',
            '--body', ('@{0}' -f $tempFile),
            '--headers', 'Content-Type=application/json'
        )
        $result = Invoke-AzJson -ArgumentList $azArgs
    }
    finally {
        Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
    }
    $rows = @()
    if ($null -eq $result -or $null -eq $result.tables -or $result.tables.Count -eq 0) {
        return $rows
    }
    $table = $result.tables[0]
    foreach ($row in $table.rows) {
        $item = [ordered]@{}
        for ($i = 0; $i -lt $table.columns.Count; $i++) {
            $item[$table.columns[$i].name] = $row[$i]
        }
        $rows += [pscustomobject]$item
    }
    return $rows
}

function Invoke-GatewayRequest {
    <#
    .SYNOPSIS
        Calls an API Management gateway and returns status, key headers and body without throwing on 4xx/5xx.
    .EXAMPLE
        Invoke-GatewayRequest -Url "$($Lab.GatewayUrl)/s07/echo/ok" -SubscriptionKey $Lab.SeatKey
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Url,
        [string] $SubscriptionKey,
        [string] $Method = 'GET',
        [hashtable] $Headers = @{},
        [int] $TimeoutSec = 30,
        [switch] $SkipCertificateCheck
    )
    $all = @{}
    foreach ($key in $Headers.Keys) {
        $all[$key] = $Headers[$key]
    }
    if (-not [string]::IsNullOrWhiteSpace($SubscriptionKey)) {
        $all['Ocp-Apim-Subscription-Key'] = $SubscriptionKey
    }
    $response = Invoke-WebRequest -Uri $Url -Method $Method -Headers $all -SkipHttpErrorCheck -TimeoutSec $TimeoutSec -SkipCertificateCheck:$SkipCertificateCheck
    $region = ''
    if ($response.Headers.ContainsKey('x-echo-region')) {
        $region = ($response.Headers['x-echo-region'] | Select-Object -First 1)
    }
    $cookie = ''
    if ($response.Headers.ContainsKey('Set-Cookie')) {
        $cookie = ($response.Headers['Set-Cookie'] | Select-Object -First 1)
    }
    return [pscustomobject]@{
        Status    = [int]$response.StatusCode
        Region    = $region
        SetCookie = $cookie
        Body      = $response.Content
    }
}

function Get-ServedCertificate {
    <#
    .SYNOPSIS
        Opens a TLS connection and reports the certificate the server presents.
    .DESCRIPTION
        Works with self-signed lab certificates because validation errors are ignored here.
        This is a diagnostic probe only. Never ignore validation in application code.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $HostName,
        [int] $Port = 443
    )
    $client = [System.Net.Sockets.TcpClient]::new()
    $stream = $null
    try {
        $client.Connect($HostName, $Port)
        $callback = [System.Net.Security.RemoteCertificateValidationCallback] { param($source, $certificate, $chain, $policyErrors) return $true }
        $stream = [System.Net.Security.SslStream]::new($client.GetStream(), $false, $callback)
        $stream.AuthenticateAsClient($HostName)
        $cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($stream.RemoteCertificate)
        return [pscustomobject]@{
            HostName     = $HostName
            Subject      = $cert.Subject
            Issuer       = $cert.Issuer
            Thumbprint   = $cert.Thumbprint
            NotBefore    = $cert.NotBefore.ToUniversalTime()
            NotAfter     = $cert.NotAfter.ToUniversalTime()
            DaysToExpiry = [int][math]::Floor(($cert.NotAfter.ToUniversalTime() - [datetime]::UtcNow).TotalDays)
        }
    }
    finally {
        if ($null -ne $stream) {
            $stream.Dispose()
        }
        $client.Dispose()
    }
}

function Get-ClassResourceGroups {
    <#
    .SYNOPSIS
        Lists the class resource groups by tag. Used for discovery when no context file is present.
    #>
    [CmdletBinding()]
    param()
    $groups = Invoke-AzJson @('group', 'list', '--tag', 'classKit')
    if ($null -eq $groups) {
        return @()
    }
    return @($groups)
}

function Save-ClassState {
    <#
    .SYNOPSIS
        Persists generated values (name suffix, app registration id) next to the config file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [Parameter(Mandatory)] [hashtable] $State
    )
    $json = $State | ConvertTo-Json -Depth 5
    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($StatePath, $json, $encoding)
}

function Get-RegionCode {
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Location)
    $map = @{
        westus2 = 'wus2'; eastus = 'eus'; eastus2 = 'eus2'; westus3 = 'wus3'; westus = 'wus'
        centralus = 'cus'; northcentralus = 'ncus'; southcentralus = 'scus'; westcentralus = 'wcus'
    }
    $key = $Location.ToLowerInvariant().Replace(' ', '')
    if ($map.ContainsKey($key)) {
        return $map[$key]
    }
    return $key
}

function Get-ClassPlan {
    <#
    .SYNOPSIS
        Reads class.config.json and returns every resource name the setup scripts use.

    .DESCRIPTION
        Names follow one convention so that scripts, guides and screenshots agree:
          rg-<prefix>-shared            shared resource group (workspaces, classic gateway, load testing)
          rg-<prefix>-hub               instructor pod (also hosts the fleet backends and the generator)
          rg-<prefix>-pod1..n           student pods
          apim-<prefix>-<pod>-<suffix>  Standard v2 gateway per pod
          apim-<prefix>-classic-<suffix> shared classic Standard gateway

        Optional: set "resourceGroup" in the config to an existing resource group name to put
        every resource into that one group (single resource group mode, for operators without
        subscription-scope rights). Pod resources stay distinguishable through their names.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $ConfigPath)

    if (-not (Test-Path -LiteralPath $ConfigPath)) {
        throw ("Config file not found: {0}. Copy class.config.sample.json to class.config.json and edit it." -f $ConfigPath)
    }
    $resolved = (Resolve-Path -LiteralPath $ConfigPath).Path
    $config = Get-Content -Raw -LiteralPath $resolved | ConvertFrom-Json
    $statePath = Join-Path -Path (Split-Path -Parent -Path $resolved) -ChildPath 'class.state.json'

    $state = @{}
    if (Test-Path -LiteralPath $statePath) {
        $stateObject = Get-Content -Raw -LiteralPath $statePath | ConvertFrom-Json
        foreach ($property in $stateObject.PSObject.Properties) {
            $state[$property.Name] = $property.Value
        }
    }

    $prefix = ([string]$config.prefix).ToLowerInvariant()
    if ($prefix -notmatch '^[a-z][a-z0-9]{2,7}$') {
        throw 'prefix must be 3 to 8 characters: a lowercase letter followed by lowercase letters or digits.'
    }

    # Single resource group mode: an optional existing group that receives everything.
    $rgOverride = ''
    if ($null -ne $config.PSObject.Properties['resourceGroup']) {
        $rgOverride = ([string]$config.resourceGroup).Trim()
    }
    $singleResourceGroup = -not [string]::IsNullOrWhiteSpace($rgOverride)

    $suffix = ([string]$config.suffix).ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($suffix)) {
        if ($state.ContainsKey('suffix')) {
            $suffix = [string]$state['suffix']
        }
        else {
            $alphabet = 'abcdefghijkmnpqrstuvwxyz23456789'.ToCharArray()
            $suffix = -join (1..5 | ForEach-Object { $alphabet | Get-Random })
            $state['suffix'] = $suffix
            Save-ClassState -StatePath $statePath -State $state
        }
    }
    if ($suffix -notmatch '^[a-z0-9]{3,6}$') {
        throw 'suffix must be 3 to 6 lowercase letters or digits (or leave it empty to generate one).'
    }

    # ConvertFrom-Json may turn ISO timestamps into DateTime objects. Normalize to a UTC string.
    $t0 = ''
    if ($config.classDay1StartUtc -is [datetime]) {
        $t0 = $config.classDay1StartUtc.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    elseif (-not [string]::IsNullOrWhiteSpace([string]$config.classDay1StartUtc)) {
        $t0 = [string]$config.classDay1StartUtc
    }

    $primary = ([string]$config.primaryLocation).ToLowerInvariant()
    $secondary = ([string]$config.secondaryLocation).ToLowerInvariant()
    $primaryCode = Get-RegionCode -Location $primary
    $secondaryCode = Get-RegionCode -Location $secondary
    $zone = ([string]$config.dnsZoneName).ToLowerInvariant()

    $pods = @()
    foreach ($podConfig in $config.pods) {
        $id = ([string]$podConfig.id).ToLowerInvariant()
        if ($id -notmatch '^(hub|pod[0-9])$') {
            throw ("Pod id '{0}' is not valid. Use hub, pod1, pod2 and so on." -f $id)
        }
        $seats = @($podConfig.seats | ForEach-Object { ([string]$_).ToLowerInvariant() })
        $podRg = 'rg-{0}-{1}' -f $prefix, $id
        if ($singleResourceGroup) {
            $podRg = $rgOverride
        }
        $pods += [ordered]@{
            Id               = $id
            IsHub            = ($id -eq 'hub')
            Seats            = $seats
            ResourceGroup    = $podRg
            Apim             = 'apim-{0}-{1}-{2}' -f $prefix, $id, $suffix
            KeyVault         = 'kv-{0}-{1}-{2}' -f $prefix, $id, $suffix
            GatewayIdentity  = 'id-{0}-{1}' -f $prefix, $id
            AlertIdentity    = 'id-{0}-{1}-alerts' -f $prefix, $id
            StoragePrimary   = 'st{0}{1}p{2}' -f $prefix, $id, $suffix
            StorageSecondary = 'st{0}{1}s{2}' -f $prefix, $id, $suffix
            FuncPrimary      = 'func-{0}-{1}-{2}-{3}' -f $prefix, $id, $primaryCode, $suffix
            FuncSecondary    = 'func-{0}-{1}-{2}-{3}' -f $prefix, $id, $secondaryCode, $suffix
            AppInsights      = 'appi-{0}-{1}' -f $prefix, $id
            CustomHost       = '{0}.{1}' -f $id, $zone
            LoadTestId       = '{0}-autoscale' -f $id
            SystemTopic      = 'evgt-{0}-{1}' -f $prefix, $id
        }
    }
    if (@($pods | Where-Object { $_.IsHub }).Count -ne 1) {
        throw 'The config must contain exactly one pod with id "hub" (the instructor pod).'
    }

    $subscriptionId = [string]$config.subscriptionId
    $rgShared = 'rg-{0}-shared' -f $prefix
    if ($singleResourceGroup) {
        $rgShared = $rgOverride
    }
    return [ordered]@{
        ConfigPath         = $resolved
        StatePath          = $statePath
        State              = $state
        Config             = $config
        SubscriptionId     = $subscriptionId
        Prefix             = $prefix
        Suffix             = $suffix
        PrimaryLocation    = $primary
        SecondaryLocation  = $secondary
        PrimaryCode        = $primaryCode
        SecondaryCode      = $secondaryCode
        ClassStartUtc      = $t0
        DnsZone            = $zone
        DnsZoneResourceGroup = [string]$config.dnsZoneResourceGroup
        ResourceGroupShared = $rgShared
        SingleResourceGroup = $singleResourceGroup
        MonitorWorkspace   = 'amw-{0}-{1}' -f $prefix, $suffix
        ActivityLogSetting = 'class-{0}-activity' -f $prefix
        WorkspacePrimary   = 'law-{0}-{1}-{2}' -f $prefix, $primaryCode, $suffix
        WorkspaceSecondary = 'law-{0}-{1}-{2}' -f $prefix, $secondaryCode, $suffix
        ClassicApim        = 'apim-{0}-classic-{1}' -f $prefix, $suffix
        ClassicIdentity    = 'id-{0}-classic' -f $prefix
        LoadTestResource   = 'lt-{0}-{1}' -f $prefix, $suffix
        EchoAppName        = '{0}-echo-backend-api' -f $prefix
        Pods               = $pods
        Hub                = @($pods | Where-Object { $_.IsHub })[0]
    }
}

function Get-ResourceId {
    <#
    .SYNOPSIS
        Builds an ARM resource ID from its parts.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $SubscriptionId,
        [Parameter(Mandatory)] [string] $ResourceGroup,
        [Parameter(Mandatory)] [string] $Provider,
        [Parameter(Mandatory)] [string] $Name
    )
    return ('/subscriptions/{0}/resourceGroups/{1}/providers/{2}/{3}' -f $SubscriptionId, $ResourceGroup, $Provider, $Name)
}

function Get-PodContext {
    <#
    .SYNOPSIS
        Discovers the lab environment for one seat by reading resource tags. No config file needed.

    .DESCRIPTION
        Learners run this through 02-labs/Get-LabContext.ps1. It finds the pod resource group whose
        classSeats tag contains the seat, then reads the resources inside it.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Seat)

    $seatKey = $Seat.ToLowerInvariant()
    $account = Invoke-AzJson @('account', 'show')
    $groups = Get-ClassResourceGroups
    if ($groups.Count -eq 0) {
        throw 'No class resource groups are visible to your account. Check that you are signed in to the training subscription (az account show).'
    }
    $shared = $null
    $podGroup = $null
    $hubGroup = $null
    foreach ($group in $groups) {
        $role = [string]$group.tags.classRole
        if ($role -eq 'shared') {
            $shared = $group
        }
        if ($role -eq 'pod') {
            if ([string]$group.tags.classPod -eq 'hub') {
                $hubGroup = $group
            }
            $seats = ([string]$group.tags.classSeats).Split('.')
            if ($seats -contains $seatKey) {
                $podGroup = $group
            }
        }
    }
    $podId = ''
    $podSeatsRaw = ''
    if ($null -ne $podGroup) {
        $podId = [string]$podGroup.tags.classPod
        $podSeatsRaw = [string]$podGroup.tags.classSeats
    }
    else {
        # Single resource group mode: every pod lives in one group, so the seat map is read
        # from the classPod/classSeats tags on the pod gateways instead of group tags.
        foreach ($group in $groups) {
            $apims = @(Invoke-AzJson @('apim', 'list', '--resource-group', [string]$group.name))
            foreach ($candidate in $apims) {
                if ($null -eq $candidate) {
                    continue
                }
                $candidateSeats = ([string]$candidate.tags.classSeats).Split('.')
                if ($candidateSeats -contains $seatKey) {
                    $podGroup = $group
                    $hubGroup = $group
                    $shared = $group
                    $podId = [string]$candidate.tags.classPod
                    $podSeatsRaw = [string]$candidate.tags.classSeats
                    break
                }
            }
            if ($null -ne $podGroup) {
                break
            }
        }
    }
    if ($null -eq $podGroup) {
        throw ("Seat '{0}' was not found on any pod. Seats look like s01 to s15 (s00 is the instructor)." -f $seatKey)
    }
    if ($null -eq $shared) {
        throw 'The shared resource group is not visible to your account. Ask the instructor to rerun Set-SeatAccess.ps1.'
    }

    $podRg = [string]$podGroup.name
    $sharedRg = [string]$shared.name
    $podSeats = @($podSeatsRaw.Split('.') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    # Pod-level steps (one gateway per pod) are done by one learner, the pod driver, so that five
    # people never change the same service setting at the same moment. The driver rotates per lab.
    $lab4Driver = $seatKey
    $lab5Driver = $seatKey
    if ($podSeats.Count -gt 0) {
        $lab4Driver = [string]$podSeats[0]
        $lab5Driver = [string]$podSeats[[math]::Min(1, $podSeats.Count - 1)]
    }

    # In single resource group mode every pod shares one group, so each list is narrowed
    # to this pod through the pod id that every resource name carries. In the classic
    # multi-group layout the filter matches everything in the pod group, so nothing changes.
    $forPod = {
        param([object[]] $Items)
        $match = @($Items | Where-Object {
                $null -ne $_ -and ([string]$_.name -like ('*-{0}' -f $podId) -or [string]$_.name -like ('*-{0}-*' -f $podId))
            })
        if ($match.Count -gt 0) {
            return $match
        }
        return @($Items | Where-Object { $null -ne $_ })
    }

    $apim = @(& $forPod @(Invoke-AzJson @('apim', 'list', '--resource-group', $podRg)))[0]
    $classicCandidates = @(Invoke-AzJson @('apim', 'list', '--resource-group', $sharedRg))
    $classic = @($classicCandidates | Where-Object { $null -ne $_ -and [string]$_.name -like '*-classic-*' })[0]
    if ($null -eq $classic) {
        $classic = $classicCandidates[0]
    }
    $vault = @(& $forPod @(Invoke-AzJson @('keyvault', 'list', '--resource-group', $podRg)))[0]
    $functions = @(& $forPod @(Invoke-AzJson @('functionapp', 'list', '--resource-group', $podRg)))
    $identities = @(& $forPod @(Invoke-AzJson @('identity', 'list', '--resource-group', $podRg)))
    $workspaces = @(Invoke-AzJson @('monitor', 'log-analytics', 'workspace', 'list', '--resource-group', $sharedRg))
    $loadTests = @(Invoke-AzJson @('resource', 'list', '--resource-group', $sharedRg, '--resource-type', 'Microsoft.LoadTestService/loadTests'))
    $systemTopics = @(& $forPod @(Invoke-AzJson @('resource', 'list', '--resource-group', $podRg, '--resource-type', 'Microsoft.EventGrid/systemTopics')))

    $funcPrimary = @($functions | Where-Object { [string]$_.tags.classRegionRole -eq 'primary' })[0]
    $funcSecondary = @($functions | Where-Object { [string]$_.tags.classRegionRole -eq 'secondary' })[0]
    $gatewayIdentity = @($identities | Where-Object { [string]$_.tags.classIdentityRole -eq 'gateway' })[0]
    $alertIdentity = @($identities | Where-Object { [string]$_.tags.classIdentityRole -eq 'alerts' })[0]
    $wsPrimary = @($workspaces | Where-Object { [string]$_.tags.classRegionRole -eq 'primary' })[0]
    $wsSecondary = @($workspaces | Where-Object { [string]$_.tags.classRegionRole -eq 'secondary' })[0]

    $seatKeyValue = ''
    try {
        $seatKeyValue = Get-ApimSubscriptionKey -ApimId $apim.id -SubscriptionName $seatKey
    }
    catch {
        Write-Problem ("Could not read the subscription key for seat {0}. Lab 3 needs it; ask the instructor." -f $seatKey)
    }
    $teamsWebhook = Invoke-AzTsv @('keyvault', 'secret', 'show', '--vault-name', $vault.name, '--name', 'teams-webhook-url', '--query', 'value') -AllowFailure

    $echoAppId = [string]$shared.tags.classEchoAppId
    $zone = [string]$shared.tags.classDnsZone
    $loadTestName = ''
    if ($loadTests.Count -gt 0 -and $null -ne $loadTests[0]) {
        $loadTestName = [string]$loadTests[0].name
    }
    $hubRg = ''
    if ($null -ne $hubGroup) {
        $hubRg = [string]$hubGroup.name
    }
    $systemTopicName = ''
    $systemTopicId = ''
    if ($systemTopics.Count -gt 0 -and $null -ne $systemTopics[0]) {
        $systemTopicName = [string]$systemTopics[0].name
        $systemTopicId = [string]$systemTopics[0].id
    }
    $vaultUri = ('https://{0}.vault.azure.net' -f [string]$vault.name)
    if ($null -ne $vault.properties -and -not [string]::IsNullOrWhiteSpace([string]$vault.properties.vaultUri)) {
        $vaultUri = ([string]$vault.properties.vaultUri).TrimEnd('/')
    }
    # In single resource group mode the group can sit in another region than the pod
    # resources, so the pod location comes from the gateway itself.
    $podLocation = ([string]$apim.location).ToLowerInvariant().Replace(' ', '')
    if ([string]::IsNullOrWhiteSpace($podLocation)) {
        $podLocation = [string]$podGroup.location
    }

    return [pscustomobject][ordered]@{
        Seat                 = $seatKey
        Pod                  = $podId
        PodSeats             = $podSeats
        Lab4Driver           = $lab4Driver
        Lab5Driver           = $lab5Driver
        SubscriptionId       = [string]$account.id
        TenantId             = [string]$account.tenantId
        PodResourceGroup     = $podRg
        SharedResourceGroup  = $sharedRg
        HubResourceGroup     = $hubRg
        Location             = $podLocation
        ApimName             = [string]$apim.name
        ApimId               = [string]$apim.id
        GatewayUrl           = [string]$apim.gatewayUrl
        GatewayHost          = ([string]$apim.gatewayUrl).Replace('https://', '')
        SeatKey              = $seatKeyValue
        SeatApiId            = '{0}-echo' -f $seatKey
        ClassicApimName      = [string]$classic.name
        ClassicApimId        = [string]$classic.id
        KeyVaultName         = [string]$vault.name
        KeyVaultId           = [string]$vault.id
        KeyVaultUri          = $vaultUri
        # az functionapp list returns Flex Consumption apps unflattened in some CLI
        # versions, so both shapes are checked.
        PrimaryBackendHost   = [string]($funcPrimary.defaultHostName ?? $funcPrimary.properties.defaultHostName)
        SecondaryBackendHost = [string]($funcSecondary.defaultHostName ?? $funcSecondary.properties.defaultHostName)
        GatewayIdentityName  = [string]$gatewayIdentity.name
        GatewayIdentityId    = [string]$gatewayIdentity.id
        GatewayIdentityClientId = [string]$gatewayIdentity.clientId
        GatewayIdentityPrincipalId = [string]$gatewayIdentity.principalId
        AlertIdentityName    = [string]$alertIdentity.name
        AlertIdentityId      = [string]$alertIdentity.id
        EchoAudience         = 'api://{0}' -f $echoAppId
        WorkspaceName        = [string]$wsPrimary.name
        WorkspaceId          = [string]$wsPrimary.id
        WorkspaceCustomerId  = [string]$wsPrimary.customerId
        WorkspaceEastName    = [string]$wsSecondary.name
        WorkspaceEastId      = [string]$wsSecondary.id
        CustomDomain         = '{0}.{1}' -f $podId, $zone
        LoadTestResource     = $loadTestName
        LoadTestId           = '{0}-autoscale' -f $podId
        TeamsWebhookUrl      = $teamsWebhook
        SystemTopicName      = $systemTopicName
        SystemTopicId        = $systemTopicId
        CertNotifierName     = 'logic-{0}-certs' -f $seatKey
        AlertNotifierName    = 'logic-{0}-alerts' -f $seatKey
    }
}

function Get-LabTokens {
    <#
    .SYNOPSIS
        Returns the placeholder values (__SEAT__, __GATEWAY__ and so on) for a lab context.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] $Context)
    return @{
        SEAT                       = $Context.Seat
        POD                        = $Context.Pod
        SUBSCRIPTION_ID            = $Context.SubscriptionId
        TENANT_ID                  = $Context.TenantId
        POD_RG                     = $Context.PodResourceGroup
        SHARED_RG                  = $Context.SharedResourceGroup
        HUB_RG                     = $Context.HubResourceGroup
        LOCATION                   = $Context.Location
        GATEWAY                    = $Context.ApimName
        APIM_ID                    = $Context.ApimId
        GATEWAY_URL                = $Context.GatewayUrl
        GATEWAY_HOST               = $Context.GatewayHost
        CLASSIC_GATEWAY            = $Context.ClassicApimName
        KEYVAULT                   = $Context.KeyVaultName
        KEYVAULT_ID                = $Context.KeyVaultId
        KEYVAULT_URI               = $Context.KeyVaultUri
        PRIMARY_BACKEND_HOST       = $Context.PrimaryBackendHost
        SECONDARY_BACKEND_HOST     = $Context.SecondaryBackendHost
        GATEWAY_IDENTITY_NAME      = $Context.GatewayIdentityName
        GATEWAY_IDENTITY_ID        = $Context.GatewayIdentityId
        GATEWAY_IDENTITY_CLIENT_ID = $Context.GatewayIdentityClientId
        ALERT_IDENTITY_ID          = $Context.AlertIdentityId
        ALERT_IDENTITY_NAME        = $Context.AlertIdentityName
        ECHO_AUDIENCE              = $Context.EchoAudience
        WORKSPACE_WEST             = $Context.WorkspaceName
        WORKSPACE_WEST_ID          = $Context.WorkspaceId
        WORKSPACE_EAST             = $Context.WorkspaceEastName
        WORKSPACE_EAST_ID          = $Context.WorkspaceEastId
        CUSTOM_DOMAIN              = $Context.CustomDomain
        LOADTEST_RESOURCE          = $Context.LoadTestResource
        LOADTEST_ID                = $Context.LoadTestId
        SYSTEM_TOPIC               = $Context.SystemTopicName
        CERT_NOTIFIER              = $Context.CertNotifierName
        ALERT_NOTIFIER             = $Context.AlertNotifierName
        LAB4_DRIVER                = $Context.Lab4Driver
        LAB5_DRIVER                = $Context.Lab5Driver
    }
}

function Expand-TokensInFolder {
    <#
    .SYNOPSIS
        Replaces placeholders in every text file under a folder. Returns the number of files changed.
    .DESCRIPTION
        PowerShell scripts are left alone: they read their values from the lab context at run time.
        Placeholders that are filled in later by a script (for example a callback URL) stay as they are.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [hashtable] $Tokens
    )
    $textTypes = @('.kql', '.json', '.xml', '.bicep', '.bicepparam', '.http', '.md', '.yaml', '.txt')
    $encoding = [System.Text.UTF8Encoding]::new($false)
    $changed = 0
    foreach ($file in Get-ChildItem -LiteralPath $Path -Recurse -File) {
        if ($textTypes -notcontains $file.Extension.ToLowerInvariant()) {
            continue
        }
        $text = Get-Content -Raw -LiteralPath $file.FullName
        if ([string]::IsNullOrEmpty($text)) {
            continue
        }
        $updated = Expand-Tokens -Text $text -Tokens $Tokens -AllowUnresolved
        if ($updated -cne $text) {
            [System.IO.File]::WriteAllText($file.FullName, $updated, $encoding)
            $changed++
        }
    }
    return $changed
}

function Test-PodDriver {
    <#
    .SYNOPSIS
        Guards a pod-level step. Returns $true when the seat is the pod driver for the lab (or -Force is used).
    .DESCRIPTION
        Each pod shares one gateway. Steps that change the gateway itself (custom domain, autoscale,
        load test) are run once per pod by the driver. Everyone else verifies the result.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] $Context,
        [Parameter(Mandatory)] [ValidateSet(4, 5)] [int] $Lab,
        [switch] $Force
    )
    $driver = [string]$Context.Lab4Driver
    if ($Lab -eq 5) {
        $driver = [string]$Context.Lab5Driver
    }
    if ($Force -or $driver -eq [string]$Context.Seat) {
        return $true
    }
    Write-Problem ("This is a pod-level step. The driver for pod {0} in Lab {1} is seat {2}; your seat is {3}." -f $Context.Pod, $Lab, $driver, $Context.Seat)
    Write-Info 'Nothing was changed. Verify the result with the commands in the lab instead, or add -Force if your instructor asks you to take over.'
    return $false
}

function Get-LogicAppCallbackUrl {
    <#
    .SYNOPSIS
        Returns the callback URL of a Consumption Logic App's HTTP Request trigger.
    .DESCRIPTION
        The URL contains a signature. Treat it like a secret: keep it out of source control and screenshots.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $ResourceId,
        [string] $TriggerName = 'manual'
    )
    $url = '{0}{1}/triggers/{2}/listCallbackUrl?api-version=2019-05-01' -f $script:ArmBase, $ResourceId, $TriggerName
    $result = Invoke-ArmRequest -Method post -Url $url
    if ($null -eq $result -or [string]::IsNullOrWhiteSpace([string]$result.value)) {
        throw ("No callback URL was returned for {0}. Check that the Logic App exists and has a Request trigger named '{1}'." -f $ResourceId, $TriggerName)
    }
    return [string]$result.value
}

function Get-GatewayMetric {
    <#
    .SYNOPSIS
        Reads a platform metric for a resource and returns one row per minute.
    .EXAMPLE
        Get-GatewayMetric -ResourceId $Lab.ApimId -Metric CpuPercent_Gateway -Minutes 30
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $ResourceId,
        [string] $Metric = 'CpuPercent_Gateway',
        [ValidateRange(5, 1440)] [int] $Minutes = 30,
        [ValidateSet('Average', 'Maximum', 'Total')] [string] $Aggregation = 'Average'
    )
    $result = Invoke-AzJson @(
        'monitor', 'metrics', 'list', '--resource', $ResourceId, '--metric', $Metric,
        '--interval', 'PT1M', '--aggregation', $Aggregation, '--offset', ('{0}m' -f $Minutes)
    )
    $rows = @()
    if ($null -eq $result -or $null -eq $result.value) {
        return $rows
    }
    $property = $Aggregation.ToLowerInvariant()
    foreach ($metricItem in @($result.value)) {
        foreach ($series in @($metricItem.timeseries)) {
            foreach ($point in @($series.data)) {
                if ($null -eq $point) {
                    continue
                }
                $value = $point.$property
                if ($null -eq $value) {
                    continue
                }
                $rows += [pscustomobject]@{
                    Time  = ([datetime]$point.timeStamp).ToUniversalTime()
                    Value = [math]::Round([double]$value, 1)
                }
            }
        }
    }
    return $rows
}

function Get-SeatFromFolder {
    <#
    .SYNOPSIS
        Returns the seat that a personalized lab folder belongs to (my-labs-s07 gives s07), or an empty string.
    .DESCRIPTION
        Looks at the folder itself and at every folder above it. Learner scripts use it so that the
        seat does not have to be typed again inside a personalized copy of the labs.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path)
    $current = $Path
    while (-not [string]::IsNullOrEmpty($current)) {
        $leaf = Split-Path -Path $current -Leaf
        if ($leaf -match '^my-labs-(s[0-9]{2})$') {
            return $Matches[1].ToLowerInvariant()
        }
        $parent = Split-Path -Path $current -Parent
        if ($parent -eq $current) {
            break
        }
        $current = $parent
    }
    return ''
}

Export-ModuleMember -Function @(
    'Write-Step', 'Write-Info', 'Write-Good', 'Write-Problem',
    'Invoke-Az', 'Invoke-AzJson', 'Invoke-AzTsv', 'Test-AzResource', 'Test-AzCommand', 'Invoke-WithRetry', 'Assert-AzSession',
    'Expand-Tokens', 'New-KitTempFile', 'Invoke-ArmRequest', 'Wait-ArmResource',
    'Invoke-ApimManifest', 'Get-ApimSubscriptionKey', 'Invoke-ResourceGraphQuery', 'Invoke-LogQuery',
    'Invoke-GatewayRequest', 'Get-ServedCertificate', 'Get-ClassResourceGroups',
    'Save-ClassState', 'Get-RegionCode', 'Get-ClassPlan', 'Get-ResourceId', 'Get-PodContext',
    'Get-LogicAppCallbackUrl', 'Get-GatewayMetric', 'Test-PodDriver', 'Get-LabTokens', 'Expand-TokensInFolder',
    'Get-SeatFromFolder'
)
