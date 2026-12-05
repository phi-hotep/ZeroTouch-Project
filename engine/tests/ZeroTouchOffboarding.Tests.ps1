<#
    Send-ZtOffboardingReport hands the summary to Send-ZtEmail and maps its
    result onto the offboarding action shape (Action = 'Report').
#>

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module (Join-Path $PSScriptRoot '../ZeroTouchOffboarding.psm1') -Force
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
