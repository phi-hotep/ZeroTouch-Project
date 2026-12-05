<#
    ZeroTouchRoster.psm1
    --------------------
    Roster sync (v2): HR declares the full roster as a CSV; ZeroTouch diffs it
    against the managed users in Entra ID and produces a plan.

        Get-ZtProvisioningPlan   read-only: validate the roster, diff it, return the plan
        Invoke-ZtAdoption        one-time: tag users ZeroTouch already created so the
                                 first roster sync does not see them as leavers

    Managed scope (v2 rule 1): a user is managed only if employeeId is set AND
    employeeType = 'ZeroTouch'. Nobody else is ever planned for, modified or
    reported as a leaver. Users are matched on employeeId only (rule 2).

    Get-ZtProvisioningPlan makes ZERO Graph write calls (rule 3): it only reads
    users, group members, groups, subscribed SKUs and the organization. The Pester
    suite (engine/tests) proves it by failing on any write cmdlet.

    Dependency direction: depends on ZeroTouch.Common only, and stays read-only
    (plus the one-time adoption). Apply lives in ZeroTouchLifecycle
    (Invoke-ZtProvisioningPlan), which routes each plan row through
    Invoke-ZtLifecycle, the single front door for writes.

    Graph application permissions (read side): User.Read.All, GroupMember.Read.All,
    Organization.Read.All (all covered by the engine's existing *.ReadWrite.All).
#>

Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot 'ZeroTouch.Common.psm1') -Force

$script:ManagedEmployeeType = 'ZeroTouch'
$script:EmployeeIdMaxLength = 16   # Entra ID limit
$script:RosterColumns   = 'employeeId', 'givenName', 'surname', 'department', 'jobTitle',
                          'usageLocation', 'managerEmployeeId', 'startDate', 'userType'
$script:RequiredColumns = 'employeeId', 'givenName', 'surname', 'department', 'usageLocation'

#region helpers ---------------------------------------------------------------

function New-ZtIssue {
    param(
        [ValidateSet('error', 'warning')][string]$Severity,
        [string]$Code,
        [string]$Message
    )
    [pscustomobject]@{ severity = $Severity; code = $Code; message = $Message }
}

function Get-ZtText {
    # Trimmed string, '' for null. Keeps comparisons StrictMode-safe and null-proof.
    param($Value)
    if ($null -eq $Value) { return '' }
    return "$Value".Trim()
}

function ConvertFrom-ZtRosterCsv {
    <#
        Parses roster CSV text into normalized rows. Header names are matched
        case-insensitively to the contract's camelCase columns. Throws when the file
        is empty or a required column is missing (the whole file is unusable then);
        row-level problems are left to validation.
        Returns: Rows (RowNumber + every contract column, trimmed), UnknownColumns.
    #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$CsvText)

    $text = $CsvText.TrimStart([char]0xFEFF)
    if (-not $text.Trim()) { throw 'The roster is empty: expected a CSV with a header row.' }

    $headerLine = ($text -split "\r?\n" | Where-Object { $_.Trim() } | Select-Object -First 1)
    $headers = @($headerLine -split ',' | ForEach-Object { $_.Trim().Trim('"').Trim() } | Where-Object { $_ })

    $canonical = @{}
    $unknown   = @()
    foreach ($h in $headers) {
        $match = $script:RosterColumns | Where-Object { $_ -ieq $h } | Select-Object -First 1
        if ($match) { $canonical[$h] = $match } else { $unknown += $h }
    }
    $missing = @($script:RequiredColumns | Where-Object { $canonical.Values -notcontains $_ })
    if ($missing.Count) {
        throw "The roster is missing required column(s): $($missing -join ', '). See samples/employees-template.csv."
    }

    $records = @(ConvertFrom-Csv -InputObject $text)
    $rows = for ($i = 0; $i -lt $records.Count; $i++) {
        $rec = $records[$i]
        $row = [ordered]@{ RowNumber = $i + 2 }   # line 1 is the header
        foreach ($col in $script:RosterColumns) { $row[$col] = '' }
        foreach ($p in $rec.PSObject.Properties) {
            $key = "$($p.Name)".Trim()
            if ($canonical.ContainsKey($key)) { $row[$canonical[$key]] = Get-ZtText $p.Value }
        }
        # Skip fully blank lines (trailing commas from spreadsheet exports).
        if (-not ($script:RosterColumns | Where-Object { $row[$_] })) { continue }
        [pscustomobject]$row
    }

    return [pscustomobject]@{ Rows = @($rows); UnknownColumns = $unknown }
}

