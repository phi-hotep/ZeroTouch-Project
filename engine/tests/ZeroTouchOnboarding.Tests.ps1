<#
    New-ZtUser puts new accounts in roster-sync scope (employeeId +
    employeeType = 'ZeroTouch') and refuses a duplicate employeeId.
    Send-ZtWelcomeEmail hands a complete message to Send-ZtEmail.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module (Join-Path $PSScriptRoot '../ZeroTouchOnboarding.psm1') -Force
}

Describe 'New-ZtUser' {

    BeforeEach {
        Mock -ModuleName ZeroTouchOnboarding Write-ZtLog { }
        Mock -ModuleName ZeroTouchOnboarding Get-MgUser { }   # nobody exists yet
        Mock -ModuleName ZeroTouchOnboarding New-MgUser { [pscustomobject]@{ Id = 'new-id' } }
        $script:NewUserArgs = @{
            DisplayName = 'Ada Byron'; UserPrincipalName = 'ada.byron@contoso.test'; MailNickname = 'ada.byron'
            GivenName = 'Ada'; Surname = 'Byron'; Department = 'Engineering'; UsageLocation = 'CA'
        }
    }

    It 'tags employeeId and employeeType = ZeroTouch when given an employeeId' {
        $r = New-ZtUser @NewUserArgs -EmployeeId 'E1001' -Confirm:$false
        $r.Created | Should -BeTrue
        Should -Invoke -ModuleName ZeroTouchOnboarding New-MgUser -Times 1 -Exactly -ParameterFilter {
            $EmployeeId -eq 'E1001' -and $EmployeeType -eq 'ZeroTouch'
        }
    }

    It 'creates an untagged user when no employeeId is given' {
        New-ZtUser @NewUserArgs -Confirm:$false | Out-Null
        Should -Invoke -ModuleName ZeroTouchOnboarding New-MgUser -Times 1 -Exactly -ParameterFilter { -not $EmployeeId -and -not $EmployeeType }
    }

    It 'refuses to create a user whose employeeId is already held' {
        Mock -ModuleName ZeroTouchOnboarding Get-MgUser { [pscustomobject]@{ Id = 'x'; UserPrincipalName = 'someone@contoso.test' } } -ParameterFilter { $Filter -like 'employeeId*' }
        { New-ZtUser @NewUserArgs -EmployeeId 'E1001' -Confirm:$false } | Should -Throw '*already belongs to*'
        Should -Invoke -ModuleName ZeroTouchOnboarding New-MgUser -Times 0 -Exactly
    }

    It 'stays idempotent: an existing UPN is returned untouched' {
        Mock -ModuleName ZeroTouchOnboarding Get-MgUser { [pscustomobject]@{ Id = 'u1' } } -ParameterFilter { $Filter -like 'userPrincipalName*' }
        $r = New-ZtUser @NewUserArgs -EmployeeId 'E1001' -Confirm:$false
        $r.Created | Should -BeFalse
        Should -Invoke -ModuleName ZeroTouchOnboarding New-MgUser -Times 0 -Exactly
    }
}

Describe 'Send-ZtWelcomeEmail' {

    BeforeEach {
        Mock -ModuleName ZeroTouchOnboarding Send-ZtEmail { [pscustomobject]@{ Sent = $true; Simulated = $false; Id = 'email-1'; Reason = 'ok' } }
        $script:WelcomeArgs = @{
            ToEmail = 'ada@example.com'; ToName = 'Ada & co'; FromEmail = 'onboarding@zt.example'
            ReplyTo = 'help@example.com'; UserPrincipalName = 'ada.byron@contoso.test'; TempPassword = 'Tmp-Pass-123'
        }
    }

    It 'sends through Send-ZtEmail with the reply-to address and both bodies' {
        $r = Send-ZtWelcomeEmail @WelcomeArgs -Confirm:$false
        $r.Sent | Should -BeTrue
        Should -Invoke -ModuleName ZeroTouchOnboarding Send-ZtEmail -Times 1 -Exactly -ParameterFilter {
            @($To) -join ',' -eq 'ada@example.com' -and $From -eq 'onboarding@zt.example' -and
            $FromName -eq 'IT Onboarding' -and $ReplyTo -eq 'help@example.com' -and
            $Text -like '*ada.byron@contoso.test*' -and $Text -like '*Tmp-Pass-123*' -and
            $Html -like '*Ada &amp; co*'
        }
    }

    It 'sends nothing under -WhatIf' {
        $r = Send-ZtWelcomeEmail @WelcomeArgs -WhatIf
        $r.Sent | Should -BeFalse
        $r.Reason | Should -Be 'WhatIf'
        Should -Invoke -ModuleName ZeroTouchOnboarding Send-ZtEmail -Times 0 -Exactly
    }
}
