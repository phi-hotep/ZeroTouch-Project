# ZeroTouch v2: Execution Plan

**Goal:** turn ZeroTouch from a single-user demo into a deployable identity lifecycle product that shows dev and ops skills (IaC, CI/CD, security, scope discipline).

**Timeline:** 7 working days, no buffer. See "Cut order" if the schedule slips.

**How to use this file (for humans and Claude Code):** work one day at a time, in order. Each task has acceptance criteria. A task is done only when its criteria pass. Anything listed under "Later versions" is out of scope for v2.

---

## 0. Starting point: what already exists

v2 builds on the current codebase. It does not rewrite it.

| Existing piece | How v2 uses it |
|---|---|
| `engine/` modules (Common, Onboarding, Offboarding, Lifecycle router) | Apply runs each plan row through `Invoke-ZtLifecycle`. No new write paths to Graph. |
| Idempotent stage functions | Make apply safe to re-run after a partial failure |
| `-WhatIf` dry run on Mover/Leaver | Kept for single-user flows. Roster sync gets its own plan step, because Joiner has no dry run today and the plan needs a diff, not just a simulation. |
| `Invoke-ZtOffboarding` (snapshot, lock out, reclaim, strip, tombstone, report; no hard delete) | Every roster leaver goes through it unchanged |
| `Invoke-ZtMove` with `removeStaleAccess` | Roster movers call it with `removeStaleAccess = true` (desired state) |
| `Get-ZtSecret` (vault first, `Zt_*` env var fallback) | Unchanged. In Azure, `Zt_*` App Settings become Key Vault references. |
| `engine/config.json` (gitignored) | Extended with department rules. Needs a delivery mechanism in Azure (Day 1). |
| `Watch-Lifecycle.ps1` (action-per-row CSV watcher) | Kept as a separate trigger. Roster sync is a different model (full roster, diffed), documented side by side. |
| `scripts/Deploy-Azure.ps1` (imperative `az` deploy) | Replaced by Bicep + CI. Kept until Bicep is proven, then removed. |
| `.github/workflows/ci.yml` (Flutter + PSScriptAnalyzer) | Extended, not replaced |
| `scripts/Copy-Engine.ps1` | Must run in CI before every Function deploy |
| No Pester suite | v2 adds the first one, focused on the plan engine |

---

## 1. Guiding principles

1. **Plan before apply.** Nothing writes to the tenant without a preview. Apply always recomputes the plan first.
2. **Desired state.** HR declares who should exist (full roster). ZeroTouch converges Entra toward it.
3. **Respect source of authority.** Cloud-only users are fully managed. Users synced from on-prem AD only get cloud-side actions.
4. **Serverless, pay-per-use.** No resource that costs money while idle.
5. **Tenant-agnostic.** Every tenant-specific value lives in parameters or config, never in code.

---

## 2. Contracts

### 2.1 CSV roster (v2)

| Column | Required | Notes |
|---|---|---|
| `employeeId` | Yes | Stable match key. Never match on name or UPN. |
| `givenName` | Yes | |
| `surname` | Yes | |
| `department` | Yes | Must exist in the `departments` section of config |
| `jobTitle` | No | |
| `usageLocation` | Yes | ISO country code, needed for license assignment |
| `managerEmployeeId` | No | Resolved to an Entra user |
| `startDate` | No | ISO date |

- Members only. A `userType` other than `Member` is rejected with a clear message.
- The file is the **full roster**, not a list of changes.
- Template lives in `samples/employees-template.csv`.

### 2.2 Managed scope

A user is managed by ZeroTouch only if **both** are true:
- `employeeId` is set
- `employeeType = "ZeroTouch"`

Users outside this scope (admins, service accounts, shared mailboxes, rooms, guests) are never planned for, never modified, and never reported as leavers.

### 2.3 Plan actions

| In CSV | In Entra (managed) | Action |
|---|---|---|
| Yes | No | `Join` |
| Yes | Yes, attributes differ | `Move` |
| No | Yes | `Leave` |
| Yes | Yes, identical | `NoChange` |
| Invalid row | n/a | `Error` |

