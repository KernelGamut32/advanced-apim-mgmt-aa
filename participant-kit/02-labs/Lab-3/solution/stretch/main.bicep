// Lab 3 stretch: deploy the backend-pool module once per environment.
// In a real estate each environment would be its own API Management instance and region pair.
// In the lab all three land on your pod gateway under different name prefixes.
//
// Deploy:
//   az deployment group create --resource-group $Lab.PodResourceGroup --template-file main.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) primaryHost=$($Lab.PrimaryBackendHost) secondaryHost=$($Lab.SecondaryBackendHost)
targetScope = 'resourceGroup'

@description('API Management instance name.')
param apimName string

@description('Seat prefix, for example s07.')
param seat string

@description('Host name of the echo Function App in the primary region.')
param primaryHost string

@description('Host name of the echo Function App in the secondary region.')
param secondaryHost string

// Region pairs per stage (environment). Prod prefers the primary region; test deliberately reverses the pair.
var stages = [
  {
    name: 'dev'
    primaryUrl: 'https://${primaryHost}/api/${seat}-dev'
    secondaryUrl: 'https://${secondaryHost}/api/${seat}-dev'
    failureCount: 5
  }
  {
    name: 'test'
    primaryUrl: 'https://${secondaryHost}/api/${seat}-test'
    secondaryUrl: 'https://${primaryHost}/api/${seat}-test'
    failureCount: 3
  }
  {
    name: 'prod'
    primaryUrl: 'https://${primaryHost}/api/${seat}-prod'
    secondaryUrl: 'https://${secondaryHost}/api/${seat}-prod'
    failureCount: 3
  }
]

module pools 'modules/backend-pool.bicep' = [for stage in stages: {
  name: 'pool-${seat}-${stage.name}'
  params: {
    apimName: apimName
    namePrefix: '${seat}-${stage.name}'
    primaryUrl: stage.primaryUrl
    secondaryUrl: stage.secondaryUrl
    failureCount: stage.failureCount
  }
}]

output poolNames array = [for (stage, index) in stages: pools[index].outputs.poolName]
