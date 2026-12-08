<#
    ZeroTouch.Common.psm1
    ---------------------
    Shared core for the ZeroTouch Identity Lifecycle Engine. Both the onboarding and
    offboarding modules depend on THIS — not on each other. Single source of truth for:

        Write-ZtLog        timestamped console + best-effort file logging
        Get-ZtConfig       loads config from ZT_CONFIG_JSON or config.json (cached)
        Get-ZtSecret       vault-first / env-var fallback secret resolution
        Connect-ZtGraph    app-only Microsoft Graph connection (idempotent)
        Send-ZtEmail       sends email through Resend (simulated when no key)
        New-ZtPassword     complex temp password generator
        Get-ZtWritableDir  resolves a writable directory (ZT_LOG_DIR / TEMP / script dir)
        Get-ZtDepartmentRule / -RuleSet  department -> groups, license SKUs, UPN format
        Get-ZtUserPrincipalName  UPN + mailNickname for a new user

    Requires (PowerShell 7+): Microsoft.Graph.* submodules,
    Microsoft.PowerShell.SecretManagement, Microsoft.PowerShell.SecretStore.

    Azure Functions note: the deployed code filesystem (wwwroot) is READ-ONLY. All
    file writes go through Get-ZtWritableDir, which honours the ZT_LOG_DIR environment
    variable (set in profile.ps1) and degrades gracefully — a failed file write never
    aborts a run, because the console log is already captured by Application Insights.
#>

Set-StrictMode -Version Latest

# Module-scoped cache so Get-ZtConfig doesn't re-read/parse the file on every call.
$script:ZtConfigCache = $null

function Get-ZtProp {
    <#
        Safe property read that works whether InputObject is a [pscustomobject] or a
        [Hashtable]/IDictionary. Returns the property's value if present, otherwise the
        supplied default (null by default). Needed because under
        Set-StrictMode -Version Latest, reading a missing property on a [pscustomobject]
        throws — and a plain .PSObject.Properties[$Name] lookup silently fails on a
        Hashtable (it only sees the Hashtable type's own members, not its dynamic keys).
        This one function handles both shapes correctly.
    #>
    param(
        [Parameter(Mandatory)][AllowNull()]$InputObject,
        [Parameter(Mandatory)][string]$Name,
        $Default = $null
    )
    if ($null -eq $InputObject) { return $Default }

    if ($InputObject -is [System.Collections.IDictionary]) {
        foreach ($key in $InputObject.Keys) {
            if ($key -ieq $Name) { return $InputObject[$key] }
        }
        return $Default
    }

    $prop = $InputObject.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $Default
}

function Get-ZtWritableDir {
    <#
        Resolves a writable directory for logs / tombstones, in priority order:
          1. $env:ZT_LOG_DIR                  (set by profile.ps1 in Azure)
          2. <system temp>/zerotouch          (works locally and in Azure)
          3. $PSScriptRoot/<SubDir>           (dev fallback on a writable checkout)
        Returns $null if none can be created — callers must treat file logging as
        best-effort and never depend on the return value being non-null.
    #>
    param([string]$SubDir = 'logs')

    $candidates = @()
    if ($env:ZT_LOG_DIR)  { $candidates += (Join-Path $env:ZT_LOG_DIR $SubDir) }
    $sysTemp = [System.IO.Path]::GetTempPath()
    if ($sysTemp)         { $candidates += (Join-Path (Join-Path $sysTemp 'zerotouch') $SubDir) }
    if ($PSScriptRoot)    { $candidates += (Join-Path $PSScriptRoot $SubDir) }

    foreach ($dir in $candidates) {
        try {
            if (-not (Test-Path $dir)) {
                New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
            }
            # Confirm we can actually write, not just create the folder.
            $probe = Join-Path $dir '.zt-write-probe'
            [System.IO.File]::WriteAllText($probe, 'ok')
            Remove-Item $probe -Force -ErrorAction SilentlyContinue
            return $dir
        }
        catch {
            continue  # try the next candidate
        }
    }
    return $null
}

function Write-ZtLog {
    <#
        Timestamped console logging (always) + best-effort file logging (never fatal).
        Levels: INFO / WARN / ERROR. The console line is what Application Insights
        captures in Azure; the file is a convenience for local runs.
    #>
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )
    $ts   = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    $line = "[$ts] [$Level] $Message"

    switch ($Level) {
        'ERROR' { Write-Host $line -ForegroundColor Red }
        'WARN'  { Write-Host $line -ForegroundColor Yellow }
        default { Write-Host $line -ForegroundColor Gray }
    }

    # Best-effort file write. A read-only filesystem (Azure wwwroot) must NOT crash a run.
    try {
        $logDir = Get-ZtWritableDir -SubDir 'logs'
        if ($logDir) {
            $logFile = Join-Path $logDir ('lifecycle-{0}.log' -f (Get-Date -Format 'yyyy-MM-dd'))
            Add-Content -Path $logFile -Value $line -ErrorAction Stop
        }
    }
    catch {
        # Swallow — console already carries the message; file logging is optional.
    }
}

