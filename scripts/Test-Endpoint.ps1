<#
    Test-Endpoint.ps1
    -----------------
    Smoke-tests the LifecycleHttp endpoint (local or deployed) for all three JML
    actions plus a future-dated Leaver. Prints the HTTP status and JSON body of each.

    Local:
        ./scripts/Test-Endpoint.ps1 -BaseUrl http://localhost:7071/api/LifecycleHttp `
            -TestDomain <yourtenant>.onmicrosoft.com

    Deployed:
        ./scripts/Test-Endpoint.ps1 `
            -BaseUrl https://<function-app>.azurewebsites.net/api/LifecycleHttp `
            -FunctionKey <key> -TestDomain <yourtenant>.onmicrosoft.com

    -TestDomain must be the upnDomain from your config. The Mover and Leaver cases target
    the user the Joiner case just created.

    Each case asserts its expected HTTP status (and ok = true for 2xx). The script exits
    1 if any case fails, so it can gate a deploy. Note: it runs a REAL Joiner + Leaver
    against the tenant. The test user is left disabled, never deleted (by design).
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$BaseUrl,
    [string]$FunctionKey,
    [Parameter(Mandatory)][string]$TestDomain
)

Set-StrictMode -Version Latest

$headers = @{ 'Content-Type' = 'application/json' }
if ($FunctionKey) { $headers['x-functions-key'] = $FunctionKey }

$script:failures = 0

function Invoke-Case {
    param([string]$Name, [hashtable]$Body, [int]$ExpectedStatus)
    Write-Host "`n--- $Name ---" -ForegroundColor Cyan
    try {
        $resp = Invoke-WebRequest -Uri $BaseUrl -Method Post -Headers $headers `
            -Body ($Body | ConvertTo-Json) -SkipHttpErrorCheck
        Write-Host "HTTP $($resp.StatusCode)" -ForegroundColor Yellow
        Write-Host $resp.Content

        $problem = $null
        if ($resp.StatusCode -ne $ExpectedStatus) {
            $problem = "expected HTTP $ExpectedStatus, got $($resp.StatusCode)"
        }
        elseif ($ExpectedStatus -lt 300) {
            $json = $null
            try { $json = $resp.Content | ConvertFrom-Json -ErrorAction Stop } catch { $json = $null }
            if (-not $json -or -not $json.PSObject.Properties['ok'] -or $json.ok -ne $true) {
                $problem = 'response body does not have ok = true'
            }
        }

        if ($problem) {
            $script:failures++
            Write-Host "FAIL: $problem" -ForegroundColor Red
        } else {
            Write-Host 'PASS' -ForegroundColor Green
        }
    }
    catch {
        $script:failures++
        Write-Host "FAIL: request failed: $($_.Exception.Message)" -ForegroundColor Red
    }
}

$stamp = Get-Date -Format 'HHmmss'

Invoke-Case 'Joiner' -ExpectedStatus 200 -Body @{
    action        = 'Joiner'
    employeeId    = "ZT-TEST-$stamp"
    firstName     = 'Ada'
    lastName      = "Test$stamp"
    department    = 'Engineering'
    jobTitle      = 'Developer'
    personalEmail = 'ada@example.com'
}

Invoke-Case 'Mover' -ExpectedStatus 200 -Body @{
    action        = 'Mover'
    identity      = "ada.test$stamp@$TestDomain"
    newDepartment = 'Sales'
}

Invoke-Case 'Leaver (immediate)' -ExpectedStatus 200 -Body @{
    action   = 'Leaver'
    identity = "ada.test$stamp@$TestDomain"
}

Invoke-Case 'Leaver (future, should return scheduled:true, no change)' -ExpectedStatus 202 -Body @{
    action   = 'Leaver'
    identity = "someone@$TestDomain"
    lastDay  = (Get-Date).AddDays(30).ToString('yyyy-MM-dd')
}

Invoke-Case 'Invalid action (should return 400)' -ExpectedStatus 400 -Body @{
    action = 'Bogus'
}

Invoke-Case 'Joiner without employeeId (should return 400, nothing created)' -ExpectedStatus 400 -Body @{
    action        = 'Joiner'
    firstName     = 'Ada'
    lastName      = "NoId$stamp"
    department    = 'Engineering'
    personalEmail = 'ada@example.com'
}

if ($script:failures) {
    Write-Host "`n$($script:failures) case(s) FAILED." -ForegroundColor Red
    exit 1
}
Write-Host "`nAll cases passed." -ForegroundColor Green
