<#
    Department rules and UPN computation (ZeroTouch.Common): the single source the
    Joiner, the Mover and the roster plan share. Also the managed-scope test
    (Test-ZtManagedUser) and Send-ZtEmail, the one place that calls the email
    provider (Resend).
#>

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module (Join-Path $PSScriptRoot '../ZeroTouch.Common.psm1') -Force
}

Describe 'Get-ZtDepartmentRule' {

    It 'returns defaults + department groups, SKUs and UPN format for a configured department' {
        $rule = Get-ZtDepartmentRule -Department 'Engineering' -Config (New-TestConfig)
        $rule.Known | Should -BeTrue
        $rule.GroupIds | Should -Be @($G.All, $G.Eng)
        $rule.DepartmentGroupIds | Should -Be @($G.Eng)
        $rule.LicenseSkus | Should -Be @('POWERAPPS_DEV')
    }

    It 'matches the department case-sensitively and falls back to default groups only' {
        $rule = Get-ZtDepartmentRule -Department 'engineering' -Config (New-TestConfig)
        $rule.Known | Should -BeFalse
        $rule.GroupIds | Should -Be @($G.All)
        $rule.LicenseSkus | Should -BeNullOrEmpty
    }

    It 'drops placeholder group ids (all zeros, angle-bracket text)' {
        $cfg = New-TestConfig
        $cfg.defaultGroupIds = @('00000000-0000-0000-0000-000000000000', '<all staff group>')
        (Get-ZtDepartmentRule -Department 'Sales' -Config $cfg).GroupIds | Should -Be @($G.Sales)
    }

    It 'reads a legacy v1 config (departmentGroupMap + licenseSkuPartNumber)' {
        $legacy = [pscustomobject]@{
            upnDomain            = 'contoso.test'
            licenseSkuPartNumber = 'POWERAPPS_DEV'
            defaultGroupIds      = @($G.All)
            departmentGroupMap   = [pscustomobject]@{ Engineering = @($G.Eng) }
        }
        $rule = Get-ZtDepartmentRule -Department 'Engineering' -Config $legacy
        $rule.Known | Should -BeTrue
        $rule.GroupIds | Should -Be @($G.All, $G.Eng)
        $rule.LicenseSkus | Should -Be @('POWERAPPS_DEV')
        # v1 behavior kept: an unmapped department still gets the global license.
        (Get-ZtDepartmentRule -Department 'Ops' -Config $legacy).LicenseSkus | Should -Be @('POWERAPPS_DEV')
    }

    It 'returns one rule per configured department' {
        @(Get-ZtDepartmentRuleSet -Config (New-TestConfig)).Department | Should -Be @('Engineering', 'Sales', 'Finance')
    }
}

Describe 'Get-ZtUserPrincipalName' {

    It 'builds <Expected> from <Given> <Surname>' -ForEach @(
        @{ Given = 'Ada'; Surname = 'Byron'; Expected = 'ada.byron@contoso.test' }
        @{ Given = 'Zoë'; Surname = 'Núñez'; Expected = 'zoe.nunez@contoso.test' }
        @{ Given = 'Mary Ann'; Surname = "O'Brien-Smith"; Expected = 'maryann.obriensmith@contoso.test' }
    ) {
        (Get-ZtUserPrincipalName -GivenName $Given -Surname $Surname -Domain 'contoso.test').UserPrincipalName | Should -Be $Expected
    }

    It 'honors a custom upnFormat' {
        (Get-ZtUserPrincipalName -GivenName 'Ada' -Surname 'Byron' -UpnFormat '{surname}.{givenName}' -Domain 'contoso.test').MailNickname |
            Should -Be 'byron.ada'
    }
}

Describe 'Test-ZtManagedUser' {

    It 'is <Expected> for employeeId <Id> and employeeType <Type>' -ForEach @(
        @{ Id = 'E1'; Type = 'ZeroTouch'; Expected = $true }
        @{ Id = ' E1 '; Type = ' ZeroTouch '; Expected = $true }
        @{ Id = 'E1'; Type = 'zerotouch'; Expected = $false }
        @{ Id = 'E1'; Type = 'ZeroTouchDemo'; Expected = $false }
        @{ Id = 'E1'; Type = $null; Expected = $false }
        @{ Id = $null; Type = 'ZeroTouch'; Expected = $false }
        @{ Id = '  '; Type = 'ZeroTouch'; Expected = $false }
    ) {
        Test-ZtManagedUser ([pscustomobject]@{ EmployeeId = $Id; EmployeeType = $Type }) | Should -Be $Expected
    }

    It 'reads a hashtable as well as an object' {
        Test-ZtManagedUser @{ EmployeeId = 'E1'; EmployeeType = 'ZeroTouch' } | Should -BeTrue
    }

    It 'is false for no user at all' {
        Test-ZtManagedUser $null | Should -BeFalse
    }
}