function Test-ZtRosterRow {
    # Row-level validation against the CSV contract and the department config.
    param($Row, $Rules)

    $issues = @()
    foreach ($col in $script:RequiredColumns) {
        if (-not $Row.$col) { $issues += New-ZtIssue error missingField "Required field '$col' is empty." }
    }
    if ($Row.employeeId.Length -gt $script:EmployeeIdMaxLength) {
        $issues += New-ZtIssue error employeeIdTooLong "employeeId is longer than $script:EmployeeIdMaxLength characters (Entra ID limit)."
    }
    if ($Row.department -and -not ($Rules | Where-Object { $_.Department -ceq $Row.department })) {
        $hint = $Rules | Where-Object { $_.Department -ieq $Row.department } | Select-Object -First 1
        $msg  = "Department '$($Row.department)' is not configured."
        if ($hint) { $msg += " Did you mean '$($hint.Department)'? (case-sensitive)" }
        $issues += New-ZtIssue error unknownDepartment $msg
    }
    if ($Row.usageLocation -and $Row.usageLocation -notmatch '^[A-Za-z]{2}$') {
        $issues += New-ZtIssue error invalidUsageLocation "usageLocation '$($Row.usageLocation)' is not a two-letter ISO country code."
    }
    if ($Row.startDate) {
        $d = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($Row.startDate, 'yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture,
                [Globalization.DateTimeStyles]::None, [ref]$d)) {
            $issues += New-ZtIssue error invalidStartDate "startDate '$($Row.startDate)' is not an ISO date (yyyy-MM-dd)."
        }
    }
    if ($Row.userType -and $Row.userType -ine 'Member') {
        $issues += New-ZtIssue error unsupportedUserType "userType '$($Row.userType)' is not supported: the roster is for Members only (guests are out of scope)."
    }
    return $issues   # unrolled: callers collect with @()
}

function Get-ZtGroupInfo {
    # Cached read of one group: name, and whether ZeroTouch may change its members.
    param([string]$GroupId, [hashtable]$Cache)
    if ($Cache.ContainsKey($GroupId)) { return $Cache[$GroupId] }

    $info = [pscustomobject]@{ Id = $GroupId; DisplayName = $GroupId; Readable = $false; Editable = $false; Reason = 'Not readable' }
    try {
        $g = Get-MgGroup -GroupId $GroupId -Property Id, DisplayName, GroupTypes, OnPremisesSyncEnabled -ErrorAction Stop
        $dynamic = @(Get-ZtProp $g 'GroupTypes') -contains 'DynamicMembership'
        $synced  = (Get-ZtProp $g 'OnPremisesSyncEnabled') -eq $true
        $info = [pscustomobject]@{
            Id          = $GroupId
            DisplayName = Get-ZtText (Get-ZtProp $g 'DisplayName')
            Readable    = $true
            Editable    = -not ($dynamic -or $synced)
            Reason      = if ($dynamic) { 'Dynamic group (rule-driven)' } elseif ($synced) { 'Synced from on-prem AD' } else { $null }
        }
    }
    catch {
        # Reported to the caller as Readable = $false (a plan warning, not a failure).
        Write-ZtLog "Group $GroupId could not be read: $($_.Exception.Message)" -Level WARN
    }
    $Cache[$GroupId] = $info
    return $info
}

function Get-ZtSetDifference {
    # Items of $Left not in $Right (case-insensitive), order kept. Returns the array
    # as one object: callers assign it directly, never wrap it in @().
    param($Left, $Right)
    $r = @($Right | ForEach-Object { "$_".ToLower() })
    return , @(@($Left) | Where-Object { $_ -and $r -notcontains "$_".ToLower() })
}

#endregion

#region plan ------------------------------------------------------------------

