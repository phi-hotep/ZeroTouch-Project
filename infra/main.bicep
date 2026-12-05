// ZeroTouch v2: full Azure footprint for one environment, deployed into one resource group.
//
//   az group create -n <rg> -l <location>
//   az deployment group create -g <rg> -f infra/main.bicep -p infra/main.bicepparam
//
// Tenant-specific values come only from parameters (see main.sample.bicepparam).
// Secrets are never parameters here: see scripts/Set-ZtKeyVaultSecrets.ps1.

targetScope = 'resourceGroup'

// ── General ──────────────────────────────────────────────────────────────────────
param location string = resourceGroup().location

@description('Short prefix for resource names.')
@maxLength(6)
param namePrefix string = 'zt'

@description('Suffix that makes the globally unique names (function, storage, key vault) unique. Defaults to a hash of the resource group id.')
param uniqueSuffix string = uniqueString(resourceGroup().id)

param tags object = {
  app: 'zerotouch'
  managedBy: 'bicep'
}

// ── Function App ─────────────────────────────────────────────────────────────────
@description('PowerShell runtime on Flex Consumption. 7.4 reached end of support on 2026-11-10.')
param powerShellVersion string = '7.6'

@description('Upper bound on scale-out. Kept low: this is a low-traffic admin tool, and the cap bounds worst-case cost.')
@minValue(1)
param maximumInstanceCount int = 2

@allowed([ 512, 2048, 4096 ])
param instanceMemoryMB int = 2048

@description('Browser origins allowed to call the Function (the Flutter web app, local dev).')
param corsAllowedOrigins array = []

@description('Engine config (the content of engine/config.json) as a JSON string. Delivered to the Function as the ZT_CONFIG_JSON App Setting.')
param ztConfigJson string

@description('Set true only after Zt-EmailApiKey (Resend) exists in the vault.')
param enableEmail bool = false

// ── Key Vault ────────────────────────────────────────────────────────────────────
@description('Optional: object id of the person/pipeline that seeds secrets. Gets Key Vault Secrets Officer.')
param deployerPrincipalId string = ''

@allowed([ 'User', 'ServicePrincipal', 'Group' ])
param deployerPrincipalType string = 'User'

// ── Monitoring / cost ────────────────────────────────────────────────────────────
@description('Log Analytics daily ingestion cap in GB (string, so decimals work), e.g. "0.1".')
param dailyCapGb string = '0.1'

@description('Monthly budget amount in the billing currency.')
param budgetAmount int = 5

@description('Budget start: first day of a month (yyyy-MM-dd). Pin it in the .bicepparam.')
param budgetStartDate string = utcNow('yyyy-MM-01')

param budgetContactEmails array = []
param budgetContactRoles array = [ 'Owner' ]

// ── Names ────────────────────────────────────────────────────────────────────────
var functionAppName = 'func-${namePrefix}-${uniqueSuffix}'
var planName = 'plan-${namePrefix}-${uniqueSuffix}'
var storageAccountName = take(toLower('st${namePrefix}${uniqueSuffix}'), 24)
var keyVaultName = take('kv-${namePrefix}-${uniqueSuffix}', 24)
var workspaceName = 'log-${namePrefix}-${uniqueSuffix}'
var appInsightsName = 'appi-${namePrefix}-${uniqueSuffix}'
var deploymentContainerName = 'app-package'

// ── Modules ──────────────────────────────────────────────────────────────────────
module storage 'modules/storage.bicep' = {
  name: 'storage'
  params: {
    location: location
    storageAccountName: storageAccountName
    deploymentContainerName: deploymentContainerName
    tags: tags
  }
}

module monitoring 'modules/monitoring.bicep' = {
  name: 'monitoring'
  params: {
    location: location
    workspaceName: workspaceName
    appInsightsName: appInsightsName
    dailyCapGb: dailyCapGb
    tags: tags
  }
}

module functionApp 'modules/functionapp.bicep' = {
  name: 'functionapp'
  params: {
    location: location
    functionAppName: functionAppName
    planName: planName
    storageAccountName: storage.outputs.storageAccountName
    deploymentContainerName: deploymentContainerName
    appInsightsConnectionString: monitoring.outputs.appInsightsConnectionString
    keyVaultName: keyVaultName
    powerShellVersion: powerShellVersion
    maximumInstanceCount: maximumInstanceCount
    instanceMemoryMB: instanceMemoryMB
    corsAllowedOrigins: corsAllowedOrigins
    ztConfigJson: ztConfigJson
    enableEmail: enableEmail
    tags: tags
  }
}

module keyVault 'modules/keyvault.bicep' = {
  name: 'keyvault'
  params: {
    location: location
    keyVaultName: keyVaultName
    functionPrincipalId: functionApp.outputs.principalId
    deployerPrincipalId: deployerPrincipalId
    deployerPrincipalType: deployerPrincipalType
    tags: tags
  }
}

module budget 'modules/budget.bicep' = {
  name: 'budget'
  params: {
    budgetName: 'budget-${namePrefix}-${uniqueSuffix}'
    amount: budgetAmount
    startDate: budgetStartDate
    contactEmails: budgetContactEmails
    contactRoles: budgetContactRoles
  }
}

// ── Outputs ──────────────────────────────────────────────────────────────────────
output functionAppName string = functionApp.outputs.functionAppName
output functionBaseUrl string = 'https://${functionApp.outputs.defaultHostName}/api/LifecycleHttp'
output keyVaultName string = keyVault.outputs.keyVaultName
output storageAccountName string = storage.outputs.storageAccountName
output appInsightsName string = monitoring.outputs.appInsightsName
