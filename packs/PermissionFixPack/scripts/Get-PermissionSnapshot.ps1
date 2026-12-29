#Requires -Version 5.1
<#
.SYNOPSIS
    Records the permissions that are in place right now, so a later change can be undone.
.DESCRIPTION
    Walks the roots and writes one JSON file holding the security descriptor of every folder
    (and file, with -IncludeFiles), plus the SMB share permissions of any root that is shared.
    This file is the undo point. Restore-PermissionSnapshot puts it back exactly.

    Read-only. Nothing on the file system changes.
.PARAMETER Root
    One or more folders to record. A UNC path or a drive root works.
.PARAMETER IncludeFiles
    Record file permissions as well as folders. Slower, and usually not needed: files inherit.
.PARAMETER ExcludePath
    Folders to skip, with everything under them.
.PARAMETER OutputPath
    Where to write the snapshot. Default: .\PermissionSnapshot-<date>.json
.EXAMPLE
    .\Get-PermissionSnapshot.ps1 -Root 'D:\Shares' -OutputPath C:\Perm\before.json
.OUTPUTS
    One object per recorded item, plus a summary object. The file path is in the summary.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Root,
    [switch]$IncludeFiles,
    [string[]]$ExcludePath = @(),
    [string]$OutputPath = (Join-Path (Get-Location).Path ("PermissionSnapshot-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.json'))
)

. (Join-Path $PSScriptRoot '_Common.ps1')
Assert-WindowsHost

$items = New-Object 'System.Collections.Generic.List[object]'
$errors = New-Object 'System.Collections.Generic.List[object]'
foreach ($item in (Get-TargetItem -Root $Root -IncludeFiles:$IncludeFiles -ExcludePath $ExcludePath)) {
    if ($item.Error) { $errors.Add($item); continue }
    try {
        $sddl = Get-ItemSddl -Path $item.Path -Directory:$item.IsDirectory
        $items.Add([pscustomobject]@{
            Path        = $item.Path
            IsDirectory = $item.IsDirectory
            Dacl        = $sddl
        })
    } catch {
        $errors.Add([pscustomobject]@{ Path = $item.Path; IsDirectory = $item.IsDirectory; Error = $_.Exception.Message; Depth = $item.Depth })
    }
}

$shares = New-Object 'System.Collections.Generic.List[object]'
if (Get-Command Get-SmbShare -ErrorAction SilentlyContinue) {
    foreach ($r in $Root) {
        $full = Get-FullPath $r
        foreach ($s in @(Get-SmbShare -ErrorAction SilentlyContinue)) {
            if (-not $s.Path) { continue }
            if ($s.Special) { continue }
            if ((Get-FullPath $s.Path) -ne $full) { continue }
            $access = @(Get-SmbShareAccess -Name $s.Name -ErrorAction SilentlyContinue | ForEach-Object {
                [pscustomobject]@{ AccountName = $_.AccountName; AccessRight = [string]$_.AccessRight; AccessControlType = [string]$_.AccessControlType }
            })
            $shares.Add([pscustomobject]@{ Name = $s.Name; Path = $s.Path; Description = $s.Description; Access = $access })
        }
    }
}

$doc = [pscustomobject]@{
    Tool      = 'Permission Fix Pack'
    Version   = 1
    Computer  = $env:COMPUTERNAME
    Generated = (Get-Date).ToString('o')
    Roots     = $Root
    Items     = $items
    Shares    = $shares
    Errors    = $errors
}
$dir = Split-Path -Parent $OutputPath
if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
$doc | ConvertTo-Json -Depth 8 -Compress | Set-Content -LiteralPath $OutputPath -Encoding UTF8

[pscustomobject]@{
    SnapshotPath   = (Resolve-Path -LiteralPath $OutputPath).Path
    ItemsRecorded  = $items.Count
    SharesRecorded = $shares.Count
    Errors         = $errors.Count
    Generated      = $doc.Generated
}
