#Requires -Version 7.2
# Lab 3 command sheet.
# Do NOT run this whole file. Select the lines for the step you are on and press F8 in VS Code,
# or paste them into your PowerShell 7 terminal.
throw 'Run one block at a time: select the lines and press F8.'

# ---------------------------------------------------------------------------
# Once per terminal: load your lab context (creates $Lab and the helper commands)
# ---------------------------------------------------------------------------
../common/Get-LabContext.ps1                 # reads your seat from the folder name my-labs-sNN
$api = '{0}/{1}/echo' -f $Lab.GatewayUrl, $Lab.Seat

# ---------------------------------------------------------------------------
# Task 1 - Backend resources with a managed identity
# ---------------------------------------------------------------------------
# Before: expect 401. The gateway sends no credentials to the backend yet.
Invoke-GatewayRequest -Url "$api/ok" -SubscriptionKey $Lab.SeatKey | Format-List 'Status', 'Region', 'Body'

# After you create the two backends and point the policy at the primary: expect 200.
Invoke-GatewayRequest -Url "$api/whoami" -SubscriptionKey $Lab.SeatKey | Select-Object -ExpandProperty Body
$Lab.GatewayIdentityClientId                 # compare with caller.appId in the response

# ---------------------------------------------------------------------------
# Tasks 2 and 3 - Pool: which region serves each of ten calls?
# ---------------------------------------------------------------------------
1..10 | ForEach-Object { (Invoke-GatewayRequest -Url "$api/ok" -SubscriptionKey $Lab.SeatKey).Region } | Group-Object -NoElement

# ---------------------------------------------------------------------------
# Task 4 - Circuit breaker and forced failover
# ---------------------------------------------------------------------------
1..12 | ForEach-Object {
    $r = Invoke-GatewayRequest -Url "$api/fail" -SubscriptionKey $Lab.SeatKey
    '{0:HH:mm:ss}  status {1}  served by {2}' -f (Get-Date), $r.Status, $r.Region
}

# A healthy call while the circuit is open, and again 2 minutes later.
Invoke-GatewayRequest -Url "$api/ok" -SubscriptionKey $Lab.SeatKey | Format-List 'Status', 'Region'

# ---------------------------------------------------------------------------
# Task 5 - Session affinity
# ---------------------------------------------------------------------------
./solution/Set-PoolAffinity.ps1 -Seat $Lab.Seat

$headers = @{ 'Ocp-Apim-Subscription-Key' = $Lab.SeatKey }
$first = Invoke-WebRequest -Uri "$api/ok" -Headers $headers -SessionVariable session
$first.Headers['Set-Cookie']
$first.Headers['x-echo-region']

# 50 requests that replay the cookie: expect ONE region.
1..50 | ForEach-Object { (Invoke-WebRequest -Uri "$api/ok" -Headers $headers -WebSession $session).Headers['x-echo-region'] } | Group-Object -NoElement

# Control: 10 requests without the cookie: expect BOTH regions.
1..10 | ForEach-Object { (Invoke-GatewayRequest -Url "$api/ok" -SubscriptionKey $Lab.SeatKey).Region } | Group-Object -NoElement

# ---------------------------------------------------------------------------
# Task 6 - Read your backends through the management REST API
# ---------------------------------------------------------------------------
$token = az account get-access-token --resource https://management.azure.com --query accessToken --output tsv
$armHeaders = @{ Authorization = "Bearer $token" }
$url = 'https://management.azure.com{0}/backends?api-version=2024-05-01' -f $Lab.ApimId
$backends = Invoke-RestMethod -Method Get -Uri $url -Headers $armHeaders
$backends.value | Where-Object { $_.name -like ('{0}-*' -f $Lab.Seat) } | ConvertTo-Json -Depth 12

# ---------------------------------------------------------------------------
# Task 7 - Change the breaker through the REST API (token, ETag, If-Match)
# ---------------------------------------------------------------------------
./solution/Update-BreakerRule.ps1 -Seat $Lab.Seat -FailureCount 5

# ---------------------------------------------------------------------------
# Task 8 - Compliance check: flag plain-http backends
# ---------------------------------------------------------------------------
./solution/Find-InsecureBackends.ps1 -Seat $Lab.Seat

# ---------------------------------------------------------------------------
# Stretch - Bicep module for dev, test and prod
# ---------------------------------------------------------------------------
az deployment group create --resource-group $Lab.PodResourceGroup --template-file ./solution/stretch/main.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) primaryHost=$($Lab.PrimaryBackendHost) secondaryHost=$($Lab.SecondaryBackendHost)
