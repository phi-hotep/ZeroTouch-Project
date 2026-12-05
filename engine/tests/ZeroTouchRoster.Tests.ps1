<#
    Pester tests for the roster plan engine (Get-ZtProvisioningPlan) and the
    one-time adoption (Invoke-ZtAdoption). All Graph calls are mocked; every write
    cmdlet is a throwing stub, so any write fails the run.

        Invoke-Pester ./engine/tests
#>

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module (Join-Path $PSScriptRoot '../ZeroTouchRoster.psm1') -Force

    # Builds the tenant the plan reads: users, group members, SKUs, sync status.
    function Set-TestTenant {
        param(
            [object[]]$Users = @(),
            [hashtable]$Members = @{},
            [object[]]$Skus = @((New-TestSku)),
            [bool]$Hybrid = $false,
            [hashtable]$MemberOf = @{},
            [hashtable]$GroupOverrides = @{}
        )
        $script:TenantUsers    = $Users
        $script:TenantMembers  = $Members
        $script:TenantSkus     = $Skus
        $script:TenantHybrid   = $Hybrid
        $script:TenantMemberOf = $MemberOf
        $script:TenantGroups   = $GroupOverrides
    }

    function Invoke-TestPlan {
        param([string]$Csv, $Config = (New-TestConfig), [double]$Threshold = 0.10)
        Get-ZtProvisioningPlan -CsvText $Csv -Config $Config -MassLeaveThreshold $Threshold
    }

    function Get-Row { param($Plan, [string]$EmployeeId) $Plan.rows | Where-Object employeeId -EQ $EmployeeId }
}

