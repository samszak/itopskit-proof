#Requires -Version 5.1
<#
.SYNOPSIS
    Applies a permission policy to a share tree, with an undo point taken first.
.DESCRIPTION
    Reads the policy, records the current permissions to a snapshot file, then writes only the
    changes the policy asks for. Every write is appended to a journal, so the run can be undone
    with Restore-PermissionSnapshot even if it stops halfway.

    No file is opened, moved or deleted. This script changes security descriptors and SMB share
    permissions only.

    -WhatIf prints the changes and writes nothing. That is the same output Test-PermissionPolicy
    gives you without needing a snapshot.
.PARAMETER Policy
    Path to the policy JSON file.
.PARAMETER SnapshotPath
    Where to write the undo point. Default: next to the policy, named PermissionSnapshot-<date>.json
.PARAMETER JournalPath
    Where to append the record of every write. Default: same folder as the snapshot.
.PARAMETER SkipSnapshot
    Do not take an undo point. Only for a run you can redo from a known-good snapshot you already hold.
.PARAMETER ContinueOnError
    Keep going when one item fails. Without it the run stops at the first failure. Either way the
    journal holds everything already written.
.EXAMPLE
    .\Invoke-PermissionFix.ps1 -Policy .\policy.json -WhatIf
.EXAMPLE
    .\Invoke-PermissionFix.ps1 -Policy .\policy.json
.EXAMPLE
    .\Restore-PermissionSnapshot.ps1 -SnapshotPath .\PermissionSnapshot-20261229-130000.json
.OUTPUTS
    One object per change, with Result Written, Skipped or Failed, plus a summary object.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)][string]$Policy,
    [string]$SnapshotPath,
    [string]$JournalPath,
    [switch]$SkipSnapshot,
    [switch]$ContinueOnError
)

. (Join-Path $PSScriptRoot '_Common.ps1')
Assert-WindowsHost

$pol = Read-PolicyFile -Path $Policy
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$policyDir = Split-Path -Parent (Resolve-Path -LiteralPath $Policy).Path
if (-not $SnapshotPath) { $SnapshotPath = Join-Path $policyDir "PermissionSnapshot-$stamp.json" }
if (-not $JournalPath) { $JournalPath = Join-Path (Split-Path -Parent $SnapshotPath) "PermissionJournal-$stamp.jsonl" }
$runId = [guid]::NewGuid().ToString()

if (-not $SkipSnapshot) {
    $snap = & (Join-Path $PSScriptRoot 'Get-PermissionSnapshot.ps1') -Root $pol.Roots -IncludeFiles:$pol.IncludeFiles -ExcludePath $pol.ExcludePath -OutputPath $SnapshotPath
    Write-Verbose ("Undo point: {0} ({1} items, {2} shares)" -f $snap.SnapshotPath, $snap.ItemsRecorded, $snap.SharesRecorded)
} else {
    Write-Warning 'Running without an undo point. You will not be able to restore the previous permissions from this run.'
}

function Add-Journal {
    param($Entry)
    $line = $Entry | ConvertTo-Json -Depth 6 -Compress
    Add-Content -LiteralPath $JournalPath -Value $line -Encoding UTF8
}

$results = New-Object 'System.Collections.Generic.List[object]'
$written = 0
$failed = 0

