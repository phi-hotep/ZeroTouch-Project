<#
    Set-ZtKeyVaultSecrets.ps1
    -------------------------
    One-time (or on rotation) seeding of the Function's Key Vault from your LOCAL
    SecretStore vault (the one engine/Setup-Secrets.ps1 fills). Secrets therefore never
    pass through Bicep parameters, deployment history or CI.

    Secret names match what the Function App's Key Vault references expect:
        Zt-TenantId, Zt-ClientId, Zt-ClientSecret, Zt-EmailApiKey (optional, Resend)

    Prereqs:
      - 'az login' done, and YOUR identity holds 'Key Vault Secrets Officer' on the
        vault (pass your object id as the deployerPrincipalId Bicep parameter, or
        assign it by hand). A fresh role assignment can take a few minutes to apply;
        this script retries on 403.
      - Microsoft.PowerShell.SecretManagement + the local vault from Setup-Secrets.ps1.

    Usage:
        ./scripts/Set-ZtKeyVaultSecrets.ps1 -KeyVaultName <kv-name from the deployment outputs>

    After seeding, restart the Function App so its Key Vault references re-resolve:
        az functionapp restart --name <function-app> --resource-group <rg>
#>
#Requires -Modules Microsoft.PowerShell.SecretManagement
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$KeyVaultName,
    [string]$LocalVaultName = 'ZeroTouch',
    [int]$MaxAttempts = 6,
    [int]$RetryDelaySeconds = 20
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$required = 'Zt-TenantId', 'Zt-ClientId', 'Zt-ClientSecret'
$optional = 'Zt-EmailApiKey'

function Get-LocalSecretPlain {
    param([string]$Name)
    try { $v = Get-Secret -Name $Name -Vault $LocalVaultName -ErrorAction Stop } catch { return $null }
    if ($v -is [securestring]) { $v = [System.Net.NetworkCredential]::new('', $v).Password }
    if ([string]::IsNullOrWhiteSpace([string]$v)) { return $null }
    return [string]$v
}

function Set-KvSecret {
    <#
        Writes one secret. The value goes through a temp file (--file), never the
        command line, so it doesn't show up in process listings or shell history.
    #>
    param([string]$Name, [string]$Value)

    $tmpDir = Join-Path ([System.IO.Path]::GetTempPath()) ("zt-kv-" + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmpDir | Out-Null
    $tmpFile = Join-Path $tmpDir 'value'
    try {
        [System.IO.File]::WriteAllText($tmpFile, $Value, [System.Text.UTF8Encoding]::new($false))
        for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
            $out = & az keyvault secret set --vault-name $KeyVaultName --name $Name `
                --file $tmpFile --encoding utf-8 --query id -o tsv 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host "Set $Name" -ForegroundColor Green
                return
            }
            $isRbacLag = "$out" -match 'Forbidden|ForbiddenByRbac|403'
            if (-not $isRbacLag -or $attempt -eq $MaxAttempts) {
                throw "az keyvault secret set $Name failed (exit $LASTEXITCODE):`n$out"
            }
            Write-Host "403 on $Name (role assignment still propagating?). Retry $attempt/$MaxAttempts in ${RetryDelaySeconds}s..." -ForegroundColor Yellow
            Start-Sleep -Seconds $RetryDelaySeconds
        }
    }
    finally {
        Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$account = az account show 2>$null | ConvertFrom-Json
if (-not $account) { throw "Not logged in. Run 'az login' first." }

foreach ($name in $required) {
    $value = Get-LocalSecretPlain $name
    if (-not $value) { throw "Secret '$name' not found in local vault '$LocalVaultName'. Run engine/Setup-Secrets.ps1 first." }
    Set-KvSecret -Name $name -Value $value
}

$emailKey = Get-LocalSecretPlain $optional
if ($emailKey) {
    Set-KvSecret -Name $optional -Value $emailKey
    Write-Host "Email key stored. Deploy with enableEmail = true so the Function references it." -ForegroundColor Cyan
} else {
    Write-Host "No $optional in the local vault. Skipped (keep enableEmail = false; email will SIMULATE)." -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Done. Restart the Function App so Key Vault references re-resolve." -ForegroundColor Cyan
