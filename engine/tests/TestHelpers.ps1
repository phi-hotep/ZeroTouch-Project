<#
    Shared Pester helpers: Microsoft Graph stubs + test-data builders.

    CI does not install the Graph SDK, so every Graph cmdlet the engine calls is
    defined here as a stub function (a function also wins over an installed cmdlet,
    so local runs never reach a real tenant). Tests then Mock the read stubs with
    data. Every WRITE stub throws: if any code path writes, the test fails even
    without an explicit assertion.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalFunctions', '', Justification = 'Graph stubs must be visible to the modules under test')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the real cmdlets for Pester parameter filters')]
param()

# ---- read stubs (mocked per test) --------------------------------------------
function global:Get-MgContext { [CmdletBinding()] param([Parameter(ValueFromRemainingArguments)]$Rest) }
function global:Get-MgOrganization { [CmdletBinding()] param($Property, [Parameter(ValueFromRemainingArguments)]$Rest) }
function global:Get-MgUser {
    [CmdletBinding()]
    param($UserId, $Filter, [switch]$All, $Property, $ExpandProperty, $ConsistencyLevel, $CountVariable,
        [Parameter(ValueFromRemainingArguments)]$Rest)
}
function global:Get-MgGroup { [CmdletBinding()] param($GroupId, $Property, [Parameter(ValueFromRemainingArguments)]$Rest) }
function global:Get-MgGroupMember { [CmdletBinding()] param($GroupId, [switch]$All, [Parameter(ValueFromRemainingArguments)]$Rest) }
function global:Get-MgUserMemberOf { [CmdletBinding()] param($UserId, [switch]$All, [Parameter(ValueFromRemainingArguments)]$Rest) }
function global:Get-MgSubscribedSku { [CmdletBinding()] param([switch]$All, [Parameter(ValueFromRemainingArguments)]$Rest) }
function global:Get-MgUserLicenseDetail { [CmdletBinding()] param($UserId, [Parameter(ValueFromRemainingArguments)]$Rest) }
function global:Get-MgUserManager { [CmdletBinding()] param($UserId, [Parameter(ValueFromRemainingArguments)]$Rest) }

# ---- write stubs: must never be reached by a read-only path -------------------
$script:GraphWriteCommands = @(
    'New-MgUser', 'Update-MgUser', 'Remove-MgUser', 'Set-MgUserLicense',
    'New-MgGroupMemberByRef', 'Remove-MgGroupMemberByRef', 'Revoke-MgUserSignInSession',
    'Set-MgUserManagerByRef', 'Remove-MgUserManagerByRef', 'Invoke-MgGraphRequest', 'Connect-MgGraph'
)
foreach ($name in $script:GraphWriteCommands) {
    $body = "[CmdletBinding()] param(`$UserId, `$EmployeeId, `$EmployeeType, `$Department, `$JobTitle, `$AccountEnabled, `$GroupId, `$DirectoryObjectId, `$BodyParameter, `$AddLicenses, `$RemoveLicenses, [Parameter(ValueFromRemainingArguments)]`$Rest) throw 'Graph WRITE call reached: $name'"
    Set-Item -Path "function:global:$name" -Value ([scriptblock]::Create($body))
}

# ---- outbound HTTP: email (Resend) goes through Invoke-RestMethod ----------------
# Throws unless a test mocks it, so no test can ever send a real email.
function global:Invoke-RestMethod {
    [CmdletBinding()]
    param($Method, $Uri, $Headers, $ContentType, $Body, [Parameter(ValueFromRemainingArguments)]$Rest)
    throw "HTTP call reached: Invoke-RestMethod $Method $Uri"
}

# ---- builders ---------------------------------------------------------------------
$script:G = @{
    All   = 'aaaaaaaa-0000-0000-0000-000000000001'
    Eng   = 'eeeeeeee-0000-0000-0000-000000000001'
    Sales = '5a1e5000-0000-0000-0000-000000000001'
    Fin   = 'f1000000-0000-0000-0000-000000000001'
    Other = '07e40000-0000-0000-0000-000000000001'   # unmanaged group
}
$script:SkuDev = @{ Id = 'deadbeef-0000-0000-0000-000000000001'; Name = 'POWERAPPS_DEV' }

function New-TestConfig {
    param([string[]]$EngineeringSkus = @('POWERAPPS_DEV'))
    [pscustomobject]@{
        upnDomain       = 'contoso.test'
        usageLocation   = 'CA'
        defaultGroupIds = @($script:G.All)
        departments     = [pscustomobject]@{
            Engineering = [pscustomobject]@{ groupIds = @($script:G.Eng); licenseSkus = $EngineeringSkus; upnFormat = '{givenName}.{surname}' }
            Sales       = [pscustomobject]@{ groupIds = @($script:G.Sales); licenseSkus = @(); upnFormat = '{givenName}.{surname}' }
            Finance     = [pscustomobject]@{ groupIds = @($script:G.Fin); licenseSkus = @() }
        }
        offboarding     = [pscustomobject]@{ resetPassword = $true; removeAllLicenses = $true; removeFromAllGroups = $true; groupExclusions = @() }
    }
}

function New-TestUser {
    param(
        [string]$Id, [string]$Upn, [string]$EmployeeId, [string]$EmployeeType = 'ZeroTouch',
        [string]$Department = 'Engineering', [string]$JobTitle = 'Developer',
        [bool]$Enabled = $true, [bool]$Synced = $false, [string]$ManagerId, [string[]]$SkuIds = @()
    )
    [pscustomobject]@{
        Id                    = $Id
        UserPrincipalName     = $Upn
        DisplayName           = $Upn
        Department            = $Department
        JobTitle              = $JobTitle
        EmployeeId            = $EmployeeId
        EmployeeType          = $EmployeeType
        AccountEnabled        = $Enabled
        OnPremisesSyncEnabled = if ($Synced) { $true } else { $null }
        UserType              = 'Member'
        AssignedLicenses      = @($SkuIds | ForEach-Object { [pscustomobject]@{ SkuId = $_ } })
        Manager               = if ($ManagerId) { [pscustomobject]@{ Id = $ManagerId } } else { $null }
    }
}

function New-TestSku {
    param([string]$Id = $script:SkuDev.Id, [string]$Name = $script:SkuDev.Name, [int]$Enabled = 10, [int]$Consumed = 2)
    [pscustomobject]@{ SkuId = $Id; SkuPartNumber = $Name; PrepaidUnits = [pscustomobject]@{ Enabled = $Enabled }; ConsumedUnits = $Consumed }
}

function New-TestCsv {
    # Rows are hashtables; missing columns become empty cells.
    param([hashtable[]]$Rows, [string[]]$Columns = @('employeeId', 'givenName', 'surname', 'department', 'jobTitle', 'usageLocation', 'managerEmployeeId', 'startDate'))
    $lines = @($Columns -join ',')
    foreach ($r in $Rows) { $lines += (($Columns | ForEach-Object { if ($r.ContainsKey($_)) { $r[$_] } else { '' } }) -join ',') }
    return ($lines -join "`n")
}
