#Requires -Version 5.1
<#
.SYNOPSIS
    Shows exactly what Invoke-PermissionFix would change, without changing anything.
.DESCRIPTION
    Reads a policy file, compares it with the permissions on disk, and returns one object per
    change it would make: which folder, which account, which rights, and why. Nothing is written
    to the file system or to any share. Run this, read the list, then run Invoke-PermissionFix.

    If this returns no changes, the tree already matches the policy.
.PARAMETER Policy
    Path to the policy JSON file.
.PARAMETER OutputPath
    Optional folder. Writes PermissionPlan.csv there.
.EXAMPLE
    .\Test-PermissionPolicy.ps1 -Policy .\policy.example.json
.EXAMPLE
    .\Test-PermissionPolicy.ps1 -Policy .\policy.json | Group-Object Action
.OUTPUTS
    One object per planned change: Path, Target, Action, Identity, Rights, Inheritance, Reason.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Policy,
    [string]$OutputPath
)

. (Join-Path $PSScriptRoot '_Common.ps1')
Assert-WindowsHost

$pol = Read-PolicyFile -Path $Policy
$all = New-Object 'System.Collections.Generic.List[object]'
$rootsDone = New-Object 'System.Collections.Generic.List[object]'

foreach ($root in $pol.Roots) {
    $targets = @(Get-TargetItem -Root @($root) -IncludeFiles:$pol.IncludeFiles -ExcludePath $pol.ExcludePath)
    $count = 0
    foreach ($item in $targets) {
        if ($item.Error) {
            $all.Add((New-Change -Path $item.Path -Action 'Error' -Reason $item.Error -IsDirectory:$item.IsDirectory))
            continue
        }
        $count++
        try {
            $sddl = Get-ItemSddl -Path $item.Path -Directory:$item.IsDirectory
            $plan = Get-DesiredAcl -AclSddl $sddl -Item $item -Policy $pol
            foreach ($c in $plan.Changes) { $all.Add($c) }
        } catch {
            $all.Add((New-Change -Path $item.Path -Action 'Error' -Reason $_.Exception.Message -IsDirectory:$item.IsDirectory))
        }
    }
    if ($pol.Share) {
        foreach ($c in (Get-SharePlan -RootPath $root -SharePolicy $pol.Share)) { $all.Add($c) }
    }
    $rootsDone.Add([pscustomobject]@{ Root = $root; ItemsScanned = $count })
}

if ($OutputPath) {
    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $csv = Join-Path $OutputPath 'PermissionPlan.csv'
    $all | Select-Object Path, Target, Action, Identity, Rights, Inheritance, Reason |
        Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    Write-Verbose "Plan written to $csv"
}

Write-Verbose ("Policy '{0}' would make {1} change(s) across {2} item(s)." -f $pol.Name, $all.Count, ($rootsDone | Measure-Object -Property ItemsScanned -Sum).Sum)
$all
