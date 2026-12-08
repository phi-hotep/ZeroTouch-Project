<#
    Roster apply (Invoke-ZtProvisioningPlan) and the extended Mover (Invoke-ZtMove).

    Apply tests mock the plan (Get-ZtProvisioningPlan) and the single front door
    (Invoke-ZtLifecycle): they check refusals, routing, ordering, error isolation
    and the summary email, not the workflows themselves (tested elsewhere).
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Mock bodies record call order in a global list (Pester mock scope)')]
param()

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module (Join-Path $PSScriptRoot '../ZeroTouchLifecycle.psm1') -Force

    function New-PlanRow {
        param([string]$EmployeeId, [string]$Action, [string]$Department = 'Engineering', $Manager, [bool]$Synced = $false)
        [pscustomobject]@{
            rowNumber = 2; employeeId = $EmployeeId; action = $Action
            userPrincipalName = "$($EmployeeId.ToLower())@contoso.test"; displayName = "Person $EmployeeId"
            department = $Department; groupsToAdd = @(); groupsToRemove = @(); licensesToAdd = @(); licensesToRemove = @()
            manager = $Manager; isSynced = $Synced; changes = @(); issues = @()
        }
    }

    function New-Plan {
        param([object[]]$Rows, [bool]$Guardrail = $false)
        [pscustomobject]@{
            summary = [pscustomobject]@{
                blockingErrors = @($Rows | Where-Object action -EQ 'Error').Count
                guardrailTriggered = $Guardrail; activeManagedUsers = 10; massLeaveThreshold = 0.1
            }
            rows    = @($Rows)
        }
    }

    function New-ApplyConfig {
        $c = New-TestConfig
        $c | Add-Member -NotePropertyName senderEmail -NotePropertyValue 'onboarding@zt.example'
        $c.offboarding | Add-Member -NotePropertyName reportTo -NotePropertyValue 'it@example.com'
        $c
    }

    # Roster CSV matching the plan rows used below.
    $script:Csv = New-TestCsv @(
        @{ employeeId = 'E1'; givenName = 'Ada'; surname = 'Byron'; department = 'Engineering'; jobTitle = 'Developer'; usageLocation = 'ca' }
        @{ employeeId = 'E2'; givenName = 'Bob'; surname = 'Ng'; department = 'Sales'; jobTitle = 'Lead'; usageLocation = 'CA' }
        @{ employeeId = 'E4'; givenName = 'Dee'; surname = 'Oh'; department = 'Finance'; usageLocation = 'CA' }
    )
}

AfterAll {
    Remove-Variable -Name ZtCalls -Scope Global -ErrorAction SilentlyContinue
}

