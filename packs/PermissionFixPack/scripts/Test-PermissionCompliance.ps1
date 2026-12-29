#Requires -Version 5.1
<#
.SYNOPSIS
    Checks whether a tree now matches the policy, rule by rule, and says PASS or FAIL.
.DESCRIPTION
    The after picture. Reads the same policy, walks the same roots, and for every rule in the
    policy counts what is still wrong. One object per rule, so the result can go into a ticket,
    a change record or a spreadsheet.

    Read-only. Run it after Invoke-PermissionFix, and again next month to prove nothing drifted.
.PARAMETER Policy
    Path to the policy JSON file.
.PARAMETER OutputPath
    Optional folder. Writes PermissionCompliance.csv there.
.EXAMPLE
    .\Test-PermissionCompliance.ps1 -Policy .\policy.json
.EXAMPLE
    .\Test-PermissionCompliance.ps1 -Policy .\policy.json | Format-Table Target, Rule, Status, Violations
.OUTPUTS
    One object per rule: Root, Target, Rule, Status, Violations, Detail.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Policy,
    [string]$OutputPath
)

. (Join-Path $PSScriptRoot '_Common.ps1')
Assert-WindowsHost

$pol = Read-PolicyFile -Path $Policy
$rows = New-Object 'System.Collections.Generic.List[object]'

function New-Row {
    param([string]$Root, [string]$Target, [string]$Rule, [int]$Violations, [string]$Detail)
    [pscustomobject]@{
        Root = $Root; Target = $Target; Rule = $Rule
        Status = if ($Violations -eq 0) { 'PASS' } else { 'FAIL' }
        Violations = $Violations; Detail = $Detail
    }
}

foreach ($root in $pol.Roots) {
    $aces = @{}
    $protected = @{}
    $scanned = 0
    foreach ($item in (Get-TargetItem -Root @($root) -IncludeFiles:$pol.IncludeFiles -ExcludePath $pol.ExcludePath)) {
        if ($item.Error) {
            $rows.Add([pscustomobject]@{ Root = $root; Target = 'NTFS'; Rule = 'Read permissions'; Status = 'FAIL'; Violations = 1; Detail = "$($item.Path): $($item.Error)" })
            continue
        }
        try {
            $sddl = Get-ItemSddl -Path $item.Path -Directory:$item.IsDirectory
            $aces[$item.Path] = @(Get-AceInfo -Sddl $sddl)
            $protected[$item.Path] = Get-SddlIsProtected -Sddl $sddl
            $scanned++
        } catch {
            $rows.Add([pscustomobject]@{ Root = $root; Target = 'NTFS'; Rule = 'Read permissions'; Status = 'FAIL'; Violations = 1; Detail = "$($item.Path): $($_.Exception.Message)" })
        }
    }

    foreach ($rule in $pol.Remove) {
        $ruleSid = ConvertTo-Sid $rule.identity
        $wantRights = $null
        if ($rule.PSObject.Properties.Name -contains 'rights' -and $rule.rights) { $wantRights = Get-RightsValue $rule.rights }
        $hits = 0
        $example = ''
        foreach ($path in $aces.Keys) {
            foreach ($ace in $aces[$path]) {
                if ($ace.IsInherited) { continue }
                $match = if ($ruleSid) { $ace.Sid -eq $ruleSid } else { $ace.Name -eq $rule.identity }
                if (-not $match) { continue }
                if ($null -ne $wantRights -and (($ace.Mask -band $wantRights) -eq 0)) { continue }
                $hits++
                if (-not $example) { $example = $path }
                break
            }
        }
        $rows.Add((New-Row -Root $root -Target 'NTFS' -Rule "No permission for $($rule.identity)" -Violations $hits -Detail $(if ($hits -eq 0) { '' } else { "Still granted on $hits folder(s), first: $example" })))
    }

    foreach ($rule in $pol.Grant) {
        $ruleSid = ConvertTo-Sid $rule.identity
        if (-not $ruleSid) {
            $rows.Add((New-Row -Root $root -Target 'NTFS' -Rule "Permission for $($rule.identity)" -Violations $scanned -Detail 'This account does not exist here, so the permission cannot be checked.'))
            continue
        }
        $want = Get-RightsValue $rule.rights
        $missing = 0
        $example = ''
        foreach ($path in $aces.Keys) {
            $ok = $false
            foreach ($ace in $aces[$path]) {
                if (-not $ace.Allow) { continue }
                if ($ace.Sid -ne $ruleSid) { continue }
                if (Test-RightsCovered -Have $ace.Mask -Want $want) { $ok = $true; break }
            }
            if (-not $ok) { $missing++; if (-not $example) { $example = $path } }
        }
        $rows.Add((New-Row -Root $root -Target 'NTFS' -Rule "$($rule.rights) for $($rule.identity)" -Violations $missing -Detail $(if ($missing -eq 0) { '' } else { "Missing on $missing folder(s), first: $example" })))
    }

    if ($pol.InheritanceMode -ne 'Keep') {
        $wantProtected = ($pol.InheritanceMode -eq 'Disable')
        $wrong = 0
        $example = ''
        foreach ($path in $protected.Keys) {
            if ($protected[$path] -ne $wantProtected) { $wrong++; if (-not $example) { $example = $path } }
        }
        $rows.Add((New-Row -Root $root -Target 'NTFS' -Rule "Inheritance $($pol.InheritanceMode.ToLower())d" -Violations $wrong -Detail $(if ($wrong -eq 0) { '' } else { "Wrong on $wrong folder(s), first: $example" })))
    }

    $orphans = 0
    $orphanExample = ''
    foreach ($path in $aces.Keys) {
        foreach ($ace in $aces[$path]) {
            if ($ace.IsInherited) { continue }
            if ($ace.IsOrphan) { $orphans++; if (-not $orphanExample) { $orphanExample = "$path ($($ace.Name))" } }
        }
    }
    $rows.Add((New-Row -Root $root -Target 'NTFS' -Rule 'No orphaned permissions' -Violations $orphans -Detail $(if ($orphans -eq 0) { '' } else { "Unresolvable account(s) still on $orphans folder(s), first: $orphanExample" })))

    if ($pol.Share) {
        $shareChanges = @(Get-SharePlan -RootPath $root -SharePolicy $pol.Share)
        $rows.Add((New-Row -Root $root -Target 'Share' -Rule 'Share permissions match the policy' -Violations $shareChanges.Count -Detail $(if ($shareChanges.Count -eq 0) { '' } else { ($shareChanges | ForEach-Object { "$($_.Action) $($_.Identity)" }) -join '; ' })))
    }

    $rows.Add([pscustomobject]@{ Root = $root; Target = 'NTFS'; Rule = 'Folders scanned'; Status = 'INFO'; Violations = 0; Detail = "$scanned item(s)" })
}

if ($OutputPath) {
    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $rows | Export-Csv -LiteralPath (Join-Path $OutputPath 'PermissionCompliance.csv') -NoTypeInformation -Encoding UTF8
}

$rows
