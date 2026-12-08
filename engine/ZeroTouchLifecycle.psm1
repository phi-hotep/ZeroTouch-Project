<#
    ZeroTouchLifecycle.psm1
    -----------------------
    The single front door for the unified app. Imports the three building-block
    modules and routes a request to the right workflow using the JML model:

        Joiner  -> Invoke-ZtOnboarding   (create user, license, groups, manager, welcome email)
        Mover   -> Invoke-ZtMove         (profile, manager, access for the (new) department)
        Leaver  -> Invoke-ZtOffboarding  (lock out, reclaim, strip groups, report)

    Roster apply (Invoke-ZtProvisioningPlan) recomputes the roster plan and sends
    each row through Invoke-ZtLifecycle, so bulk and single-user writes share one path.

    Dependency direction is one-way:
        ZeroTouch.Common  <-  Onboarding / Offboarding / Roster  <-  ZeroTouchLifecycle (this)

    Mover is composed entirely from stage functions the other modules expose.

    IMPORTANT — -WhatIf / -Confirm forwarding:
        PowerShell does NOT auto-cascade -WhatIf or -Confirm across separately defined
        functions. This router therefore forwards both explicitly to the nested
        workflows, so `Invoke-ZtLifecycle -WhatIf` truly simulates a Leaver, and
        `Invoke-ZtLifecycle -Confirm:$false` (used by run.ps1 and the watcher) truly
        suppresses interactive prompts in non-interactive hosts.

    Usage:
        Import-Module ./ZeroTouchLifecycle.psm1 -Force
        Invoke-ZtLifecycle -Request ([pscustomobject]@{ Action='Joiner'; EmployeeId='E1001'; FirstName='Ada'; LastName='Byron'; Department='Engineering'; JobTitle='Dev'; PersonalEmail='ada@x.com' })
        Invoke-ZtLifecycle -Request ([pscustomobject]@{ Action='Leaver'; Identity='ada.byron@tenant.onmicrosoft.com' }) -Confirm:$false
        Invoke-ZtLifecycle -Request ([pscustomobject]@{ Action='Mover';  Identity='ada.byron@tenant.onmicrosoft.com'; NewDepartment='Sales' })
#>

Set-StrictMode -Version Latest

Import-Module (Join-Path $PSScriptRoot 'ZeroTouch.Common.psm1')       -Force
Import-Module (Join-Path $PSScriptRoot 'ZeroTouchOnboarding.psm1')    -Force
Import-Module (Join-Path $PSScriptRoot 'ZeroTouchOffboarding.psm1')   -Force
Import-Module (Join-Path $PSScriptRoot 'ZeroTouchRoster.psm1')        -Force

$script:DefaultMaxActionsPerRun = 25