Each plan row includes: `employeeId`, `action`, computed `userPrincipalName`, `groupsToAdd`, `groupsToRemove`, `licensesToAdd`, `licensesToRemove`, `manager`, `isSynced`, `issues[]`.

Plan summary includes: counts per action, license seat check per SKU (needed vs available), and `guardrailTriggered` (bool).

### 2.4 API

| Endpoint | Behavior |
|---|---|
| `POST /bulk-import?mode=plan` | Read-only. Returns the plan. |
| `POST /bulk-import?mode=apply` | Recomputes the plan, refuses if blocking errors exist or if the guardrail is triggered without `confirmMassLeave=true`, then executes. Returns per-row results. |

- New HTTP trigger alongside `LifecycleHttp`, sharing the same engine modules.
- JSON keys stay camelCase on the wire, like the existing contract.

### 2.5 Config: department rules

Extend `engine/config.json` (and `config.sample.json`) with a `departments` section: department to groups, license SKUs and naming convention. Read through `Get-ZtConfig`, never hardcoded.

### 2.6 New engine functions

New module `engine/ZeroTouchRoster.psm1`, depending on `ZeroTouch.Common` only, consistent with the one-way dependency direction:
- `Get-ZtProvisioningPlan`: read-only diff and validation
- `Invoke-ZtProvisioningPlan`: recomputes the plan, then routes each row through `Invoke-ZtLifecycle`

The router module stays the single front door for writes.

---

## 3. Day-by-day

### Day 1: Infrastructure as code (Bicep)

- [x] Check the Function App PowerShell runtime version (7.4 support ended Nov 10, 2026). Parameterize the version in Bicep.
- [x] Inventory current resources and everything `scripts/Deploy-Azure.ps1` creates or configures (Function App, storage, app settings, CORS).
- [x] Bicep modules: Function App (**Flex Consumption**, always-ready = 0), Storage, Key Vault, App Insights + Log Analytics.
- [x] Set `functionTimeout` in `host.json` explicitly, sized for the apply cap (Day 4).
- [x] App Insights daily ingestion cap + sampling.
- [x] Budget alert (about CA$5/month, notifications at 50% and 100%).
- [x] The four secrets in Key Vault; `Zt_*` App Settings as Key Vault references (`Get-ZtSecret` unchanged). Function App gets a managed identity with read access to the vault.
- [x] **Config delivery:** `config.json` is gitignored, so decide how it reaches Azure. Recommended: a `ZT_CONFIG_JSON` App Setting (or a blob) that `Get-ZtConfig` reads when no local file exists. Bicep parameters feed it.
- [x] Add the `departments` section to `config.sample.json`.
- [x] Deploy to a new resource group. Keep `Deploy-Azure.ps1` until this works, then remove it.

**Acceptance:** `az deployment group create` from a clean resource group succeeds; `scripts/Test-Endpoint.ps1` passes against the new Function; no tenant-specific literal remains in code (grep check).

**Fallback:** if Flex Consumption blocks for more than half a day, keep the current plan in Bicep and move the Flex migration to v2.1.

**Day 1 outcome (2026-12-04): done, all three acceptance checks passed.** Flex Consumption worked first time, so the fallback wasn't needed.
- Runtime: PowerShell **7.6** on Flex, the platform default, end of life Nov 2028. The old `func-zerotouch` was already on 7.6, upgraded by hand at some point.
- Graph modules are bundled (pinned 2.41.2) because Flex has no managed dependencies.
- On Flex the per-function key list is empty, so the API is called with the **host** `default` key. Day 2's `FUNCTION_KEY` secret must be that key.
- Found for Day 4: right after a write, Graph `memberOf` lags by seconds. A Leaver that runs right after a Joiner/Mover can see no groups and strip nothing, and `-ErrorAction SilentlyContinue` hides any read failure. A re-run strips correctly. Roster leavers are usually long-standing users, but the scenario test (and any retry logic) must allow for this.
- The test tenant has no license SKUs, so the license stage simulates. This is a tenant matter, not infrastructure.

