<#
    Invoke-Adoption.ps1
    -------------------
    One-time adoption before the first roster sync: tags accounts ZeroTouch created
    before v2 with employeeId + employeeType = 'ZeroTouch', so roster sync manages
    them (matches them by employeeId) instead of ignoring them and planning their
    roster rows as new joiners.

    Input: a CSV mapping each account to its HR employeeId
    (samples/adoption-template.csv):
        userPrincipalName,employeeId
        ada.byron@yourtenant.onmicrosoft.com,E1001

    DEFAULTS TO A DRY RUN, like Mover/Leaver: prints what it would tag. Add -Execute
    to write. Existing employeeId/employeeType values are never overwritten, synced
    and guest accounts are skipped. Re-running is safe (already tagged = no-op).

        ./Invoke-Adoption.ps1 -Path ./adoption.csv            # dry run
        ./Invoke-Adoption.ps1 -Path ./adoption.csv -Execute   # apply
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [switch]$Execute
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'ZeroTouchRoster.psm1') -Force

if (-not $Execute) {
    Write-Host 'DRY RUN (adoption): no changes will be made. Re-run with -Execute to apply.' -ForegroundColor Cyan
    $results = @(Invoke-ZtAdoption -Path $Path -WhatIf)
}
else {
    Write-Host 'EXECUTING (adoption): tagging accounts.' -ForegroundColor Yellow
    $results = @(Invoke-ZtAdoption -Path $Path -Confirm:$false)
}

$results | Format-Table UserPrincipalName, EmployeeId, Status, Message -AutoSize -Wrap
$results | Group-Object Status | ForEach-Object { Write-Host ("{0}: {1}" -f $_.Name, $_.Count) }