Describe 'Invoke-ZtProvisioningPlan' {

    BeforeEach {
        $global:ZtCalls = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName ZeroTouchLifecycle Write-ZtLog { }
        Mock -ModuleName ZeroTouchLifecycle Send-ZtEmail { [pscustomobject]@{ Sent = $true; Simulated = $false; Id = 'mail-1'; Reason = 'ok' } }
        Mock -ModuleName ZeroTouchLifecycle Invoke-ZtLifecycle {
            $global:ZtCalls.Add($Request)
            [pscustomobject]@{ UserId = "id-$($Request.EmployeeId)"; Created = $true }
        }
        $script:Cfg = New-ApplyConfig
        $script:Standard = New-Plan @(
            (New-PlanRow 'E1' 'Join')
            (New-PlanRow 'E2' 'Move' -Department 'Sales')
            (New-PlanRow 'E3' 'Leave')
            (New-PlanRow 'E4' 'NoChange' -Department 'Finance')
        )
    }

    It 'routes Join, Move and Leave through Invoke-ZtLifecycle with the roster values, and skips NoChange' {
        $plan = $Standard
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false

        $r.applied | Should -BeTrue
        $r.summary.applied | Should -Be 3
        @($r.rows).Count | Should -Be 3
        $ZtCalls.Count | Should -Be 3
        $join = $ZtCalls | Where-Object Action -EQ 'Joiner'
        $join.FirstName | Should -Be 'Ada'
        $join.LastName | Should -Be 'Byron'
        $join.UsageLocation | Should -Be 'CA'
        $join.JobTitle | Should -Be 'Developer'
        $join.PSObject.Properties['PersonalEmail'] | Should -BeNullOrEmpty
        $move = $ZtCalls | Where-Object Action -EQ 'Mover'
        $move.Identity | Should -Be 'e2@contoso.test'
        $move.NewDepartment | Should -Be 'Sales'
        $move.RemoveStaleAccess | Should -BeTrue
        $move.JobTitle | Should -Be 'Lead'
        ($ZtCalls | Where-Object Action -EQ 'Leaver').Identity | Should -Be 'e3@contoso.test'
    }

    It 'runs joiners, then movers, then leavers' {
        $plan = New-Plan @((New-PlanRow 'E3' 'Leave'), (New-PlanRow 'E2' 'Move' -Department 'Sales'), (New-PlanRow 'E1' 'Join'))
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false | Out-Null
        @($ZtCalls.Action) | Should -Be @('Joiner', 'Mover', 'Leaver')
    }

    It 'refuses a plan with blocking errors and writes nothing' {
        $plan = New-Plan @((New-PlanRow 'E1' 'Join'), (New-PlanRow 'E9' 'Error'))
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false
        $r.applied | Should -BeFalse
        $r.refusal.code | Should -Be 'blockingErrors'
        $ZtCalls.Count | Should -Be 0
        Should -Invoke -ModuleName ZeroTouchLifecycle Send-ZtEmail -Times 0 -Exactly
    }

    It 'refuses a mass leave unless it is confirmed' {
        $plan = New-Plan @((New-PlanRow 'E3' 'Leave'), (New-PlanRow 'E5' 'Leave')) -Guardrail $true
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())

        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false
        $r.refusal.code | Should -Be 'massLeave'
        $ZtCalls.Count | Should -Be 0

        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -ConfirmMassLeave -Confirm:$false
        $r.applied | Should -BeTrue
        $ZtCalls.Count | Should -Be 2
    }

    It 'refuses more actions than the per-run cap' {
        $plan = $Standard
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -MaxActions 2 -Confirm:$false
        $r.refusal.code | Should -Be 'tooManyActions'
        $r.refusal.message | Should -BeLike '*3 actions*at most 2*'
        $ZtCalls.Count | Should -Be 0
    }

    It 'takes the cap from config rosterSync.maxActionsPerRun' {
        $plan = $Standard
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        $Cfg | Add-Member -NotePropertyName rosterSync -NotePropertyValue ([pscustomobject]@{ maxActionsPerRun = 1 })
        (Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false).summary.maxActions | Should -Be 1
    }

    It 'records a failed row and goes on with the others' {
        $plan = $Standard
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        Mock -ModuleName ZeroTouchLifecycle Invoke-ZtLifecycle { $global:ZtCalls.Add($Request); throw 'Graph said no' } -ParameterFilter { $Request.Action -eq 'Mover' }
        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false
        $r.summary.applied | Should -Be 2
        $r.summary.failed | Should -Be 1
        $failed = $r.rows | Where-Object status -EQ 'failed'
        $failed.employeeId | Should -Be 'E2'
        $failed.message | Should -BeLike '*Graph said no*'
        $ZtCalls.Count | Should -Be 3
    }

    It 'skips a synced leaver without calling the offboarding pipeline' {
        $plan = New-Plan @((New-PlanRow 'E3' 'Leave' -Synced $true))
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false
        $r.rows[0].status | Should -Be 'skipped'
        $r.rows[0].message | Should -BeLike '*disable it in AD*'
        $ZtCalls.Count | Should -Be 0
    }

    It 'creates a joiner manager first and passes its new id to the report' {
        $plan = New-Plan @(
            (New-PlanRow 'E1' 'Join' -Manager ([pscustomobject]@{ employeeId = 'E2'; userPrincipalName = 'e2@contoso.test'; pending = $true }))
            (New-PlanRow 'E2' 'Join')
        )
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false | Out-Null
        @($ZtCalls.EmployeeId) | Should -Be @('E2', 'E1')
        $ZtCalls[1].ManagerId | Should -Be 'id-E2'
    }

    It 'passes an existing manager by UPN to a mover' {
        $plan = New-Plan @((New-PlanRow 'E2' 'Move' -Department 'Sales' -Manager ([pscustomobject]@{ employeeId = 'E7'; userPrincipalName = 'boss@contoso.test'; pending = $false })))
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false | Out-Null
        $ZtCalls[0].ManagerId | Should -Be 'boss@contoso.test'
    }

    It 'writes nothing and sends nothing under -WhatIf' {
        $plan = $Standard
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -WhatIf
        $r.applied | Should -BeFalse
        $r.whatIf | Should -BeTrue
        @($r.rows.status | Select-Object -Unique) | Should -Be @('whatIf')
        $ZtCalls.Count | Should -Be 0
        Should -Invoke -ModuleName ZeroTouchLifecycle Send-ZtEmail -Times 0 -Exactly
    }

    It 'emails one summary to the report address' {
        $plan = $Standard
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false
        $r.summaryEmail.Sent | Should -BeTrue
        Should -Invoke -ModuleName ZeroTouchLifecycle Send-ZtEmail -Times 1 -Exactly -ParameterFilter {
            @($To) -join ',' -eq 'it@example.com' -and $Subject -eq 'Roster sync: 3 applied, 0 failed' -and
            $Text -like '*Join  E1 e1@contoso.test: applied*' -and $Text -like '*not deleted*'
        }
    }

    It 'does nothing (and sends no email) when every row is NoChange' {
        $plan = New-Plan @((New-PlanRow 'E4' 'NoChange'))
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false
        $r.applied | Should -BeTrue
        @($r.rows).Count | Should -Be 0
        $ZtCalls.Count | Should -Be 0
        Should -Invoke -ModuleName ZeroTouchLifecycle Send-ZtEmail -Times 0 -Exactly
    }

    It 'notes a roster joiner whose welcome email could not be sent' {
        $plan = New-Plan @((New-PlanRow 'E1' 'Join'))
        Mock -ModuleName ZeroTouchLifecycle Get-ZtProvisioningPlan ({ $plan }.GetNewClosure())
        Mock -ModuleName ZeroTouchLifecycle Invoke-ZtLifecycle {
            [pscustomobject]@{ UserId = 'id-E1'; Created = $true; Email = [pscustomobject]@{ Sent = $false; Reason = 'No personal email' } }
        }
        $r = Invoke-ZtProvisioningPlan -CsvText $Csv -Config $Cfg -Confirm:$false
        $r.rows[0].notes | Should -Contain 'Welcome email not sent (no personal email in the roster): reset the password in Entra ID to hand the account over.'
    }
}