### Day 2: CI/CD (GitHub Actions)

- [x] OIDC federated credential GitHub to Azure (manual setup, documented in DEPLOYMENT.md). No Azure secrets in GitHub.
- [x] Keep `ci.yml` (Flutter + PSScriptAnalyzer) as the PR gate; add Pester to it once the suite exists (Day 3).
- [x] `infra.yml`: Bicep lint + `what-if` on PR, deploy on merge to `master`.
- [x] `api.yml`: run `scripts/Copy-Engine.ps1`, then deploy the Function (never deploy a stale `shared/`).
- [x] `web.yml`: build with `FUNCTION_URL`/`FUNCTION_KEY` from GitHub secrets via `--dart-define`, `wrangler pages deploy`, then **automated Cloudflare cache purge**.
- [x] Branch protection on `master`: PR required, checks must pass.

**Acceptance:** a merged PR deploys infra, API and web with zero portal clicks; the custom domain serves the new build without manual cache purge.

**Day 2 outcome (2026-12-05): done.** Merging PR #2 ran all three deploys. Infra and web passed first time. The API published fine, but its smoke test had a bug (below), fixed in the follow-up PR whose merge re-ran `api.yml`. The custom domain now calls the v2 Function: the switch from the old `func-zerotouch` is done.
- Deploy identity: app registration `gh-zerotouch-deploy`, no secret. Federated credentials for `pull_request` (what-if) and `environment:production` (deploys). Roles on `rg-zerotouch-v2` only: Contributor, plus Role Based Access Control Administrator constrained to the 5 roles the Bicep assigns.
- What-if can't read App Settings, so it always shows the whole `appsettings` block as new, `ZT_CONFIG_JSON` included. The repo is public, so `infra.yml` never prints raw what-if: `scripts/Show-ZtWhatIf.ps1` prints change types and property paths, no values.
- CI params come from `infra/main.ci.bicepparam` (`readEnvironmentVariable`, committed, no values). Changing `engine/config.json` now also means updating the `ZT_CONFIG_JSON` secret.
- For a Flex app, `az functionapp show` returns the raw ARM shape (`properties.defaultHostName`), so `--query defaultHostName` is empty. Use `az resource show`.
- The API smoke test only posts an invalid action (expects 400): no tenant writes in CI. The full Joiner/Mover/Leaver check stays manual (`scripts/Test-Endpoint.ps1`).

### Day 3: Plan engine (read-only)