function Invoke-ZtMove {
    <#
        Mover: brings a user to their (new) department's access and profile. Composed
        from stage functions: Set-ZtUserProfile, Set-ZtUserManager, Set-ZtUserLicense,
        Remove-ZtUserLicense, Add-ZtUserToGroups (onboarding) and
        Remove-ZtUserFromGroups (offboarding). Every stage is idempotent.

          * department (and -JobTitle when given) set on the user; skipped for synced
            users, whose profile is mastered in AD (v2 rule 4)
          * -ManagerId (object id or UPN) sets the manager; skipped for synced users
          * the department's groups and license SKUs are granted
          * with -RemoveStale, groups and SKUs of OTHER departments are removed

        By default it only ADDS access (the low-risk transfer case). Removing stale
        access is a flag because revoking is a deliberate decision; roster apply
        always passes it, so the user ends up exactly as the roster says.

        Honors -WhatIf / -Confirm (forwarded to nested stage functions).
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory)][string]$Identity,
        [Parameter(Mandatory)][string]$NewDepartment,
        [string]$JobTitle,
        [string]$ManagerId,
        [switch]$RemoveStale
    )
    $isWhatIf = $WhatIfPreference -eq $true
    $cfg  = Get-ZtConfig
    # Managed users only (v2 rule 1): refused before any change.
    $user = Resolve-ZtUser -Identity $Identity -ManagedOnly
    Write-ZtLog "=== Move: $($user.UserPrincipalName) -> $NewDepartment ===" -Level INFO

    # Profile and manager (each skips synced users itself)
    $userProfile = Set-ZtUserProfile -UserId $user.Id -Department $NewDepartment -JobTitle $JobTitle -Confirm:$false -WhatIf:$isWhatIf
    $manager = if ($ManagerId) { Set-ZtUserManager -UserId $user.Id -ManagerId $ManagerId -Confirm:$false -WhatIf:$isWhatIf }

    # Grant the new department's groups (+ defaults) and licenses.
    # Same department rule the Joiner and the roster plan use.
    $rule = Get-ZtDepartmentRule -Department $NewDepartment -Config $cfg
    if (-not $rule.Known) {
        Write-ZtLog "Department '$NewDepartment' is not configured: default groups only." -Level WARN
    }
    $newGroupIds = $rule.GroupIds
    $groupsAdded = @(if ($newGroupIds) { Add-ZtUserToGroups -UserId $user.Id -GroupIds $newGroupIds -Confirm:$false -WhatIf:$isWhatIf })
    $licenses = @(foreach ($sku in $rule.LicenseSkus) {
            Set-ZtUserLicense -UserId $user.Id -SkuPartNumber $sku -Confirm:$false -WhatIf:$isWhatIf
        })

    # Optionally remove access tied to OTHER departments
    $groupsRemoved = $null
    if ($RemoveStale) {
        $ruleSet = @(Get-ZtDepartmentRuleSet -Config $cfg)
        $keep = @($newGroupIds)
        $allDeptGroupIds = @(foreach ($r in $ruleSet) { $r.DepartmentGroupIds })
        $staleGroupIds = $allDeptGroupIds | Where-Object { $keep -notcontains $_ }

        # Remove-ZtUserFromGroups strips everything editable EXCEPT excluded ids, so we
        # invert: exclude every current group that is NOT a stale department group.
        $memberGroupIds = @(Get-MgUserMemberOf -UserId $user.Id -All -ErrorAction SilentlyContinue |
            Where-Object { $_.AdditionalProperties['@odata.type'] -eq '#microsoft.graph.group' } |
            ForEach-Object { $_.Id })
        $exclude = @($memberGroupIds | Where-Object { $staleGroupIds -notcontains $_ })
        if (@($memberGroupIds | Where-Object { $staleGroupIds -contains $_ }).Count) {
            $groupsRemoved = Remove-ZtUserFromGroups -UserId $user.Id -ExcludeGroupIds $exclude -Confirm:$false -WhatIf:$isWhatIf
        }

        # Licenses: SKUs other departments use, that this department does not.
        $staleSkus = @(foreach ($r in $ruleSet) { $r.LicenseSkus }) | Select-Object -Unique |
            Where-Object { $rule.LicenseSkus -notcontains $_ }
        $licenses += @(foreach ($sku in $staleSkus) {
                Remove-ZtUserLicense -UserId $user.Id -SkuPartNumber $sku -Confirm:$false -WhatIf:$isWhatIf
            })
    }

    Write-ZtLog "=== Move complete for $($user.UserPrincipalName) ===" -Level INFO
    return [pscustomobject]@{
        UserPrincipalName = $user.UserPrincipalName
        NewDepartment     = $NewDepartment
        Profile           = $userProfile
        Manager           = $manager
        GroupsAdded       = $groupsAdded
        GroupsRemoved     = $groupsRemoved
        Licenses          = $licenses
    }
}