function Get-ZtConfig {
    <#
        Loads the engine config and caches it. Sources, in priority order:
          1. $env:ZT_CONFIG_JSON   the whole config as a JSON string. In Azure this is an
                                   App Setting fed by a Bicep parameter (infra/), so the
                                   deployed config is declared, not copied by hand.
          2. config.json           (gitignored) beside this module. Local runs and
                                   'func start' use this.
        The env var wins on purpose: azure-function/.funcignore keeps shared/config.json
        out of the deploy package, but even if a stale copy slipped in, Azure would still
        run on the Bicep-declared config. Throws a helpful error if neither source exists.
        Pass -Force to bypass the cache.
    #>
    param([switch]$Force)

    if ($script:ZtConfigCache -and -not $Force) { return $script:ZtConfigCache }

    if ($env:ZT_CONFIG_JSON) {
        try {
            $script:ZtConfigCache = $env:ZT_CONFIG_JSON | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            throw "ZT_CONFIG_JSON is set but is not valid JSON: $($_.Exception.Message)"
        }
        return $script:ZtConfigCache
    }

    $path = Join-Path $PSScriptRoot 'config.json'
    if (-not (Test-Path $path)) {
        throw "No config found: ZT_CONFIG_JSON is not set and config.json is not next to " +
              "ZeroTouch.Common.psm1 ($PSScriptRoot). Locally: copy config.sample.json to " +
              "config.json and fill it in. In Azure: set the ztConfigJson Bicep parameter."
    }
    $script:ZtConfigCache = Get-Content $path -Raw | ConvertFrom-Json
    return $script:ZtConfigCache
}

#region department rules ------------------------------------------------------

# A real Entra object id. Filters out the all-zeros placeholder and the
# '<... group object id>' placeholders of config.sample.json.
$script:ZtGuidPattern = '^(?!0{8}-0{4}-0{4}-0{4}-0{12}$)[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'

function Get-ZtConfiguredGroupId {
    # Keeps only real object ids from a config array, de-duplicated, order kept.
    param($Value)
    $seen = [System.Collections.Generic.List[string]]::new()
    foreach ($v in @($Value)) {
        if ($v -and "$v" -match $script:ZtGuidPattern -and -not $seen.Contains("$v".ToLower())) {
            $seen.Add("$v".ToLower())
        }
    }
    return $seen.ToArray()
}

