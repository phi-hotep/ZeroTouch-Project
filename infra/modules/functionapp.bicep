// Flex Consumption (FC1, Linux) Function App running PowerShell.
//
//  - Always-ready instances: none (scale to zero, nothing billed while idle).
//  - Identity: system-assigned. Used for host storage, the deployment container and
//    Key Vault references. No storage keys or connection strings anywhere.
//  - Secrets: Zt_* App Settings are Key Vault references. They surface as ordinary env
//    vars, so the engine's Get-ZtSecret (vault -> Zt_* env var) works unchanged.
//  - Config: the engine config arrives whole in ZT_CONFIG_JSON (read by Get-ZtConfig).
//  - Flex rejects FUNCTIONS_WORKER_RUNTIME / FUNCTIONS_EXTENSION_VERSION app settings;
//    the runtime is declared in functionAppConfig.runtime instead.
//  - Flex has no managed dependencies: Graph modules ship inside the package
//    (azure-function/Modules, populated by scripts/Copy-Engine.ps1).

param location string
param functionAppName string
param planName string
param storageAccountName string
param deploymentContainerName string
param appInsightsConnectionString string
param keyVaultName string

@description('PowerShell runtime version on Flex Consumption. Check: az functionapp list-flexconsumption-runtimes --location <loc> --runtime powershell')
param powerShellVersion string

@minValue(1)
param maximumInstanceCount int

@allowed([ 512, 2048, 4096 ])
param instanceMemoryMB int

param corsAllowedOrigins array

@description('Engine config as a JSON string (re-serialized compactly into ZT_CONFIG_JSON).')
param ztConfigJson string

@description('Only add the Zt_SendGridKey reference when the secret exists in the vault. An unresolved reference would reach the engine as a literal "@Microsoft.KeyVault(...)" string instead of "absent", and email would fail instead of simulating.')
param enableSendGrid bool

param tags object = {}

var storageBlobDataOwnerRoleId = 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b'
var storageQueueDataContributorRoleId = '974c5e8b-45b9-4653-ba55-5f855dd0fb88'
var storageTableDataContributorRoleId = '0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3'

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: storageAccountName
}

resource plan 'Microsoft.Web/serverfarms@2024-04-01' = {
  name: planName
  location: location
  tags: tags
  kind: 'functionapp'
  sku: {
    tier: 'FlexConsumption'
    name: 'FC1'
  }
  properties: {
    reserved: true // Linux
  }
}

var kvRef = 'VaultName=${keyVaultName};SecretName='

var baseSettings = {
  AzureWebJobsStorage__accountName: storageAccountName
  APPLICATIONINSIGHTS_CONNECTION_STRING: appInsightsConnectionString
  ZT_CONFIG_JSON: string(json(ztConfigJson))
  Zt_TenantId: '@Microsoft.KeyVault(${kvRef}Zt-TenantId)'
  Zt_ClientId: '@Microsoft.KeyVault(${kvRef}Zt-ClientId)'
  Zt_ClientSecret: '@Microsoft.KeyVault(${kvRef}Zt-ClientSecret)'
}

var sendGridSettings = enableSendGrid
  ? {
      Zt_SendGridKey: '@Microsoft.KeyVault(${kvRef}Zt-SendGridKey)'
    }
  : {}

resource functionApp 'Microsoft.Web/sites@2024-04-01' = {
  name: functionAppName
  location: location
  tags: tags
  kind: 'functionapp,linux'
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    serverFarmId: plan.id
    httpsOnly: true
    siteConfig: {
      minTlsVersion: '1.2'
      ftpsState: 'Disabled'
      cors: {
        allowedOrigins: corsAllowedOrigins
        supportCredentials: false
      }
    }
    functionAppConfig: {
      deployment: {
        storage: {
          type: 'blobContainer'
          value: '${storage.properties.primaryEndpoints.blob}${deploymentContainerName}'
          authentication: {
            type: 'SystemAssignedIdentity'
          }
        }
      }
      scaleAndConcurrency: {
        maximumInstanceCount: maximumInstanceCount
        instanceMemoryMB: instanceMemoryMB
        // no alwaysReady block = zero always-ready instances
      }
      runtime: {
        name: 'powershell'
        version: powerShellVersion
      }
    }
  }

  resource appSettings 'config' = {
    name: 'appsettings'
    properties: union(baseSettings, sendGridSettings)
  }
}

// Host storage + deployment container access for the app's identity.
var storageRoles = [
  storageBlobDataOwnerRoleId
  storageQueueDataContributorRoleId
  storageTableDataContributorRoleId
]

resource storageRoleAssignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for roleId in storageRoles: {
    name: guid(storage.id, functionApp.id, roleId)
    scope: storage
    properties: {
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleId)
      principalId: functionApp.identity.principalId
      principalType: 'ServicePrincipal'
    }
  }
]

output functionAppName string = functionApp.name
output defaultHostName string = functionApp.properties.defaultHostName
output principalId string = functionApp.identity.principalId