function Invoke-ZtLifecycle {
    <#
        Routes one normalized request object to the right workflow. The request must
        have an .Action of Joiner / Mover / Leaver plus the fields that action needs.

        -WhatIf and -Confirm are forwarded explicitly to the nested workflows (they do
        NOT cascade automatically in PowerShell). run.ps1 and Watch-Lifecycle.ps1 call
        this with -Confirm:$false for unattended execution.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][pscustomobject]$Request)

    $isWhatIf = $WhatIfPreference -eq $true

    # Was -Confirm:$false explicitly passed to us? If so, forward that suppression down.
    $suppressConfirm = $PSBoundParameters.ContainsKey('Confirm') -and ($PSBoundParameters['Confirm'] -eq $false)

    Connect-ZtGraph

    $action = Get-ZtProp $Request 'Action'
    switch ($action) {
        'Joiner' {
            $hire = [pscustomobject]@{
                FirstName     = Get-ZtProp $Request 'FirstName'
                LastName      = Get-ZtProp $Request 'LastName'
                Department    = Get-ZtProp $Request 'Department'
                JobTitle      = Get-ZtProp $Request 'JobTitle'
                PersonalEmail = Get-ZtProp $Request 'PersonalEmail'
                EmployeeId    = Get-ZtProp $Request 'EmployeeId'
                UsageLocation = Get-ZtProp $Request 'UsageLocation'
                ManagerId     = Get-ZtProp $Request 'ManagerId'
            }
            return Invoke-ZtOnboarding -Hire $hire -WhatIf:$isWhatIf
        }
        'Mover' {
            $moverParams = @{
                Identity      = Get-ZtProp $Request 'Identity'
                NewDepartment = Get-ZtProp $Request 'NewDepartment'
                WhatIf        = $isWhatIf
            }
            # Optional (roster apply sends them; the web form does not): blank = not managed.
            foreach ($k in 'JobTitle', 'ManagerId') {
                $v = Get-ZtProp $Request $k
                if ($v) { $moverParams[$k] = $v }
            }
            if ([bool](Get-ZtProp $Request 'RemoveStaleAccess' $false)) { $moverParams.RemoveStale = $true }
            if ($suppressConfirm) { $moverParams.Confirm = $false }
            return Invoke-ZtMove @moverParams
        }
        'Leaver' {
            $leaverParams = @{ Identity = (Get-ZtProp $Request 'Identity'); WhatIf = $isWhatIf }
            if ($suppressConfirm) { $leaverParams.Confirm = $false }
            return Invoke-ZtOffboarding @leaverParams
        }
        default {
            throw "Unknown lifecycle action '$action'. Expected Joiner, Mover, or Leaver."
        }
    }
}

#region roster apply -------------------------------------------------------------

function Get-ZtApplyNote {
    # Human-readable notes from a workflow result: what was simulated or skipped.
    param($Result)
    $notes = [System.Collections.Generic.List[string]]::new()
    if ($null -eq $Result) { return , @() }
    if ((Get-ZtProp $Result 'Created') -eq $false) { $notes.Add('Account already existed: left as is.') }
    foreach ($l in @(Get-ZtProp $Result 'License') + @(Get-ZtProp $Result 'Licenses') | Where-Object { $_ }) {
        if ((Get-ZtProp $l 'Simulated') -eq $true) {
            $sku = Get-ZtProp $l 'SkuPartNumber'
            $notes.Add(("License {0}simulated: {1}." -f $(if ($sku) { "$sku " } else { '' }), (Get-ZtProp $l 'Reason')))
        }
    }
    foreach ($g in @(Get-ZtProp $Result 'Groups') + @(Get-ZtProp $Result 'GroupsAdded') | Where-Object { $_ }) {
        if ((Get-ZtProp $g 'Added') -eq $false -and (Get-ZtProp $g 'Reason') -notin 'Already a member', 'WhatIf') {
            $notes.Add("Group $(Get-ZtProp $g 'GroupId') not added: $(Get-ZtProp $g 'Reason')")
        }
    }
    foreach ($k in 'Profile', 'Manager') {
        $r = Get-ZtProp $Result $k
        if ($r -and "$(Get-ZtProp $r 'Reason')" -like 'Synced account*') { $notes.Add("$k not changed: $(Get-ZtProp $r 'Reason').") }
    }
    $email = Get-ZtProp $Result 'Email'
    if ($email -and (Get-ZtProp $email 'Reason') -eq 'No personal email') {
        $notes.Add('Welcome email not sent (no personal email in the roster): reset the password in Entra ID to hand the account over.')
    }
    return , @($notes)
}

