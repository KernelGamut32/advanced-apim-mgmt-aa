#Requires -Version 7.2
<#
.SYNOPSIS
    Checks that your workstation is ready for the labs. Run it before Day 1 and again if anything misbehaves.

.DESCRIPTION
    Checks PowerShell, the Azure CLI and its extensions, Bicep, your sign-in, and (with -Seat) that your lab
    environment is visible. It changes nothing except installing missing Azure CLI extensions when you add -Fix.

.EXAMPLE
    ./common/Test-Workstation.ps1
.EXAMPLE
    ./common/Test-Workstation.ps1 -Seat s07 -Fix
#>
[CmdletBinding()]
param(
    [ValidatePattern('^[sS][0-9]{2}$')] [string] $Seat,
    [switch] $Fix
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path -Path $PSScriptRoot -ChildPath 'ClassKit.psm1') -Force

$script:failures = 0
function Add-Result {
    param([bool] $Ok, [string] $Message, [string] $HowToFix = '')
    if ($Ok) {
        Write-Good $Message
    }
    else {
        $script:failures++
        Write-Problem $Message
        if (-not [string]::IsNullOrWhiteSpace($HowToFix)) {
            Write-Info ("fix: {0}" -f $HowToFix)
        }
    }
}

Write-Step 'PowerShell'
Add-Result -Ok ($PSVersionTable.PSVersion -ge [version]'7.2') -Message ("PowerShell {0}" -f $PSVersionTable.PSVersion) -HowToFix 'Install PowerShell 7.4 or later: https://aka.ms/powershell'

Write-Step 'Azure CLI'
$azCommand = Get-Command -Name 'az' -ErrorAction SilentlyContinue
Add-Result -Ok ($null -ne $azCommand) -Message 'Azure CLI is installed' -HowToFix 'Install the Azure CLI: https://aka.ms/installazurecli'
if ($null -ne $azCommand) {
    $versionInfo = Invoke-AzJson @('version')
    $cliVersion = [string]$versionInfo.'azure-cli'
    Add-Result -Ok ([version]$cliVersion -ge [version]'2.90.0') -Message ("Azure CLI {0} (2.90.0 or later is needed)" -f $cliVersion) -HowToFix 'Run: az upgrade'

    $installed = @()
    if ($null -ne $versionInfo.extensions) {
        $installed = @($versionInfo.extensions.PSObject.Properties | ForEach-Object { $_.Name })
    }
    foreach ($extension in @('load')) {
        $present = $installed -contains $extension
        if (-not $present -and $Fix) {
            Invoke-Az @('extension', 'add', '--name', $extension, '--output', 'none') -AllowFailure
            $present = Test-AzCommand @('extension', 'show', '--name', $extension)
        }
        Add-Result -Ok $present -Message ("Azure CLI extension '{0}'" -f $extension) -HowToFix ("Run: az extension add --name {0}   (or rerun this script with -Fix)" -f $extension)
    }

    $bicepOk = Test-AzCommand @('bicep', 'version')
    if (-not $bicepOk -and $Fix) {
        Invoke-Az @('bicep', 'install') -AllowFailure
        $bicepOk = Test-AzCommand @('bicep', 'version')
    }
    Add-Result -Ok $bicepOk -Message 'Bicep CLI (needed for the Lab 3 stretch goal and Lab 5 task 9)' -HowToFix 'Run: az bicep install   (or rerun this script with -Fix)'

    Write-Step 'Sign-in'
    $account = Invoke-AzJson @('account', 'show') -AllowFailure
    Add-Result -Ok ($null -ne $account) -Message 'Signed in to Azure' -HowToFix 'Run: az login   then: az account set --subscription <training subscription>'
    if ($null -ne $account) {
        Write-Info ("account: {0}   subscription: {1}" -f $account.user.name, $account.name)
        if (-not [string]::IsNullOrWhiteSpace($Seat)) {
            Write-Step ("Lab environment for seat {0}" -f $Seat.ToLowerInvariant())
            try {
                $context = Get-PodContext -Seat $Seat
                Add-Result -Ok $true -Message ("pod {0}: gateway {1}" -f $context.Pod, $context.ApimName)
                Add-Result -Ok (-not [string]::IsNullOrWhiteSpace($context.SeatKey)) -Message 'your subscription key is readable' -HowToFix 'Tell the instructor: Deploy-ClassEnvironment.ps1 -Phase Seats'
                $probe = Invoke-GatewayRequest -Url ('{0}/{1}/echo/ok' -f $context.GatewayUrl, $context.Seat)
                Add-Result -Ok ($probe.Status -gt 0) -Message ("the gateway answers over HTTPS (status {0}; 401 without a key is expected)" -f $probe.Status) -HowToFix 'Check your network: outbound HTTPS to *.azure-api.net must be allowed'
            }
            catch {
                Add-Result -Ok $false -Message ("lab environment not reachable: {0}" -f $_.Exception.Message) -HowToFix 'Check the subscription with az account show, then ask the instructor to rerun Set-SeatAccess.ps1'
            }
        }
    }
}

Write-Step 'Editors (information only)'
$code = Get-Command -Name 'code' -ErrorAction SilentlyContinue
if ($null -ne $code) {
    Write-Good 'Visual Studio Code is on the path. Lab 5 task 9 also needs the GitHub Copilot and Bicep extensions, signed in.'
}
else {
    Write-Info 'Visual Studio Code was not found on the path. Lab 5 task 9 needs it, with the GitHub Copilot and Bicep extensions.'
}

Write-Step 'Result'
if ($script:failures -eq 0) {
    Write-Good 'Your workstation is ready.'
}
else {
    Write-Problem ("{0} item(s) need attention. Fix them and run this script again." -f $script:failures)
    exit 1
}
