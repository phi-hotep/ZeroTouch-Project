// Log Analytics workspace + workspace-based Application Insights.
// Cost guardrail: the workspace has a hard daily ingestion cap. When the cap is hit,
// ingestion stops until the next UTC day (telemetry is lost, the app keeps running).

param location string
param workspaceName string
param appInsightsName string

@description('Daily ingestion cap in GB for the Log Analytics workspace.')
param dailyCapGb string

param tags object = {}

resource workspace 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: workspaceName
  location: location
  tags: tags
  properties: {
    sku: {
      name: 'PerGB2018'
    }
    retentionInDays: 30 // included free retention
    workspaceCapping: {
      dailyQuotaGb: json(dailyCapGb)
    }
  }
}

resource appInsights 'Microsoft.Insights/components@2020-02-02' = {
  name: appInsightsName
  location: location
  tags: tags
  kind: 'web'
  properties: {
    Application_Type: 'web'
    WorkspaceResourceId: workspace.id
    IngestionMode: 'LogAnalytics'
  }
}

output appInsightsConnectionString string = appInsights.properties.ConnectionString
output appInsightsName string = appInsights.name
output workspaceName string = workspace.name
