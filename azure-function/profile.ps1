# profile.ps1
# Runs ONCE per cold start of each PowerShell worker. Loads the engine so it's
# ready for every invocation the worker handles. On a warm worker, invocations
# reuse the already-loaded module and the existing Graph context.

Set-StrictMode -Version Latest

# The deployed code (wwwroot) is READ-ONLY. Point file logging + tombstones at a
# writable temp folder. The console log is always captured by Application Insights
# regardless, so this is a convenience, not a dependency.
# GetTempPath() rather than $env:TEMP: Flex Consumption is Linux, where TEMP is unset.
$env:ZT_LOG_DIR = Join-Path ([System.IO.Path]::GetTempPath()) 'zerotouch'

# Load the unified router (which cascades to Common + Onboarding + Offboarding).
# $PSScriptRoot here is the Function App root, so the engine lives in ./shared.
$enginePath = Join-Path $PSScriptRoot 'shared/ZeroTouchLifecycle.psm1'
if (Test-Path $enginePath) {
    Import-Module $enginePath -Force
    # Roster sync (BulkImport). Depends on Common only, like the router.
    Import-Module (Join-Path $PSScriptRoot 'shared/ZeroTouchRoster.psm1') -Force
    Write-Host "ZeroTouch: engine loaded (profile.ps1)."
} else {
    Write-Host "ZeroTouch: WARNING: engine not found at $enginePath. Did you run scripts/Copy-Engine.ps1 before deploying?"
}

# Graph connection is made on demand inside Invoke-ZtLifecycle (Connect-ZtGraph is
# idempotent and reuses the context on a warm worker).
