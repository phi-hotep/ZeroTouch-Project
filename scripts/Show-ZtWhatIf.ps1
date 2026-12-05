<#
    Show-ZtWhatIf.ps1
    -----------------
    Summarizes 'az deployment group what-if --no-pretty-print -o json' output as a
    Markdown table: change type, resource, and the property paths that change.

    It never prints property VALUES. ARM can't read App Settings back, so what-if
    reports the whole appsettings block as new on every run, ZT_CONFIG_JSON included.
    The repo is public, so its workflow logs are public too: the pretty what-if
    output would publish the engine config on every PR. This summary is safe to log.

    Usage:
        az deployment group what-if -g <rg> -f infra/main.bicep -p <params> `
            --no-pretty-print -o json > whatif.json
        ./scripts/Show-ZtWhatIf.ps1 -Path whatif.json [-SummaryPath $env:GITHUB_STEP_SUMMARY]
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [string]$SummaryPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$result = Get-Content $Path -Raw | ConvertFrom-Json -Depth 100

# Flatten a what-if delta tree into "path [changeType]" strings (names only).
function Get-DeltaPath {
    param($Delta, [string]$Prefix = '')
    foreach ($d in @($Delta)) {
        if (-not $d) { continue }
        $p = if ($Prefix) { "$Prefix.$($d.path)" } else { $d.path }
        $children = @()
        if ($d.PSObject.Properties['children']) { $children = @($d.children | Where-Object { $_ }) }
        if ($children.Count -gt 0) {
            Get-DeltaPath -Delta $children -Prefix $p
        } else {
            "$p [$($d.propertyChangeType)]"
        }
    }
}

# Short "type/name" from a resource id.
function Get-ShortName {
    param([string]$ResourceId)
    $parts = $ResourceId -split '/providers/' | Select-Object -Last 1
    $segments = $parts -split '/'
    # provider/type/name[/subtype/subname...] -> drop the provider namespace
    ($segments | Select-Object -Skip 1) -join '/'
}

$lines = @(
    '## Bicep what-if'
    ''
    '| Change | Resource | Changed properties (values hidden) |'
    '|---|---|---|'
)
$counts = @{}
foreach ($c in @($result.changes)) {
    $counts[$c.changeType] = 1 + ($counts[$c.changeType] ?? 0)
    if ($c.changeType -in 'NoChange', 'Ignore') { continue }
    $props = ''
    if ($c.changeType -eq 'Modify' -and $c.PSObject.Properties['delta'] -and $c.delta) {
        $props = (Get-DeltaPath -Delta $c.delta) -join '<br>'
    } elseif ($c.changeType -eq 'Create' -and $c.after -and $c.after.PSObject.Properties['properties'] -and $c.after.properties) {
        $props = 'new: ' + (($c.after.properties.PSObject.Properties.Name) -join ', ')
    }
    $lines += "| $($c.changeType) | $(Get-ShortName $c.resourceId) | $props |"
}
$lines += ''
$lines += 'Totals: ' + (($counts.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name) $($_.Value)" }) -join ', ')
$lines += ''
$lines += '_What-if cannot read App Settings, so `config/appsettings` always shows as changed; that is expected._'

$text = $lines -join "`n"
Write-Output $text
if ($SummaryPath) { Add-Content -Path $SummaryPath -Value $text }
