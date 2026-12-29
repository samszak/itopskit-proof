#Requires -Version 5.1
<#
.SYNOPSIS
    Puts back the permissions recorded by Get-PermissionSnapshot.
.DESCRIPTION
    The undo button. Takes a snapshot file and writes every recorded security descriptor back,
    exactly as it was, including whether inheritance was on or off. SMB share permissions are put
    back the same way.

    With -JournalPath it restores only the items that run actually changed, which is faster and
    leaves alone anything you fixed by hand afterwards.

    Owner and auditing are not touched: only the permissions (the DACL) are restored, because
    changing an owner needs a privilege this pack does not ask for.
.PARAMETER SnapshotPath
    The snapshot file written by Get-PermissionSnapshot or by Invoke-PermissionFix.
.PARAMETER JournalPath
    Optional journal from an Invoke-PermissionFix run. When given, only those items are restored.
.PARAMETER SkipShares
    Leave SMB share permissions alone.
.EXAMPLE
    .\Restore-PermissionSnapshot.ps1 -SnapshotPath .\PermissionSnapshot-20261229-130000.json
.EXAMPLE
    .\Restore-PermissionSnapshot.ps1 -SnapshotPath .\before.json -JournalPath .\PermissionJournal-20261229-130000.jsonl
.OUTPUTS
    One object per restored item, plus a summary that includes a verification count.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory)][string]$SnapshotPath,
    [string]$JournalPath,
    [switch]$SkipShares
)

. (Join-Path $PSScriptRoot '_Common.ps1')
Assert-WindowsHost

$snap = Get-Content -LiteralPath $SnapshotPath -Raw | ConvertFrom-Json
$only = $null
$shareInJournal = $true
if ($JournalPath) {
    $shareInJournal = $false
    $only = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($line in (Get-Content -LiteralPath $JournalPath)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $e = $line | ConvertFrom-Json
        if ($e.Target -eq 'NTFS') { [void]$only.Add([string]$e.Path) }
        if ($e.Target -eq 'Share') { $shareInJournal = $true }
    }
    Write-Verbose ("Journal selects {0} item(s)." -f $only.Count)
}

$results = New-Object 'System.Collections.Generic.List[object]'
$restored = 0
$failed = 0
$mismatch = 0

foreach ($item in $snap.Items) {
    if ($only -and -not $only.Contains([string]$item.Path)) { continue }
    if (-not $PSCmdlet.ShouldProcess($item.Path, 'Restore permissions')) { continue }
    try {
        if (-not (Test-Path -LiteralPath $item.Path)) {
            $results.Add([pscustomobject]@{ Path = $item.Path; Target = 'NTFS'; Result = 'Missing'; Detail = 'The item no longer exists.' })
            $failed++
            continue
        }
        Set-ItemSddl -Path $item.Path -Sddl $item.Dacl -Directory:([bool]$item.IsDirectory)
        $now = Get-ItemSddl -Path $item.Path -Directory:([bool]$item.IsDirectory)
        if ($now -ne $item.Dacl) {
            $mismatch++
            $results.Add([pscustomobject]@{ Path = $item.Path; Target = 'NTFS'; Result = 'Mismatch'; Detail = 'Written, but the descriptor reads back differently.' })
        } else {
            $restored++
            $results.Add([pscustomobject]@{ Path = $item.Path; Target = 'NTFS'; Result = 'Restored'; Detail = '' })
        }
    } catch {
        $failed++
        $results.Add([pscustomobject]@{ Path = $item.Path; Target = 'NTFS'; Result = 'Failed'; Detail = $_.Exception.Message })
    }
}

if (-not $SkipShares -and $shareInJournal) {
    foreach ($s in @($snap.Shares)) {
        if (-not $PSCmdlet.ShouldProcess($s.Name, 'Restore share permissions')) { continue }
        try {
            foreach ($a in @(Get-SmbShareAccess -Name $s.Name -ErrorAction Stop)) {
                Revoke-SmbShareAccess -Name $s.Name -AccountName $a.AccountName -Force -ErrorAction Stop
            }
            foreach ($a in @($s.Access)) {
                Grant-SmbShareAccess -Name $s.Name -AccountName $a.AccountName -AccessRight $a.AccessRight -Force -ErrorAction Stop
            }
            $restored++
            $results.Add([pscustomobject]@{ Path = $s.Name; Target = 'Share'; Result = 'Restored'; Detail = '' })
        } catch {
            $failed++
            $results.Add([pscustomobject]@{ Path = $s.Name; Target = 'Share'; Result = 'Failed'; Detail = $_.Exception.Message })
        }
    }
}

$results

[pscustomobject]@{
    SnapshotPath = (Resolve-Path -LiteralPath $SnapshotPath).Path
    Restored     = $restored
    Failed       = $failed
    Mismatch     = $mismatch
}
