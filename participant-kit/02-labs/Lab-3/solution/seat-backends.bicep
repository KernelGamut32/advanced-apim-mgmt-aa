// Lab 3 solution as infrastructure as code:
// two Backend resources, a circuit breaker on the primary and a priority pool for one seat.
//
// Deploy (from a terminal where $Lab is loaded):
//   az deployment group create --resource-group $Lab.PodResourceGroup --template-file seat-backends.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) primaryHost=$($Lab.PrimaryBackendHost) secondaryHost=$($Lab.SecondaryBackendHost)
//
// Note: Bicep may warn that url and protocol are missing on the pool. A pool has no URL of its own;
// the warning comes from the published type definitions and does not stop the deployment.
targetScope = 'resourceGroup'

@description('Name of the pod API Management instance.')
param apimName string

@description('Seat prefix, for example s07.')
param seat string

@description('Host name of the primary (same region) echo Function App.')
param primaryHost string

@description('Host name of the secondary (other region) echo Function App.')
param secondaryHost string

@description('Failures within one minute that trip the circuit breaker.')
@minValue(1)
param failureCount int = 3

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

resource primary 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: '${seat}-echo-primary'
  properties: {
    title: '${seat} echo primary'
    description: 'Lab 3 primary echo backend.'
    url: 'https://${primaryHost}/api/${seat}'
    protocol: 'http'
    circuitBreaker: {
      rules: [
        {
          name: '${seat}Breaker'
          failureCondition: {
            count: failureCount
            interval: 'PT1M'
            statusCodeRanges: [
              {
                min: 500
                max: 599
              }
            ]
            errorReasons: [
              'Server errors'
            ]
          }
          tripDuration: 'PT2M'
          acceptRetryAfter: false
        }
      ]
    }
  }
}

resource secondary 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: '${seat}-echo-secondary'
  properties: {
    title: '${seat} echo secondary'
    description: 'Lab 3 secondary echo backend.'
    url: 'https://${secondaryHost}/api/${seat}'
    protocol: 'http'
  }
}

resource pool 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: '${seat}-echo-pool'
  properties: {
    title: '${seat} echo pool'
    description: 'Priority pool: primary first; secondary when the primary circuit is open.'
    type: 'Pool'
    pool: {
      services: [
        {
          id: primary.id
          priority: 1
        }
        {
          id: secondary.id
          priority: 2
        }
      ]
    }
  }
}

output poolId string = pool.id
