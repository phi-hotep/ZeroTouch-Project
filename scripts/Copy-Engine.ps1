<#
    Copy-Engine.ps1
    ---------------
    Prepares azure-function/ for 'func start' (local) or 'func azure functionapp
    publish' (deploy):
      1. copies the engine modules + your filled-in config.json into shared/
         (.funcignore keeps shared/config.json out of the deploy package; Azure gets
         its config from the ZT_CONFIG_JSON App Setting instead)
      2. bundles the pinned Microsoft Graph submodules into Modules/. Flex Consumption
         has no managed dependencies, so the modules must ship inside the package.
         Skipped when the pinned version is already there; -Force re-downloads.

    Run it before every 'func start' / publish, and any time an engine module changes.

    Usage (from the repo root or scripts/):
        ./scripts/Copy-Engine.ps1
        ./scripts/Copy-Engine.ps1 -SkipModules     # engine only (fast)
#>
[CmdletBinding()]
param(
    [switch]$SkipModules,
    [switch]$Force
)

# Pinned: every deploy ships exactly these. Bump deliberately; all five move together
# because the Graph submodules require the matching Microsoft.Graph.Authentication.
$GraphVersion = '2.41.2'
$GraphModules = @(
    'Microsoft.Graph.Authentication'
    'Microsoft.Graph.Users'
    'Microsoft.Graph.Users.Actions'
    'Microsoft.Graph.Groups'
    'Microsoft.Graph.Identity.DirectoryManagement'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot   = Split-Path $PSScriptRoot -Parent
$engineDir  = Join-Path $repoRoot 'engine'
$sharedDir  = Join-Path $repoRoot 'azure-function/shared'

if (-not (Test-Path $sharedDir)) { New-Item -ItemType Directory -Path $sharedDir -Force | Out-Null }

# Copy the engine modules (not the CLI/watcher scripts — the Function only needs the engine).
$modules = 'ZeroTouch.Common.psm1', 'ZeroTouchOnboarding.psm1', 'ZeroTouchOffboarding.psm1',
           'ZeroTouchLifecycle.psm1', 'ZeroTouchRoster.psm1'
foreach ($m in $modules) {
    $src = Join-Path $engineDir $m
    if (-not (Test-Path $src)) { throw "Missing engine module: $src" }
    Copy-Item $src $sharedDir -Force
    Write-Host "Copied $m" -ForegroundColor Green
}

# Copy config.json (your filled-in one, NOT the sample).
$configSrc = Join-Path $engineDir 'config.json'
if (Test-Path $configSrc) {
    Copy-Item $configSrc $sharedDir -Force
    Write-Host "Copied config.json" -ForegroundColor Green
} else {
    Write-Host "WARNING: engine/config.json not found. Copy config.sample.json to config.json and fill it in first." -ForegroundColor Yellow
}

if (-not $SkipModules) {
    $modulesDir = Join-Path $repoRoot 'azure-function/Modules'
    if (-not (Test-Path $modulesDir)) { New-Item -ItemType Directory -Path $modulesDir -Force | Out-Null }

    foreach ($name in $GraphModules) {
        $target = Join-Path (Join-Path $modulesDir $name) $GraphVersion
        if ((Test-Path $target) -and -not $Force) {
            Write-Host "Module $name $GraphVersion already bundled" -ForegroundColor Gray
            continue
        }
        Write-Host "Bundling $name $GraphVersion ..." -ForegroundColor Green
        # Save-Module also pulls the matching Microsoft.Graph.Authentication dependency.
        Save-Module -Name $name -RequiredVersion $GraphVersion -Path $modulesDir -Repository PSGallery -Force
    }

    # Drop any other bundled versions so the package ships exactly one per module.
    Get-ChildItem $modulesDir -Directory | ForEach-Object {
        Get-ChildItem $_.FullName -Directory | Where-Object Name -NE $GraphVersion |
            ForEach-Object {
                Write-Host "Removing stale bundled $($_.Parent.Name) $($_.Name)" -ForegroundColor Yellow
                Remove-Item $_.FullName -Recurse -Force
            }
    }
}

Write-Host ""
Write-Host "azure-function/ is ready. Next: 'cd azure-function; func start' (local) or 'func azure functionapp publish <app>' (see docs/DEPLOYMENT.md)." -ForegroundColor Cyan
