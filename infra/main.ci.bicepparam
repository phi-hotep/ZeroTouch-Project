// Parameters for CI (.github/workflows/infra.yml). Committed, because it holds no
// values: every tenant-specific value comes from an environment variable that the
// workflow fills from GitHub secrets and variables. Local deploys keep using the
// gitignored main.bicepparam (copied from main.sample.bicepparam).
//
//   ZT_CONFIG_JSON         secret    whole content of engine/config.json
//   ZT_CORS_ORIGINS        variable  JSON array, e.g. ["https://app.example.com"]
//   ZT_DEPLOYER_OBJECT_ID  variable  your Entra object id (keeps your vault access)
//   ZT_BUDGET_START_DATE   variable  first day of the month you first deployed, yyyy-MM-01
using 'main.bicep'

param ztConfigJson = readEnvironmentVariable('ZT_CONFIG_JSON')
param corsAllowedOrigins = json(readEnvironmentVariable('ZT_CORS_ORIGINS'))
param deployerPrincipalId = readEnvironmentVariable('ZT_DEPLOYER_OBJECT_ID')
param budgetStartDate = readEnvironmentVariable('ZT_BUDGET_START_DATE')
// Email key (Resend). True only while Zt-EmailApiKey is in the vault: an
// unresolved reference would make email fail instead of simulating.
param enableEmail = true
