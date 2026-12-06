using namespace System.Net

# run.ps1: roster sync HTTP entry point, POST /api/bulk-import?mode=plan|apply
#
# Body: the roster as raw CSV text (Content-Type: text/csv), the format of
# samples/employees-template.csv. The server parses and validates it: one parser
# for the API and the CLI (Get-ZtProvisioningPlan -Path).
#
#   mode=plan   read-only: returns the plan (zero Graph writes)
#   mode=apply  recomputes the plan from the same CSV, then executes it
#               (Invoke-ZtProvisioningPlan). Add confirmMassLeave=true to the
#               query string to allow a plan whose guardrail triggered.
#
# Responses (camelCase):
#   plan:    200 { ok, mode, plan: { generatedAt, summary, groups, rows } }
#   apply:   200 { ok, mode, result: { applied, summary, rows, summaryEmail, plan, ... } }
#   refused: 409 { ok: false, mode, error, result }   (blocking errors, unconfirmed
#            mass leave, too many actions; nothing was written)
param($Request, $TriggerMetadata)

Set-StrictMode -Version Latest

# Safety net like LifecycleHttp: profile.ps1 already loads the engine at cold start.
Import-Module (Join-Path $PSScriptRoot '../shared/ZeroTouchLifecycle.psm1') -Force -ErrorAction SilentlyContinue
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
    if ($mode -notin 'plan', 'apply') {
        Write-JsonResponse ([HttpStatusCode]::BadRequest) @{ ok = $false; error = "Invalid mode: '$mode'. Expected mode=plan or mode=apply." }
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
        if ($mode -eq 'apply') {
            $confirm = "$(Get-DictValue $Request.Query 'confirmMassLeave')".Trim() -ieq 'true'
            # -Confirm:$false is required: the host is non-interactive and apply is
            # ConfirmImpact=High. The guardrail is the confirmation that matters here.
            $result = Invoke-ZtProvisioningPlan -CsvText $body -ConfirmMassLeave:$confirm -Confirm:$false
        }
        else {
            $plan = Get-ZtProvisioningPlan -CsvText $body
        }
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

    if ($mode -eq 'apply') {
        $s = $result.summary
        if ($result.refusal) {
            Write-Host "BulkImport apply refused: $($result.refusal.code)"
            Write-JsonResponse ([HttpStatusCode]::Conflict) @{ ok = $false; mode = 'apply'; error = $result.refusal.message; result = $result }
            return
        }
        # Counts only: no names or UPNs in the logs.
        Write-Host ("BulkImport apply: join={0} move={1} leave={2} applied={3} failed={4} skipped={5} seconds={6}" -f `
                $s.join, $s.move, $s.leave, $s.applied, $s.failed, $s.skipped, $s.durationSeconds)
        Write-JsonResponse ([HttpStatusCode]::OK) @{ ok = $true; mode = 'apply'; result = $result }
        return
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
