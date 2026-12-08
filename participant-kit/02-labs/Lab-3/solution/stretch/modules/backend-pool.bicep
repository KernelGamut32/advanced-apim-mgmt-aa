// Lab 3 stretch: a reusable module. One call creates a primary backend with a circuit breaker,
// a secondary backend and a priority pool. The caller supplies names and URLs, so the same
// module serves dev, test and prod with different region pairs.
targetScope = 'resourceGroup'

@description('API Management instance name.')
param apimName string

@description('Prefix for the three backend names, for example s07-dev.')
param namePrefix string

@description('Full URL of the primary backend.')
param primaryUrl string

@description('Full URL of the secondary backend.')
param secondaryUrl string

@description('Failures within the interval that trip the circuit breaker.')
param failureCount int = 3

@description('ISO 8601 duration during which failures are counted.')
param failureInterval string = 'PT1M'

@description('ISO 8601 duration the circuit stays open.')
param tripDuration string = 'PT2M'

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

resource primary 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: '${namePrefix}-primary'
  properties: {
    title: '${namePrefix} primary'
    url: primaryUrl
    protocol: 'http'
    circuitBreaker: {
      rules: [
        {
          name: 'tripOn5xx'
          failureCondition: {
            count: failureCount
            interval: failureInterval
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
          tripDuration: tripDuration
          acceptRetryAfter: false
        }
      ]
    }
  }
}

resource secondary 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: '${namePrefix}-secondary'
  properties: {
    title: '${namePrefix} secondary'
    url: secondaryUrl
    protocol: 'http'
  }
}

resource pool 'Microsoft.ApiManagement/service/backends@2024-05-01' = {
  parent: apim
  name: '${namePrefix}-pool'
  properties: {
    title: '${namePrefix} pool'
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

output poolName string = pool.name
