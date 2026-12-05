<#
    Department rules and UPN computation (ZeroTouch.Common): the single source the
    Joiner, the Mover and the roster plan share.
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