Describe 'Send-ZtEmail' {

    BeforeEach {
        Mock -ModuleName ZeroTouch.Common Write-ZtLog { }
        Mock -ModuleName ZeroTouch.Common Get-ZtSecret { 'test-key' } -ParameterFilter { $Name -eq 'Zt-EmailApiKey' }
        Mock -ModuleName ZeroTouch.Common Invoke-RestMethod { [pscustomobject]@{ id = 'email-123' } }
        $script:Mail = @{ To = 'ada@example.com'; From = 'onboarding@zt.example'; Subject = 'Hello'; Text = 'Plain body' }
    }

    It 'sends one POST to Resend with the key, sender, recipients and both bodies' {
        $r = Send-ZtEmail @Mail -FromName 'IT Onboarding' -Html '<p>Hi</p>' -ReplyTo 'help@example.com' -Confirm:$false
        $r.Sent | Should -BeTrue
        $r.Simulated | Should -BeFalse
        $r.Id | Should -Be 'email-123'
        Should -Invoke -ModuleName ZeroTouch.Common Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $j = [Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json
            $Method -eq 'Post' -and $Uri -eq 'https://api.resend.com/emails' -and
            $Headers.Authorization -eq 'Bearer test-key' -and $ContentType -like 'application/json*' -and
            $j.from -eq 'IT Onboarding <onboarding@zt.example>' -and
            @($j.to).Count -eq 1 -and $j.to[0] -eq 'ada@example.com' -and
            $j.subject -eq 'Hello' -and $j.text -eq 'Plain body' -and $j.html -eq '<p>Hi</p>' -and
            $j.reply_to -eq 'help@example.com'
        }
    }

    It 'sends "to" as a JSON array even for one recipient, and omits html and reply_to when not given' {
        Send-ZtEmail @Mail -Confirm:$false | Out-Null
        Should -Invoke -ModuleName ZeroTouch.Common Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $raw = [Text.Encoding]::UTF8.GetString($Body)
            $j = $raw | ConvertFrom-Json
            $raw -match '"to":\s*\[' -and $j.from -eq 'onboarding@zt.example' -and
            -not $j.PSObject.Properties['html'] -and -not $j.PSObject.Properties['reply_to']
        }
    }

    It 'encodes the body as UTF-8 so accented names survive' {
        $name = "Zo$([char]0xEB) N$([char]0xFA)$([char]0xF1)ez"
        Send-ZtEmail @Mail -Text "Hi $name" -Confirm:$false | Out-Null
        Should -Invoke -ModuleName ZeroTouch.Common Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            ([Text.Encoding]::UTF8.GetString($Body) | ConvertFrom-Json).text -eq "Hi $name"
        }
    }

    It 'simulates with zero HTTP calls when no key is configured' {
        Mock -ModuleName ZeroTouch.Common Get-ZtSecret { throw 'not found' } -ParameterFilter { $Name -eq 'Zt-EmailApiKey' }
        $r = Send-ZtEmail @Mail -Confirm:$false
        $r.Simulated | Should -BeTrue
        $r.Sent | Should -BeFalse
        Should -Invoke -ModuleName ZeroTouch.Common Invoke-RestMethod -Times 0 -Exactly
    }

    It 'simulates when the key is blank' {
        Mock -ModuleName ZeroTouch.Common Get-ZtSecret { '  ' } -ParameterFilter { $Name -eq 'Zt-EmailApiKey' }
        (Send-ZtEmail @Mail -Confirm:$false).Simulated | Should -BeTrue
        Should -Invoke -ModuleName ZeroTouch.Common Invoke-RestMethod -Times 0 -Exactly
    }

    It 'makes no HTTP call under -WhatIf' {
        $r = Send-ZtEmail @Mail -WhatIf
        $r.Sent | Should -BeFalse
        $r.Reason | Should -Be 'WhatIf'
        Should -Invoke -ModuleName ZeroTouch.Common Invoke-RestMethod -Times 0 -Exactly
    }

    It 'returns a failure instead of throwing when Resend rejects the call' {
        Mock -ModuleName ZeroTouch.Common Invoke-RestMethod { throw '403 domain not verified' }
        $r = Send-ZtEmail @Mail -Confirm:$false
        $r.Sent | Should -BeFalse
        $r.Simulated | Should -BeFalse
        $r.Reason | Should -BeLike '*domain not verified*'
    }
}