- [x] CSV template in `samples/`.
- [x] `New-ZtUser` sets `employeeId` + `employeeType = "ZeroTouch"`; the existing single-user Joiner form gains an `employeeId` field (Dart model, `toJson`, `run.ps1`, router mapping).
- [x] **One-time adoption script:** tag users already created by ZeroTouch with `employeeId` + `employeeType = "ZeroTouch"` so the first roster sync does not see them as leavers. Defaults to dry run, like Mover/Leaver.
- [x] `engine/ZeroTouchRoster.psm1` + `Copy-Engine.ps1` updated to include it.
- [x] `Get-ZtProvisioningPlan`:
  - [x] Server-side validation: required fields, duplicates within the file, unknown departments, unsupported `userType`
  - [x] Roster diff on `employeeId` within managed scope
  - [x] Mover detection (department, title, manager) mapped to group/license changes via the `departments` config
  - [x] Synced users (`onPremisesSyncEnabled = true`): cloud-side actions only; identity changes flagged "Must be done in AD"
  - [x] Hybrid tenant warning for new joiners
  - [x] License seat check via `subscribedSkus` (when no SKU is configured, report it as simulated, matching the engine's free-tier behavior)
  - [x] Guardrail: more than 10% of managed users leaving sets `guardrailTriggered = true`
- [x] New HTTP trigger: `POST /bulk-import?mode=plan`.
- [x] First Pester suite in `engine/tests/`, with mocked Graph calls for every action type, the guardrail, synced users, out-of-scope users and validation errors. Wire it into `ci.yml`.

**Acceptance:** plan endpoint makes zero write calls to Graph (verified by tests); Pester suite green in CI.

**Day 3 outcome (2026-12-05): done, 58 Pester tests green locally and in CI (PR #4).** A read-only plan against the real tenant (sample roster, 3 joiners) matched expectations.
- Decisions: the single-user Joiner **requires** `employeeId` in the form and `run.ps1` (max 16 characters, the Entra limit); the engine, CLI and watcher keep it optional with a WARN. `POST /api/bulk-import?mode=plan` takes the roster as **raw CSV text** (`Content-Type: text/csv`), parsed server-side; the response is `{ ok, mode, plan }`.
- One source for department rules: `Get-ZtDepartmentRule` (Common) feeds Joiner, Mover and the plan, so the plan describes what apply does. It reads `departments` and falls back to the v1 `departmentGroupMap` + `licenseSkuPartNumber` when that section is absent. The live `engine/config.json` (and the `ZT_CONFIG_JSON` secret) still has no `departments` section: it works through the fallback, but should be migrated.
- Plan shape, beyond section 2.3: rows also carry `rowNumber`, `displayName`, `department`, `changes[]` (`attribute`, `from`, `to`); `issues[]` items are `{ severity, code, message }`; `manager` is `{ employeeId, userPrincipalName, pending }`. The summary adds `blockingErrors`, `managedUsers`, `activeManagedUsers`, `hybridTenant`, `warnings[]`, and a top-level `groups` map (id to display name).
- Plan rules worth knowing: a blank optional field (`jobTitle`, `managerEmployeeId`) means "not managed", never "clear it". A configured SKU missing from the tenant is simulated and left out of the per-user diff, so a free tenant still reaches `NoChange`. Already disabled managed users are not leavers; a roster row matching one is an `Error` (re-hire is manual in v2). Conflicts with out-of-scope accounts are reported without naming them (the plan endpoint becomes public on Day 6). The guardrail denominator is active managed users, and exactly 10% does not trigger.
- **For Day 4 (apply):** `Invoke-ZtMove` sets the department and groups only: it does not set `jobTitle` or the manager, nor add/remove licenses, all of which the plan can contain. `Invoke-ZtOffboarding` disables the account and resets the password with `Update-MgUser`, which a synced leaver must not get (rule 4). Both need extending, which conflicts with "no new write code": decide on Day 4.
- Local `func start` with the SecretStore vault: the worker cannot answer the vault password prompt, so a plan returns an empty 500 locally. Azure is unaffected (no SecretManagement module there; secrets come from `Zt_*` App Settings). `func start` also generates a `requirements.psd1`: delete it, Flex has no managed dependencies.
- Not done yet: running the adoption script against the tenant (writes, needs the owner's go-ahead) and adding `PowerShell — Pester` as a required check in the `protect-master` ruleset.

### Day 4: Apply engine + UI

**`Invoke-ZtProvisioningPlan`**
- [x] `mode=apply` recomputes the plan before executing.
- [x] Each row goes through `Invoke-ZtLifecycle` (existing, idempotent stage functions). No new write code (agreed exception: the Mover now also sets job title, manager and licenses, see "Day 4 decisions" in CLAUDE.md).
  - Join: `Invoke-ZtOnboarding`
  - Move: `Invoke-ZtMove` with `removeStaleAccess = true`
  - Leave: `Invoke-ZtOffboarding` (existing pipeline, no hard delete; synced leavers are skipped and reported)
- [x] Forward `-WhatIf:$isWhatIf` and `-Confirm:$false` explicitly (they don't cascade).
- [x] One failed row never aborts the run: catch, record, continue.
- [x] Cap: **50 actions per run** (actions, not roster rows). Measure real per-row timing on Day 4 and adjust the cap against the **~230 s HTTP response limit** of the Azure front end. That limit applies on every plan, whatever `functionTimeout` says (set to 10 min on Day 1). Above the cap, refuse with a clear message. (Set to **25** by default, `rosterSync.maxActionsPerRun`: a joiner measured about 7 s.)
- [x] Handle 429 with `Retry-After` in any Graph call the rows hit. (The Graph SDK's retry handler does it; no custom retry code.)
- [x] Per-row results + email summary to HR/IT (Resend, through `Send-ZtEmail`).

> **Why not `$batch` in v2:** the engine's stage functions make one call per user per stage. Reusing them gets correctness and idempotency for free; rewriting them for `$batch` would take days. Batching moves to v2.1 together with async processing.

**Flutter**
- [x] Upload, then plan view: leavers section in red at the top, color-coded rows, summary line (e.g. "2 joiners · 1 mover · 0 leavers · 40 unchanged"), license warnings.
- [x] Apply disabled while blocking errors exist; explicit confirmation dialog when the guardrail is triggered.
- [x] Results screen + downloadable CSV report.

UI notes (2026-12-06): a "command center" redesign of the whole web app (dark first, light theme toggle), with a shared shell for "Single request" and "Roster sync". Roster sync is a four-step flow: upload (drag and drop or browse), review, apply, results. Every apply asks for confirmation; with the guardrail triggered, the person must type the number of leavers. A 409 refusal says that nothing was written. A lost response (timeout, 504) leads to "plan again", which is safe because every stage is idempotent. "Verify: plan again" after an apply shows the re-run reaching NoChange. The bulk-import URL is derived from `FUNCTION_URL` (same app, same host key: no new `--dart-define`). Fonts are bundled (Inter and JetBrains Mono, OFL, Latin subset), with no runtime font fetch. 35 Flutter tests (models, API client, CSV report, the flow as widget tests). Apply progress is an estimate: the call is synchronous, with no per-row progress until v2.1 async.

**Acceptance:** scenario test passes: roster of 40, then +2 joiners, 1 mover, 1 leaver; the leaver goes through the full offboarding pipeline and is not deleted; re-running the same apply changes nothing; a file that would remove more than 10% is blocked until confirmed.

**Day 4 outcome (2026-12-06): done.** Engine, API and UI merged in PR #6 (`be758b7`); CI, API and Web workflows green; Pester 97/97, 35 Flutter tests.
- **Scenario, scaled down** (owner's choice): a roster of 10 instead of 40, to stay well inside the per-run cap and the free email quota. Every step ran from the live web app (`zerotouch.huguesbomokin.ca`) against the live Function, and each one was checked afterwards with a read-only `mode=plan` call.
  1. Baseline: 10 joiners (`E9101` to `E9110`) applied; the owner then added an 11th row (`E9111`) and applied again. Re-plan of the same file: 0 actions, 11 unchanged.
  2. Changes: +2 joiners (`E9112`, `E9113`, the second reporting to the first), 1 mover (`E9105` to Sales with a new manager), 1 leaver (`E9110`). Re-plan: 0 actions, 12 unchanged. The leaver went through `Invoke-ZtOffboarding` and is disabled and retained, not deleted.
  3. Mass leave: a file without `E9108` and `E9109` (2 of 12 active managed users, 17%). The plan set `guardrailTriggered`, apply was blocked until the owner typed the leaver count, then ran. Re-plan: 0 actions, 10 unchanged, 14 managed users (10 active), guardrail off.
- Idempotency held at every step: the same file applied twice reaches NoChange. Licenses simulated throughout (the tenant has no subscribed SKUs, see the 2026-12-05 finding), as expected.
- First live browser call with a raw `text/csv` body: no CORS or content-type issue.
- After a web deploy, the browser can keep the old build (Flutter's service worker cache); a hard reload fixes it. `web.yml` already checks that the domain serves the new build.
- Test accounts `E9101` to `E9113` stay in the tenant (3 disabled, 10 active); they can serve the Day 5 end-to-end test.
- **Finding:** the plan does not diff `firstName`/`lastName`. Reusing an `employeeId` for a different person keeps the old name silently. Not a v2 blocker (roster ids are not reused in practice); noted under v2.1.

### Day 5: Portability proof + docs

- [x] End-to-end test of the Day 4 scenario on the live deployment. (The Day 4 scenario already ran end to end on the live deployment, from the web app.)
- [ ] **Deploy to a second test tenant** from scratch using only the README. (Deferred by the owner, cut order #2: the README says "tested on 1 tenant".)
- [x] README sections:
  - [x] Architecture diagram
  - [x] Why not Entra bulk create? (comparison table)
  - [x] Supported identities (cloud / synced / guest / excluded)
  - [x] Deploy in your own tenant
  - [x] Cost table + what was deliberately excluded
  - [x] Roadmap

**Acceptance:** someone else could deploy ZeroTouch to their tenant by following the README alone.

**Day 5 outcome (2026-12-08): done, with the second-tenant deploy cut** (owner's choice, cut order #2). The acceptance is therefore met on paper, not proven: the README's deploy section is marked "tested on 1 tenant".
- End-to-end test: covered by the Day 4 scenario, which ran from the live web app against the live Function, every step re-planned to NoChange. No new tenant writes on Day 5.
- README rewritten for v2: architecture (Mermaid diagram of the whole footprint, plus the engine flow), comparison with Entra bulk create, supported identities, a seven-step deploy guide linking to `DEPLOYMENT.md`, expected cost (not measured from the bill) with the excluded services, roadmap. No em dashes.
- `DEPLOYMENT.md` Phase 1: the license SKU is now optional (the `POWERAPPS_DEV` route is not reliable, see the 2026-12-05 finding), and the troubleshooting row matches.
- Portability gaps found while writing it, documented rather than changed: `scripts/Test-Endpoint.ps1` assumes departments `Engineering` and `Sales` exist in config; `web.yml` deploys to a Cloudflare Pages project named `zerotouch` (hardcoded `--project-name`). A second-tenant deploy would be the place to fix them if they bite.

### Day 6: Public demo mode

- [ ] Plan endpoint public (read-only).
- [ ] Apply requires an **access code** stored in Key Vault and validated server-side.
- [ ] Demo limits enforced server-side: 10 actions, `demo-` prefix, `employeeType = "ZeroTouchDemo"`, no license assignment.
- [ ] Nightly **cleanup timer function** removing demo users. This is the **only** hard-delete path in the project: it filters on `demo-` prefix AND `employeeType = "ZeroTouchDemo"`, lives in its own function, and is documented in `docs/OFFBOARDING.md` as a deliberate exception.
- [ ] Cloudflare Turnstile on upload.

**Acceptance:** without the access code, apply is refused; demo users disappear after the nightly run.

**Day 6 outcome (2026-12-08): cut** (owner's choice, cut order #1), **replaced by a lockdown.** Checking the trade-offs showed the live site was more open than demo mode would have made it: the function key sat in the public JavaScript, `LifecycleHttp` executes for real, and the single-request Mover and Leaver did not check the managed scope, so anyone could create users and move or disable any non-admin account. Instead of a public demo:
- **Managed-scope guard** (PR #10): `Test-ZtManagedUser` (Common) is the one definition of managed scope, used by roster sync and by `Resolve-ZtUser -ManagedOnly`, which `Invoke-ZtMove` and `Invoke-ZtOffboarding` always call. An unknown or unmanaged account is refused before any change, with the same `ItemNotFoundException` message for both cases (no account probing); `run.ps1` answers 404. Also fixed: quotes in the identity are escaped in the Graph `$filter`. Applies to the CLI and the watcher too (trigger-agnostic): pre-v2 accounts must be adopted first. Pester 115/115 (+18).
- **Invite-only web app** (Cloudflare Access, `DEPLOYMENT.md` 8.7): one Access application for the custom domain (owner's email, one-time PIN), one for `zerotouch.pages.dev` and `*.zerotouch.pages.dev` (deployment URLs). The bare `pages.dev` hostname only saved through "Switch to custom input"; the plain form dropped it silently. All four checked unauthenticated: each redirects to the Access login, `main.dart.js` included.
- **Key rotated** after Access was on: the old, public key now gets 401. The new one went from Azure to the clipboard to the `FUNCTION_KEY` secret without being displayed.
- **CI through Access:** `web.yml`'s deploy check sends a service token (`CF_ACCESS_CLIENT_ID`/`_SECRET`, Service Auth policy on the custom-domain app). The first run failed because the GitHub secrets held other values than the token's; re-pasted, the manual Web run passed every step.
- Verified live: a read-only roster plan from the locked app (new key works); a Mover for an unknown account answered 404 with the managed-scope message, nothing written.
- Public demo mode moves to v2.1 (section 6). The project still has no hard-delete path.

### Day 7: Show it

- [ ] 60-second demo video: CSV with errors, plan flags them + license warning, fix, apply, users visible in Entra.
- [ ] LinkedIn post + profile project update.
- [x] DEPLOYMENT.md: function key in compiled JS remains a known limitation, fixed in v2.1. (Done with the lockdown: `DEPLOYMENT.md` 8.7 and the README security notes.)

---

## 4. Cut order (if the schedule slips)

1. Demo mode (Day 6). The video covers it.
2. Second-tenant deployment test (keep the README section, mark it "tested on 1 tenant").
3. Flex Consumption migration.

**Never cut:** plan engine, Bicep, CI/CD, leaver guardrail.

---

## 5. Definition of done (v2)

- [ ] `git push` deploys infra + API + web with no portal clicks.
- [ ] A roster upload produces an accurate plan, and apply converges Entra to it.
- [ ] Leavers are soft-disabled and protected against mass offboarding.
- [ ] Another person can deploy it to their own tenant from the README.

---

## 6. Later versions (out of scope for v2)

### v2.1: Hardening
| Item | Reason deferred |
|---|---|
| Terraform for Entra app registration, Graph app roles, GitHub OIDC, Cloudflare | Bicep already covers IaC; Terraform adds the multi-provider story |
| Easy Auth + MSAL replacing the function key | Highest risk of eating several days |
| Managed identity for Graph (replaces the client secret behind `Get-ZtSecret`) | Pairs with Easy Auth; v2 already gives the Function a managed identity for Key Vault |
| Async processing (Blob + Storage Queue + status endpoint) | Removes the per-run action cap (25 by default) |
| Name changes in the roster diff (`firstName`/`lastName`), at least as a warning | Found on Day 4: a reused `employeeId` keeps the old name silently |
| Optional `personalEmail` roster column (welcome email for roster joiners) | CSV contract change; today roster joiners get no welcome email |
| Graph `$batch` in the stage functions | Performance; needs a refactor of the engine |
| Scheduled leavers: `lastDay` column + timer function | The engine already returns 202 for future-dated leavers but nothing processes them yet |
| Separate dev/prod environments with approval gates | Not needed for the demo |
| Separate, lower-privilege OIDC identity for PR what-if | v2 uses one deploy identity (Contributor on the RG) for both what-if and deploy, so anyone with write access could run arbitrary Azure commands from a PR. Fine while the owner is the only writer |
| Guest invitations (`userType`, sponsor, end date) | Different lifecycle from the HR roster |
| Observability: custom events, KQL workbook, failure-rate alert | v2 ships with basic App Insights |
| Public demo mode (old Day 6: public read-only plan, apply behind an access code, demo limits, nightly cleanup of `demo-` users, Turnstile) | Cut from v2 for the lockdown (see "Day 6 outcome"). Would add the project's only hard-delete path |
| PowerShell 7.6 once GA | One-line Bicep parameter change |

### v3: Product
| Item | Note |
|---|---|
| Hybrid support via Entra API-driven inbound provisioning (`/bulkUpload`) | Needs Entra ID P1 (included in Business Premium) + provisioning agent on a Windows Server |
| HR system connectors (e.g. BambooHR API) | Scheduled sync instead of CSV upload |
| Multi-tenant SaaS | Multi-tenant app registration, consent flows, publisher verification |
| Approval workflow | e.g. manager approves leavers before apply |