foreach ($root in $pol.Roots) {
    foreach ($item in (Get-TargetItem -Root @($root) -IncludeFiles:$pol.IncludeFiles -ExcludePath $pol.ExcludePath)) {
        if ($item.Error) {
            $results.Add([pscustomobject]@{ Path = $item.Path; Target = 'NTFS'; Action = 'Error'; Identity = ''; Rights = ''; Result = 'Failed'; Detail = $item.Error })
            $failed++
            continue
        }
        try {
            $sddl = Get-ItemSddl -Path $item.Path -Directory:$item.IsDirectory
            $plan = Get-DesiredAcl -AclSddl $sddl -Item $item -Policy $pol
        } catch {
            $results.Add([pscustomobject]@{ Path = $item.Path; Target = 'NTFS'; Action = 'Error'; Identity = ''; Rights = ''; Result = 'Failed'; Detail = $_.Exception.Message })
            $failed++
            if (-not $ContinueOnError) { throw }
            continue
        }

        foreach ($c in $plan.Changes) {
            if ($c.Action -in @('Report', 'CannotResolve', 'Error')) {
                $results.Add([pscustomobject]@{ Path = $c.Path; Target = $c.Target; Action = $c.Action; Identity = $c.Identity; Rights = $c.Rights; Result = 'Skipped'; Detail = $c.Reason })
                continue
            }
            if (-not $plan.Changed) { continue }
            if (-not $PSCmdlet.ShouldProcess($c.Path, ("{0} {1} {2}" -f $c.Action, $c.Identity, $c.Rights))) {
                $results.Add([pscustomobject]@{ Path = $c.Path; Target = $c.Target; Action = $c.Action; Identity = $c.Identity; Rights = $c.Rights; Result = 'Skipped'; Detail = 'WhatIf' })
                continue
            }
            $results.Add([pscustomobject]@{ Path = $c.Path; Target = $c.Target; Action = $c.Action; Identity = $c.Identity; Rights = $c.Rights; Result = 'Written'; Detail = $c.Reason })
        }

        if ($plan.Changed -and $PSCmdlet.ShouldProcess($item.Path, 'Write permissions')) {
            try {
                Set-ItemSddl -Path $item.Path -Sddl $plan.After -Directory:$item.IsDirectory
                $written++
                Add-Journal ([pscustomobject]@{
                    RunId   = $runId
                    Time    = (Get-Date).ToString('o')
                    Target  = 'NTFS'
                    Path    = $item.Path
                    Before  = $plan.Before
                    After   = $plan.After
                    Changes = @($plan.Changes | ForEach-Object { "$($_.Action) $($_.Identity) $($_.Rights)".Trim() })
                })
            } catch {
                $failed++
                $results.Add([pscustomobject]@{ Path = $item.Path; Target = 'NTFS'; Action = 'WriteAcl'; Identity = ''; Rights = ''; Result = 'Failed'; Detail = $_.Exception.Message })
                if (-not $ContinueOnError) { throw }
            }
        }
    }

    if ($pol.Share) {
        foreach ($c in (Get-SharePlan -RootPath $root -SharePolicy $pol.Share)) {
            if ($c.Action -in @('Report', 'CannotResolve', 'Error')) {
                $results.Add([pscustomobject]@{ Path = $c.Path; Target = 'Share'; Action = $c.Action; Identity = $c.Identity; Rights = $c.Rights; Result = 'Skipped'; Detail = $c.Reason })
                continue
            }
            if (-not $PSCmdlet.ShouldProcess($c.Path, ("{0} {1} {2}" -f $c.Action, $c.Identity, $c.Rights))) {
                $results.Add([pscustomobject]@{ Path = $c.Path; Target = 'Share'; Action = $c.Action; Identity = $c.Identity; Rights = $c.Rights; Result = 'Skipped'; Detail = 'WhatIf' })
                continue
            }
            try {
                if ($c.Action -eq 'RevokeShare') { Revoke-SmbShareAccess -Name $c.Path -AccountName $c.Identity -Force -ErrorAction Stop }
                if ($c.Action -eq 'GrantShare') { Grant-SmbShareAccess -Name $c.Path -AccountName $c.Identity -AccessRight $c.Rights -Force -ErrorAction Stop }
                $written++
                $results.Add([pscustomobject]@{ Path = $c.Path; Target = 'Share'; Action = $c.Action; Identity = $c.Identity; Rights = $c.Rights; Result = 'Written'; Detail = $c.Reason })
                Add-Journal ([pscustomobject]@{ RunId = $runId; Time = (Get-Date).ToString('o'); Target = 'Share'; Path = $c.Path; Before = ''; After = ''; Changes = @("$($c.Action) $($c.Identity) $($c.Rights)") })
            } catch {
                $failed++
                $results.Add([pscustomobject]@{ Path = $c.Path; Target = 'Share'; Action = $c.Action; Identity = $c.Identity; Rights = $c.Rights; Result = 'Failed'; Detail = $_.Exception.Message })
                if (-not $ContinueOnError) { throw }
            }
        }
    }
}

Write-Verbose ("Wrote {0} item(s), {1} failure(s). Journal: {2}" -f $written, $failed, $JournalPath)
$results

[pscustomobject]@{
    RunId        = $runId
    Policy       = $pol.Name
    Written      = $written
    Failed       = $failed
    SnapshotPath = if ($SkipSnapshot) { '' } else { (Resolve-Path -LiteralPath $SnapshotPath).Path }
    JournalPath  = $JournalPath
}
