// Copy to main.bicepparam (gitignored) and fill in. Nothing secret belongs here:
// the four Zt-* secrets go into Key Vault via scripts/Set-ZtKeyVaultSecrets.ps1.
using 'main.bicep'

// Engine config: one source of truth, read from your gitignored engine/config.json.
param ztConfigJson = loadTextContent('../engine/config.json')

// Browser origins of the Flutter web app (+ local dev if you use 'flutter run').
param corsAllowedOrigins = [
  'https://<your-web-app-domain>'
  'http://localhost:5000'
]

// Your Entra object id (az ad signed-in-user show --query id -o tsv), so you can seed
// the vault. Leave empty to assign 'Key Vault Secrets Officer' some other way.
param deployerPrincipalId = '<your-object-id>'

// Pin to the first day of the month you first deploy in. Don't change it afterwards.
param budgetStartDate = '2026-12-01'

// Flip to true once Zt-EmailApiKey (Resend) is in the vault.
param enableEmail = false