function Get-ZtDepartmentRuleSet {
    <#
        Returns every configured department rule. The single place that reads
        department config, shared by Joiner, Mover and the roster plan so that the
        plan always describes exactly what apply will do.

        Source: the v2 'departments' section. Legacy fallback when it is absent: the
        v1 'departmentGroupMap' + global 'licenseSkuPartNumber', so a deployed config
        that predates v2 keeps working.

        Each rule: Department, GroupIds (defaults + department), DepartmentGroupIds,
        LicenseSkus, UpnFormat.
    #>
    param($Config = (Get-ZtConfig))

    $defaults = [string[]]@(Get-ZtConfiguredGroupId (Get-ZtProp $Config 'defaultGroupIds'))
    $rules    = [System.Collections.Generic.List[object]]::new()

    $departments = Get-ZtProp $Config 'departments'
    if ($departments) {
        $entries = if ($departments -is [System.Collections.IDictionary]) {
            $departments.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Name = $_.Key; Value = $_.Value } }
        } else { $departments.PSObject.Properties }
        foreach ($p in $entries) {
            $deptGroups = [string[]]@(Get-ZtConfiguredGroupId (Get-ZtProp $p.Value 'groupIds'))
            $skus       = @(@(Get-ZtProp $p.Value 'licenseSkus') | Where-Object { $_ })
            $fmt        = Get-ZtProp $p.Value 'upnFormat'
            $rules.Add([pscustomobject]@{
                    Department         = [string]$p.Name
                    GroupIds           = [string[]]@(Get-ZtConfiguredGroupId (@($defaults) + @($deptGroups)))
                    DepartmentGroupIds = $deptGroups
                    LicenseSkus        = [string[]]$skus
                    UpnFormat          = if ($fmt) { [string]$fmt } else { '{givenName}.{surname}' }
                })
        }
        return $rules.ToArray()
    }

    # Legacy v1 shape.
    $legacySku = Get-ZtProp $Config 'licenseSkuPartNumber'
    $map       = Get-ZtProp $Config 'departmentGroupMap'
    if ($map) {
        $entries = if ($map -is [System.Collections.IDictionary]) {
            $map.GetEnumerator() | ForEach-Object { [pscustomobject]@{ Name = $_.Key; Value = $_.Value } }
        } else { $map.PSObject.Properties }
        foreach ($p in $entries) {
            $deptGroups = [string[]]@(Get-ZtConfiguredGroupId $p.Value)
            $rules.Add([pscustomobject]@{
                    Department         = [string]$p.Name
                    GroupIds           = [string[]]@(Get-ZtConfiguredGroupId (@($defaults) + @($deptGroups)))
                    DepartmentGroupIds = $deptGroups
                    LicenseSkus        = [string[]]@(@($legacySku) | Where-Object { $_ })
                    UpnFormat          = '{givenName}.{surname}'
                })
        }
    }
    return $rules.ToArray()
}

function Get-ZtDepartmentRule {
    <#
        The rule for one department (exact, case-sensitive match on the config key,
        like the roster contract says). Known = $false when the department is not
        configured: the rule then grants the default groups only (and, on a legacy
        config, the global license), which is what v1 Joiner/Mover always did.
    #>
    param(
        [AllowEmptyString()][AllowNull()][string]$Department,
        $Config = (Get-ZtConfig)
    )
    foreach ($rule in (Get-ZtDepartmentRuleSet -Config $Config)) {
        if ($rule.Department -ceq $Department) {
            $rule | Add-Member -NotePropertyName Known -NotePropertyValue $true -Force
            return $rule
        }
    }

    $legacySku = if (Get-ZtProp $Config 'departments') { $null } else { Get-ZtProp $Config 'licenseSkuPartNumber' }
    return [pscustomobject]@{
        Department         = $Department
        GroupIds           = [string[]]@(Get-ZtConfiguredGroupId (Get-ZtProp $Config 'defaultGroupIds'))
        DepartmentGroupIds = [string[]]@()
        LicenseSkus        = [string[]]@(@($legacySku) | Where-Object { $_ })
        UpnFormat          = '{givenName}.{surname}'
        Known              = $false
    }
}

function Get-ZtUserPrincipalName {
    <#
        Computes the UPN and mailNickname for a new user from a upnFormat
        ('{givenName}.{surname}' by default). Accents are folded (Zoë -> zoe), then
        the result is lowercased and stripped to [a-z0-9.].
    #>
    param(
        [Parameter(Mandatory)][string]$GivenName,
        [Parameter(Mandatory)][string]$Surname,
        [string]$UpnFormat = '{givenName}.{surname}',
        [Parameter(Mandatory)][string]$Domain
    )
    $raw = $UpnFormat -replace '\{givenName\}', $GivenName -replace '\{surname\}', $Surname

    $decomposed = $raw.Normalize([Text.NormalizationForm]::FormD)
    $folded = -join ($decomposed.ToCharArray() | Where-Object {
            [Globalization.CharUnicodeInfo]::GetUnicodeCategory($_) -ne [Globalization.UnicodeCategory]::NonSpacingMark
        })
    $nick = ($folded.ToLowerInvariant() -replace '[^a-z0-9.]', '').Trim('.')
    $nick = $nick -replace '\.{2,}', '.'

    return [pscustomobject]@{ MailNickname = $nick; UserPrincipalName = "$nick@$Domain" }
}

