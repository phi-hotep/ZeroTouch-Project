# ZeroTouch — Deployment Runbook

Step-by-step, command-by-command, from an empty machine to a working production
deployment. Assumes the Microsoft / Azure environment is new to you, so each
cloud step is explicit.

Commands use PowerShell line continuation (backtick `` ` ``). On bash, replace
the trailing backtick with a backslash (`\`).

| Phase | Goal |
|---|---|
| 0 — Prerequisites | Install and verify the five tools |
| 1 — Entra ID | App identity, permissions, groups, a license SKU |
| 2 — Local engine | Prove the engine talks to Graph |
| 3 — Function local | Run the engine inside the Functions host locally |
| 4 — Deploy | Publish the Function to Azure |
| 5 — Flutter | Connect the web form through CORS |
| 6 — Email (Resend) | Send the welcome email and reports |
| 7 — Host (optional) | Publish the Flutter web build |
| 8 — CI/CD | Merging to `master` deploys infra, API and web (GitHub Actions) |

---

## Phase 0 — Prerequisites

Install and verify:

```powershell
pwsh --version       # PowerShell 7+ (distinct from Windows PowerShell 5.1)
az --version         # Azure CLI
func --version       # Azure Functions Core Tools v4
node --version       # Node.js 20+
flutter --version    # Flutter SDK
```

Windows: install Azure CLI and Core Tools with `winget`. macOS: `brew install
azure-cli azure-functions-core-tools@4`.

**Checkpoint:** every command prints a version, no "command not found".

---

## Phase 1 — Entra ID setup

In a browser at **entra.microsoft.com** (Identity → Applications → App
registrations):

1. **New registration** → name `ZeroTouch-Onboarding`, single tenant, no
   redirect URI. Copy the **Application (client) ID** and **Directory (tenant)
   ID**.
2. **Certificates & secrets** → New client secret → copy the **VALUE
   immediately** (shown once).
3. **API permissions** → Add → Microsoft Graph → **Application permissions** →
   add `User.ReadWrite.All`, `Group.ReadWrite.All`, `Organization.Read.All`.
4. **Grant admin consent** → all three must show "Granted".
5. **Identity → Groups** → create Security groups (e.g. Engineering, Sales,
   Finance). Copy each **Object ID**.
6. Optional: a license SKU to assign. Without one, every license stage logs
   `SIMULATING` and the rest of the pipeline runs normally, so you can skip
   this step. The free Power Apps Developer Plan (`POWERAPPS_DEV`, accepted at
   **make.powerapps.com** with a native tenant admin account) used to provide
   one, but it is not reliably available: on the author's tenant it could not
   be re-activated once the default environment had been re-created.

**Checkpoint:** you have tenant ID, client ID, client secret, three consented
permissions and group object IDs (plus a SKU, if you have one).

> Admin consent needs the Global Administrator role. If permissions still fail
> after consent, wait 5–15 min for propagation.

---

## Phase 2 — Local engine test

Prove the engine works against Graph from your machine before any cloud work.

```powershell
# 1. Install the targeted Graph submodules + secret vault modules
Install-Module Microsoft.Graph.Authentication, Microsoft.Graph.Users, `
  Microsoft.Graph.Users.Actions, Microsoft.Graph.Groups, `
  Microsoft.Graph.Identity.DirectoryManagement -Scope CurrentUser
Install-Module Microsoft.PowerShell.SecretManagement, `
  Microsoft.PowerShell.SecretStore -Scope CurrentUser

cd engine

# 2. Store secrets (prompts for tenant/client/secret and the optional Resend key)
./Setup-Secrets.ps1

# 3. Fill in config.json
Copy-Item config.sample.json config.json
#   set upnDomain, defaultGroupIds, senderEmail, replyToEmail, and 'departments'
#   (per department: your group object ids, licenseSkus such as POWERAPPS_DEV)

# 4. Run one Joiner
./Invoke-Lifecycle.ps1 -Action Joiner -FirstName Ada -LastName Byron `
  -Department Engineering -JobTitle Developer -PersonalEmail ada@example.com
```

**Checkpoint:** logs show "Created user", a license assigned (or SIMULATING),
groups added. Re-run → "already exists / already a member" (idempotency). A
Leaver **without** `-Execute` is a dry run and changes nothing.

---

## Phase 3 — Run the Function locally

```powershell
# 1. Copy the engine + your config into the Function's shared/ folder
./scripts/Copy-Engine.ps1

# 2. Local secrets
cd azure-function
Copy-Item local.settings.sample.json local.settings.json
#   fill in Zt_TenantId, Zt_ClientId, Zt_ClientSecret, Zt_EmailApiKey (blank = simulate)

# 3. Start the host
func start

# 4. In another terminal — smoke test all three actions
./scripts/Test-Endpoint.ps1 -BaseUrl http://localhost:7071/api/LifecycleHttp
```

**Checkpoint:** each action returns a structured JSON body. The first call is
slow (cold start while Graph modules load); that's expected.

---

## Phase 4 — Deploy to Azure (Bicep)

All infrastructure is declared in `infra/` (Bicep) and lands in one resource
group:

| Resource | Notes |
|---|---|
| Function App + plan | **Flex Consumption** (FC1, Linux), PowerShell 7.6, 0 always-ready instances, max 2 instances, HTTPS only, system-assigned managed identity |
| Storage account | Host storage + deployment package container. Shared-key access **disabled**; the Function reaches it with its identity |
| Key Vault | RBAC mode. Holds `Zt-TenantId`, `Zt-ClientId`, `Zt-ClientSecret`, `Zt-EmailApiKey` |
| Log Analytics + App Insights | Daily ingestion cap (0.1 GB), 30-day retention |
| Budget | CA$5/month on the resource group, alerts at 50% and 100% to Owners |

How settings reach the engine (no engine code knows it's in Azure):

- **Secrets:** the `Zt_*` App Settings are Key Vault references
  (`@Microsoft.KeyVault(...)`). They surface as ordinary env vars, so
  `Get-ZtSecret` resolves them exactly as before.
- **Config:** the whole of `engine/config.json` is delivered as the
  `ZT_CONFIG_JSON` App Setting (Bicep parameter `ztConfigJson`), read first by
  `Get-ZtConfig`. `shared/config.json` is excluded from the package by
  `.funcignore`.
- **Graph modules:** Flex has no managed dependencies, so `Copy-Engine.ps1`
  bundles pinned Graph submodules into `azure-function/Modules/`.

### 4.1 Parameters (once)

```powershell
Copy-Item infra/main.sample.bicepparam infra/main.bicepparam   # gitignored
#   corsAllowedOrigins   your web app origin(s)
#   deployerPrincipalId  az ad signed-in-user show --query id -o tsv
#   budgetStartDate      first day of the current month, then never change it
```

`ztConfigJson` is read from `engine/config.json`, so fill that in first
(Phase 2).

### 4.2 Infrastructure

```powershell
az login
az provider register -n Microsoft.KeyVault --wait      # once per subscription
az group create -n rg-zerotouch-v2 -l canadacentral
az deployment group what-if -g rg-zerotouch-v2 -f infra/main.bicep -p infra/main.bicepparam
az deployment group create  -g rg-zerotouch-v2 -n zt-infra -f infra/main.bicep -p infra/main.bicepparam
```

Note the outputs (`functionAppName`, `keyVaultName`, `functionBaseUrl`).
Re-running the same command is safe: Bicep converges, it doesn't duplicate.

### 4.3 Secrets (once, and on rotation)

Secrets never go through Bicep or CI. Copy them from your local SecretStore
vault (Phase 2) into Key Vault, then restart so the references re-resolve:

```powershell
./scripts/Set-ZtKeyVaultSecrets.ps1 -KeyVaultName <keyVaultName>
az functionapp restart -g rg-zerotouch-v2 -n <functionAppName>
```

If an email key was stored (`Zt-EmailApiKey`, Phase 6), set `enableEmail = true`
in `main.bicepparam` (CI: `infra/main.ci.bicepparam`) and re-run 4.2. Without
it, email simulates. Keep it `false` until the secret is in the vault: an
unresolved Key Vault reference reaches the engine as a literal string, and
email would then fail instead of simulating.

### 4.4 Code

```powershell
./scripts/Copy-Engine.ps1          # engine -> shared/, Graph modules -> Modules/
cd azure-function
func azure functionapp publish <functionAppName>
```

### 4.5 Test

Use the **host** `default` key (on Flex, the per-function key list is empty):

```powershell
$key = az functionapp keys list -g rg-zerotouch-v2 -n <functionAppName> `
  --query functionKeys.default -o tsv
./scripts/Test-Endpoint.ps1 -BaseUrl <functionBaseUrl> -FunctionKey $key `
  -TestDomain <yourtenant>.onmicrosoft.com
```

**Checkpoint:** the script prints PASS for all five cases and exits 0.

> **HTTP time limit.** `host.json` sets `functionTimeout` to 10 min, but an
> HTTP-triggered call is cut off by the Azure front end after **~230 s**
> regardless. Size any long-running synchronous work against 230 s.

---

## Phase 5 — Connect Flutter

CORS is declared in Bicep: add the Flutter origin (for example
`http://localhost:PORT`, with the port `flutter run` prints) to
`corsAllowedOrigins` in `infra/main.bicepparam` (CI: the `ZT_CORS_ORIGINS`
variable) and redeploy. A portal or `az functionapp cors add` change is undone by
the next infra deploy.

```powershell
cd flutter-intake
flutter pub get
flutter run -d chrome `
  --dart-define=FUNCTION_URL=https://<functionAppName>.azurewebsites.net/api/LifecycleHttp `
  --dart-define=FUNCTION_KEY=<function-key>
```

Submit a Joiner, a Mover, and a Leaver. Each returns a colour-coded SnackBar;
confirm the change in the Entra admin center.

**Checkpoint:** the full chain UI → Function → Graph works.

---

## Phase 6 — Email (Resend)

Every email (welcome, offboarding report, roster apply summary) goes through
one function, `Send-ZtEmail` in `ZeroTouch.Common.psm1`, which calls Resend's
REST API. Resend's free tier allows 3,000 emails a month, 100 a day, one domain.
Without a key, every email stage simulates (`Simulated = true`) and the rest of
the pipeline runs normally.

1. Create a Resend account. **Domains → Add domain**: use a subdomain you
   control (for example `zerotouch.example.com`), so the records don't touch
   the parent domain's own mail.
2. Add the DNS records Resend shows (DKIM `resend._domainkey`, plus the MX and
   SPF TXT records on `send.<subdomain>`; DMARC is optional) at your DNS host.
   They live on child names, so an existing CNAME on the subdomain itself (for
   example the web app) does not conflict. Wait for the domain to show
   **Verified**.
3. **API Keys → Create**: permission **Sending access**, restricted to that
   domain.
4. In `config.json`, set `senderEmail` to an address on the verified domain
   (for example `onboarding@zerotouch.example.com`), `replyToEmail` to a real
   inbox (the sending subdomain receives no mail, and the welcome email invites
   replies), and `offboarding.reportTo` to the inbox that gets reports.
   In CI, update the `ZT_CONFIG_JSON` secret with the new config.
5. Store the key locally (the vault asks for its password):

   ```powershell
   Set-Secret -Name Zt-EmailApiKey -Vault ZeroTouch -Secret (Read-Host 'Resend API key' -AsSecureString)
   ```

   (`engine/Setup-Secrets.ps1` asks for it too, along with the other three.)
6. Seed Key Vault and turn the reference on: run
   `scripts/Set-ZtKeyVaultSecrets.ps1` (4.3), set `enableEmail = true` and
   deploy the infra (4.2, or merge to `master`), then restart the Function App.
7. Submit a Joiner and check the personal-email inbox.

**Checkpoint:** the welcome email arrives from the verified domain with the UPN
and temporary password, and replying to it goes to `replyToEmail`. The Function
log shows `accepted by Resend` with the email id.

> **Daily cap.** 100 emails a day on the free tier. A 50-action roster apply plus
> its summary fits, but several test runs in one day can hit it; Resend then
> rejects the call and the stage returns the error without aborting the run.

---

## Phase 7 — Host the Flutter app (optional)

```powershell
flutter build web --release `
  --dart-define=FUNCTION_URL=https://<functionAppName>.azurewebsites.net/api/LifecycleHttp `
  --dart-define=FUNCTION_KEY=<function-key>
```

Deploy `build/web` to Cloudflare Pages, Firebase Hosting, Azure Static Web Apps,
or GitHub Pages. **After hosting, add your public URL to `corsAllowedOrigins`**
(see Phase 5) and redeploy the infra, or the browser will block the calls.

### Redeploy checklist (Cloudflare Pages, manual)

Normally you don't need this: once Phase 8 is set up, `web.yml` does all of it
on every merge (build, deploy, cache purge, verification). Keep it for a manual
deploy outside CI.

`FUNCTION_URL` / `FUNCTION_KEY` are compiled into `main.dart.js` at build time,
so every manual redeploy must repeat the `--dart-define` flags or the shipped JS ends up with an
empty Function URL and the form fails at submit time with
`Bad state: FUNCTION_URL is not set`. The steps, in order:

1. Rebuild **with both flags** (the step most easily forgotten):

   ```powershell
   cd flutter-intake
   flutter build web --release `
     --dart-define=FUNCTION_URL=https://<functionAppName>.azurewebsites.net/api/LifecycleHttp `
     --dart-define=FUNCTION_KEY=<function-key>
   ```

2. Verify the URL is actually baked in before deploying (returns a match if OK):

   ```powershell
   Select-String -Path build/web/main.dart.js -Pattern "azurewebsites.net" -SimpleMatch
   ```

3. Deploy to the **same production project** the custom domain points at:

   ```powershell
   wrangler pages deploy build\web --project-name=zerotouch
   ```

4. **Purge the Cloudflare cache** (Caching → Configuration → Purge Everything).
5. Verify in an **incognito window** (or a second browser) — a stale tab loaded
   before the fix keeps running the old JS from memory. If it still fails, confirm
   the deployed bytes are correct with
   `curl -s https://<your-domain>/main.dart.js | Select-String azurewebsites.net`
   and check DevTools → Application → Service Workers is empty for the origin.

---

## Phase 8: CI/CD (GitHub Actions)

Once this phase is done, a merged PR deploys everything with no portal clicks:

| Workflow | On a PR to `master` | On merge to `master` (or "Run workflow") | Runs when these change |
|---|---|---|---|
| `ci.yml` | Flutter analyze + test, PSScriptAnalyzer (required checks) | same | everything |
| `infra.yml` | Bicep lint + what-if (summary, values hidden) | Bicep lint + deploy | `infra/**` |
| `api.yml` | nothing | `Copy-Engine.ps1`, publish, smoke test | `engine/**`, `azure-function/**`, `scripts/Copy-Engine.ps1` |
| `web.yml` | nothing | build, Pages deploy, cache purge, verify | `flutter-intake/**` |

Each workflow also runs when its own file changes. `infra.yml` and `api.yml`
share a concurrency group, so two Azure deploys never overlap.

**Azure login is OIDC.** GitHub Actions gets a short-lived token from Entra ID
through a federated credential: there is no Azure password or client secret in
GitHub. The three ids below (client, tenant, subscription) are identifiers, not
credentials. They are stored as secrets only so they stay masked in this public
repo's logs.

### 8.1 Deploy identity (once)

Run in PowerShell, signed in with `az login --tenant <your upnDomain>`. Creating
the app registration writes to your Entra tenant.

```powershell
$rg   = 'rg-zerotouch-v2'
$repo = 'phi-hotep/ZeroTouch-Project'      # owner/name of your GitHub repo

# 1. App registration + service principal (no secret is ever created for it)
$appId = az ad app create --display-name 'gh-zerotouch-deploy' --query appId -o tsv
$spId  = az ad sp create --id $appId --query id -o tsv

# 2. Federated credentials: PRs (what-if) and the 'production' environment (deploys)
$creds = @(
  @{ name = 'gh-pull-request'; subject = "repo:${repo}:pull_request" }
  @{ name = 'gh-production';   subject = "repo:${repo}:environment:production" }
)
foreach ($c in $creds) {
  $file = Join-Path ([IO.Path]::GetTempPath()) "$($c.name).json"
  @{ name = $c.name; issuer = 'https://token.actions.githubusercontent.com'
     subject = $c.subject; audiences = @('api://AzureADTokenExchange') } |
    ConvertTo-Json | Set-Content $file
  az ad app federated-credential create --id $appId --parameters $file
}

# 3. Roles, scoped to the resource group only
$scope = az group show -n $rg --query id -o tsv
az role assignment create --assignee-object-id $spId --assignee-principal-type ServicePrincipal `
  --role Contributor --scope $scope

# Bicep creates role assignments (storage + Key Vault roles), which Contributor can't.
# Grant 'Role Based Access Control Administrator', constrained to exactly those 5 roles:
# Storage Blob Data Owner, Storage Queue Data Contributor, Storage Table Data Contributor,
# Key Vault Secrets User, Key Vault Secrets Officer.
$roles = 'b7e6dc6d-f1e8-4753-8033-0f276bb0955b, 974c5e8b-45b9-4653-ba55-5f855dd0fb88, 0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3, 4633458b-17de-408a-b874-0445c86b69e6, b86a8fe4-44ce-4948-aee5-eccb2c155cd7'
$condition = "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$roles})) AND ((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$roles}))"
az role assignment create --assignee-object-id $spId --assignee-principal-type ServicePrincipal `
  --role 'Role Based Access Control Administrator' --scope $scope `
  --condition $condition --condition-version 2.0

# 4. Values for the GitHub secrets (8.3)
"AZURE_CLIENT_ID       = $appId"
"AZURE_TENANT_ID       = $(az account show --query tenantId -o tsv)"
"AZURE_SUBSCRIPTION_ID = $(az account show --query id -o tsv)"
```

The identity can't touch anything outside `rg-zerotouch-v2`, and can't grant
itself or anyone else Owner.

### 8.2 GitHub environment `production` (once)

Repo **Settings > Environments > New environment** named `production`. Under
**Deployment branches and tags**, choose **Selected branches and tags** and add
`master`. All three deploy jobs run in this environment, and the Azure
federated credential trusts only this environment (plus PRs for what-if), so
a workflow on any other branch can't deploy.

### 8.3 Secrets and variables (once)

Repo **Settings > Secrets and variables > Actions**.

| Kind | Name | Value |
|---|---|---|
| Secret | `AZURE_CLIENT_ID` | from 8.1 |
| Secret | `AZURE_TENANT_ID` | from 8.1 |
| Secret | `AZURE_SUBSCRIPTION_ID` | from 8.1 |
| Secret | `ZT_CONFIG_JSON` | `engine/config.json` as one line (command below) |
| Secret | `FUNCTION_URL` | `https://<functionAppName>.azurewebsites.net/api/LifecycleHttp` |
| Secret | `FUNCTION_KEY` | host default key (Phase 4.5) |
| Secret | `CLOUDFLARE_API_TOKEN` | Pages deploy token (already exists) |
| Secret | `CLOUDFLARE_ACCOUNT_ID` | (already exists) |
| Secret | `CLOUDFLARE_ZONE_ID` | Cloudflare dashboard > your domain > Overview > API, **Zone ID** |
| Secret | `CLOUDFLARE_PURGE_TOKEN` | from 8.4 |
| Secret | `CF_ACCESS_CLIENT_ID` | Access service token id, from 8.7 (optional: only once the site is behind Access) |
| Secret | `CF_ACCESS_CLIENT_SECRET` | Access service token secret, from 8.7 |
| Variable | `AZURE_RESOURCE_GROUP` | `rg-zerotouch-v2` |
| Variable | `AZURE_FUNCTIONAPP_NAME` | the `functionAppName` Bicep output |
| Variable | `WEB_HOSTNAME` | the web app's custom domain, e.g. `zerotouch.example.com` (no `https://`) |
| Variable | `ZT_CORS_ORIGINS` | JSON array, e.g. `["https://zerotouch.example.com","http://localhost:5000"]` |
| Variable | `ZT_DEPLOYER_OBJECT_ID` | `az ad signed-in-user show --query id -o tsv` (keeps your Key Vault access) |
| Variable | `ZT_BUDGET_START_DATE` | the same date as in your `main.bicepparam` |

`ZT_CONFIG_JSON` as a single line, copied to the clipboard:

```powershell
Get-Content engine/config.json -Raw | ConvertFrom-Json | ConvertTo-Json -Compress -Depth 50 | Set-Clipboard
```

Why `ZT_CONFIG_JSON` is a secret although it is "config": this repo is public,
so its workflow logs are public. The config holds your tenant domain and group
ids. As a secret it is masked in logs. What-if can't read App Settings back, so
it reports the whole `appsettings` block as new on every run. That is why
`infra.yml` never prints raw what-if output: `scripts/Show-ZtWhatIf.ps1` shows
change types and property names only, never values.

CI reads these through `infra/main.ci.bicepparam` (committed, no values in it).
Your local `infra/main.bicepparam` keeps working for manual deploys. When you
change `engine/config.json`, update the `ZT_CONFIG_JSON` secret too, then run
the Infra workflow.

### 8.4 Cloudflare cache purge token (once)

Cloudflare dashboard > **My Profile > API Tokens > Create Token > Custom token**:

- Permissions: **Zone > Cache Purge > Purge**
- Zone Resources: **Include > Specific zone >** your domain

Store it as `CLOUDFLARE_PURGE_TOKEN`. It's separate from the Pages deploy token
on purpose: each token can do one thing. `web.yml` purges only `WEB_HOSTNAME`,
never the whole zone, then fetches `main.dart.js` from the custom domain and
fails unless it is byte-identical to the build it just deployed.

### 8.5 Branch protection (once)

Repo **Settings > Branches > Add branch ruleset** (or classic rule) for
`master`:

- Require a pull request before merging.
- Require status checks to pass, and add both `ci.yml` jobs:
  `Flutter — analyze & test` and `PowerShell — PSScriptAnalyzer`. They only
  appear in the picker after they've run once on a PR.
- Block force pushes.

Don't make `Bicep what-if` required: it runs only on PRs that touch `infra/`,
and a required check that never runs blocks the merge forever.

### 8.6 Checkpoint

Run each workflow once by hand (**Actions > workflow > Run workflow** on
`master`): Infra, then API, then Web. All three go green, and the Web run's
summary says the custom domain serves the new build.

PRs from forks get neither secrets nor an OIDC token, so an outside
contributor's PR can't reach Azure. Anyone with write access to the repo can,
through a PR's what-if job: keep write access to yourself (see V2_PLAN, v2.1).

### 8.7 Invite-only web app (Cloudflare Access)

The function key is compiled into `main.dart.js`, so anyone who can load the
web app can call the Function. This step puts the web app behind Cloudflare
Access: only the email addresses you list can load it (and its key). Everyone
else gets a sign-in page. Access is free for up to 50 users.

Do the steps in this order: until the key is rotated (step 5), the old key in
already-downloaded copies of the app still works.

1. **Custom domain app.** Cloudflare dashboard > **Zero Trust > Access >
   Applications > Add an application > Self-hosted**. Public hostname: your
   `WEB_HOSTNAME` (e.g. `zerotouch.example.com`). Policy: action **Allow**,
   include **Emails** with your address (add others to invite them). Login
   method: **One-time PIN** (a code sent by email; no identity provider
   needed).
2. **The `pages.dev` hostnames.** Pages also serves the same build at
   `<project>.pages.dev` and at preview URLs, which step 1 does not cover. In
   **Workers & Pages > your project > Settings > General**, enable the
   **Access policy** (this protects preview URLs). Then follow Cloudflare's
   [Enable Access on your pages.dev domain](https://developers.cloudflare.com/pages/configuration/preview-deployments/)
   steps so `<project>.pages.dev` itself is protected too. Check both in a
   private window: each must show the Access sign-in page.
3. **Service token for CI.** `web.yml` downloads `main.dart.js` from the
   custom domain to verify each deploy, so it needs to get through Access.
   **Zero Trust > Access > Service credentials > Service tokens > Create**.
   Copy the client id and secret (the secret is shown once). In the step 1
   application, add a second policy: action **Service Auth**, include
   **Service Token** = this token. Store them as repository secrets
   `CF_ACCESS_CLIENT_ID` and `CF_ACCESS_CLIENT_SECRET`.
4. **Check.** In a private window, the custom domain asks for an email; your
   address gets a code and the app loads.
5. **Rotate the Function key.** Generate a new host default key (the old one
   stops working at once, including in the live web app until step 6):

   ```powershell
   az functionapp keys set -g rg-zerotouch-v2 -n <functionAppName> `
     --key-type functionKeys --key-name default
   az functionapp keys list -g rg-zerotouch-v2 -n <functionAppName> `
     --query functionKeys.default -o tsv
   ```

6. Put the new key in the `FUNCTION_KEY` repository secret, then run the Web
   workflow by hand (**Actions > Web > Run workflow**). Its final step must
   say the custom domain serves the new build (it now authenticates with the
   service token).

`api.yml` reads the key live from Azure, so it keeps working after rotation.
Someone you invite can still copy the key out of the JavaScript; the real fix
(Entra ID sign-in instead of a key) is planned for v2.1.

---

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Insufficient privileges (Graph) | Admin consent not granted, or a permission missing. Wait 5–15 min after consent. |
| License stage always SIMULATING | No matching SKU with free units in the tenant (`Get-MgSubscribedSku`). Expected if the tenant has none. Otherwise put its `SkuPartNumber` in the department's `licenseSkus`. |
| Engine loads but Graph cmdlets are missing | `azure-function/Modules/` wasn't bundled. Run `Copy-Engine.ps1` (without `-SkipModules`) and re-publish. |
| `Secret ... not found` or Graph auth fails right after deploy | Key Vault references not resolved yet: seed the vault (4.3), then `az functionapp restart`. Portal → Function App → Environment variables shows each reference's status. |
| 401 with a key from `function keys list` | On Flex that list is empty; use the host key (`az functionapp keys list --query functionKeys.default`). |
| CORS error in browser console | Run `az functionapp cors add` for the exact Flutter origin. |
| Email fails with 401 / 403 (the logged message says which) | Domain not verified: `senderEmail` must be on the domain verified in Resend, and a domain-restricted key must allow it. Invalid key: wrong or revoked, or the `Zt_EmailApiKey` App Setting shows the literal `@Microsoft.KeyVault(...)` (secret missing from the vault while `enableEmail = true`). |
| Email fails with 429 | Resend's daily cap (100 on the free tier). It resets the next day. |
| `Get-ZtSecret: secret not found` | App Setting names must be `Zt_TenantId` etc. (underscores). |
| Mover or Leaver answers 404 "No ZeroTouch-managed user matches" | The account is unknown, or outside the managed scope (`employeeId` set and `employeeType = "ZeroTouch"`): ZeroTouch never moves or offboards anyone else. For accounts created before v2, tag them with `engine/Invoke-Adoption.ps1` first. |
| `Get-MgUserMemberOf` denied (Leaver) | Add `Directory.Read.All` to the app and re-consent. |
| Engine not loading in Function | Did you run `Copy-Engine.ps1` before publishing? `shared/` must contain the 4 modules + config.json. |
| `Bad state: FUNCTION_URL is not set` in the web app | Web build shipped without the `--dart-define` flags (or a stale cache is being served). Follow the Phase 7 redeploy checklist. |

---

## Production hardening

- **Function key is not a true secret** when embedded in a browser app (visible
  in dev tools). For production, enable **Entra ID authentication (Easy Auth)**
  on the Function App and have Flutter sign the user in with OIDC; the Function
  validates the bearer token — no key to expose.
- **Secrets** are in Key Vault, read through the Function's managed identity
  (done in v2). Next step (v2.1): a managed identity for Graph itself, which
  removes the client secret entirely.
- **Durable tombstones** → point `ZT_LOG_DIR` at a mounted Azure File share, or
  extend `Save-ZtTombstone` to push to Blob Storage. The console log (App
  Insights) already carries the record as a fallback.
