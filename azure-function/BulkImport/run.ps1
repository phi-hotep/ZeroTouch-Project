using namespace System.Net

# run.ps1: roster sync HTTP entry point, POST /api/bulk-import?mode=plan
#
# Body: the roster as raw CSV text (Content-Type: text/csv), the format of
# samples/employees-template.csv. The server parses and validates it: one parser
# for the API and the CLI (Get-ZtProvisioningPlan -Path).
#
#   mode=plan   read-only: returns the plan (zero Graph writes)
#   mode=apply  not available yet (v2 Day 4): 501
#
# Response (camelCase): { ok, mode, plan: { generatedAt, summary, groups, rows } }
param($Request, $TriggerMetadata)

Set-StrictMode -Version Latest

# Safety net like LifecycleHttp: profile.ps1 already loads the engine at cold start.
Import-Module (Join-Path $PSScriptRoot '../shared/ZeroTouchRoster.psm1') -Force -ErrorAction SilentlyContinue

$maxBodyBytes = 2MB   # a roster of tens of thousands of rows; anything larger is a mistake

function Write-JsonResponse {
    param([HttpStatusCode]$Status, $Payload)
    Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
            StatusCode = $Status
            Headers    = @{ 'Content-Type' = 'application/json; charset=utf-8' }
            Body       = ($Payload | ConvertTo-Json -Depth 10)
        })
}

# Query/headers arrive as a dictionary; read keys case-insensitively.
function Get-DictValue {
    param($Dict, [string]$Name)
    if ($null -eq $Dict) { return $null }
    foreach ($key in $Dict.Keys) { if ($key -ieq $Name) { return $Dict[$key] } }
    return $null
}

try {
    $mode = "$(Get-DictValue $Request.Query 'mode')".Trim().ToLowerInvariant()
    if ($mode -eq 'apply') {
        Write-JsonResponse ([HttpStatusCode]::NotImplemented) @{ ok = $false; error = 'mode=apply is not available yet. Use mode=plan.' }
        return
    }
    if ($mode -ne 'plan') {
        Write-JsonResponse ([HttpStatusCode]::BadRequest) @{ ok = $false; error = "Invalid mode: '$mode'. Expected mode=plan." }
        return
    }

    # The worker hands text bodies over as a string, binary ones as bytes.
    $body = $Request.Body
    if ($body -is [byte[]]) { $body = [Text.Encoding]::UTF8.GetString($body) }
    if ($null -eq $body -or ($body -is [string] -and -not $body.Trim())) {
        Write-JsonResponse ([HttpStatusCode]::BadRequest) @{ ok = $false; error = 'The roster is empty: send the CSV text in the request body.' }
        return
    }
    if ($body -isnot [string]) {
        Write-JsonResponse ([HttpStatusCode]::BadRequest) @{ ok = $false; error = 'Send the roster as CSV text (Content-Type: text/csv), not JSON.' }
        return
    }
    if ([Text.Encoding]::UTF8.GetByteCount($body) -gt $maxBodyBytes) {
        Write-JsonResponse ([HttpStatusCode]::RequestEntityTooLarge) @{ ok = $false; error = 'The roster is larger than 2 MB.' }
        return
    }

    try {
        $plan = Get-ZtProvisioningPlan -CsvText $body
    }
    catch [System.Management.Automation.RuntimeException] {
        # File-level problems (empty file, missing required column) are the caller's
        # to fix: 400 with the message. Anything else is ours: rethrow to the 500 path.
        if ($_.Exception.Message -match '^The roster ') {
            Write-JsonResponse ([HttpStatusCode]::BadRequest) @{ ok = $false; error = $_.Exception.Message }
            return
        }
        throw
    }

    $s = $plan.summary
    # Counts only: no names or UPNs in the logs.
    Write-Host ("BulkImport plan: join={0} move={1} leave={2} noChange={3} error={4} guardrail={5}" -f `
            $s.join, $s.move, $s.leave, $s.noChange, $s.error, $s.guardrailTriggered)

    Write-JsonResponse ([HttpStatusCode]::OK) @{ ok = $true; mode = 'plan'; plan = $plan }
}
catch {
    Write-Host "ERROR BulkImport: $($_.Exception.Message)"
    Write-JsonResponse ([HttpStatusCode]::InternalServerError) @{ ok = $false; error = $_.Exception.Message }
}
