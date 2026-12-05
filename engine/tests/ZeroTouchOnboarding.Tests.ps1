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

Describe 'Remove-ZtUserLicense' {

    BeforeEach {
        Mock -ModuleName ZeroTouchOnboarding Write-ZtLog { }
        Mock -ModuleName ZeroTouchOnboarding Get-MgSubscribedSku { New-TestSku }
        Mock -ModuleName ZeroTouchOnboarding Set-MgUserLicense { }
    }

    It 'removes a SKU the user holds' {
        Mock -ModuleName ZeroTouchOnboarding Get-MgUserLicenseDetail { [pscustomobject]@{ SkuId = $SkuDev.Id; SkuPartNumber = $SkuDev.Name } }
        (Remove-ZtUserLicense -UserId 'u1' -SkuPartNumber 'POWERAPPS_DEV' -Confirm:$false).Removed | Should -BeTrue
        Should -Invoke -ModuleName ZeroTouchOnboarding Set-MgUserLicense -Times 1 -Exactly -ParameterFilter { @($RemoveLicenses) -contains $SkuDev.Id }
    }

    It 'skips a SKU the user does not hold' {
        Mock -ModuleName ZeroTouchOnboarding Get-MgUserLicenseDetail { }
        (Remove-ZtUserLicense -UserId 'u1' -SkuPartNumber 'POWERAPPS_DEV' -Confirm:$false).Reason | Should -Be 'Not assigned'
        Should -Invoke -ModuleName ZeroTouchOnboarding Set-MgUserLicense -Times 0 -Exactly
    }

    It 'simulates when the SKU is not in the tenant' {
        Mock -ModuleName ZeroTouchOnboarding Get-MgSubscribedSku { }
        (Remove-ZtUserLicense -UserId 'u1' -SkuPartNumber 'POWERAPPS_DEV' -Confirm:$false).Simulated | Should -BeTrue
        Should -Invoke -ModuleName ZeroTouchOnboarding Set-MgUserLicense -Times 0 -Exactly
    }
}

Describe 'Set-ZtUserProfile' {

    BeforeEach {
        Mock -ModuleName ZeroTouchOnboarding Write-ZtLog { }
        Mock -ModuleName ZeroTouchOnboarding Update-MgUser { }
        Mock -ModuleName ZeroTouchOnboarding Get-MgUser { New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -Department 'Engineering' -JobTitle 'Developer' }
    }

    It 'writes only the attributes that differ' {
        $r = Set-ZtUserProfile -UserId 'u1' -Department 'Engineering' -JobTitle 'Lead' -Confirm:$false
        $r.Updated | Should -Be @('JobTitle')
        Should -Invoke -ModuleName ZeroTouchOnboarding Update-MgUser -Times 1 -Exactly -ParameterFilter { $JobTitle -eq 'Lead' -and -not $Department }
    }

    It 'never clears an attribute when the value is blank' {
        (Set-ZtUserProfile -UserId 'u1' -Department 'Engineering' -JobTitle '' -Confirm:$false).Changed | Should -BeFalse
        Should -Invoke -ModuleName ZeroTouchOnboarding Update-MgUser -Times 0 -Exactly
    }

    It 'does not write to a synced user (source of authority is AD)' {
        Mock -ModuleName ZeroTouchOnboarding Get-MgUser { New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -Department 'Engineering' -Synced $true }
        (Set-ZtUserProfile -UserId 'u1' -Department 'Sales' -Confirm:$false).Reason | Should -BeLike 'Synced account*'
        Should -Invoke -ModuleName ZeroTouchOnboarding Update-MgUser -Times 0 -Exactly
    }
}