#endregion

function Test-ZtManagedUser {
    <#
        The one definition of ZeroTouch's managed scope (v2 rule 1): employeeId set
        AND employeeType exactly 'ZeroTouch' (case-sensitive). Roster sync and the
        single-request Mover/Leaver both use it; nobody outside it is ever changed.
        $User is a Graph user object (or any object with EmployeeId/EmployeeType).
    #>
    param([Parameter(Mandatory)][AllowNull()]$User)
    if ($null -eq $User) { return $false }
    $employeeId   = "$(Get-ZtProp $User 'EmployeeId')".Trim()
    $employeeType = "$(Get-ZtProp $User 'EmployeeType')".Trim()
    return [bool]$employeeId -and ($employeeType -ceq 'ZeroTouch')
}

function Get-ZtSecret {
    <#
        Resolves a secret from the SecretManagement vault first, then falls back to an
        environment variable (dashes become underscores: Zt-ClientId -> Zt_ClientId).
        In Azure, the four secrets are App Settings (env vars), so the vault is skipped
        and the env-var fallback resolves them. Locally, Setup-Secrets.ps1 stores them
        in the encrypted SecretStore vault.
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [switch]$AsSecureString
    )

    $value   = $null
    $envName = $Name -replace '-', '_'

    if (Get-Command Get-Secret -ErrorAction SilentlyContinue) {
        try { $value = Get-Secret -Name $Name -ErrorAction Stop } catch { $value = $null }
    }
    if ($null -eq $value) {
        $envVal = [Environment]::GetEnvironmentVariable($envName)
        if ($envVal) { $value = $envVal }
    }
    if ($null -eq $value) {
        throw "Secret '$Name' not found in the vault or in environment variable '$envName'. " +
              "Locally: run Setup-Secrets.ps1. In Azure: set it as a Function App App Setting."
    }

    if ($AsSecureString) {
        if ($value -is [securestring]) { return $value }
        return (ConvertTo-SecureString ([string]$value) -AsPlainText -Force)
    }
    if ($value -is [securestring]) {
        return ([System.Net.NetworkCredential]::new('', $value)).Password
    }
    return [string]$value
}

function Connect-ZtGraph {
    <#
        App-only (client credentials) connection to Microsoft Graph. Idempotent:
        reuses the existing context on a warm worker / within the same session.
    #>
    [CmdletBinding()]
    param()

    if (Get-MgContext -ErrorAction SilentlyContinue) { return }  # already connected

    $tenantId = Get-ZtSecret -Name 'Zt-TenantId'
    $clientId = Get-ZtSecret -Name 'Zt-ClientId'
    $secret   = Get-ZtSecret -Name 'Zt-ClientSecret' -AsSecureString
    $cred     = [System.Management.Automation.PSCredential]::new($clientId, $secret)

    Connect-MgGraph -TenantId $tenantId -ClientSecretCredential $cred -NoWelcome -ErrorAction Stop
    Write-ZtLog "Connected to Microsoft Graph (tenant $tenantId)." -Level INFO
}

