# ZeroTouch: Identity Lifecycle Engine

[![CI](https://github.com/phi-hotep/ZeroTouch-Project/actions/workflows/ci.yml/badge.svg)](https://github.com/phi-hotep/ZeroTouch-Project/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-14B8A6.svg)](LICENSE)
[![Live app](https://img.shields.io/badge/live%20app-invite--only-0F6E56.svg)](https://zerotouch.huguesbomokin.ca)

![ZeroTouch thumbnail](docs/zerotouch-thumbnail.png)

**Live app:** [zerotouch.huguesbomokin.ca](https://zerotouch.huguesbomokin.ca)
(invite-only: it writes to a real tenant, so it sits behind Cloudflare Access.
Ask the author for access.)

In any company, when someone joins, changes departments, or leaves, IT has to
create their account, set their access, and shut everything down cleanly on
exit. Done by hand, that process is slow and error-prone, and a missed
offboarding step is a real security risk.

ZeroTouch automates **Joiner / Mover / Leaver** (JML) identity lifecycle
management on Microsoft Entra ID. It runs live against a real tenant, on a
serverless PowerShell Azure Function, with a Flutter web app in front. It
works in two ways:

- **Single request.** One joiner, mover or leaver submitted from a form. The
  engine creates or updates the account, assigns or reclaims licenses, manages
  group membership and sends the welcome email or the offboarding report.
- **Roster sync.** HR uploads the full employee roster as a CSV. ZeroTouch
  compares it with Entra ID, shows a plan (who joins, who moves, who leaves,
  what is wrong in the file), and only writes once someone applies that plan.
  Applying the same file twice changes nothing.

The whole Azure footprint is Bicep, and every merge to `master` deploys
infrastructure, API and web app through GitHub Actions with no portal clicks.

---

## Contents

- [Architecture](#architecture)
- [Why not Entra bulk create?](#why-not-entra-bulk-create)
- [Supported identities](#supported-identities)
- [Deploy in your own tenant](#deploy-in-your-own-tenant)
- [Cost](#cost)
- [Design highlights](#design-highlights)
- [Security notes](#security-notes)
- [Repository layout](#repository-layout)
- [Roadmap](#roadmap)

---

## Architecture

```mermaid
flowchart LR
    subgraph Browser
        WEB["Flutter web app<br/>Single request · Roster sync"]
    end

    subgraph Azure["Azure (resource group, all Bicep)"]
        direction TB
        LH["LifecycleHttp<br/>POST /api/LifecycleHttp<br/>(JSON)"]
        BI["BulkImport<br/>POST /api/bulk-import?mode=plan|apply<br/>(raw CSV)"]
        ENG["ZeroTouch engine<br/>(PowerShell modules)"]
        KV[("Key Vault<br/>4 secrets")]
        AI["App Insights +<br/>Log Analytics"]
        LH --> ENG
        BI --> ENG
        KV -. "Key Vault references<br/>(managed identity)" .-> ENG
        ENG -. logs .-> AI
    end

    WEB -- "HTTPS + function key" --> LH
    WEB -- "HTTPS + function key" --> BI
    ENG -- "app-only Graph" --> GRAPH["Microsoft Graph<br/>(Entra ID users, groups, licenses)"]
    ENG -- "REST" --> RESEND["Resend<br/>(email)"]

    GH["GitHub Actions<br/>(OIDC, no Azure secrets)"] -. "deploy on merge" .-> Azure
    GH -. "deploy on merge" .-> CF["Cloudflare Pages<br/>behind Cloudflare Access<br/>(invite-only)"]
    CF -. serves .-> WEB
```

The Function App runs on **Flex Consumption** (Linux, PowerShell 7.6, scales
to zero). Two HTTP triggers share one engine:

```text
LifecycleHttp ──► Invoke-ZtLifecycle (router)
                        │
        ┌───────────────┼────────────────┐
        ▼               ▼                ▼
 Invoke-ZtOnboarding  Invoke-ZtMove   Invoke-ZtOffboarding
 create, license,     department,     snapshot, lock out,
 groups, welcome      title, manager, reclaim licenses,
 email                groups, licenses strip groups, report

BulkImport ──► mode=plan:  Get-ZtProvisioningPlan   (read-only diff, zero writes)
           └─► mode=apply: Invoke-ZtProvisioningPlan (re-plans, then sends each
                                                      row through Invoke-ZtLifecycle)
```

- **One write path.** Roster apply does not have its own Graph code: every row
  goes through the same router and stage functions as a single request.
- **One source of department rules.** `Get-ZtDepartmentRule` maps a department
  to groups, license SKUs and UPN format. Joiner, Mover and the roster plan all
  use it, so the plan always describes what apply will do.
- **Trigger-agnostic engine.** The same modules also run from the command line
  (`engine/Invoke-Lifecycle.ps1`) and from an optional CSV-polling watcher
  (`engine/Watch-Lifecycle.ps1`). Business logic never branches on the caller.

---

## Why not Entra bulk create?

The Entra admin center can already
[bulk create users from a CSV](https://learn.microsoft.com/en-us/entra/identity/users/users-bulk-add).
It solves a different problem: it creates accounts once. ZeroTouch keeps
Entra ID in line with HR over time.

| | Entra bulk create (portal) | ZeroTouch roster sync |
|---|---|---|
| Joiners | Yes, one account per row | Yes, through the same Joiner pipeline as a single request |
| Movers (department, title, manager) | No (separate bulk edit or manual) | Yes: groups and licenses follow the new department |
| Leavers | No (bulk delete removes the account: no disable-first, license reclaim or report) | Yes: disable, revoke sessions, reclaim licenses, strip groups, report. Never deletes |
| Groups and licenses by department | No | Yes, from one set of department rules in config |
| Preview before writing | No | Yes: a read-only plan, with per-row errors and a license seat check |
| Re-upload the same file | Rows fail (accounts already exist) | Nothing happens (every stage is idempotent) |
| Matching | By UPN, implicitly | By `employeeId`, never by name or UPN |
| Protection against a bad file | None | Mass-leave guardrail: more than 10% of managed users leaving blocks apply until confirmed |
| Passwords | Written in the CSV by whoever prepares it | Generated server-side, never in the file |
| Accounts it can touch | Whatever the file says | Only managed users (`employeeId` set and `employeeType = "ZeroTouch"`) |
| Licensing needed | Entra ID Free | Entra ID Free (no premium feature used) |

Microsoft does have full lifecycle tools: **API-driven inbound provisioning**
(Entra ID P1) and **Lifecycle Workflows** (Entra ID Governance). Both need
paid licenses. ZeroTouch is the small-tenant answer: the same plan-then-apply discipline on
Entra ID Free, for a few dollars a month at most.

---

## Supported identities

ZeroTouch manages a user only when **both** `employeeId` is set **and**
`employeeType` is `ZeroTouch`. Users it creates get both. Everyone else is
invisible to it.

| Identity | What ZeroTouch does |
|---|---|
| **Cloud-only member**, managed | Everything: create, update department, title and manager, groups, licenses, full offboarding. |
| **Synced from on-prem AD** (`onPremisesSyncEnabled = true`), managed | Cloud-side actions only: cloud groups and licenses. Name, department, title, manager and account status are mastered in AD, so the plan flags those changes as "must be done in AD" and apply skips them. A synced leaver is reported, not offboarded: disable it in AD. Offboarding never touches on-prem synced groups. |
| **New joiner in a hybrid tenant** | Created as a cloud-only account, with a plan warning: if the person should exist in AD, create them there instead. |
| **Guest** (`userType = Guest`) | Out of scope. A roster row with a `userType` other than `Member` is rejected as an error. |
| **Excluded**: admins, service accounts, shared mailboxes, rooms, anyone without the two attributes | Never planned for, never modified, never reported as a leaver. A single-request Mover or Leaver naming one of them is refused (HTTP 404, same answer as an unknown account). A conflict with one of these accounts (for example a joiner's UPN already taken) is reported without naming the account. |
| **Disabled managed user** | Not a leaver (already offboarded). A roster row that matches one is an error: re-hiring is manual. |
| **Users created before roster sync** | Invisible until tagged. `engine/Invoke-Adoption.ps1` sets `employeeId` and `employeeType` from a mapping file (dry run unless `-Execute`), so the first sync does not see them as unknown. |

---

## Deploy in your own tenant

Everything tenant-specific (domain, group ids, license SKUs, department rules)
lives in config, Bicep parameters or Key Vault. Nothing in the code names a
tenant. This section is the short path; [`docs/DEPLOYMENT.md`](docs/DEPLOYMENT.md)
has every step with its reasoning and a troubleshooting table.

> Tested on 1 tenant (the author's). A from-scratch deploy into a second
> tenant has not been done yet: if something in these steps doesn't work in
> yours, please open an issue.

### What you need

- A Microsoft Entra ID tenant where you are Global Administrator (a free
  developer or test tenant is fine; no paid license is required).
- An Azure subscription in that tenant (pay-as-you-go; the footprint stays
  within free grants, see [Cost](#cost)).
- PowerShell 7+, Azure CLI, Azure Functions Core Tools v4, Flutter SDK.
  Optional: a domain you control (email, web hosting) and a GitHub fork (CI/CD).

### 1. Entra ID (portal, once)

1. **App registrations > New registration**, single tenant, no redirect URI.
   Note the **tenant id** and **client id**.
2. **Certificates & secrets**: new client secret, copy its value.
3. **API permissions**: Microsoft Graph, **Application** permissions
   `User.ReadWrite.All`, `Group.ReadWrite.All`, `Organization.Read.All`, then
   **Grant admin consent**.
4. **Groups**: one security group per department (and optionally an
   "all staff" group). Note each **object id**.
5. Licenses are optional. With no SKU in the tenant, the license stage logs
   `SIMULATING` and the rest of the pipeline runs normally.

Details: [DEPLOYMENT.md Phase 1](docs/DEPLOYMENT.md#phase-1--entra-id-setup).

### 2. Config and local secrets

```powershell
Install-Module Microsoft.Graph.Authentication, Microsoft.Graph.Users, `
  Microsoft.Graph.Users.Actions, Microsoft.Graph.Groups, `
  Microsoft.Graph.Identity.DirectoryManagement, `
  Microsoft.PowerShell.SecretManagement, Microsoft.PowerShell.SecretStore -Scope CurrentUser

cd engine
Copy-Item config.sample.json config.json
#   upnDomain        <yourtenant>.onmicrosoft.com (or a verified custom domain)
#   departments      one entry per department: groupIds, licenseSkus, upnFormat
#   defaultGroupIds  the all-staff group, if any
#   offboarding.reportTo, senderEmail, replyToEmail   (email, optional)
./Setup-Secrets.ps1     # tenant id, client id, client secret, Resend key (blank = simulate)
```

Prove it against your tenant before any cloud work (this creates one real user):

```powershell
./Invoke-Lifecycle.ps1 -Action Joiner -EmployeeId E1001 -FirstName Ada -LastName Byron `
  -Department Engineering -JobTitle Developer -PersonalEmail you@example.com
```

Run it again: the second run changes nothing.

### 3. Azure infrastructure (Bicep)

```powershell
Copy-Item infra/main.sample.bicepparam infra/main.bicepparam   # gitignored
#   corsAllowedOrigins   your web app origin(s), e.g. http://localhost:5000
#   deployerPrincipalId  az ad signed-in-user show --query id -o tsv
#   budgetStartDate      first day of the current month

az login --tenant <yourtenant>.onmicrosoft.com
az provider register -n Microsoft.KeyVault --wait
az group create -n rg-zerotouch -l <region>
az deployment group create -g rg-zerotouch -n zt-infra -f infra/main.bicep -p infra/main.bicepparam
```

The outputs give `functionAppName`, `keyVaultName` and `functionBaseUrl`. Your
`engine/config.json` reaches Azure as the `ZT_CONFIG_JSON` App Setting; secrets
never pass through Bicep.

### 4. Secrets into Key Vault, then the code

```powershell
./scripts/Set-ZtKeyVaultSecrets.ps1 -KeyVaultName <keyVaultName>
./scripts/Copy-Engine.ps1        # engine -> azure-function/shared, bundles Graph modules
cd azure-function
func azure functionapp publish <functionAppName>
az functionapp restart -g rg-zerotouch -n <functionAppName>
```

### 5. Test

```powershell
$key = az functionapp keys list -g rg-zerotouch -n <functionAppName> --query functionKeys.default -o tsv
./scripts/Test-Endpoint.ps1 -BaseUrl <functionBaseUrl> -FunctionKey $key `
  -TestDomain <yourtenant>.onmicrosoft.com

# Roster plan: read-only, writes nothing
$base = '<functionBaseUrl>' -replace '/LifecycleHttp$', ''
Invoke-RestMethod -Method Post -Uri "$base/bulk-import?mode=plan" `
  -Headers @{ 'x-functions-key' = $key } -ContentType 'text/csv' `
  -InFile samples/employees-template.csv | ConvertTo-Json -Depth 10
```

`Test-Endpoint.ps1` runs a real Joiner, Mover and Leaver against your tenant
(the test user is left disabled, not deleted). It uses the departments
`Engineering` and `Sales`, as in `config.sample.json`. On Flex Consumption, use the **host** default key as above: the per-function
key list is empty.

### 6. Web app

```powershell
cd flutter-intake
flutter pub get
flutter run -d chrome `
  --dart-define=FUNCTION_URL=<functionBaseUrl> `
  --dart-define=FUNCTION_KEY=$key
```

The roster sync page uses the same URL and key. To host it, build with the
same flags (`flutter build web --release ...`), publish `build/web` to any
static host, and add the origin to `corsAllowedOrigins`
([Phase 7](docs/DEPLOYMENT.md#phase-7--host-the-flutter-app-optional)).

### 7. Optional

- **Email** through Resend (welcome email, offboarding report, roster apply
  summary): a verified sending domain, then `enableEmail = true`.
  [Phase 6](docs/DEPLOYMENT.md#phase-6--email-resend).
- **CI/CD**: OIDC deploy identity, repository secrets and variables, branch
  ruleset. [Phase 8](docs/DEPLOYMENT.md#phase-8-cicd-github-actions). The web
  workflow deploys to a Cloudflare Pages project named `zerotouch`: create one
  with that name or change `--project-name` in `.github/workflows/web.yml`.
- **Existing users**: tag them with `engine/Invoke-Adoption.ps1` before the
  first roster apply ([`samples/adoption-template.csv`](samples/adoption-template.csv)).

### Roster CSV

```csv
employeeId,givenName,surname,department,jobTitle,usageLocation,managerEmployeeId,startDate
E1001,Ada,Byron,Engineering,Engineering Manager,CA,,2026-01-05
E1002,Grace,Hopper,Engineering,Developer,CA,E1001,2026-02-02
```

The file is the **full roster**: a managed user missing from it is planned as
a leaver. Columns and rules: [`samples/README.md`](samples/README.md). Apply
runs at most 25 actions per call by default (`rosterSync.maxActionsPerRun`),
because one HTTP call must finish within about 230 seconds.

---

## Cost

Expected: **under CA$1 a month** for a small tenant, with a CA$5
budget alert as the backstop. Nothing costs money while idle.

| Component | Tier | Expected monthly cost |
|---|---|---|
| Azure Function App | Flex Consumption, 0 always-ready instances | 0: well inside the free grant (250,000 executions and 100,000 GB-s per subscription) |
| Storage account | Standard LRS (host storage, deployment package) | A few cents |
| Key Vault | Standard, RBAC | Cents (secrets are read at startup, not per request) |
| Log Analytics + App Insights | Pay-as-you-go, 0.1 GB daily cap, 30-day retention | 0: the cap keeps ingestion under the 5 GB monthly free allowance |
| Budget alert | CA$5 on the resource group, alerts at 50% and 100% | Free |
| Microsoft Entra ID | Free tier | Free |
| Resend | Free tier (3,000 emails a month, 100 a day) | Free |
| Cloudflare Pages | Free plan | Free |
| GitHub Actions | Public repository | Free |

### Deliberately excluded

| Not used | Why |
|---|---|
| Premium or Dedicated Function plans, always-ready instances | Fixed monthly cost for a workload that runs a few minutes a month |
| API Management, Front Door, private endpoints, VNet | Fixed cost or per-hour billing; the Function's own key and HTTPS are enough for a demo |
| Redis, Cosmos DB, SQL | No state to keep: Entra ID is the state, and the plan is recomputed every time |
| Paid Entra features (P1/P2, Governance, inbound provisioning, group-based licensing, dynamic groups) | The point is to run on Entra ID Free |
| Paid Microsoft 365 licenses | License stages simulate when no SKU exists, so the code path is proven without them |
| Graph `$batch` and queues | One call per user per stage keeps the stages simple and idempotent; batching and async come in v2.1 |

---

## Design highlights

- **Plan before apply.** The roster plan makes zero Graph writes (enforced by
  the Pester suite). Apply recomputes the plan itself, so it never acts on a
  stale preview.
- **Idempotent at every stage.** Each stage checks current state before acting
  and no-ops if there is nothing to do. Re-running a request, or a whole
  roster, is safe; it is also how a partial failure is recovered.
- **One failed row never aborts a run.** Apply catches, records and continues,
  then reports per row.
- **Lock-out first (Leaver).** Disable and session revocation happen before
  anything else, so the account is dead the instant the run starts even if a
  later stage fails.
- **Never hard-deletes.** Leavers are disabled and retained with a pre-state
  tombstone; deletion is a separate, manual step. See
  [`docs/OFFBOARDING.md`](docs/OFFBOARDING.md).
- **Free-tier aware.** A missing license SKU or email key makes that stage
  simulate instead of failing.
- **Correct `-WhatIf` / `-Confirm` propagation.** PowerShell does not cascade
  them across functions, so every orchestrator forwards them explicitly: dry
  runs are truly non-destructive and the Function never waits on a prompt.
- **Read-only filesystem safe.** All file writes go through
  `Get-ZtWritableDir`, because the deployed `wwwroot` is read-only.
- **Tested without a tenant.** 97 Pester tests with every Graph write cmdlet
  stubbed to throw, 35 Flutter tests, and PSScriptAnalyzer, all required on
  every pull request.

---

## Security notes

- **No secrets in the repo or in CI.** Locally the four secrets live in an
  encrypted SecretStore vault. In Azure they live in Key Vault and reach the
  Function as Key Vault references through its managed identity. GitHub
  Actions logs in to Azure with OIDC: there is no Azure password in GitHub.
- **Least privilege for the deploy identity.** It is scoped to the one
  resource group, and can only grant the five data roles the Bicep needs.
- **Public repo, private values.** Workflow logs are public, so config and
  what-if output are never printed (`scripts/Show-ZtWhatIf.ps1` shows change
  types only).
- **The web app is invite-only.** The function key is compiled into the web
  app's JavaScript, so whoever can load the app can read it. The app (custom
  domain, `pages.dev` and every deployment URL) therefore sits behind
  Cloudflare Access: only listed email addresses get in, with a one-time code.
  The key was rotated once the app was locked, so the copy that used to be
  public no longer works. An invited user can still read the key: the real fix
  (Entra ID sign-in with Easy Auth, no key in the browser) is planned for v2.1.
  Setup: `docs/DEPLOYMENT.md` 8.7.
- **Managed scope everywhere.** Single-request Movers and Leavers, like roster
  sync, only ever touch accounts with an `employeeId` and `employeeType =
  "ZeroTouch"`. Any other account is refused with the same 404 as an unknown
  one, so the API can't be used to probe which accounts exist.
- This project runs against a personal test tenant with no real organizational
  data. A tenant id or client id is an identifier, not a credential.

---

## Repository layout

```text
ZeroTouch-Project/
├── engine/                    PowerShell engine (all business logic)
│   ├── ZeroTouch.Common.psm1         log, config, secrets, Graph connection, email, department rules
│   ├── ZeroTouchOnboarding.psm1      Joiner stages (+ profile, manager, license stages reused by Mover)
│   ├── ZeroTouchOffboarding.psm1     Leaver pipeline
│   ├── ZeroTouchLifecycle.psm1       JML router, Mover, roster apply
│   ├── ZeroTouchRoster.psm1          roster plan (read-only) and adoption
│   ├── Invoke-Lifecycle.ps1          CLI (Joiner runs; Mover/Leaver dry run unless -Execute)
│   ├── Invoke-Adoption.ps1           tag existing users (dry run unless -Execute)
│   ├── Watch-Lifecycle.ps1           optional CSV-polling trigger
│   ├── Setup-Secrets.ps1             local secret vault setup
│   ├── config.sample.json            copy to config.json
│   └── tests/                        Pester suite (Graph stubbed)
├── azure-function/            HTTP triggers (deploy target)
│   ├── LifecycleHttp/                single request (JSON)
│   ├── BulkImport/                   roster plan / apply (raw CSV)
│   ├── profile.ps1                   cold start: loads the engine
│   └── shared/, Modules/             generated by scripts/Copy-Engine.ps1 (never edit)
├── flutter-intake/            web app (Flutter, Riverpod, Material 3)
├── infra/                     Bicep: main.bicep + modules (function app, storage,
│                              Key Vault, monitoring, budget)
├── samples/                   roster and adoption CSV templates
├── scripts/                   Copy-Engine, Set-ZtKeyVaultSecrets, Test-Endpoint, Show-ZtWhatIf
├── docs/                      DEPLOYMENT.md, OFFBOARDING.md, V2_PLAN.md
└── .github/workflows/         ci.yml (PR gate), infra.yml, api.yml, web.yml (deploy on merge)
```

---

## Roadmap

**v1 (done):** single-request Joiner / Mover / Leaver from a web form.

**v2 (in progress):** roster sync, infrastructure as code, CI/CD.

- [x] Bicep for the whole Azure footprint, Flex Consumption, Key Vault
- [x] CI/CD: PR gate, deploy on merge, OIDC, automated cache purge
- [x] Roster plan (read-only diff) with Pester suite
- [x] Roster apply and the roster sync page, proven live against the tenant
- [x] This README (architecture, comparison, identities, deploy guide, cost)
- [ ] Deploy into a second tenant from the README alone (deferred: tested on
      1 tenant so far)
- [x] Invite-only live app (Cloudflare Access, key rotated) and the managed
      scope enforced on single requests too
- [ ] Demo video

**v2.1 (hardening):**

- Entra ID sign-in (Easy Auth + MSAL) instead of the function key
- Public demo mode: read-only plan for anyone, apply behind an access code,
  demo users removed nightly (planned for v2, deferred)
- Managed identity for Graph, removing the client secret
- Async apply (queue + status endpoint), removing the per-run cap
- Graph `$batch` in the stage functions
- Scheduled leavers (`lastDay` column + timer function)
- Name changes in the roster diff, optional `personalEmail` column (welcome
  email for roster joiners)
- Observability: custom events, KQL workbook, failure alert
- Terraform for the Entra app registration, OIDC and Cloudflare
- Separate dev/prod environments, lower-privilege identity for PR what-if

**v3 (product):** hybrid support through Entra API-driven inbound
provisioning, HR system connectors (for example BambooHR), multi-tenant SaaS,
approval workflow for leavers.

Full plan and rationale: [`docs/V2_PLAN.md`](docs/V2_PLAN.md).

---

## License

MIT: see [LICENSE](LICENSE). Use it, fork it, learn from it.
