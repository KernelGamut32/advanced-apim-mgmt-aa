// Lab 5 task 9 - Reference solution for the GitHub Copilot exercise.
// A metric alert on an existing API Management instance: average backend duration above a threshold.
//
// Check, preview and deploy (from a terminal where $Lab is loaded):
//   az bicep build --file ./solution/alert-backend-latency.bicep --stdout
//   az deployment group what-if --resource-group $Lab.PodResourceGroup --template-file ./solution/alert-backend-latency.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) actionGroupId=$sev3
//   az deployment group create  --resource-group $Lab.PodResourceGroup --template-file ./solution/alert-backend-latency.bicep --parameters apimName=$($Lab.ApimName) seat=$($Lab.Seat) actionGroupId=$sev3
targetScope = 'resourceGroup'

@description('Name of the existing API Management instance to monitor.')
param apimName string

@description('Seat prefix used in the alert rule name, for example s07.')
param seat string

@description('Resource ID of the action group to notify.')
param actionGroupId string

@description('Average backend duration in milliseconds that triggers the alert.')
@minValue(100)
param thresholdMs int = 2000

resource apim 'Microsoft.ApiManagement/service@2024-05-01' existing = {
  name: apimName
}

resource latencyAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = {
  name: '${seat}-backend-latency'
  location: 'global'
  properties: {
    description: 'Average backend duration is above ${thresholdMs} ms over 15 minutes.'
    severity: 2
    enabled: true
    scopes: [
      apim.id
    ]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'backendDuration'
          criterionType: 'StaticThresholdCriterion'
          metricNamespace: 'Microsoft.ApiManagement/service'
          metricName: 'BackendDuration'
          operator: 'GreaterThan'
          threshold: thresholdMs
          timeAggregation: 'Average'
        }
      ]
    }
    autoMitigate: true
    actions: [
      {
        actionGroupId: actionGroupId
      }
    ]
  }
}

output alertRuleId string = latencyAlert.id