function Get-ZtProvisioningPlan {
    <#
        Validates a full roster and diffs it against the managed users in Entra ID.
        Read-only: no Graph write call is made.

        Input: -CsvText (what the HTTP trigger receives) or -Path (local file).

        Actions per row: Join, Move, Leave, NoChange, Error (V2_PLAN 2.3).
        Each row: employeeId, action, userPrincipalName, groupsToAdd, groupsToRemove,
        licensesToAdd, licensesToRemove, manager, isSynced, issues[] (+ rowNumber,
        displayName, department, changes[]).
        Summary: counts per action, licenseCheck per SKU (needed vs available),
        guardrailTriggered (leavers > MassLeaveThreshold of active managed users),
        blockingErrors, warnings.

        Desired state, with two deliberate limits:
          * a blank optional field (jobTitle, managerEmployeeId) means "not managed",
            never "clear it";
          * a configured SKU that does not exist in the tenant is simulated (reported
            in licenseCheck) and left out of the per-user diff, so a free tenant still
            reaches NoChange on a re-run.

        Example:
            Get-ZtProvisioningPlan -Path ../samples/employees-template.csv | ConvertTo-Json -Depth 8
    #>
    [CmdletBinding(DefaultParameterSetName = 'Text')]
    param(
        [Parameter(Mandatory, ParameterSetName = 'Text')][AllowEmptyString()][string]$CsvText,
        [Parameter(Mandatory, ParameterSetName = 'Path')][string]$Path,
        $Config,
        [ValidateRange(0.0, 1.0)][double]$MassLeaveThreshold = 0.10
    )

    if ($PSCmdlet.ParameterSetName -eq 'Path') { $CsvText = Get-Content -Path $Path -Raw -ErrorAction Stop }
    if (-not $Config) { $Config = Get-ZtConfig }

    $parsed = ConvertFrom-ZtRosterCsv -CsvText $CsvText
    $rules  = @(Get-ZtDepartmentRuleSet -Config $Config)
    $domain = Get-ZtProp $Config 'upnDomain'
    $warnings = [System.Collections.Generic.List[object]]::new()
    if ($parsed.UnknownColumns.Count) {
        $warnings.Add((New-ZtIssue warning unknownColumns "Ignored column(s) not in the roster contract: $($parsed.UnknownColumns -join ', ')."))
    }
    if (-not $rules.Count) {
        $warnings.Add((New-ZtIssue warning noDepartments "No department is configured: every row will fail validation. Add a 'departments' section to the config."))
    }

    Connect-ZtGraph

    # ---- reads -----------------------------------------------------------------
    $org = Get-MgOrganization -Property Id, OnPremisesSyncEnabled -ErrorAction Stop | Select-Object -First 1
    $hybridTenant = (Get-ZtProp $org 'OnPremisesSyncEnabled') -eq $true

    $userProps = 'id', 'userPrincipalName', 'displayName', 'department', 'jobTitle', 'employeeId',
                 'employeeType', 'accountEnabled', 'onPremisesSyncEnabled', 'userType', 'assignedLicenses'
    $allUsers = @(Get-MgUser -All -Property $userProps -ExpandProperty 'manager($select=id)' -ErrorAction Stop)

    $skus = @(Get-MgSubscribedSku -All -ErrorAction Stop)
    $skuById   = @{}
    $skuByName = @{}
    foreach ($s in $skus) {
        $skuById["$(Get-ZtProp $s 'SkuId')".ToLower()] = $s
        $skuByName["$(Get-ZtProp $s 'SkuPartNumber')"] = $s
    }

    # Groups ZeroTouch manages: defaults + every department's groups.
    $groupCache = @{}
    $managedGroupIds = @(foreach ($r in $rules) { $r.GroupIds }) | Select-Object -Unique
    $deptGroupIds    = @(foreach ($r in $rules) { $r.DepartmentGroupIds }) | Select-Object -Unique
    $membersByGroup  = @{}
    foreach ($gid in $managedGroupIds) {
        $info = Get-ZtGroupInfo -GroupId $gid -Cache $groupCache
        if (-not $info.Readable) {
            $warnings.Add((New-ZtIssue warning groupNotReadable "Configured group $gid could not be read: it is left out of the plan. Check the id in the config."))
            continue
        }
        if (-not $info.Editable) {
            $warnings.Add((New-ZtIssue warning groupNotEditable "Configured group '$($info.DisplayName)' cannot be changed by ZeroTouch ($($info.Reason)): it is left out of the plan."))
            continue
        }
        $set = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($m in @(Get-MgGroupMember -GroupId $gid -All -ErrorAction Stop)) { [void]$set.Add("$(Get-ZtProp $m 'Id')") }
        $membersByGroup[$gid] = $set
    }
    $plannableGroupIds = @($membersByGroup.Keys)

    # ---- index users -----------------------------------------------------------
    $managedByEmpId = @{}   # employeeId -> list of managed users (case-insensitive keys)
    $otherEmpIds    = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $upnsInUse      = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $managedById    = @{}
    foreach ($u in $allUsers) {
        [void]$upnsInUse.Add((Get-ZtText (Get-ZtProp $u 'UserPrincipalName')))
        $empId = Get-ZtText (Get-ZtProp $u 'EmployeeId')
        if (-not $empId) { continue }
        if ((Get-ZtText (Get-ZtProp $u 'EmployeeType')) -ceq $script:ManagedEmployeeType) {
            if (-not $managedByEmpId.ContainsKey($empId)) { $managedByEmpId[$empId] = [System.Collections.Generic.List[object]]::new() }
            $managedByEmpId[$empId].Add($u)
            $managedById["$(Get-ZtProp $u 'Id')"] = $u
        }
        else { [void]$otherEmpIds.Add($empId) }
    }
    $activeManagedCount = @($managedById.Values | Where-Object { (Get-ZtProp $_ 'AccountEnabled') -ne $false }).Count

    # ---- per-row validation ------------------------------------------------------
    $rows = @($parsed.Rows)
    $idCounts = @{}
    foreach ($r in $rows) { if ($r.employeeId) { $idCounts[$r.employeeId] = 1 + [int]$idCounts[$r.employeeId] } }

    $entries = foreach ($r in $rows) {
        $issues = @(Test-ZtRosterRow -Row $r -Rules $rules)
        if ($r.employeeId -and $idCounts[$r.employeeId] -gt 1) {
            $issues += New-ZtIssue error duplicateEmployeeId "employeeId '$($r.employeeId)' appears $($idCounts[$r.employeeId]) times in the file."
        }
        $match = @(if ($r.employeeId -and $managedByEmpId.ContainsKey($r.employeeId)) { $managedByEmpId[$r.employeeId] })
        if ($match.Count -gt 1) {
            $issues += New-ZtIssue error ambiguousMatch "$($match.Count) managed accounts share employeeId '$($r.employeeId)'. Fix the duplicates in Entra ID first."
        }
        [pscustomobject]@{ Row = $r; Issues = $issues; Match = if ($match.Count -eq 1) { $match[0] } else { $null } }
    }
    $entries = @($entries)

    # Joiner UPNs, and collisions between joiners of the same file.
    $joinUpns = @{}
    foreach ($e in $entries) {
        if ($e.Match -or ($e.Issues | Where-Object severity -EQ 'error')) { continue }
        $rule  = Get-ZtDepartmentRule -Department $e.Row.department -Config $Config
        $names = Get-ZtUserPrincipalName -GivenName $e.Row.givenName -Surname $e.Row.surname -UpnFormat $rule.UpnFormat -Domain $domain
        $e | Add-Member -NotePropertyName Upn -NotePropertyValue $names.UserPrincipalName
        if ($names.MailNickname -notmatch '[a-z0-9]') { continue }
        $joinUpns[$names.UserPrincipalName] = 1 + [int]$joinUpns[$names.UserPrincipalName]
    }

    # Valid joiners can be referenced as managers before they exist.
    $joinerByEmpId = @{}
    foreach ($e in $entries) {
        if (-not $e.Match -and $e.PSObject.Properties['Upn'] -and -not ($e.Issues | Where-Object severity -EQ 'error')) {
            $joinerByEmpId[$e.Row.employeeId] = $e.Upn
        }
    }

    # ---- build plan rows -----------------------------------------------------------
    $planRows = [System.Collections.Generic.List[object]]::new()
    $inRoster = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)

    foreach ($e in $entries) {
        $r = $e.Row
        if ($r.employeeId) { [void]$inRoster.Add($r.employeeId) }
        $issues = [System.Collections.Generic.List[object]]::new()
        foreach ($i in $e.Issues) { $issues.Add($i) }
        $rule = Get-ZtDepartmentRule -Department $r.department -Config $Config
        $user = $e.Match

        $row = [ordered]@{
            rowNumber         = $r.RowNumber
            employeeId        = $r.employeeId
            action            = $null
            userPrincipalName = $null
            displayName       = (Get-ZtText "$($r.givenName) $($r.surname)")
            department        = $r.department
            groupsToAdd       = @()
            groupsToRemove    = @()
            licensesToAdd     = @()
            licensesToRemove  = @()
            manager           = $null
            isSynced          = $false
            changes           = @()
            issues            = @()
        }

        # Manager: a managed user in Entra, or a joiner of this same file.
        $desiredManagerId = $null
        if ($r.managerEmployeeId) {
            if ($r.managerEmployeeId -ieq $r.employeeId) {
                $issues.Add((New-ZtIssue warning managerSelf 'managerEmployeeId is the employee themself: ignored.'))
            }
            elseif ($managedByEmpId.ContainsKey($r.managerEmployeeId) -and @($managedByEmpId[$r.managerEmployeeId]).Count -eq 1) {
                $m = @($managedByEmpId[$r.managerEmployeeId])[0]
                $desiredManagerId = "$(Get-ZtProp $m 'Id')"
                $row.manager = [pscustomobject]@{ employeeId = $r.managerEmployeeId; userPrincipalName = Get-ZtText (Get-ZtProp $m 'UserPrincipalName'); pending = $false }
            }
            elseif ($joinerByEmpId.ContainsKey($r.managerEmployeeId)) {
                $row.manager = [pscustomobject]@{ employeeId = $r.managerEmployeeId; userPrincipalName = $joinerByEmpId[$r.managerEmployeeId]; pending = $true }
            }
            else {
                $issues.Add((New-ZtIssue warning managerNotFound "Manager '$($r.managerEmployeeId)' is neither a managed user nor a valid joiner in this file: manager left unchanged."))
            }
        }

        if (-not $user) {
            # ---- Join ----
            if (-not ($issues | Where-Object severity -EQ 'error')) {
                if ($otherEmpIds.Contains($r.employeeId)) {
                    $issues.Add((New-ZtIssue error employeeIdConflict "employeeId '$($r.employeeId)' is already set on an account outside ZeroTouch scope. Tag it with the adoption script, or fix the roster."))
                }
                $upn = $e.Upn
                $row.userPrincipalName = $upn
                if ($upn -notmatch '^[a-z0-9]' ) {
                    $issues.Add((New-ZtIssue error invalidUpn 'Cannot build a user principal name from this name (no Latin letters or digits left). Use a different upnFormat or a transliterated name.'))
                }
                elseif ($upnsInUse.Contains($upn)) {
                    $issues.Add((New-ZtIssue error upnTaken "User principal name '$upn' is already taken by an existing account."))
                }
                elseif ($joinUpns[$upn] -gt 1) {
                    $issues.Add((New-ZtIssue error upnDuplicateInFile "$($joinUpns[$upn]) joiners in this file would get the same user principal name '$upn'."))
                }
                $row.groupsToAdd   = @($rule.GroupIds | Where-Object { $plannableGroupIds -contains $_ })
                $row.licensesToAdd = @($rule.LicenseSkus | Where-Object { $skuByName.ContainsKey($_) })
                if ($hybridTenant) {
                    $issues.Add((New-ZtIssue warning hybridTenant 'This tenant syncs from on-prem AD: the joiner will be created as a cloud-only account. If it should exist in AD, create it there instead.'))
                }
            }
            $row.action = 'Join'
        }
        else {
            # ---- matched managed user: Move or NoChange ----
            $userId = "$(Get-ZtProp $user 'Id')"
            $row.userPrincipalName = Get-ZtText (Get-ZtProp $user 'UserPrincipalName')
            $row.isSynced = (Get-ZtProp $user 'OnPremisesSyncEnabled') -eq $true

            if ((Get-ZtProp $user 'AccountEnabled') -eq $false) {
                $issues.Add((New-ZtIssue error accountDisabled 'The account is disabled (previously offboarded). Re-hire is not automated in v2: re-enable it manually, or remove the row.'))
            }

            if (-not ($issues | Where-Object severity -EQ 'error')) {
                # Attribute changes (department, title, manager). Blank optional = not managed.
                $diffs = @()
                $curDept = Get-ZtText (Get-ZtProp $user 'Department')
                if ($curDept -cne $r.department) { $diffs += [pscustomobject]@{ attribute = 'department'; from = $curDept; to = $r.department } }
                $curTitle = Get-ZtText (Get-ZtProp $user 'JobTitle')
                if ($r.jobTitle -and $curTitle -cne $r.jobTitle) { $diffs += [pscustomobject]@{ attribute = 'jobTitle'; from = $curTitle; to = $r.jobTitle } }
                if ($row.manager) {
                    $curMgrId = Get-ZtText (Get-ZtProp (Get-ZtProp $user 'Manager') 'Id')
                    if ($row.manager.pending -or $curMgrId -ne $desiredManagerId) {
                        $curMgr = if ($curMgrId -and $managedById.ContainsKey($curMgrId)) { Get-ZtText (Get-ZtProp $managedById[$curMgrId] 'EmployeeId') } else { $curMgrId }
                        $diffs += [pscustomobject]@{ attribute = 'manager'; from = $curMgr; to = $r.managerEmployeeId }
                    }
                }

                if ($row.isSynced) {
                    # Source of authority (rule 4): on-prem-mastered attributes are AD's job.
                    foreach ($d in $diffs) {
                        $issues.Add((New-ZtIssue warning syncedAttribute "$($d.attribute) differs ('$($d.from)' -> '$($d.to)'): must be done in AD (synced account)."))
                    }
                }
                else { $row.changes = @($diffs) }

                # Access: desired groups/licenses from the roster department.
                $current = @($plannableGroupIds | Where-Object { $membersByGroup[$_].Contains($userId) })
                $desired = @($rule.GroupIds | Where-Object { $plannableGroupIds -contains $_ })
                $row.groupsToAdd    = Get-ZtSetDifference $desired $current
                $row.groupsToRemove = Get-ZtSetDifference @($current | Where-Object { $deptGroupIds -contains $_ }) $desired

                $heldSkus = @(foreach ($al in @(Get-ZtProp $user 'AssignedLicenses' @()) | Where-Object { $_ }) {
                        $s = $skuById["$(Get-ZtProp $al 'SkuId')".ToLower()]
                        if ($s) { "$(Get-ZtProp $s 'SkuPartNumber')" }
                    })
                $managedSkus = @(foreach ($x in $rules) { $x.LicenseSkus }) | Select-Object -Unique
                $desiredSkus = @($rule.LicenseSkus | Where-Object { $skuByName.ContainsKey($_) })
                $row.licensesToAdd    = Get-ZtSetDifference $desiredSkus $heldSkus
                $row.licensesToRemove = Get-ZtSetDifference @($heldSkus | Where-Object { $managedSkus -contains $_ }) $desiredSkus
            }

            $hasWork = $row.changes.Count -or $row.groupsToAdd.Count -or $row.groupsToRemove.Count -or
                       $row.licensesToAdd.Count -or $row.licensesToRemove.Count
            $row.action = if ($hasWork) { 'Move' } else { 'NoChange' }
        }

        if ($issues | Where-Object severity -EQ 'error') {
            $row.action = 'Error'
            foreach ($k in 'groupsToAdd', 'groupsToRemove', 'licensesToAdd', 'licensesToRemove', 'changes') { $row[$k] = @() }
        }
        $row.issues = @($issues)
        $planRows.Add([pscustomobject]$row)
    }

    # ---- Leave: managed, active, not in the roster ----------------------------------
    $offboarding = Get-ZtProp $Config 'offboarding'
    $stripGroups = [bool](Get-ZtProp $offboarding 'removeFromAllGroups' $true)
    $stripLicenses = [bool](Get-ZtProp $offboarding 'removeAllLicenses' $true)
    $exclusions  = @(Get-ZtProp $offboarding 'groupExclusions' @())

    foreach ($empId in @($managedByEmpId.Keys | Sort-Object)) {
        if ($inRoster.Contains($empId)) { continue }
        foreach ($user in $managedByEmpId[$empId]) {
            if ((Get-ZtProp $user 'AccountEnabled') -eq $false) { continue }   # already offboarded
            $userId = "$(Get-ZtProp $user 'Id')"
            $issues = [System.Collections.Generic.List[object]]::new()
            $isSynced = (Get-ZtProp $user 'OnPremisesSyncEnabled') -eq $true
            if ($isSynced) {
                $issues.Add((New-ZtIssue warning syncedLeaver 'Synced account: disable it in AD. Apply skips it (no cloud-side offboarding for synced users in v2).'))
            }

            # Mirror Invoke-ZtOffboarding: every editable group, every license.
            $groups = @()
            if ($stripGroups) {
                $groups = @(foreach ($obj in @(Get-MgUserMemberOf -UserId $userId -All -ErrorAction Stop)) {
                        $odataType = Get-ZtProp (Get-ZtProp $obj 'AdditionalProperties') '@odata.type'
                        if ($odataType -ne '#microsoft.graph.group') { continue }
                        $gid = "$(Get-ZtProp $obj 'Id')"
                        if ($exclusions -contains $gid) { continue }
                        $info = Get-ZtGroupInfo -GroupId $gid -Cache $groupCache
                        if ($info.Readable -and $info.Editable) { $gid }
                    })
            }
            $licenses = @()
            if ($stripLicenses) {
                $licenses = @(foreach ($al in @(Get-ZtProp $user 'AssignedLicenses' @()) | Where-Object { $_ }) {
                        $s = $skuById["$(Get-ZtProp $al 'SkuId')".ToLower()]
                        if ($s) { "$(Get-ZtProp $s 'SkuPartNumber')" } else { "$(Get-ZtProp $al 'SkuId')" }
                    })
            }

            $planRows.Add([pscustomobject][ordered]@{
                    rowNumber         = $null
                    employeeId        = $empId
                    action            = 'Leave'
                    userPrincipalName = Get-ZtText (Get-ZtProp $user 'UserPrincipalName')
                    displayName       = Get-ZtText (Get-ZtProp $user 'DisplayName')
                    department        = Get-ZtText (Get-ZtProp $user 'Department')
                    groupsToAdd       = @()
                    groupsToRemove    = $groups
                    licensesToAdd     = @()
                    licensesToRemove  = $licenses
                    manager           = $null
                    isSynced          = $isSynced
                    changes           = @()
                    issues            = @($issues)
                })
        }
    }

    # ---- summary ----------------------------------------------------------------------
    $count = { param($a) @($planRows | Where-Object action -EQ $a).Count }
    $leaveCount = & $count 'Leave'
    $guardrail = $activeManagedCount -gt 0 -and ($leaveCount / $activeManagedCount) -gt $MassLeaveThreshold

    $licenseCheck = @()
    $configuredSkus = @(foreach ($x in $rules) { $x.LicenseSkus }) | Select-Object -Unique
    if (-not $configuredSkus) {
        $licenseCheck += [pscustomobject]@{ skuPartNumber = $null; simulated = $true; reason = 'No license SKU configured'; needed = 0; freed = 0; available = $null; sufficient = $true }
    }
    foreach ($sku in $configuredSkus) {
        $needed = @($planRows | ForEach-Object { $_.licensesToAdd } | Where-Object { $_ -eq $sku }).Count
        $freed  = @($planRows | ForEach-Object { $_.licensesToRemove } | Where-Object { $_ -eq $sku }).Count
        if (-not $skuByName.ContainsKey($sku)) {
            $licenseCheck += [pscustomobject]@{ skuPartNumber = $sku; simulated = $true; reason = 'SKU not found in tenant'; needed = 0; freed = 0; available = $null; sufficient = $true }
            continue
        }
        $s = $skuByName[$sku]
        $available = [int](Get-ZtProp (Get-ZtProp $s 'PrepaidUnits') 'Enabled') - [int](Get-ZtProp $s 'ConsumedUnits')
        $licenseCheck += [pscustomobject]@{
            skuPartNumber = $sku; simulated = $false; reason = $null
            needed = $needed; freed = $freed; available = $available; sufficient = ($needed -le $available)
        }
    }
    foreach ($lc in $licenseCheck) {
        if (-not $lc.sufficient) {
            $warnings.Add((New-ZtIssue warning licenseShortage "$($lc.skuPartNumber): $($lc.needed) needed, $($lc.available) available. The license stage will simulate for the users beyond the free seats."))
        }
    }
    if ($guardrail) {
        $warnings.Add((New-ZtIssue warning massLeave "$leaveCount of $activeManagedCount active managed users would be offboarded (more than $([int]($MassLeaveThreshold * 100))%). Apply is blocked unless this is explicitly confirmed."))
    }

    $groupNames = [ordered]@{}
    foreach ($k in ($groupCache.Keys | Sort-Object)) { $groupNames[$k] = $groupCache[$k].DisplayName }

    return [pscustomobject]@{
        generatedAt = (Get-Date).ToUniversalTime().ToString('o')
        summary     = [pscustomobject]@{
            join                 = & $count 'Join'
            move                 = & $count 'Move'
            leave                = $leaveCount
            noChange             = & $count 'NoChange'
            error                = & $count 'Error'
            rosterRows           = $rows.Count
            managedUsers         = $managedById.Count
            activeManagedUsers   = $activeManagedCount
            guardrailTriggered   = [bool]$guardrail
            massLeaveThreshold   = $MassLeaveThreshold
            blockingErrors       = & $count 'Error'
            hybridTenant         = $hybridTenant
            licenseCheck         = @($licenseCheck)
            warnings             = @($warnings)
        }
        groups      = [pscustomobject]$groupNames
        rows        = @($planRows)
    }
}