Describe 'Set-ZtUserManager' {

    BeforeEach {
        Mock -ModuleName ZeroTouchOnboarding Write-ZtLog { }
        Mock -ModuleName ZeroTouchOnboarding Set-MgUserManagerByRef { }
        Mock -ModuleName ZeroTouchOnboarding Get-MgUser { New-TestUser -Id 'u1' -Upn 'ada@contoso.test' } -ParameterFilter { $UserId -eq 'u1' }
        Mock -ModuleName ZeroTouchOnboarding Get-MgUser { New-TestUser -Id 'm1' -Upn 'boss@contoso.test' } -ParameterFilter { $UserId -in 'm1', 'boss@contoso.test' }
    }

    It 'sets the manager by object id, resolving a UPN' {
        Mock -ModuleName ZeroTouchOnboarding Get-MgUserManager { throw 'no manager' }
        (Set-ZtUserManager -UserId 'u1' -ManagerId 'boss@contoso.test' -Confirm:$false).Changed | Should -BeTrue
        Should -Invoke -ModuleName ZeroTouchOnboarding Set-MgUserManagerByRef -Times 1 -Exactly -ParameterFilter {
            $UserId -eq 'u1' -and $BodyParameter['@odata.id'] -like '*/users/m1'
        }
    }

    It 'skips an unchanged manager' {
        Mock -ModuleName ZeroTouchOnboarding Get-MgUserManager { [pscustomobject]@{ Id = 'm1' } }
        (Set-ZtUserManager -UserId 'u1' -ManagerId 'm1' -Confirm:$false).Changed | Should -BeFalse
        Should -Invoke -ModuleName ZeroTouchOnboarding Set-MgUserManagerByRef -Times 0 -Exactly
    }

    It 'does not write to a synced user' {
        Mock -ModuleName ZeroTouchOnboarding Get-MgUser { New-TestUser -Id 'u1' -Upn 'ada@contoso.test' -Synced $true } -ParameterFilter { $UserId -eq 'u1' }
        Mock -ModuleName ZeroTouchOnboarding Get-MgUserManager { throw 'no manager' }
        (Set-ZtUserManager -UserId 'u1' -ManagerId 'm1' -Confirm:$false).Changed | Should -BeFalse
        Should -Invoke -ModuleName ZeroTouchOnboarding Set-MgUserManagerByRef -Times 0 -Exactly
    }
}

Describe 'Invoke-ZtOnboarding (roster joiner)' {

    BeforeEach {
        Mock -ModuleName ZeroTouchOnboarding Write-ZtLog { }
        Mock -ModuleName ZeroTouchOnboarding Connect-ZtGraph { }
        Mock -ModuleName ZeroTouchOnboarding Get-ZtConfig { New-TestConfig | Add-Member -NotePropertyName senderEmail -NotePropertyValue 'onboarding@zt.example' -PassThru }
        Mock -ModuleName ZeroTouchOnboarding New-ZtUser { [pscustomobject]@{ User = [pscustomobject]@{ Id = 'new-id' }; TempPassword = 'x'; Created = $true } }
        Mock -ModuleName ZeroTouchOnboarding Set-ZtUserLicense { [pscustomobject]@{ Assigned = $true; Simulated = $false; Reason = 'Assigned' } }
        Mock -ModuleName ZeroTouchOnboarding Add-ZtUserToGroups { }
        Mock -ModuleName ZeroTouchOnboarding Set-ZtUserManager { [pscustomobject]@{ Action = 'Manager'; Changed = $true; Reason = 'Updated' } }
        Mock -ModuleName ZeroTouchOnboarding Send-ZtWelcomeEmail { }
    }

    It 'skips the welcome email without a personal email, and sets the manager' {
        $hire = [pscustomobject]@{ FirstName = 'Ada'; LastName = 'Byron'; Department = 'Engineering'; EmployeeId = 'E1'; ManagerId = 'm1' }
        $r = Invoke-ZtOnboarding -Hire $hire -Confirm:$false
        $r.Email.Reason | Should -Be 'No personal email'
        Should -Invoke -ModuleName ZeroTouchOnboarding Send-ZtWelcomeEmail -Times 0 -Exactly
        Should -Invoke -ModuleName ZeroTouchOnboarding Set-ZtUserManager -Times 1 -Exactly -ParameterFilter { $UserId -eq 'new-id' -and $ManagerId -eq 'm1' }
    }

    It 'still sends the welcome email when a personal email is given (single-user form)' {
        $hire = [pscustomobject]@{ FirstName = 'Ada'; LastName = 'Byron'; Department = 'Engineering'; EmployeeId = 'E1'; PersonalEmail = 'ada@example.com' }
        Invoke-ZtOnboarding -Hire $hire -Confirm:$false | Out-Null
        Should -Invoke -ModuleName ZeroTouchOnboarding Send-ZtWelcomeEmail -Times 1 -Exactly
        Should -Invoke -ModuleName ZeroTouchOnboarding Set-ZtUserManager -Times 0 -Exactly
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