function Send-ZtEmail {
    <#
        The one place that sends email: Resend's REST API (POST /emails, Bearer key).
        Every caller (welcome email, offboarding report, roster apply summary) goes
        through here, so swapping provider means changing only this function.

        From must be on the domain verified in Resend. ReplyTo matters because the
        sending subdomain receives no mail: replies would bounce without it.

        No key configured (Zt-EmailApiKey missing or blank) -> SIMULATED, zero HTTP
        calls, so local runs and demos work without an email provider. A send
        failure is logged and returned, never thrown: email is the last stage of
        every pipeline and must not undo or abort the identity work before it.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string[]]$To,
        [Parameter(Mandatory)][string]$From,
        [string]$FromName,
        [Parameter(Mandatory)][string]$Subject,
        [Parameter(Mandatory)][string]$Text,
        [string]$Html,
        [string]$ReplyTo
    )

    $recipients = $To -join ', '

    $apiKey = $null
    try { $apiKey = Get-ZtSecret -Name 'Zt-EmailApiKey' } catch { $apiKey = $null }
    if ([string]::IsNullOrWhiteSpace($apiKey)) {
        Write-ZtLog "No email API key configured. SIMULATING email '$Subject' to $recipients." -Level WARN
        return [pscustomobject]@{ Sent = $false; Simulated = $true; Id = $null; Reason = 'No email API key' }
    }

    $payload = [ordered]@{
        from    = if ($FromName) { "$FromName <$From>" } else { $From }
        to      = @($To)
        subject = $Subject
        text    = $Text
    }
    if ($Html)    { $payload.html     = $Html }
    if ($ReplyTo) { $payload.reply_to = $ReplyTo }

    if (-not $PSCmdlet.ShouldProcess($recipients, "Send email '$Subject'")) {
        return [pscustomobject]@{ Sent = $false; Simulated = $false; Id = $null; Reason = 'WhatIf' }
    }

    # UTF-8 bytes, so accented names and typographic characters survive on every
    # PowerShell version (a string body is not UTF-8 by default on older 7.x).
    $body = [System.Text.Encoding]::UTF8.GetBytes(($payload | ConvertTo-Json -Depth 5))
    try {
        $resp = Invoke-RestMethod -Method Post -Uri 'https://api.resend.com/emails' `
                    -Headers @{ Authorization = "Bearer $apiKey" } `
                    -ContentType 'application/json; charset=utf-8' -Body $body -ErrorAction Stop
        $id = Get-ZtProp $resp 'id'
        Write-ZtLog "Email '$Subject' accepted by Resend for $recipients (id $id)." -Level INFO
        return [pscustomobject]@{ Sent = $true; Simulated = $false; Id = $id; Reason = 'Accepted by Resend (HTTP 200)' }
    }
    catch {
        Write-ZtLog "Email '$Subject' to $recipients failed: $($_.Exception.Message)" -Level ERROR
        return [pscustomobject]@{ Sent = $false; Simulated = $false; Id = $null; Reason = $_.Exception.Message }
    }
}

function New-ZtPassword {
    <# Generates a complex temp password. Excludes ambiguous chars (0/O, 1/l/I). #>
    param([int]$Length = 16)

    if ($Length -lt 8) { $Length = 8 }  # guard: room for one of each class + entropy

    $upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ'
    $lower = 'abcdefghijkmnpqrstuvwxyz'
    $digit = '23456789'
    $sym   = '!@#$%^&*-_'
    $all   = $upper + $lower + $digit + $sym

    # guarantee one of each character class
    $chars = [System.Collections.Generic.List[char]]::new()
    $chars.Add($upper[(Get-Random -Maximum $upper.Length)])
    $chars.Add($lower[(Get-Random -Maximum $lower.Length)])
    $chars.Add($digit[(Get-Random -Maximum $digit.Length)])
    $chars.Add($sym[(Get-Random   -Maximum $sym.Length)])

    while ($chars.Count -lt $Length) {
        $chars.Add($all[(Get-Random -Maximum $all.Length)])
    }
    # shuffle so the guaranteed-class chars aren't always in the first four positions
    return (-join ($chars | Sort-Object { Get-Random }))
}

Export-ModuleMember -Function `
    Write-ZtLog, Get-ZtConfig, Get-ZtSecret, Connect-ZtGraph, Send-ZtEmail, New-ZtPassword, Get-ZtWritableDir, Get-ZtProp,
    Get-ZtDepartmentRuleSet, Get-ZtDepartmentRule, Get-ZtUserPrincipalName, Test-ZtManagedUser