function Send-ZtApplySummary {
    # One summary email per apply run to rosterSync.reportTo (or offboarding.reportTo).
    param($Config, $Rows, $Summary)
    $to = Get-ZtProp (Get-ZtProp $Config 'rosterSync') 'reportTo'
    if (-not $to) { $to = Get-ZtProp (Get-ZtProp $Config 'offboarding') 'reportTo' }
    if (-not $to) {
        Write-ZtLog 'No rosterSync.reportTo or offboarding.reportTo configured: apply summary not emailed.' -Level WARN
        return [pscustomobject]@{ Sent = $false; Simulated = $false; Id = $null; Reason = 'No recipient configured' }
    }
    $lines = foreach ($r in $Rows) {
        $line = "  - {0,-5} {1} {2}: {3}" -f $r.action, $r.employeeId, $r.userPrincipalName, $r.status
        if ($r.message) { $line += " ($($r.message))" }
        $line
        foreach ($n in $r.notes) { "      $n" }
    }
    $text = @"
Roster sync applied.

Joiners: $($Summary.join)   Movers: $($Summary.move)   Leavers: $($Summary.leave)
Applied: $($Summary.applied)   Failed: $($Summary.failed)   Skipped: $($Summary.skipped)
Duration: $($Summary.durationSeconds) s

Rows:
$($lines -join "`n")

Leavers are disabled and retained, not deleted.
"@
    $subject = "Roster sync: $($Summary.applied) applied, $($Summary.failed) failed"
    return Send-ZtEmail -To $to -From (Get-ZtProp $Config 'senderEmail') -FromName 'ZeroTouch roster sync' `
        -ReplyTo (Get-ZtProp $Config 'replyToEmail') -Subject $subject -Text $text -WhatIf:$false -Confirm:$false
}

function Invoke-ZtProvisioningPlan {
    <#
        Roster apply (v2 Day 4). Recomputes the plan from the roster (never trusts a
        plan sent by a client), refuses when it must, then routes every Join, Move
        and Leave row through Invoke-ZtLifecycle, the single front door for writes.

        Refuses (nothing written) when:
          * the plan has blocking errors (any 'Error' row)
          * the mass-leave guardrail triggered and -ConfirmMassLeave was not given
          * there are more actions (Join + Move + Leave rows) than the per-run cap
            (config rosterSync.maxActionsPerRun, default 25: sized against the
            ~230 s HTTP limit, a joiner takes about 7 s)

        Order: joiners first (managers who are joiners before their reports), then
        movers, then leavers. Moves always remove stale access (the roster is the
        full desired state). Synced leavers are skipped: disable them in AD.
        One failed row never aborts the run: it is recorded and the run goes on.
        Graph throttling (429/503) is retried by the Graph SDK's own retry handler,
        which honors Retry-After.

        -WhatIf: plan + refusal checks run, nothing is written, each row reports
        'whatIf'. No summary email.

        Returns (camelCase, for the API): applied, whatIf, refusal { code, message },
        summary { join, move, leave, applied, failed, skipped, durationSeconds,
        maxActions }, rows [{ employeeId, action, userPrincipalName, displayName,
        status, message, notes[], durationMs }], summaryEmail, plan.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High', DefaultParameterSetName = 'Text')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Text')][AllowEmptyString()][string]$CsvText,
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        [switch]$ConfirmMassLeave,
        [ValidateRange(0, 500)][int]$MaxActions = 0,
        $Config
    )

    $isWhatIf = $WhatIfPreference -eq $true
    if ($PSCmdlet.ParameterSetName -eq 'Path') { $CsvText = Get-Content -Path $Path -Raw -ErrorAction Stop }
    if (-not $Config) { $Config = Get-ZtConfig }
    if (-not $MaxActions) {
        $MaxActions = [int](Get-ZtProp (Get-ZtProp $Config 'rosterSync') 'maxActionsPerRun' $script:DefaultMaxActionsPerRun)
    }
    $clock = [System.Diagnostics.Stopwatch]::StartNew()

    $plan = Get-ZtProvisioningPlan -CsvText $CsvText -Config $Config
    $rosterById = @{}
    foreach ($r in (ConvertFrom-ZtRosterCsv -CsvText $CsvText).Rows) { if ($r.employeeId) { $rosterById[$r.employeeId] = $r } }

    $joins  = @($plan.rows | Where-Object action -EQ 'Join')
    $moves  = @($plan.rows | Where-Object action -EQ 'Move')
    $leaves = @($plan.rows | Where-Object action -EQ 'Leave')
    $actionCount = $joins.Count + $moves.Count + $leaves.Count

    $result = [ordered]@{
        applied      = $false
        whatIf       = $isWhatIf
        refusal      = $null
        summary      = [ordered]@{
            join = $joins.Count; move = $moves.Count; leave = $leaves.Count
            applied = 0; failed = 0; skipped = 0; durationSeconds = 0; maxActions = $MaxActions
        }
        rows         = @()
        summaryEmail = $null
        plan         = $plan
    }
    $refuse = {
        param($Code, $Message)
        Write-ZtLog "Apply refused ($Code): $Message" -Level WARN
        $result.refusal = [pscustomobject]@{ code = $Code; message = $Message }
        $result.summary.durationSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 1)
        $result.summary = [pscustomobject]$result.summary
        return [pscustomobject]$result
    }

    if ($plan.summary.blockingErrors -gt 0) {
        return & $refuse 'blockingErrors' "The plan has $($plan.summary.blockingErrors) row(s) in error. Fix the roster and plan again: nothing was applied."
    }
    if ($plan.summary.guardrailTriggered -and -not $ConfirmMassLeave) {
        return & $refuse 'massLeave' "$($leaves.Count) of $($plan.summary.activeManagedUsers) active managed users would be offboarded (more than $([int]($plan.summary.massLeaveThreshold * 100))%). Confirm the mass leave explicitly to apply."
    }
    if ($actionCount -gt $MaxActions) {
        return & $refuse 'tooManyActions' "The plan has $actionCount actions; one run applies at most $MaxActions. Split the change into smaller roster updates."
    }
    if (-not $actionCount) {
        Write-ZtLog 'Apply: nothing to do (every row is NoChange).' -Level INFO
    }
    elseif (-not $isWhatIf -and -not $PSCmdlet.ShouldProcess("$actionCount roster action(s)", 'Apply roster plan')) {
        return & $refuse 'cancelled' 'Apply cancelled by the operator.'
    }

    $rows = [System.Collections.Generic.List[object]]::new()
    $createdIds = @{}   # employeeId -> object id of joiners created in this run

    $runRow = {
        param($PlanRow, [scriptblock]$Work)
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $out = [ordered]@{
            employeeId = $PlanRow.employeeId; action = $PlanRow.action
            userPrincipalName = $PlanRow.userPrincipalName; displayName = $PlanRow.displayName
            status = 'applied'; message = $null; notes = @(); durationMs = 0
        }
        if ($isWhatIf) {
            $out.status = 'whatIf'
        }
        else {
            try {
                $res = & $Work
                if ($res -is [string]) { $out.status = 'skipped'; $out.message = $res }   # a skip reason
                else { $out.notes = Get-ZtApplyNote $res }
            }
            catch {
                $out.status = 'failed'
                $out.message = $_.Exception.Message
                Write-ZtLog "Apply: $($PlanRow.action) $($PlanRow.employeeId) failed: $($_.Exception.Message)" -Level ERROR
            }
        }
        $out.durationMs = [int]$sw.ElapsedMilliseconds
        $rows.Add([pscustomobject]$out)
    }

    # ---- joiners: a joiner whose manager is another joiner waits for that one ----
    $pending  = [System.Collections.Generic.List[object]]::new()
    foreach ($j in $joins) { $pending.Add($j) }
    $attempted = @{}
    while ($pending.Count) {
        $next = $pending | Where-Object {
            -not $_.manager -or -not $_.manager.pending -or $attempted.ContainsKey($_.manager.employeeId)
        } | Select-Object -First 1
        if (-not $next) { $next = $pending[0] }   # a cycle: run it without the pending manager
        [void]$pending.Remove($next)
        $attempted[$next.employeeId] = $true

        $src = $rosterById[$next.employeeId]
        $mgr = $null
        if ($next.manager) {
            $mgr = if ($next.manager.pending) { $createdIds[$next.manager.employeeId] } else { $next.manager.userPrincipalName }
        }
        $planRow = $next
        & $runRow $planRow {
            $req = [pscustomobject]@{
                Action = 'Joiner'; EmployeeId = $planRow.employeeId
                FirstName = $src.givenName; LastName = $src.surname; Department = $src.department
                JobTitle = $src.jobTitle; UsageLocation = $src.usageLocation.ToUpperInvariant(); ManagerId = $mgr
            }
            $res = Invoke-ZtLifecycle -Request $req -Confirm:$false
            if ($res -and (Get-ZtProp $res 'UserId')) { $createdIds[$planRow.employeeId] = Get-ZtProp $res 'UserId' }
            $res
        }
        if ($next.manager -and $next.manager.pending -and -not $mgr -and -not $isWhatIf) {
            $rows[$rows.Count - 1].notes += "Manager $($next.manager.employeeId) was not created in this run: manager not set."
        }
    }

    # ---- movers: always to the exact roster state (stale access removed) ----
    foreach ($m in $moves) {
        $src = $rosterById[$m.employeeId]
        $planRow = $m
        & $runRow $planRow {
            $req = [pscustomobject]@{
                Action = 'Mover'; Identity = $planRow.userPrincipalName; NewDepartment = $planRow.department
                RemoveStaleAccess = $true; JobTitle = $src.jobTitle
                ManagerId = if ($planRow.manager) {
                    if ($planRow.manager.pending) { $createdIds[$planRow.manager.employeeId] } else { $planRow.manager.userPrincipalName }
                }
            }
            Invoke-ZtLifecycle -Request $req -Confirm:$false
        }
    }

    # ---- leavers: the full offboarding pipeline (no hard delete); synced: skipped ----
    foreach ($l in $leaves) {
        $planRow = $l
        & $runRow $planRow {
            if ($planRow.isSynced) { return 'Synced account: disable it in AD. Apply does not offboard synced users.' }
            Invoke-ZtLifecycle -Request ([pscustomobject]@{ Action = 'Leaver'; Identity = $planRow.userPrincipalName }) -Confirm:$false
        }
    }

    $result.applied = -not $isWhatIf
    $result.rows = @($rows)
    $result.summary.applied = @($rows | Where-Object status -EQ 'applied').Count
    $result.summary.failed  = @($rows | Where-Object status -EQ 'failed').Count
    $result.summary.skipped = @($rows | Where-Object status -EQ 'skipped').Count
    $result.summary.durationSeconds = [math]::Round($clock.Elapsed.TotalSeconds, 1)
    $result.summary = [pscustomobject]$result.summary

    Write-ZtLog ("Apply done: applied={0} failed={1} skipped={2} in {3}s" -f $result.summary.applied, $result.summary.failed, $result.summary.skipped, $result.summary.durationSeconds) -Level INFO
    if (-not $isWhatIf -and $rows.Count) {
        $result.summaryEmail = Send-ZtApplySummary -Config $Config -Rows $rows -Summary $result.summary
    }
    return [pscustomobject]$result
}

#endregion

# Re-export the workflow entry points so callers only need to import this one module.
Export-ModuleMember -Function `
    Invoke-ZtLifecycle, Invoke-ZtMove, Invoke-ZtOnboarding, Invoke-ZtOffboarding, Invoke-ZtProvisioningPlan,
    Get-ZtProvisioningPlan, Connect-ZtGraph, Get-ZtConfig
