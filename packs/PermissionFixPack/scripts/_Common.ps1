#Requires -Version 5.1
<#
    Shared helpers for the Permission Fix Pack. Dot-source it from the other scripts:

        . (Join-Path $PSScriptRoot '_Common.ps1')

    Everything here works on the security descriptor as a string (SDDL). That is deliberate: the
    descriptor string is the same on Windows PowerShell 5.1 and PowerShell 7, it works for paths over
    260 characters, and it is the exact value the snapshot stores and the rollback writes back.
#>

function Assert-WindowsHost {
    if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
        throw 'This pack changes Windows file permissions. It only runs on Windows.'
    }
}

function ConvertTo-LongPath {
    param([Parameter(Mandatory)][string]$Path)
    if ($Path.StartsWith('\\?\')) { return $Path }
    if ($Path.StartsWith('\\')) { return '\\?\UNC\' + $Path.Substring(2) }
    return '\\?\' + $Path
}

function Get-FullPath {
    param([Parameter(Mandatory)][string]$Path)
    $p = $Path
    if ($p.StartsWith('\\?\UNC\')) { $p = '\\' + $p.Substring(8) }
    elseif ($p.StartsWith('\\?\')) { $p = $p.Substring(4) }
    return [System.IO.Path]::GetFullPath($p).TrimEnd('\')
}

function Test-PathPrefix {
    param([string]$Path, [string[]]$Prefixes)
    foreach ($pre in $Prefixes) {
        if ([string]::IsNullOrWhiteSpace($pre)) { continue }
        $p = (Get-FullPath $pre)
        if ($Path.Equals($p, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
        if ($Path.StartsWith($p + '\', [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Get-ItemSddl {
    <# The permission list of one file or folder, as an SDDL string. Long paths included. #>
    param([Parameter(Mandatory)][string]$Path, [switch]$Directory)
    $long = ConvertTo-LongPath (Get-FullPath $Path)
    try {
        if ($Directory) { $info = New-Object System.IO.DirectoryInfo($long) }
        else { $info = New-Object System.IO.FileInfo($long) }
        if ($PSVersionTable.PSVersion.Major -le 5) { $sd = $info.GetAccessControl() }
        else { $sd = [System.IO.FileSystemAclExtensions]::GetAccessControl($info) }
    } catch {
        $sd = Get-Acl -LiteralPath (Get-FullPath $Path) -ErrorAction Stop
    }
    if ($null -eq $sd) { throw "Could not read the permissions of $Path" }
    return $sd.GetSecurityDescriptorSddlForm([System.Security.AccessControl.AccessControlSections]::Access)
}

function Set-ItemSddl {
    <# Writes a permission list back. Owner and auditing are not touched. #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Sddl,
        [switch]$Directory
    )
    if ($Directory) { $sd = New-Object System.Security.AccessControl.DirectorySecurity }
    else { $sd = New-Object System.Security.AccessControl.FileSecurity }
    $sd.SetSecurityDescriptorSddlForm($Sddl, [System.Security.AccessControl.AccessControlSections]::Access)
    $long = ConvertTo-LongPath (Get-FullPath $Path)
    if ($Directory) { $info = New-Object System.IO.DirectoryInfo($long) } else { $info = New-Object System.IO.FileInfo($long) }
    if ($PSVersionTable.PSVersion.Major -le 5) { $info.SetAccessControl($sd) }
    else { [System.IO.FileSystemAclExtensions]::SetAccessControl($info, $sd) }
}

function Get-AceInfo {
    <# Every entry in a permission list, one object each, read from the descriptor string. #>
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Sddl)
    $out = New-Object 'System.Collections.Generic.List[object]'
    if ([string]::IsNullOrWhiteSpace($Sddl)) { return $out }
    $sd = New-Object System.Security.AccessControl.CommonSecurityDescriptor($true, $false, $Sddl)
    if ($null -eq $sd.DiscretionaryAcl) { return $out }
    foreach ($ace in @($sd.DiscretionaryAcl)) {
        if ($null -eq $ace) { continue }
        $sid = $ace.SecurityIdentifier.Value
        $name = $sid
        $orphan = $false
        try { $name = $ace.SecurityIdentifier.Translate([System.Security.Principal.NTAccount]).Value }
        catch { $orphan = $true }
        $out.Add([pscustomobject]@{
            Sid          = $sid
            Name         = $name
            IsOrphan     = $orphan
            Allow        = ($ace.AceType -eq [System.Security.AccessControl.AceType]::AccessAllowed)
            Mask         = [int]$ace.AccessMask
            Rights       = (ConvertTo-RightsText ([int]$ace.AccessMask))
            IsInherited  = [bool]$ace.IsInherited
            Inheritance  = [string]$ace.InheritanceFlags
        })
    }
    return $out
}

function Get-SddlSignature {
    <# The permission list without the ordering, so a re-write that changes nothing reads as no change. #>
    param([AllowEmptyString()][string]$Sddl)
    if ([string]::IsNullOrWhiteSpace($Sddl)) { return 'empty' }
    $sd = New-Object System.Security.AccessControl.CommonSecurityDescriptor($true, $false, $Sddl)
    $protected = [bool]($sd.ControlFlags -band [System.Security.AccessControl.ControlFlags]::DiscretionaryAclProtected)
    $parts = New-Object 'System.Collections.Generic.List[string]'
    foreach ($ace in @($sd.DiscretionaryAcl)) {
        if ($null -eq $ace) { continue }
        $kind = if ($ace.AceType -eq [System.Security.AccessControl.AceType]::AccessDenied) { 'D' } else { 'A' }
        $parts.Add(('{0}|{1}|{2}|{3}|{4}' -f $kind, $ace.SecurityIdentifier.Value, [int]$ace.AccessMask, [int]$ace.InheritanceFlags, [int]$ace.PropagationFlags))
    }
    return ('P=' + $protected + '|' + (($parts | Sort-Object) -join ';'))
}

function Get-SddlIsProtected {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Sddl)
    $sd = New-Object System.Security.AccessControl.CommonSecurityDescriptor($true, $false, $Sddl)
    return [bool]($sd.ControlFlags -band [System.Security.AccessControl.ControlFlags]::DiscretionaryAclProtected)
}

function ConvertTo-Sid {
    <# Turns Everyone, BUILTIN\Users, S-1-5-32-545 or a real account into a SID string. Returns $null when it cannot. #>
    param([Parameter(Mandatory)][string]$Identity)
    if ($Identity -match '^S-1-[0-9-]+$') {
        try { return (New-Object System.Security.Principal.SecurityIdentifier($Identity)).Value } catch { return $null }
    }
    try {
        $nt = New-Object System.Security.Principal.NTAccount($Identity)
        return $nt.Translate([System.Security.Principal.SecurityIdentifier]).Value
    } catch { return $null }
}

function Get-TargetItem {
    <#
        Walks the roots and returns one object per folder (and per file when -IncludeFiles).
        Reparse points are not followed. Access-denied folders are reported, not thrown.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Root,
        [switch]$IncludeFiles,
        [string[]]$ExcludePath = @()
    )
    foreach ($r in $Root) {
        $full = Get-FullPath $r
        if (-not (Test-Path -LiteralPath $full)) {
            [pscustomobject]@{ Path = $full; IsDirectory = $true; Error = 'Root does not exist'; Depth = 0 }
            continue
        }
        $stack = New-Object 'System.Collections.Generic.Stack[string]'
        $stack.Push($full)
        while ($stack.Count -gt 0) {
            $dir = $stack.Pop()
            if (Test-PathPrefix -Path $dir -Prefixes $ExcludePath) { continue }
            $depth = ($dir.Substring($full.Length).Split('\') | Where-Object { $_ }).Count
            $err = $null
            try {
                $entries = @([System.IO.Directory]::EnumerateFileSystemEntries((ConvertTo-LongPath $dir)))
            } catch {
                $entries = @()
                $err = $_.Exception.Message
            }
            [pscustomobject]@{ Path = $dir; IsDirectory = $true; Error = $err; Depth = $depth }
            foreach ($e in $entries) {
                $attrs = $null
                try { $attrs = [System.IO.File]::GetAttributes((ConvertTo-LongPath $e)) } catch { continue }
                if (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
                if (($attrs -band [System.IO.FileAttributes]::Directory) -ne 0) { $stack.Push((Get-FullPath $e)) }
                elseif ($IncludeFiles) {
                    [pscustomobject]@{ Path = (Get-FullPath $e); IsDirectory = $false; Error = $null; Depth = $depth + 1 }
                }
            }
        }
    }
}

function Get-RightsValue {
    <# Rights as a number, so generic bits in an existing entry never fail a conversion. #>
    param([string]$Rights)
    $v = 0
    foreach ($r in ($Rights -split ',')) {
        $v = $v -bor [int][System.Enum]::Parse([System.Security.AccessControl.FileSystemRights], $r.Trim())
    }
    return [int]$v
}

function Test-RightsCovered {
    <# True when the entry already carries every right the rule asks for. #>
    param([int]$Have, [int]$Want)
    return (($Have -band $Want) -eq $Want)
}

function ConvertTo-RightsText {
    <# Turns an access mask into readable right names, including bits with no name. #>
    param([int]$Mask)
    $names = New-Object 'System.Collections.Generic.List[string]'
    foreach ($name in [System.Enum]::GetNames([System.Security.AccessControl.FileSystemRights])) {
        $v = [int][System.Enum]::Parse([System.Security.AccessControl.FileSystemRights], $name)
        if ($v -ne 0 -and (($Mask -band $v) -eq $v)) { $names.Add($name) }
    }
    if ($names.Count -eq 0) { return ('0x{0:x}' -f $Mask) }
    return ($names -join ', ')
}

function Get-InheritanceFlags {
    param([string]$Inheritance)
    if ([string]::IsNullOrWhiteSpace($Inheritance)) { return [System.Security.AccessControl.InheritanceFlags]::None }
    $f = [System.Security.AccessControl.InheritanceFlags]0
    foreach ($i in ($Inheritance -split ',')) {
        $t = $i.Trim()
        if ($t -eq 'None') { continue }
        $f = $f -bor [System.Enum]::Parse([System.Security.AccessControl.InheritanceFlags], $t)
    }
    return $f
}

function New-Change {
    param(
        [string]$Path, [string]$Target = 'NTFS', [string]$Action, [string]$Identity = '',
        [string]$Rights = '', [string]$Inheritance = '', [string]$Reason = '',
        [string]$Before = '', [string]$After = '', [switch]$IsDirectory
    )
    [pscustomobject]@{
        Path = $Path; IsDirectory = [bool]$IsDirectory; Target = $Target; Action = $Action
        Identity = $Identity; Rights = $Rights; Inheritance = $Inheritance
        Reason = $Reason; Before = $Before; After = $After
    }
}

function Read-PolicyFile {
    <# Loads and validates a policy file. Anything wrong throws before a single permission is touched. #>
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "Policy file not found: $Path" }
    $raw = Get-Content -LiteralPath $Path -Raw
    try { $p = $raw | ConvertFrom-Json } catch { throw "Policy file is not valid JSON: $($_.Exception.Message)" }

    $problems = New-Object 'System.Collections.Generic.List[string]'
    if (-not ($p.PSObject.Properties.Name -contains 'roots') -or @($p.roots).Count -eq 0) { $problems.Add('The policy has no roots.') }
    foreach ($root in @($p.roots)) { if ([string]::IsNullOrWhiteSpace($root)) { $problems.Add('A root is empty.') } }

    $remove = @(); $grant = @(); $preserve = @()
    if ($p.PSObject.Properties.Name -contains 'remove') { $remove = @($p.remove) }
    if ($p.PSObject.Properties.Name -contains 'grant') { $grant = @($p.grant) }
    if ($p.PSObject.Properties.Name -contains 'preserveExplicit') { $preserve = @($p.preserveExplicit) }

    $validRights = @([System.Enum]::GetNames([System.Security.AccessControl.FileSystemRights]))
    foreach ($rule in $remove) {
        if (-not $rule.identity) { $problems.Add('A remove rule has no identity.'); continue }
        if ($rule.PSObject.Properties.Name -contains 'rights' -and $rule.rights) {
            foreach ($r in ($rule.rights -split ',')) {
                if ($validRights -notcontains $r.Trim()) { $problems.Add("Remove rule $($rule.identity) has an unknown right: $($r.Trim())") }
            }
        }
    }
    foreach ($rule in $grant) {
        if (-not $rule.identity) { $problems.Add('A grant rule has no identity.'); continue }
        if (-not $rule.rights) { $problems.Add("Grant rule $($rule.identity) has no rights."); continue }
        foreach ($r in ($rule.rights -split ',')) {
            if ($validRights -notcontains $r.Trim()) { $problems.Add("Grant rule $($rule.identity) has an unknown right: $($r.Trim())") }
        }
        if ($rule.PSObject.Properties.Name -contains 'inheritance' -and $rule.inheritance) {
            foreach ($i in ($rule.inheritance -split ',')) {
                if (@('ContainerInherit', 'ObjectInherit', 'None') -notcontains $i.Trim()) { $problems.Add("Grant rule $($rule.identity) has an unknown inheritance flag: $($i.Trim())") }
            }
        }
    }
    foreach ($id in $preserve) {
        foreach ($rule in $remove) { if ($rule.identity -eq $id) { $problems.Add("$id is both removed and preserved by the policy.") } }
    }

    $mode = 'Keep'
    if ($p.PSObject.Properties.Name -contains 'inheritance' -and $p.inheritance -and $p.inheritance.PSObject.Properties.Name -contains 'mode') { $mode = [string]$p.inheritance.mode }
    if (@('Keep', 'Enable', 'Disable') -notcontains $mode) { $problems.Add("inheritance.mode must be Keep, Enable or Disable, not $mode") }

    if ($problems.Count -gt 0) { throw ("The policy cannot be applied as written:`n  - " + ($problems -join "`n  - ")) }

    [pscustomobject]@{
        Name             = if ($p.PSObject.Properties.Name -contains 'name') { $p.name } else { 'unnamed policy' }
        Roots            = @($p.roots)
        IncludeFiles     = [bool]($p.PSObject.Properties.Name -contains 'includeFiles' -and $p.includeFiles)
        ExcludePath      = @(if ($p.PSObject.Properties.Name -contains 'excludePaths') { $p.excludePaths } else { @() })
        Remove           = @($remove)
        Grant            = @($grant)
        PreserveExplicit = @($preserve)
        InheritanceMode  = $mode
        RemoveOrphaned   = [bool]($p.PSObject.Properties.Name -contains 'removeOrphanedSids' -and $p.removeOrphanedSids)
        Share            = if ($p.PSObject.Properties.Name -contains 'share') { $p.share } else { $null }
        Raw              = $p
    }
}

function Get-DesiredAcl {
    <#
        Works out what the policy wants for one item without writing anything.
        Returns the changes, the descriptor that should be in place afterwards, and whether it differs.
    #>
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$AclSddl,
        [Parameter(Mandatory)]$Item,
        [Parameter(Mandatory)]$Policy
    )
    $changes = New-Object 'System.Collections.Generic.List[object]'
    $isDir = [bool]$Item.IsDirectory
    $defaultInherit = if ($isDir) { 'ContainerInherit, ObjectInherit' } else { 'None' }
    $sd = New-Object System.Security.AccessControl.CommonSecurityDescriptor($true, $false, $AclSddl)
    $protectedFlag = [System.Security.AccessControl.ControlFlags]::DiscretionaryAclProtected
    $isProtected = [bool]($sd.ControlFlags -band $protectedFlag)

    # 1. the inheritance state the policy asks for
    if ($Policy.InheritanceMode -eq 'Enable' -and $isProtected) {
        $sd.SetDiscretionaryAclProtection($false, $false)
        $isProtected = $false
        $changes.Add((New-Change -Path $Item.Path -Action 'EnableInheritance' -Reason 'The policy wants this folder to inherit from its parent again.' -IsDirectory:$isDir))
    }
    if ($Policy.InheritanceMode -eq 'Disable' -and -not $isProtected) {
        $sd.SetDiscretionaryAclProtection($true, $true)
        $isProtected = $true
        $changes.Add((New-Change -Path $Item.Path -Action 'DisableInheritance' -Reason 'The policy wants this folder to keep its own permission list.' -IsDirectory:$isDir))
    }

    # 2. an inherited entry that has to go means the folder has to stop inheriting first
    if (-not $isProtected -and $Policy.Remove.Count -gt 0) {
        $need = $false
        foreach ($ace in (Get-AceInfo -Sddl $sd.GetSddlForm([System.Security.AccessControl.AccessControlSections]::Access))) {
            if (-not $ace.IsInherited) { continue }
            foreach ($rule in $Policy.Remove) {
                $rs = ConvertTo-Sid $rule.identity
                if ($rs) { if ($ace.Sid -eq $rs) { $need = $true } }
                elseif ($ace.Name -eq $rule.identity) { $need = $true }
            }
        }
        if ($need) {
            $sd.SetDiscretionaryAclProtection($true, $true)
            $isProtected = $true
            $changes.Add((New-Change -Path $Item.Path -Action 'DisableInheritance' -Reason 'An inherited entry has to be removed, so this folder keeps its own list from now on.' -IsDirectory:$isDir))
        }
    }

    # 3. removals, and permissions pointing at accounts that no longer exist
    $toRemove = New-Object 'System.Collections.Generic.List[object]'
    foreach ($ace in @($sd.DiscretionaryAcl)) {
        if ($null -eq $ace) { continue }
        $aceSid = $ace.SecurityIdentifier.Value
        $aceName = $aceSid
        $orphan = $false
        try { $aceName = $ace.SecurityIdentifier.Translate([System.Security.Principal.NTAccount]).Value } catch { $orphan = $true }
        $rightsText = ConvertTo-RightsText ([int]$ace.AccessMask)
        if ($orphan) {
            $doRemove = ($Policy.RemoveOrphaned -and -not $ace.IsInherited)
            $changes.Add((New-Change -Path $Item.Path -Action $(if ($doRemove) { 'Remove' } else { 'Report' }) -Identity $aceName -Rights $rightsText -Reason 'The account behind this permission no longer exists.' -IsDirectory:$isDir))
            if ($doRemove) { $toRemove.Add($ace) }
            continue
        }
        foreach ($rule in $Policy.Remove) {
            $rs = ConvertTo-Sid $rule.identity
            $match = if ($rs) { $aceSid -eq $rs } else { $aceName -eq $rule.identity }
            if (-not $match) { continue }
            $wantRights = $null
            if ($rule.PSObject.Properties.Name -contains 'rights' -and $rule.rights) { $wantRights = Get-RightsValue $rule.rights }
            $type = if ($ace.AceType -eq [System.Security.AccessControl.AceType]::AccessDenied) { [System.Security.AccessControl.AccessControlType]::Deny } else { [System.Security.AccessControl.AccessControlType]::Allow }
            if ($null -eq $wantRights) {
                $toRemove.Add([pscustomobject]@{ Kind = 'Remove'; Ace = $ace; Mask = [int]$ace.AccessMask; Type = $type })
                $changes.Add((New-Change -Path $Item.Path -Action 'Remove' -Identity $aceName -Rights $rightsText -Reason "Remove rule for $($rule.identity)." -IsDirectory:$isDir))
                break
            }
            $have = [int]$ace.AccessMask
            if (($have -band $wantRights) -eq 0) { continue }
            $remainder = $have -band (-bnot $wantRights)
            if ($remainder -eq 0) {
                $toRemove.Add([pscustomobject]@{ Kind = 'Remove'; Ace = $ace; Mask = $have; Type = $type })
                $changes.Add((New-Change -Path $Item.Path -Action 'Remove' -Identity $aceName -Rights $rightsText -Reason "Remove rule for $($rule.identity)." -IsDirectory:$isDir))
            } else {
                $toRemove.Add([pscustomobject]@{ Kind = 'Reduce'; Ace = $ace; Mask = $remainder; Type = $type })
                $changes.Add((New-Change -Path $Item.Path -Action 'Reduce' -Identity $aceName -Rights (ConvertTo-RightsText $remainder) -Reason "Remove rule for $($rule.identity): the entry keeps its other rights." -IsDirectory:$isDir))
            }
            break
        }
    }
    foreach ($op in $toRemove) {
        $ace = $op.Ace
        $sd.DiscretionaryAcl.RemoveAccessSpecific($op.Type, $ace.SecurityIdentifier, [int]$ace.AccessMask, $ace.InheritanceFlags, $ace.PropagationFlags)
        if ($op.Kind -eq 'Reduce') {
            $sd.DiscretionaryAcl.AddAccess($op.Type, $ace.SecurityIdentifier, [int]$op.Mask, $ace.InheritanceFlags, $ace.PropagationFlags)
        }
    }

    # 4. grants
    foreach ($rule in $Policy.Grant) {
        $rs = ConvertTo-Sid $rule.identity
        $want = Get-RightsValue $rule.rights
        $inherit = $defaultInherit
        if ($rule.PSObject.Properties.Name -contains 'inheritance' -and $rule.inheritance) { $inherit = $rule.inheritance }
        if (-not $rs) {
            $changes.Add((New-Change -Path $Item.Path -Action 'CannotResolve' -Identity $rule.identity -Rights $rule.rights -Reason 'This account does not exist here, so the permission cannot be written.' -IsDirectory:$isDir))
            continue
        }
        $covered = $false
        foreach ($ace in @($sd.DiscretionaryAcl)) {
            if ($null -eq $ace) { continue }
            if ($ace.AceType -ne [System.Security.AccessControl.AceType]::AccessAllowed) { continue }
            if ($ace.SecurityIdentifier.Value -ne $rs) { continue }
            if (Test-RightsCovered -Have ([int]$ace.AccessMask) -Want $want) { $covered = $true; break }
        }
        if ($covered) { continue }
        $existing = @($sd.DiscretionaryAcl | Where-Object {
            $null -ne $_ -and -not $_.IsInherited -and
            $_.AceType -eq [System.Security.AccessControl.AceType]::AccessAllowed -and
            $_.SecurityIdentifier.Value -eq $rs
        })
        $union = $want
        foreach ($e in $existing) { $union = $union -bor [int]$e.AccessMask }
        foreach ($e in $existing) {
            $sd.DiscretionaryAcl.RemoveAccessSpecific([System.Security.AccessControl.AccessControlType]::Allow, $e.SecurityIdentifier, [int]$e.AccessMask, $e.InheritanceFlags, $e.PropagationFlags)
        }
        $acl = $sd.DiscretionaryAcl
        if ($null -eq $acl) {
            $sd.DiscretionaryAcl = New-Object System.Security.AccessControl.DiscretionaryAcl($true, $false, [int]16)
            $acl = $sd.DiscretionaryAcl
        }
        $acl.AddAccess(
            [System.Security.AccessControl.AccessControlType]::Allow,
            (New-Object System.Security.Principal.SecurityIdentifier($rs)),
            [int]$union,
            (Get-InheritanceFlags $inherit),
            [System.Security.AccessControl.PropagationFlags]::None)
        $changes.Add((New-Change -Path $Item.Path -Action 'Grant' -Identity $rule.identity -Rights ([string]$union) -Inheritance $inherit -Reason 'The policy requires this permission and it is missing or too narrow.' -IsDirectory:$isDir))
    }

    $after = $sd.GetSddlForm([System.Security.AccessControl.AccessControlSections]::Access)
    foreach ($c in $changes) { $c.Before = $AclSddl; $c.After = $after }
    [pscustomobject]@{
        Path    = $Item.Path
        Changes = $changes
        Changed = ((Get-SddlSignature $after) -ne (Get-SddlSignature $AclSddl))
        Before  = $AclSddl
        After   = $after
    }
}

function Get-SharePlan {
    <# Share-level permissions for the root that is published as an SMB share. Reads only. #>
    param([Parameter(Mandatory)][string]$RootPath, [Parameter(Mandatory)]$SharePolicy)
    $changes = New-Object 'System.Collections.Generic.List[object]'
    if (-not (Get-Command Get-SmbShare -ErrorAction SilentlyContinue)) { return $changes }
    $full = Get-FullPath $RootPath
    $share = Get-SmbShare -ErrorAction SilentlyContinue | Where-Object {
        $_.Path -and (-not $_.Special) -and ((Get-FullPath $_.Path) -eq $full)
    } | Select-Object -First 1
    if (-not $share) { return $changes }

    $current = @(Get-SmbShareAccess -Name $share.Name -ErrorAction SilentlyContinue)
    if ($SharePolicy.PSObject.Properties.Name -contains 'removeIdentities') {
        foreach ($id in @($SharePolicy.removeIdentities)) {
            $sid = ConvertTo-Sid $id
            foreach ($a in $current) {
                $match = ($a.AccountName -eq $id)
                if (-not $match -and $sid) { if ((ConvertTo-Sid $a.AccountName) -eq $sid) { $match = $true } }
                if ($match) { $changes.Add((New-Change -Path $share.Name -Target 'Share' -Action 'RevokeShare' -Identity $a.AccountName -Rights ([string]$a.AccessRight) -Reason "Remove rule for $id.")) }
            }
        }
    }
    if ($SharePolicy.PSObject.Properties.Name -contains 'grant') {
        foreach ($rule in @($SharePolicy.grant)) {
            $have = @($current | Where-Object { $_.AccountName -eq $rule.identity })
            $ok = $false
            foreach ($h in $have) { if ([string]$h.AccessRight -eq [string]$rule.access) { $ok = $true } }
            if ($ok) { continue }
            if (-not (ConvertTo-Sid $rule.identity)) {
                $changes.Add((New-Change -Path $share.Name -Target 'Share' -Action 'CannotResolve' -Identity $rule.identity -Rights ([string]$rule.access) -Reason 'This account does not exist here.'))
                continue
            }
            foreach ($h in $have) { $changes.Add((New-Change -Path $share.Name -Target 'Share' -Action 'RevokeShare' -Identity $h.AccountName -Rights ([string]$h.AccessRight) -Reason "Replace with $($rule.access).")) }
            $changes.Add((New-Change -Path $share.Name -Target 'Share' -Action 'GrantShare' -Identity $rule.identity -Rights ([string]$rule.access) -Reason 'The policy requires this share permission.'))
        }
    }
    return $changes
}
