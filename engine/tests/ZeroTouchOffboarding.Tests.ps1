<#
    Managed-scope guard (Resolve-ZtUser -ManagedOnly, Invoke-ZtOffboarding refusing
    unmanaged accounts), and Send-ZtOffboardingReport, which hands the summary to
    Send-ZtEmail and maps its result onto the offboarding action shape.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module (Join-Path $PSScriptRoot '../ZeroTouchOffboarding.psm1') -Force

    function New-GraphUser {
        param([string]$EmployeeId = 'E1', [string]$EmployeeType = 'ZeroTouch')
        [pscustomobject]@{
            Id = 'u1'; UserPrincipalName = 'ada@contoso.test'; DisplayName = 'Ada Byron'
            AccountEnabled = $true; Mail = $null; EmployeeId = $EmployeeId; EmployeeType = $EmployeeType
        }
    }
}

Describe 'Resolve-ZtUser' {

    BeforeEach {
        Mock -ModuleName ZeroTouchOffboarding Write-ZtLog { }
    }

    It 'returns a managed user with -ManagedOnly' {
        Mock -ModuleName ZeroTouchOffboarding Get-MgUser { New-GraphUser }
        (Resolve-ZtUser -Identity 'ada@contoso.test' -ManagedOnly).Id | Should -Be 'u1'
    }

    It 'refuses <Case> with -ManagedOnly, with the same message as an unknown user' -ForEach @(
        @{ Case = 'an account without employeeType'; EmpId = 'E1'; EmpType = '' }
        @{ Case = 'an account of another employeeType'; EmpId = 'E1'; EmpType = 'Contractor' }
        @{ Case = 'an account without employeeId'; EmpId = ''; EmpType = 'ZeroTouch' }
    ) {
        $graphUser = New-GraphUser -EmployeeId $EmpId -EmployeeType $EmpType
        Mock -ModuleName ZeroTouchOffboarding Get-MgUser ({ $graphUser }.GetNewClosure())
        { Resolve-ZtUser -Identity 'ada@contoso.test' -ManagedOnly } |
            Should -Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException]) -ExpectedMessage "No ZeroTouch-managed user matches 'ada@contoso.test'*"
    }

    It 'refuses an unknown user with -ManagedOnly, with the same message' {
        Mock -ModuleName ZeroTouchOffboarding Get-MgUser { }
        { Resolve-ZtUser -Identity 'ada@contoso.test' -ManagedOnly } |
            Should -Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException]) -ExpectedMessage "No ZeroTouch-managed user matches 'ada@contoso.test'*"
    }

    It 'still returns an unmanaged user without -ManagedOnly' {
        Mock -ModuleName ZeroTouchOffboarding Get-MgUser { New-GraphUser -EmployeeType '' }
        (Resolve-ZtUser -Identity 'ada@contoso.test').Id | Should -Be 'u1'
    }

    It 'escapes quotes in the identity it puts in the Graph filter' {
        Mock -ModuleName ZeroTouchOffboarding Get-MgUser { throw 'not an object id' } -ParameterFilter { $UserId }
        Mock -ModuleName ZeroTouchOffboarding Get-MgUser { New-GraphUser } -ParameterFilter { $Filter }
        Resolve-ZtUser -Identity "x' or accountEnabled eq true or mail eq 'y" -ManagedOnly | Out-Null
        Should -Invoke -ModuleName ZeroTouchOffboarding Get-MgUser -Times 1 -Exactly -ParameterFilter {
            $Filter -eq "mail eq 'x'' or accountEnabled eq true or mail eq ''y' or userPrincipalName eq 'x'' or accountEnabled eq true or mail eq ''y'"
        }
    }
}

Describe 'Invoke-ZtOffboarding scope guard' {

    BeforeEach {
        Mock -ModuleName ZeroTouchOffboarding Write-ZtLog { }
        Mock -ModuleName ZeroTouchOffboarding Get-ZtConfig { New-TestConfig }
        Mock -ModuleName ZeroTouchOffboarding Connect-ZtGraph { }
        Mock -ModuleName ZeroTouchOffboarding Get-ZtUserSnapshot { }
        Mock -ModuleName ZeroTouchOffboarding Disable-ZtUser { }
        Mock -ModuleName ZeroTouchOffboarding Revoke-ZtUserSessions { }
    }

    It 'refuses an unmanaged account before any snapshot or change' {
        Mock -ModuleName ZeroTouchOffboarding Get-MgUser { New-GraphUser -EmployeeType '' }
        { Invoke-ZtOffboarding -Identity 'ada@contoso.test' -Confirm:$false } |
            Should -Throw -ExceptionType ([System.Management.Automation.ItemNotFoundException])
        Should -Invoke -ModuleName ZeroTouchOffboarding Get-ZtUserSnapshot -Times 0 -Exactly
        Should -Invoke -ModuleName ZeroTouchOffboarding Disable-ZtUser -Times 0 -Exactly
        Should -Invoke -ModuleName ZeroTouchOffboarding Revoke-ZtUserSessions -Times 0 -Exactly
    }
}

Describe 'Send-ZtOffboardingReport' {

    BeforeEach {
        Mock -ModuleName ZeroTouchOffboarding Send-ZtEmail { [pscustomobject]@{ Sent = $true; Simulated = $false; Id = 'email-1'; Reason = 'ok' } }
        $script:ReportArgs = @{
            ToEmail = 'it@example.com'; FromEmail = 'onboarding@zt.example'; ReplyTo = 'help@example.com'
            DepartedUpn = 'ada.byron@contoso.test'; TombstonePath = '/tmp/tombstone.json'
            Results = @(
                [pscustomobject]@{ Action = 'Disable'; Changed = $true }
                [pscustomobject]@{ Action = 'ReclaimLicenses'; Changed = $true; Reclaimed = @('POWERAPPS_DEV') }
            )
        }
    }

    It 'sends the action summary to the report address' {
        $r = Send-ZtOffboardingReport @ReportArgs
        $r.Action | Should -Be 'Report'
        $r.Changed | Should -BeTrue
        Should -Invoke -ModuleName ZeroTouchOffboarding Send-ZtEmail -Times 1 -Exactly -ParameterFilter {
            @($To) -join ',' -eq 'it@example.com' -and $From -eq 'onboarding@zt.example' -and
            $ReplyTo -eq 'help@example.com' -and $Subject -like '*ada.byron@contoso.test*' -and
            $Text -like '*Disable: done*' -and $Text -like '*POWERAPPS_DEV*' -and $Text -like '*/tmp/tombstone.json*'
        }
    }

    It 'reports a simulated send as not changed' {
        Mock -ModuleName ZeroTouchOffboarding Send-ZtEmail { [pscustomobject]@{ Sent = $false; Simulated = $true; Id = $null; Reason = 'No email API key' } }
        $r = Send-ZtOffboardingReport @ReportArgs
        $r.Changed | Should -BeFalse
        $r.Simulated | Should -BeTrue
        $r.Reason | Should -Be 'No email API key'
    }
}