Describe 'Invoke-ZtMove' {

    BeforeEach {
        Mock -ModuleName ZeroTouchLifecycle Write-ZtLog { }
        Mock -ModuleName ZeroTouchLifecycle Get-ZtConfig { New-TestConfig }
        Mock -ModuleName ZeroTouchLifecycle Resolve-ZtUser { [pscustomobject]@{ Id = 'u1'; UserPrincipalName = 'ada@contoso.test' } }
        Mock -ModuleName ZeroTouchLifecycle Set-ZtUserProfile { [pscustomobject]@{ Action = 'Profile'; Changed = $true; Reason = 'Updated' } }
        Mock -ModuleName ZeroTouchLifecycle Set-ZtUserManager { [pscustomobject]@{ Action = 'Manager'; Changed = $true; Reason = 'Updated' } }
        Mock -ModuleName ZeroTouchLifecycle Add-ZtUserToGroups { }
        Mock -ModuleName ZeroTouchLifecycle Set-ZtUserLicense { }
        Mock -ModuleName ZeroTouchLifecycle Remove-ZtUserLicense { }
        Mock -ModuleName ZeroTouchLifecycle Remove-ZtUserFromGroups { }
        # Currently in the Engineering department group (+ the all-staff default).
        Mock -ModuleName ZeroTouchLifecycle Get-MgUserMemberOf {
            foreach ($id in $G.All, $G.Eng) { [pscustomobject]@{ Id = $id; AdditionalProperties = @{ '@odata.type' = '#microsoft.graph.group' } } }
        }
    }

    It 'looks the user up in the managed scope only, and changes nothing when refused' {
        Invoke-ZtMove -Identity 'ada@contoso.test' -NewDepartment 'Sales' -Confirm:$false | Out-Null
        Should -Invoke -ModuleName ZeroTouchLifecycle Resolve-ZtUser -Times 1 -Exactly -ParameterFilter { $ManagedOnly }

        Mock -ModuleName ZeroTouchLifecycle Resolve-ZtUser { throw [System.Management.Automation.ItemNotFoundException]::new('No ZeroTouch-managed user matches') }
        { Invoke-ZtMove -Identity 'admin@contoso.test' -NewDepartment 'Sales' -Confirm:$false } |
            Should -Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException])
        Should -Invoke -ModuleName ZeroTouchLifecycle Set-ZtUserProfile -Times 1 -Exactly   # the first call only
        Should -Invoke -ModuleName ZeroTouchLifecycle Add-ZtUserToGroups -Times 1 -Exactly
    }

    It 'sets the profile and manager, grants the new access, and strips the old with -RemoveStale' {
        Invoke-ZtMove -Identity 'ada@contoso.test' -NewDepartment 'Sales' -JobTitle 'Lead' -ManagerId 'boss@contoso.test' -RemoveStale -Confirm:$false | Out-Null

        Should -Invoke -ModuleName ZeroTouchLifecycle Set-ZtUserProfile -Times 1 -Exactly -ParameterFilter { $Department -eq 'Sales' -and $JobTitle -eq 'Lead' }
        Should -Invoke -ModuleName ZeroTouchLifecycle Set-ZtUserManager -Times 1 -Exactly -ParameterFilter { $ManagerId -eq 'boss@contoso.test' }
        Should -Invoke -ModuleName ZeroTouchLifecycle Add-ZtUserToGroups -Times 1 -Exactly -ParameterFilter { ($GroupIds -join ',') -eq "$($G.All),$($G.Sales)" }
        # Keeps everything except the stale Engineering group.
        Should -Invoke -ModuleName ZeroTouchLifecycle Remove-ZtUserFromGroups -Times 1 -Exactly -ParameterFilter { ($ExcludeGroupIds -join ',') -eq $G.All }
        # Sales has no SKU; Engineering's POWERAPPS_DEV is stale.
        Should -Invoke -ModuleName ZeroTouchLifecycle Set-ZtUserLicense -Times 0 -Exactly
        Should -Invoke -ModuleName ZeroTouchLifecycle Remove-ZtUserLicense -Times 1 -Exactly -ParameterFilter { $SkuPartNumber -eq 'POWERAPPS_DEV' }
    }

    It 'only adds access without -RemoveStale (the web form default)' {
        Invoke-ZtMove -Identity 'ada@contoso.test' -NewDepartment 'Sales' -Confirm:$false | Out-Null
        Should -Invoke -ModuleName ZeroTouchLifecycle Remove-ZtUserFromGroups -Times 0 -Exactly
        Should -Invoke -ModuleName ZeroTouchLifecycle Remove-ZtUserLicense -Times 0 -Exactly
        Should -Invoke -ModuleName ZeroTouchLifecycle Set-ZtUserManager -Times 0 -Exactly
    }

    It 'grants the department license' {
        Invoke-ZtMove -Identity 'ada@contoso.test' -NewDepartment 'Engineering' -Confirm:$false | Out-Null
        Should -Invoke -ModuleName ZeroTouchLifecycle Set-ZtUserLicense -Times 1 -Exactly -ParameterFilter { $SkuPartNumber -eq 'POWERAPPS_DEV' }
    }
}