#endregion

#region adoption --------------------------------------------------------------

function Invoke-ZtAdoption {
    <#
        One-time adoption: tags accounts ZeroTouch created before v2 with employeeId +
        employeeType = 'ZeroTouch', so the first roster sync matches them instead of
        planning them as new joiners (and their roster-less twins as nothing at all).

        Input: a CSV with userPrincipalName,employeeId (samples/adoption-template.csv).
        The mapping is explicit on purpose: nothing is matched on names.

        Safe by construction, per row:
          * never overwrites an existing, different employeeId or employeeType;
          * refuses an employeeId already held by another account;
          * skips synced accounts (employeeId is mastered in AD there, rule 4);
          * skips non-Member accounts (guests are out of scope);
          * already tagged -> no-op.
        Honors -WhatIf (the CLI wrapper Invoke-Adoption.ps1 defaults to it).
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param([Parameter(Mandatory)][string]$Path)

    $records = @(Import-Csv -Path $Path -ErrorAction Stop)
    Connect-ZtGraph

    $counts = @{}
    foreach ($rec in $records) {
        $id = Get-ZtText (Get-ZtProp $rec 'employeeId')
        if ($id) { $counts[$id] = 1 + [int]$counts[$id] }
    }

    foreach ($rec in $records) {
        $upn = Get-ZtText (Get-ZtProp $rec 'userPrincipalName')
        $id  = Get-ZtText (Get-ZtProp $rec 'employeeId')
        $result = { param($Status, $Message) [pscustomobject]@{ UserPrincipalName = $upn; EmployeeId = $id; Status = $Status; Message = $Message } }

        if (-not $upn -or -not $id) { & $result 'Error' 'userPrincipalName and employeeId are both required.'; continue }
        if ($id.Length -gt $script:EmployeeIdMaxLength) { & $result 'Error' "employeeId is longer than $script:EmployeeIdMaxLength characters."; continue }
        if ($counts[$id] -gt 1) { & $result 'Error' 'employeeId appears more than once in the file.'; continue }

        $user = $null
        try {
            $user = Get-MgUser -UserId $upn -Property Id, UserPrincipalName, EmployeeId, EmployeeType, OnPremisesSyncEnabled, UserType -ErrorAction Stop
        }
        catch { & $result 'Error' 'User not found.'; continue }

        $curId   = Get-ZtText (Get-ZtProp $user 'EmployeeId')
        $curType = Get-ZtText (Get-ZtProp $user 'EmployeeType')
        if ($curId -ceq $id -and $curType -ceq $script:ManagedEmployeeType) { & $result 'AlreadyTagged' 'Nothing to do.'; continue }
        if ((Get-ZtText (Get-ZtProp $user 'UserType')) -and (Get-ZtText (Get-ZtProp $user 'UserType')) -ne 'Member') { & $result 'Skipped' 'Not a Member account (guests are out of scope).'; continue }
        if ((Get-ZtProp $user 'OnPremisesSyncEnabled') -eq $true) { & $result 'Skipped' 'Synced from on-prem AD: set employeeId and employeeType in AD.'; continue }
        if ($curId -and $curId -cne $id) { & $result 'Conflict' "Account already has employeeId '$curId': not overwritten."; continue }
        if ($curType -and $curType -cne $script:ManagedEmployeeType) { & $result 'Conflict' "Account already has employeeType '$curType': not overwritten."; continue }

        $holder = Get-MgUser -Filter "employeeId eq '$($id -replace "'", "''")'" -ConsistencyLevel eventual -CountVariable holderCount `
            -Property Id, UserPrincipalName -ErrorAction Stop | Where-Object { "$(Get-ZtProp $_ 'Id')" -ne "$(Get-ZtProp $user 'Id')" } | Select-Object -First 1
        if ($holder) { & $result 'Conflict' "employeeId is already held by $(Get-ZtProp $holder 'UserPrincipalName')."; continue }

        if (-not $PSCmdlet.ShouldProcess($upn, "Tag employeeId '$id', employeeType '$script:ManagedEmployeeType'")) {
            & $result 'WouldTag' 'Dry run: re-run with -Execute to apply.'; continue
        }
        try {
            Update-MgUser -UserId (Get-ZtProp $user 'Id') -EmployeeId $id -EmployeeType $script:ManagedEmployeeType -ErrorAction Stop
            Write-ZtLog "Adopted $upn (employeeId $id)." -Level INFO
            & $result 'Tagged' 'employeeId and employeeType set.'
        }
        catch { & $result 'Error' $_.Exception.Message }
    }
}

#endregion

Export-ModuleMember -Function Get-ZtProvisioningPlan, Invoke-ZtAdoption, ConvertFrom-ZtRosterCsv