Describe 'ZeroTouchRoster' {

    BeforeEach {
        Set-TestTenant
        Mock -ModuleName ZeroTouchRoster Connect-ZtGraph { }
        Mock -ModuleName ZeroTouchRoster Write-ZtLog { }
        Mock -ModuleName ZeroTouchRoster Get-MgOrganization { [pscustomobject]@{ Id = 'org'; OnPremisesSyncEnabled = $script:TenantHybrid } }
        Mock -ModuleName ZeroTouchRoster Get-MgUser { $script:TenantUsers } -ParameterFilter { $All }
        Mock -ModuleName ZeroTouchRoster Get-MgSubscribedSku { $script:TenantSkus }
        Mock -ModuleName ZeroTouchRoster Get-MgGroup {
            if ($script:TenantGroups.ContainsKey($GroupId)) { return $script:TenantGroups[$GroupId] }
            [pscustomobject]@{ Id = $GroupId; DisplayName = "Group $GroupId"; GroupTypes = @(); OnPremisesSyncEnabled = $null }
        }
        Mock -ModuleName ZeroTouchRoster Get-MgGroupMember {
            @($script:TenantMembers[$GroupId]) | Where-Object { $_ } | ForEach-Object { [pscustomobject]@{ Id = $_ } }
        }
        Mock -ModuleName ZeroTouchRoster Get-MgUserMemberOf {
            @($script:TenantMemberOf[$UserId]) | Where-Object { $_ } | ForEach-Object {
                [pscustomobject]@{ Id = $_; AdditionalProperties = @{ '@odata.type' = '#microsoft.graph.group' } }
            }
        }
        foreach ($w in $script:GraphWriteCommands) { Mock -ModuleName ZeroTouchRoster $w { throw "Graph WRITE call reached" } }
    }

    Describe 'Get-ZtProvisioningPlan: actions' {

        It 'plans a Join for a new employeeId, with the department access and computed UPN' {
            $plan = Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Zoë'; surname = 'Lee'; department = 'Engineering'; usageLocation = 'CA' }))
            $row = Get-Row $plan 'E1'
            $row.action | Should -Be 'Join'
            $row.userPrincipalName | Should -Be 'zoe.lee@contoso.test'
            $row.groupsToAdd | Should -Be @($G.All, $G.Eng)
            $row.licensesToAdd | Should -Be @('POWERAPPS_DEV')
            $row.issues | Should -BeNullOrEmpty
            $plan.summary.join | Should -Be 1
        }

        It 'plans NoChange when attributes and access already match' {
            Set-TestTenant -Users @(New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1' -SkuIds $SkuDev.Id) `
                -Members @{ $G.All = @('u1'); $G.Eng = @('u1') }
            $plan = Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; jobTitle = 'Developer'; usageLocation = 'CA' }))
            (Get-Row $plan 'E1').action | Should -Be 'NoChange'
            $plan.summary.noChange | Should -Be 1
        }

        It 'plans a Move on a department change, mapped to group and license changes' {
            Set-TestTenant -Users @(New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1' -SkuIds $SkuDev.Id) `
                -Members @{ $G.All = @('u1'); $G.Eng = @('u1') }
            $plan = Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Sales'; usageLocation = 'CA' }))
            $row = Get-Row $plan 'E1'
            $row.action | Should -Be 'Move'
            $row.changes.attribute | Should -Be @('department')
            $row.groupsToAdd | Should -Be @($G.Sales)
            $row.groupsToRemove | Should -Be @($G.Eng)
            $row.licensesToRemove | Should -Be @('POWERAPPS_DEV')
            $row.userPrincipalName | Should -Be 'ada@contoso.test'
        }

        It 'plans a Move on a job title change' {
            Set-TestTenant -Users @(New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1' -SkuIds $SkuDev.Id) `
                -Members @{ $G.All = @('u1'); $G.Eng = @('u1') }
            $plan = Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; jobTitle = 'Lead'; usageLocation = 'CA' }))
            $row = Get-Row $plan 'E1'
            $row.action | Should -Be 'Move'
            $row.changes | Should -HaveCount 1
            $row.changes[0].to | Should -Be 'Lead'
            $row.groupsToAdd | Should -BeNullOrEmpty
        }

        It 'plans a Move on a manager change, resolved by employeeId' {
            Set-TestTenant -Users @(
                (New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1' -SkuIds $SkuDev.Id),
                (New-TestUser -Id 'm2' -Upn 'boss@contoso.test' -EmployeeId 'E2' -SkuIds $SkuDev.Id)
            ) -Members @{ $G.All = @('u1', 'm2'); $G.Eng = @('u1', 'm2') }
            $csv = New-TestCsv @(
                @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA'; managerEmployeeId = 'E2' },
                @{ employeeId = 'E2'; givenName = 'Big'; surname = 'Boss'; department = 'Engineering'; usageLocation = 'CA' })
            $plan = Invoke-TestPlan $csv
            $row = Get-Row $plan 'E1'
            $row.action | Should -Be 'Move'
            $row.manager.userPrincipalName | Should -Be 'boss@contoso.test'
            $row.changes.attribute | Should -Be @('manager')
            (Get-Row $plan 'E2').action | Should -Be 'NoChange'
        }

        It 'resolves a manager who is a joiner in the same file as pending' {
            $csv = New-TestCsv @(
                @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA'; managerEmployeeId = 'E2' },
                @{ employeeId = 'E2'; givenName = 'Big'; surname = 'Boss'; department = 'Engineering'; usageLocation = 'CA' })
            $row = Get-Row (Invoke-TestPlan $csv) 'E1'
            $row.manager.pending | Should -BeTrue
            $row.manager.userPrincipalName | Should -Be 'big.boss@contoso.test'
        }

        It 'warns (does not block) when the manager cannot be resolved' {
            $row = Get-Row (Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA'; managerEmployeeId = 'NOPE' }))) 'E1'
            $row.action | Should -Be 'Join'
            $row.issues.code | Should -Contain 'managerNotFound'
            $row.manager | Should -BeNullOrEmpty
        }

        It 'plans a Leave for a managed user missing from the roster, mirroring offboarding' {
            Set-TestTenant -Users @(
                (New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1' -SkuIds $SkuDev.Id),
                (New-TestUser -Id 'u2' -Upn 'bob@contoso.test' -EmployeeId 'E2' -SkuIds $SkuDev.Id)
            ) -Members @{ $G.All = @('u1', 'u2'); $G.Eng = @('u1', 'u2') } -MemberOf @{ u2 = @($G.All, $G.Eng, $G.Other) }
            $plan = Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; jobTitle = 'Developer'; usageLocation = 'CA' })) -Threshold 0.5
            $row = Get-Row $plan 'E2'
            $row.action | Should -Be 'Leave'
            $row.userPrincipalName | Should -Be 'bob@contoso.test'
            $row.groupsToRemove | Should -Be @($G.All, $G.Eng, $G.Other)
            $row.licensesToRemove | Should -Be @('POWERAPPS_DEV')
            $plan.summary.leave | Should -Be 1
        }

        It 'does not plan a Leave for a managed user who is already disabled' {
            Set-TestTenant -Users @(New-TestUser -Id 'u2' -Upn 'bob@contoso.test' -EmployeeId 'E2' -Enabled $false)
            $plan = Invoke-TestPlan (New-TestCsv @())
            $plan.rows | Should -BeNullOrEmpty
            $plan.summary.guardrailTriggered | Should -BeFalse
        }

        It 'reaches NoChange when the configured SKU does not exist in the tenant (simulated)' {
            Set-TestTenant -Users @(New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1') `
                -Members @{ $G.All = @('u1'); $G.Eng = @('u1') } -Skus @()
            $plan = Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' }))
            (Get-Row $plan 'E1').action | Should -Be 'NoChange'
            $lc = $plan.summary.licenseCheck | Where-Object skuPartNumber -EQ 'POWERAPPS_DEV'
            $lc.simulated | Should -BeTrue
            $lc.reason | Should -Be 'SKU not found in tenant'
        }
    }

    Describe 'Get-ZtProvisioningPlan: managed scope' {

        It 'never plans for, nor reports as leavers, users outside managed scope' {
            Set-TestTenant -Users @(
                (New-TestUser -Id 'admin' -Upn 'admin@contoso.test' -EmployeeId '' -EmployeeType ''),
                (New-TestUser -Id 'svc' -Upn 'svc@contoso.test' -EmployeeId 'S1' -EmployeeType 'Contractor'),
                (New-TestUser -Id 'demo' -Upn 'demo-x@contoso.test' -EmployeeId 'D1' -EmployeeType 'ZeroTouchDemo'),
                (New-TestUser -Id 'noid' -Upn 'noid@contoso.test' -EmployeeId '' -EmployeeType 'ZeroTouch'),
                (New-TestUser -Id 'lower' -Upn 'lower@contoso.test' -EmployeeId 'L1' -EmployeeType 'zerotouch')
            )
            $plan = Invoke-TestPlan (New-TestCsv @())
            $plan.rows | Should -BeNullOrEmpty
            $plan.summary.managedUsers | Should -Be 0
            Should -Invoke -ModuleName ZeroTouchRoster Get-MgUserMemberOf -Times 0 -Exactly
        }

        It 'refuses a Join whose employeeId is held by an out-of-scope account, without naming it' {
            Set-TestTenant -Users @(New-TestUser -Id 'svc' -Upn 'secret-admin@contoso.test' -EmployeeId 'E1' -EmployeeType '')
            $row = Get-Row (Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' }))) 'E1'
            $row.action | Should -Be 'Error'
            $row.issues.code | Should -Contain 'employeeIdConflict'
            ($row.issues.message -join ' ') | Should -Not -Match 'secret-admin'
        }

        It 'refuses a Join whose UPN is already taken' {
            Set-TestTenant -Users @(New-TestUser -Id 'x' -Upn 'ada.byron@contoso.test' -EmployeeId '' -EmployeeType '')
            $row = Get-Row (Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' }))) 'E1'
            $row.action | Should -Be 'Error'
            $row.issues.code | Should -Contain 'upnTaken'
        }

        It 'refuses two joiners that would get the same UPN' {
            $csv = New-TestCsv @(
                @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' },
                @{ employeeId = 'E2'; givenName = 'Ada'; surname = 'Byron'; department = 'Sales'; usageLocation = 'CA' })
            $plan = Invoke-TestPlan $csv
            $plan.rows.action | Should -Be @('Error', 'Error')
            $plan.rows[0].issues.code | Should -Contain 'upnDuplicateInFile'
        }

        It 'refuses a row matching a disabled managed account (re-hire is manual)' {
            Set-TestTenant -Users @(New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1' -Enabled $false)
            $row = Get-Row (Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' }))) 'E1'
            $row.action | Should -Be 'Error'
            $row.issues.code | Should -Contain 'accountDisabled'
        }
    }

    Describe 'Get-ZtProvisioningPlan: synced users and hybrid tenants' {

        It 'flags identity changes on a synced user as "must be done in AD" and keeps cloud-side access changes' {
            Set-TestTenant -Users @(New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1' -Synced $true -SkuIds $SkuDev.Id) `
                -Members @{ $G.All = @('u1'); $G.Eng = @('u1') }
            $row = Get-Row (Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Sales'; jobTitle = 'Seller'; usageLocation = 'CA' }))) 'E1'
            $row.isSynced | Should -BeTrue
            $row.action | Should -Be 'Move'
            $row.changes | Should -BeNullOrEmpty
            @($row.issues | Where-Object code -EQ 'syncedAttribute') | Should -HaveCount 2
            $row.issues[0].message | Should -Match 'must be done in AD'
            $row.groupsToAdd | Should -Be @($G.Sales)
            $row.groupsToRemove | Should -Be @($G.Eng)
        }

        It 'plans NoChange (with warnings) for a synced user whose only differences are identity attributes' {
            Set-TestTenant -Users @(New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1' -Synced $true -SkuIds $SkuDev.Id) `
                -Members @{ $G.All = @('u1'); $G.Eng = @('u1') }
            $row = Get-Row (Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; jobTitle = 'Lead'; usageLocation = 'CA' }))) 'E1'
            $row.action | Should -Be 'NoChange'
            $row.issues.code | Should -Be @('syncedAttribute')
        }

        It 'warns that a synced leaver must be disabled in AD' {
            Set-TestTenant -Users @(New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId 'E1' -Synced $true)
            $row = Get-Row (Invoke-TestPlan (New-TestCsv @()) -Threshold 1.0) 'E1'
            $row.action | Should -Be 'Leave'
            $row.isSynced | Should -BeTrue
            $row.issues.code | Should -Contain 'syncedLeaver'
        }

        It 'warns on new joiners in a hybrid tenant' {
            Set-TestTenant -Hybrid $true
            $row = Get-Row (Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' }))) 'E1'
            $row.action | Should -Be 'Join'
            $row.issues.code | Should -Contain 'hybridTenant'
        }

        It 'leaves synced or dynamic configured groups out of the plan' {
            Set-TestTenant -GroupOverrides @{ $G.Eng = [pscustomobject]@{ Id = $G.Eng; DisplayName = 'Eng'; GroupTypes = @('DynamicMembership'); OnPremisesSyncEnabled = $null } }
            $plan = Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' }))
            (Get-Row $plan 'E1').groupsToAdd | Should -Be @($G.All)
            $plan.summary.warnings.code | Should -Contain 'groupNotEditable'
        }
    }

    Describe 'Get-ZtProvisioningPlan: validation' {

        It 'rejects <Case>' -ForEach @(
            @{ Case = 'a missing required field'; Data = @{ employeeId = 'E1'; givenName = ''; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' }; Code = 'missingField' }
            @{ Case = 'an unknown department'; Data = @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Marketing'; usageLocation = 'CA' }; Code = 'unknownDepartment' }
            @{ Case = 'a department in the wrong case'; Data = @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'engineering'; usageLocation = 'CA' }; Code = 'unknownDepartment' }
            @{ Case = 'a bad usageLocation'; Data = @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'Canada' }; Code = 'invalidUsageLocation' }
            @{ Case = 'a non-ISO startDate'; Data = @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA'; startDate = '05/01/2026' }; Code = 'invalidStartDate' }
            @{ Case = 'an employeeId over 16 characters'; Data = @{ employeeId = 'E12345678901234567'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' }; Code = 'employeeIdTooLong' }
            @{ Case = 'a name with no Latin letters'; Data = @{ employeeId = 'E1'; givenName = '李'; surname = '王'; department = 'Engineering'; usageLocation = 'CA' }; Code = 'invalidUpn' }
        ) {
            $row = (Invoke-TestPlan (New-TestCsv @($Data))).rows[0]
            $row.action | Should -Be 'Error'
            $row.issues.code | Should -Contain $Code
        }

        It 'suggests the configured spelling for a department in the wrong case' {
            $row = (Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'engineering'; usageLocation = 'CA' }))).rows[0]
            $row.issues[0].message | Should -Match "Did you mean 'Engineering'"
        }

        It 'rejects a userType other than Member' {
            $csv = New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA'; userType = 'Guest' }) `
                -Columns employeeId, givenName, surname, department, usageLocation, userType
            $row = (Invoke-TestPlan $csv).rows[0]
            $row.action | Should -Be 'Error'
            $row.issues.code | Should -Contain 'unsupportedUserType'
        }

        It 'rejects every copy of a duplicated employeeId' {
            $csv = New-TestCsv @(
                @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' },
                @{ employeeId = 'e1'; givenName = 'Bob'; surname = 'Smith'; department = 'Sales'; usageLocation = 'CA' })
            $plan = Invoke-TestPlan $csv
            $plan.rows.action | Should -Be @('Error', 'Error')
            $plan.rows | ForEach-Object { $_.issues.code | Should -Contain 'duplicateEmployeeId' }
            $plan.summary.blockingErrors | Should -Be 2
        }

        It 'reports the CSV line number of each row' {
            $csv = New-TestCsv @(
                @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' },
                @{ employeeId = 'E2'; givenName = 'Bob'; surname = 'Smith'; department = 'Sales'; usageLocation = 'CA' })
            (Invoke-TestPlan $csv).rows.rowNumber | Should -Be @(2, 3)
        }

        It 'throws on a roster missing a required column' {
            { Invoke-TestPlan "employeeId,givenName,surname`nE1,Ada,Byron" } | Should -Throw '*missing required column(s): department, usageLocation*'
        }

        It 'throws on an empty roster' {
            { Invoke-TestPlan '' } | Should -Throw '*empty*'
        }

        It 'accepts headers in any case, a BOM, and ignores blank lines, warning on unknown columns' {
            $csv = [char]0xFEFF + "EmployeeID,GivenName,Surname,Department,UsageLocation,Shoe size`r`nE1,Ada,Byron,Engineering,CA,42`r`n,,,,,`r`n"
            $plan = Invoke-TestPlan $csv
            $plan.rows | Should -HaveCount 1
            $plan.rows[0].action | Should -Be 'Join'
            $plan.summary.warnings.code | Should -Contain 'unknownColumns'
        }
    }

    Describe 'Get-ZtProvisioningPlan: guardrail and license check' {

        BeforeEach {
            # 10 active managed users, E0..E9, all in Engineering with the default groups.
            $users = 0..9 | ForEach-Object { New-TestUser -Id "u$_" -Upn "user$_@contoso.test" -EmployeeId "E$_" -SkuIds $SkuDev.Id }
            Set-TestTenant -Users $users -Members @{ $G.All = @(0..9 | ForEach-Object { "u$_" }); $G.Eng = @(0..9 | ForEach-Object { "u$_" }) }
            $script:RosterOf = {
                param([int[]]$Keep)
                New-TestCsv @($Keep | ForEach-Object { @{ employeeId = "E$_"; givenName = 'User'; surname = "N$_"; department = 'Engineering'; jobTitle = 'Developer'; usageLocation = 'CA' } })
            }
        }

        It 'does not trigger at exactly 10% leaving (1 of 10)' {
            $plan = Invoke-TestPlan (& $RosterOf (0..8))
            $plan.summary.leave | Should -Be 1
            $plan.summary.guardrailTriggered | Should -BeFalse
        }

        It 'triggers above 10% leaving (2 of 10) and says so in the warnings' {
            $plan = Invoke-TestPlan (& $RosterOf (0..7))
            $plan.summary.leave | Should -Be 2
            $plan.summary.guardrailTriggered | Should -BeTrue
            $plan.summary.warnings.code | Should -Contain 'massLeave'
        }

        It 'triggers when an empty roster would offboard everyone' {
            (Invoke-TestPlan (New-TestCsv @())).summary.guardrailTriggered | Should -BeTrue
        }

        It 'counts needed vs available seats per SKU' {
            $csv = (& $RosterOf (0..9)) + "`nJ1,New,Hire,Engineering,,CA,,`nJ2,Other,Hire,Engineering,,CA,,"
            $lc = (Invoke-TestPlan $csv).summary.licenseCheck | Where-Object skuPartNumber -EQ 'POWERAPPS_DEV'
            $lc.needed | Should -Be 2
            $lc.available | Should -Be 8
            $lc.sufficient | Should -BeTrue
        }

        It 'flags a seat shortage' {
            $script:TenantSkus = @(New-TestSku -Enabled 10 -Consumed 10)
            $csv = (& $RosterOf (0..9)) + "`nJ1,New,Hire,Engineering,,CA,,"
            $plan = Invoke-TestPlan $csv
            ($plan.summary.licenseCheck | Where-Object skuPartNumber -EQ 'POWERAPPS_DEV').sufficient | Should -BeFalse
            $plan.summary.warnings.code | Should -Contain 'licenseShortage'
        }

        It 'reports the license stage as simulated when no SKU is configured' {
            $plan = Invoke-TestPlan (& $RosterOf (0..9)) -Config (New-TestConfig -EngineeringSkus @())
            $plan.summary.licenseCheck | Should -HaveCount 1
            $plan.summary.licenseCheck[0].simulated | Should -BeTrue
            $plan.summary.licenseCheck[0].reason | Should -Be 'No license SKU configured'
        }
    }

    Describe 'Get-ZtProvisioningPlan: read-only' {

        It 'makes zero Graph write calls for a plan with every action type' {
            Set-TestTenant -Users @(
                (New-TestUser -Id 'u1' -Upn 'same@contoso.test' -EmployeeId 'E1' -SkuIds $SkuDev.Id),
                (New-TestUser -Id 'u2' -Upn 'mover@contoso.test' -EmployeeId 'E2' -SkuIds $SkuDev.Id),
                (New-TestUser -Id 'u3' -Upn 'leaver@contoso.test' -EmployeeId 'E3' -Synced $true)
            ) -Members @{ $G.All = @('u1', 'u2', 'u3'); $G.Eng = @('u1', 'u2', 'u3') } -MemberOf @{ u3 = @($G.All, $G.Eng) }
            $csv = New-TestCsv @(
                @{ employeeId = 'E1'; givenName = 'Same'; surname = 'User'; department = 'Engineering'; jobTitle = 'Developer'; usageLocation = 'CA' },
                @{ employeeId = 'E2'; givenName = 'Mover'; surname = 'User'; department = 'Sales'; usageLocation = 'CA' },
                @{ employeeId = 'E4'; givenName = 'New'; surname = 'Joiner'; department = 'Finance'; usageLocation = 'CA' },
                @{ employeeId = 'E5'; givenName = 'Bad'; surname = 'Row'; department = 'Nope'; usageLocation = 'CA' })
            $plan = Invoke-TestPlan $csv -Threshold 1.0

            ($plan.rows.action | Sort-Object) | Should -Be @('Error', 'Join', 'Leave', 'Move', 'NoChange')
            foreach ($w in $GraphWriteCommands) {
                Should -Invoke -ModuleName ZeroTouchRoster $w -Times 0 -Exactly
            }
        }

        It 'serializes to camelCase JSON' {
            $json = Invoke-TestPlan (New-TestCsv @(@{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; usageLocation = 'CA' })) |
                ConvertTo-Json -Depth 8
            $json | Should -Match '"guardrailTriggered"'
            $json | Should -Match '"userPrincipalName"'
            $json | Should -Match '"licensesToAdd"'
        }
    }

    Describe 'Invoke-ZtAdoption' {

        BeforeEach {
            $script:AdoptionCsv = Join-Path $TestDrive 'adoption.csv'
            $script:Directory = @{
                'ada@contoso.test'   = (New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -EmployeeId '' -EmployeeType '')
                'done@contoso.test'  = (New-TestUser -Id 'u2' -Upn 'done@contoso.test' -EmployeeId 'E2' -EmployeeType 'ZeroTouch')
                'other@contoso.test' = (New-TestUser -Id 'u3' -Upn 'other@contoso.test' -EmployeeId 'X9' -EmployeeType '')
                'sync@contoso.test'  = (New-TestUser -Id 'u4' -Upn 'sync@contoso.test' -EmployeeId '' -EmployeeType '' -Synced $true)
            }
            Mock -ModuleName ZeroTouchRoster Get-MgUser {
                if ($script:Directory.ContainsKey($UserId)) { return $script:Directory[$UserId] }
                throw 'Resource not found'
            } -ParameterFilter { $UserId }
            Mock -ModuleName ZeroTouchRoster Get-MgUser { } -ParameterFilter { $Filter }
            Mock -ModuleName ZeroTouchRoster Update-MgUser { }
            @(
                'userPrincipalName,employeeId'
                'ada@contoso.test,E1'
                'done@contoso.test,E2'
                'other@contoso.test,E3'
                'sync@contoso.test,E4'
                'ghost@contoso.test,E5'
            ) | Set-Content -Path $AdoptionCsv
        }

        It 'writes nothing under -WhatIf and reports what it would tag' {
            $results = @(Invoke-ZtAdoption -Path $AdoptionCsv -WhatIf)
            Should -Invoke -ModuleName ZeroTouchRoster Update-MgUser -Times 0 -Exactly
            ($results | Where-Object UserPrincipalName -EQ 'ada@contoso.test').Status | Should -Be 'WouldTag'
        }

        It 'tags only the eligible account, never overwriting or touching synced/unknown ones' {
            $results = @(Invoke-ZtAdoption -Path $AdoptionCsv -Confirm:$false)
            $status = @{}
            foreach ($r in $results) { $status[$r.UserPrincipalName] = $r.Status }
            $status['ada@contoso.test']   | Should -Be 'Tagged'
            $status['done@contoso.test']  | Should -Be 'AlreadyTagged'
            $status['other@contoso.test'] | Should -Be 'Conflict'
            $status['sync@contoso.test']  | Should -Be 'Skipped'
            $status['ghost@contoso.test'] | Should -Be 'Error'
            Should -Invoke -ModuleName ZeroTouchRoster Update-MgUser -Times 1 -Exactly -ParameterFilter {
                $UserId -eq 'u1' -and $EmployeeId -eq 'E1' -and $EmployeeType -eq 'ZeroTouch'
            }
        }

        It 'refuses an employeeId already held by another account' {
            Mock -ModuleName ZeroTouchRoster Get-MgUser { [pscustomobject]@{ Id = 'u9'; UserPrincipalName = 'holder@contoso.test' } } -ParameterFilter { $Filter }
            $results = @(Invoke-ZtAdoption -Path $AdoptionCsv -Confirm:$false)
            ($results | Where-Object UserPrincipalName -EQ 'ada@contoso.test').Status | Should -Be 'Conflict'
            Should -Invoke -ModuleName ZeroTouchRoster Update-MgUser -Times 0 -Exactly
        }
    }
}
