#Requires -Version 5.1
<#
.SYNOPSIS
    Runs the Permission Fix Pack against a real share tree on a real Windows file server and writes a transcript.
.DESCRIPTION
    Builds the mess a real file server has: broken inheritance, Everyone Full Control, an explicit
    grant that has to survive, an entry pointing at a deleted group, a deny entry, an excluded
    profile folder, a path over 260 characters and a few hundred files. Then it proves, in order:

      the plan changes nothing, WhatIf changes nothing, the apply fixes exactly what the policy says,
      files and content are untouched, the excluded folder is untouched, a second run changes nothing,
      compliance passes except for the orphan it was told to report, rollback puts back the exact
      descriptor that was there before, and a bad policy is refused before anything is touched.
#>
[CmdletBinding()]
param(
    [string]$EngineLabel = 'PowerShell',
    [string]$OutFile = (Join-Path $env:TEMP 'permissionfix-transcript.txt')
)

$ErrorActionPreference = 'Continue'
$log = New-Object System.Text.StringBuilder
$results = New-Object System.Collections.Generic.List[object]

function Write-Log { param([string]$Text) Write-Host $Text; [void]$script:log.AppendLine($Text) }
function Add-Result {
    param([string]$Name, [bool]$Ok, [string]$Note = '')
    $outcome = if ($Ok) { 'PASS' } else { 'FAIL' }
    $script:results.Add([pscustomobject]@{ Name = $Name; Outcome = $outcome; Note = $Note })
    Write-Log ("{0,-48} {1,-4} {2}" -f $Name, $outcome, $Note)
}

trap {
    Write-Log ''
    Write-Log 'FATAL: the harness stopped'
    Write-Log ('  ' + $_.Exception.Message)
    Write-Log ('  at ' + $_.InvocationInfo.PositionMessage)
    Write-Log ('  ' + $_.ScriptStackTrace)
    try { $log.ToString() | Set-Content -LiteralPath $OutFile -Encoding UTF8 } catch { }
    exit 1
}

$pack = (Resolve-Path (Join-Path $PSScriptRoot '..\..\packs\PermissionFixPack')).Path
$scripts = Join-Path $pack 'scripts'
. (Join-Path $scripts '_Common.ps1')

$os = Get-CimInstance Win32_OperatingSystem
Write-Log 'Permission Fix Pack: every script run against a real Windows file server tree'
Write-Log ("Engine: {0} ({1})" -f $EngineLabel, $PSVersionTable.PSVersion)
Write-Log ("Host: {0}" -f $os.Caption)
Write-Log ("Generated {0} UTC" -f (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm'))
Write-Log "Pack: $pack"
Write-Log ''

function Add-AceToPath {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Sid,
        [Parameter(Mandatory)][string]$Rights,
        [string]$AceFlags = 'ContainerInherit, ObjectInherit',
        [switch]$Deny,
        [switch]$DiscardInherited
    )
    $sddl = Get-ItemSddl -Path $Path -Directory
    $sd = New-Object System.Security.AccessControl.CommonSecurityDescriptor($true, $false, $sddl)
    if ($DiscardInherited) { $sd.SetDiscretionaryAclProtection($true, $false) }
    $type = if ($Deny) { [System.Security.AccessControl.AccessControlType]::Deny } else { [System.Security.AccessControl.AccessControlType]::Allow }
    $acl = $sd.DiscretionaryAcl
    if ($null -eq $acl) {
        $sd.DiscretionaryAcl = New-Object System.Security.AccessControl.DiscretionaryAcl($true, $false, [int]16)
        $acl = $sd.DiscretionaryAcl
    }
    $acl.AddAccess($type, (New-Object System.Security.Principal.SecurityIdentifier($Sid)), [int](Get-RightsValue $Rights), (Get-InheritanceFlags $AceFlags), [System.Security.AccessControl.PropagationFlags]::None)
    Set-ItemSddl -Path $Path -Sddl $sd.GetSddlForm([System.Security.AccessControl.AccessControlSections]::Access) -Directory
}

function Get-TreeDaclHash {
    param([string]$Root, [string[]]$Exclude = @())
    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($i in (Get-TargetItem -Root @($Root) -ExcludePath $Exclude)) {
        if ($i.Error) { continue }
        try { $lines.Add($i.Path + '|' + (Get-ItemSddl -Path $i.Path -Directory:$i.IsDirectory)) } catch { }
    }
    $text = ($lines | Sort-Object) -join "`n"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    return (($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text)) | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Get-ExplicitAceCount {
    param([string]$Root, [string]$Identity, [string[]]$Exclude = @())
    $sid = ConvertTo-Sid $Identity
    $n = 0
    foreach ($i in (Get-TargetItem -Root @($Root) -ExcludePath $Exclude)) {
        if ($i.Error) { continue }
        try { $sddl = Get-ItemSddl -Path $i.Path -Directory:$i.IsDirectory } catch { continue }
        foreach ($ace in (Get-AceInfo -Sddl $sddl)) {
            if ($ace.IsInherited) { continue }
            $match = if ($sid) { $ace.Sid -eq $sid } else { $ace.Name -eq $Identity }
            if ($match) { $n++ }
        }
    }
    return $n
}

function Get-FileContentHash {
    param([string]$Root)
    $lines = New-Object 'System.Collections.Generic.List[string]'
    foreach ($f in (Get-ChildItem -LiteralPath $Root -Recurse -File -Force -ErrorAction SilentlyContinue)) {
        $lines.Add($f.FullName + '|' + (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash)
    }
    $text = ($lines | Sort-Object) -join "`n"
    $sha = [System.Security.Cryptography.SHA256]::Create()
    return (($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text)) | ForEach-Object { $_.ToString('x2') }) -join '')
}

# ------------------------------------------------------------------ environment
Write-Log '=============================== SETUP ==============================='
$base = Join-Path $env:RUNNER_TEMP ('pfp-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$root = Join-Path $base 'Shares'
$excluded = Join-Path $root 'Profiles'
New-Item -ItemType Directory -Path $root -Force | Out-Null
Write-Log "Tree: $root"

foreach ($g in @('PFP Editors', 'PFP Orphan')) { & net.exe localgroup $g /add /comment:'Permission Fix Pack test group' | Out-Null }
Write-Log ("Local groups created: {0}" -f (((& net.exe localgroup) -join ' ').Contains('PFP Editors')))

$folders = 1..5 | ForEach-Object { $d = Join-Path $root ("Department$_"); New-Item -ItemType Directory -Path $d -Force | Out-Null; $d }
$subs = New-Object 'System.Collections.Generic.List[string]'
foreach ($f in $folders) {
    foreach ($n in 1..4) {
        $s = Join-Path $f "Sub$n"
        New-Item -ItemType Directory -Path $s -Force | Out-Null
        $subs.Add($s)
        foreach ($k in 1..10) { Set-Content -LiteralPath (Join-Path $s "file$k.txt") -Value "content $f $n $k" -Encoding ASCII }
    }
}
New-Item -ItemType Directory -Path $excluded -Force | Out-Null
Set-Content -LiteralPath (Join-Path $excluded 'profile.txt') -Value 'excluded' -Encoding ASCII
Write-Log ("Folders: {0} under the root, {1} files" -f (5 + $subs.Count + 1), ((Get-ChildItem -LiteralPath $root -Recurse -File -Force).Count))

$deep = $folders[1]
while ($deep.Length -lt 290) { $deep = Join-Path $deep ('DeepFolder-' + ('x' * 30)) }
[void][System.IO.Directory]::CreateDirectory((ConvertTo-LongPath $deep))
[System.IO.File]::WriteAllText((ConvertTo-LongPath (Join-Path $deep 'longpath.txt')), 'long path file')
Write-Log ("Long path built: {0} characters" -f $deep.Length)

$editors = ConvertTo-Sid 'PFP Editors'
$orphan = ConvertTo-Sid 'PFP Orphan'
$authUsers = ConvertTo-Sid 'Authenticated Users'
$all = @($folders) + @($subs) + @($excluded)
foreach ($d in $all) { Add-AceToPath -Path $d -Sid 'S-1-1-0' -Rights 'FullControl' -DiscardInherited }
foreach ($d in @($folders[0], $folders[1], $subs[0])) { Add-AceToPath -Path $d -Sid $editors -Rights 'Modify' }
Add-AceToPath -Path $folders[2] -Sid $editors -Rights 'Read' -Deny
Add-AceToPath -Path $folders[3] -Sid $orphan -Rights 'FullControl'
Add-AceToPath -Path $folders[4] -Sid $authUsers -Rights 'Modify'
& net.exe localgroup 'PFP Orphan' /delete | Out-Null
Write-Log 'Mess built: inheritance off everywhere, Everyone Full Control, explicit PFP Editors grant, deny entry, orphaned group entry, Authenticated Users Modify'
Write-Log ("Explicit Everyone entries before: {0}" -f (Get-ExplicitAceCount -Root $root -Identity 'Everyone'))

$shareName = 'PFPTest'
if (Get-SmbShare -Name $shareName -ErrorAction SilentlyContinue) { Remove-SmbShare -Name $shareName -Force }
New-SmbShare -Name $shareName -Path $root -FullAccess 'Everyone' -Description 'Permission Fix Pack test share' | Out-Null
Write-Log ("Share {0} created with Everyone Full Control" -f $shareName)

$policyPath = Join-Path $base 'policy.json'
$policy = [ordered]@{
    name = 'PFP test policy'
    roots = @($root)
    includeFiles = $false
    excludePaths = @($excluded)
    remove = @(
        @{ identity = 'Everyone' },
        @{ identity = 'ANONYMOUS LOGON' },
        @{ identity = 'Authenticated Users'; rights = 'Write, Modify, FullControl' }
    )
    grant = @(
        @{ identity = 'BUILTIN\Users'; rights = 'ReadAndExecute, Synchronize'; inheritance = 'ContainerInherit, ObjectInherit' },
        @{ identity = 'BUILTIN\Administrators'; rights = 'FullControl'; inheritance = 'ContainerInherit, ObjectInherit' }
    )
    preserveExplicit = @('NT AUTHORITY\SYSTEM', 'BUILTIN\Administrators')
    inheritance = @{ mode = 'Enable' }
    removeOrphanedSids = $false
    share = @{ removeIdentities = @('Everyone'); grant = @(@{ identity = 'BUILTIN\Users'; access = 'Change' }) }
}
$policy | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $policyPath -Encoding UTF8

Write-Log ("Department4 permissions before the change: " + ((Get-AceInfo -Sddl (Get-ItemSddl -Path $folders[3] -Directory)) | ForEach-Object { "$($_.Name)|orphan=$($_.IsOrphan)|inherited=$($_.IsInherited)" }) -join ' ; ')
$beforeHash = Get-TreeDaclHash -Root $root -Exclude @($excluded)
$beforeFiles = Get-FileContentHash -Root $root
$beforeExcluded = Get-ItemSddl -Path $excluded -Directory
Write-Log ("Pre-change tree hash: {0}" -f $beforeHash.Substring(0, 16))
Write-Log ''
Write-Log '=============================== TESTS ==============================='

# 1. snapshot
$snapPath = Join-Path $base 'before.json'
$snap = & (Join-Path $scripts 'Get-PermissionSnapshot.ps1') -Root $root -ExcludePath @($excluded) -OutputPath $snapPath
Add-Result 'Snapshot records the tree' ($snap.ItemsRecorded -ge 26) ("$($snap.ItemsRecorded) items, $($snap.SharesRecorded) share(s), errors $($snap.Errors)")
Add-Result 'Snapshot records the share' ($snap.SharesRecorded -eq 1) $shareName
Add-Result 'Snapshot file is valid JSON' ((Get-Content -LiteralPath $snapPath -Raw | ConvertFrom-Json).Items.Count -ge 26) $snapPath

# 2. plan changes nothing
$plan = @(& (Join-Path $scripts 'Test-PermissionPolicy.ps1') -Policy $policyPath)
$planHash = Get-TreeDaclHash -Root $root -Exclude @($excluded)
$removes = @($plan | Where-Object { $_.Action -eq 'Remove' })
$grants = @($plan | Where-Object { $_.Action -eq 'Grant' })
$inherits = @($plan | Where-Object { $_.Action -eq 'EnableInheritance' })
$reports = @($plan | Where-Object { $_.Action -eq 'Report' })
$errors = @($plan | Where-Object { $_.Action -eq 'Error' })
Add-Result 'Plan finds work to do' ($plan.Count -gt 0) ("$($plan.Count) changes: $($removes.Count) remove, $($grants.Count) grant, $($inherits.Count) inheritance, $($reports.Count) orphan report, $($errors.Count) error")
Add-Result 'Plan finds the Everyone entries' ($removes.Count -ge 26) ("$($removes.Count) removals")
Add-Result 'Plan finds the broken inheritance' ($inherits.Count -ge 24) ("$($inherits.Count) folders to re-inherit")
Add-Result 'Plan reports the orphaned permission' ($reports.Count -ge 1) ("$($reports.Count) orphan report(s)")
Add-Result 'Plan writes nothing' ($planHash -eq $beforeHash) 'tree hash unchanged'
if ($errors.Count -gt 0) { Write-Log ("Plan errors: " + (($errors | Select-Object -First 3 | ForEach-Object { "$($_.Path): $($_.Reason)" }) -join ' | ')) }

# 3. WhatIf changes nothing
$whatIf = @(& (Join-Path $scripts 'Invoke-PermissionFix.ps1') -Policy $policyPath -SnapshotPath (Join-Path $base 'whatif.json') -JournalPath (Join-Path $base 'whatif.jsonl') -WhatIf)
$whatIfHash = Get-TreeDaclHash -Root $root -Exclude @($excluded)
Add-Result 'WhatIf writes nothing' ($whatIfHash -eq $beforeHash -and $whatIf[-1].Written -eq 0) ("written=$($whatIf[-1].Written), tree hash unchanged")
Add-Result 'WhatIf still shows the changes' (@($whatIf | Where-Object { $_.Result -eq 'Skipped' -and $_.Detail -eq 'WhatIf' }).Count -gt 0) ''

# 4. apply
$applyOut = @(& (Join-Path $scripts 'Invoke-PermissionFix.ps1') -Policy $policyPath -SnapshotPath (Join-Path $base 'apply.json') -JournalPath (Join-Path $base 'apply.jsonl') -ContinueOnError)
$apply = $applyOut[-1]
$failedWrites = @($applyOut | Where-Object { $_.Result -eq 'Failed' })
Add-Result 'Apply writes the changes' ($apply.Written -gt 0) ("$($apply.Written) item(s) written, $($apply.Failed) failed")
Add-Result 'Apply reports no failures' ($failedWrites.Count -eq 0) (($failedWrites | Select-Object -First 2 | ForEach-Object { "$($_.Path): $($_.Detail)" }) -join ' | ')

# 5. what the tree looks like now
$everyoneAfter = Get-ExplicitAceCount -Root $root -Identity 'Everyone' -Exclude @($excluded)
$authAfter = Get-ExplicitAceCount -Root $root -Identity 'Authenticated Users' -Exclude @($excluded)
$editorsAfter = Get-ExplicitAceCount -Root $root -Identity 'PFP Editors' -Exclude @($excluded)
$excludedAfter = Get-ItemSddl -Path $excluded -Directory
$filesAfter = Get-FileContentHash -Root $root
$usersMissing = 0
foreach ($d in @($folders) + @($subs)) {
    $ok = $false
    foreach ($ace in (Get-AceInfo -Sddl (Get-ItemSddl -Path $d -Directory))) {
        if (-not $ace.Allow) { continue }
        if ($ace.Sid -ne (ConvertTo-Sid 'BUILTIN\Users')) { continue }
        if (Test-RightsCovered -Have $ace.Mask -Want (Get-RightsValue 'ReadAndExecute')) { $ok = $true }
    }
    if (-not $ok) { $usersMissing++ }
}
Add-Result 'Everyone is gone from every folder' ($everyoneAfter -eq 0) "$everyoneAfter explicit entries left"
Add-Result 'Authenticated Users Modify is gone' ($authAfter -eq 0) "$authAfter explicit entries left"
Add-Result 'The explicit PFP Editors grant survived' ($editorsAfter -eq 4) "$editorsAfter entries still there: 3 grants and the deny"
Add-Result 'The excluded folder was not touched' ($excludedAfter -eq $beforeExcluded) 'Profiles descriptor identical'
Add-Result 'Users can read every folder' ($usersMissing -eq 0) "$usersMissing folder(s) missing ReadAndExecute"
Add-Result 'Files and content are untouched' ($filesAfter -eq $beforeFiles) ((Get-ChildItem -LiteralPath $root -Recurse -File -Force).Count.ToString() + ' files, hashes identical')

$denyOk = $false
foreach ($ace in (Get-AceInfo -Sddl (Get-ItemSddl -Path $folders[2] -Directory))) {
    if (-not $ace.Allow -and $ace.Sid -eq $editors) { $denyOk = $true }
}
Add-Result 'The deny entry was left alone' $denyOk 'PFP Editors deny still on Department3'

$orphanOk = $false
foreach ($ace in (Get-AceInfo -Sddl (Get-ItemSddl -Path $folders[3] -Directory))) {
    if ($ace.IsOrphan -and -not $ace.IsInherited) { $orphanOk = $true }
}
Add-Result 'The orphaned permission was reported, not removed' $orphanOk 'Department4 still carries the deleted group SID'

$longEveryone = 0
$longUsers = 0
foreach ($ace in (Get-AceInfo -Sddl (Get-ItemSddl -Path $deep -Directory))) {
    if ($ace.Sid -eq 'S-1-1-0') { $longEveryone++ }
    if ($ace.Sid -eq (ConvertTo-Sid 'BUILTIN\Users') -and $ace.Allow) { $longUsers++ }
}
Add-Result 'The path over 260 characters is clean' ($longEveryone -eq 0 -and $longUsers -ge 1) ("everyone=$longEveryone users=$longUsers, path length $($deep.Length)")

$shareAccess = @(Get-SmbShareAccess -Name $shareName)
$shareEveryone = @($shareAccess | Where-Object { $_.AccountName -eq 'Everyone' }).Count
$shareUsers = @($shareAccess | Where-Object { $_.AccountName -eq 'BUILTIN\Users' -and [string]$_.AccessRight -eq 'Change' }).Count
Add-Result 'Share permissions were fixed' ($shareEveryone -eq 0 -and $shareUsers -eq 1) ("Everyone=$shareEveryone, Users Change=$shareUsers")

# 6. a second run changes nothing
$second = @(& (Join-Path $scripts 'Invoke-PermissionFix.ps1') -Policy $policyPath -SnapshotPath (Join-Path $base 'second.json') -JournalPath (Join-Path $base 'second.jsonl') -ContinueOnError)
Add-Result 'A second run changes nothing' ($second[-1].Written -eq 0) ("written=$($second[-1].Written): " + (($second | Where-Object { $_.Result -eq 'Written' } | Select-Object -First 4 | ForEach-Object { "$($_.Action) $($_.Identity) $($_.Path)" }) -join ' | '))

# 7. compliance
$compliance = @(& (Join-Path $scripts 'Test-PermissionCompliance.ps1') -Policy $policyPath)
$fails = @($compliance | Where-Object { $_.Status -eq 'FAIL' })
$passes = @($compliance | Where-Object { $_.Status -eq 'PASS' })
$orphanFail = @($fails | Where-Object { $_.Rule -eq 'No orphaned permissions' })
if ($fails.Count -gt $orphanFail.Count) { Write-Log ("Compliance failures: " + (($fails | ForEach-Object { "$($_.Rule) [$($_.Violations)] $($_.Detail)" }) -join ' | ')) }
Add-Result 'Compliance passes every rule it fixed' ($fails.Count -eq $orphanFail.Count) ("$($passes.Count) PASS, $($fails.Count) FAIL, of which orphan: $($orphanFail.Count)")
Add-Result 'Compliance names the orphan it was told to leave' ($orphanFail.Count -eq 1 -and $orphanFail[0].Violations -ge 1) (($orphanFail | Select-Object -First 1).Detail)

# 8. report
$rep = & (Join-Path $scripts 'New-PermissionChangeReport.ps1') -JournalPath (Join-Path $base 'apply.jsonl') -SnapshotPath (Join-Path $base 'apply.json') -OutputPath $base
Add-Result 'Change report is written' ((Test-Path -LiteralPath $rep.HtmlPath) -and $rep.Changes -gt 0) ("$($rep.Changes) changes in $($rep.HtmlPath)")

# 9. rollback
$restore = @(& (Join-Path $scripts 'Restore-PermissionSnapshot.ps1') -SnapshotPath (Join-Path $base 'apply.json') -JournalPath (Join-Path $base 'apply.jsonl'))
$restoreHash = Get-TreeDaclHash -Root $root -Exclude @($excluded)
$shareBack = @(Get-SmbShareAccess -Name $shareName | Where-Object { $_.AccountName -eq 'Everyone' -and [string]$_.AccessRight -eq 'Full' }).Count
Add-Result 'Rollback restores every descriptor' ($restoreHash -eq $beforeHash) ("restored=$($restore[-1].Restored) failed=$($restore[-1].Failed) mismatch=$($restore[-1].Mismatch), hash matches before: $($restoreHash -eq $beforeHash)")
Add-Result 'Rollback puts the share permission back' ($shareBack -eq 1) 'Everyone Full Control restored'

# 10. a bad policy is refused before anything is touched
$badPolicy = Join-Path $base 'bad.json'
$bad = [ordered]@{
    name = 'bad'; roots = @($root)
    remove = @(@{ identity = 'BUILTIN\Administrators' })
    preserveExplicit = @('BUILTIN\Administrators')
    grant = @(@{ identity = 'BUILTIN\Users'; rights = 'ReadAndExecute' })
}
$bad | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $badPolicy -Encoding UTF8
$refused = $false
$reason = ''
try { & (Join-Path $scripts 'Invoke-PermissionFix.ps1') -Policy $badPolicy -SkipSnapshot -ContinueOnError | Out-Null } catch { $refused = $true; $reason = $_.Exception.Message }
$afterBad = Get-TreeDaclHash -Root $root -Exclude @($excluded)
Add-Result 'A contradictory policy is refused' ($refused -and $afterBad -eq $beforeHash) (($reason -split "`n")[0])

$badRight = Join-Path $base 'badright.json'
@{ name = 'bad2'; roots = @($root); grant = @(@{ identity = 'BUILTIN\Users'; rights = 'ReadEverything' }) } |
    ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $badRight -Encoding UTF8
$refused2 = $false
try { & (Join-Path $scripts 'Test-PermissionPolicy.ps1') -Policy $badRight | Out-Null } catch { $refused2 = $true }
Add-Result 'An unknown right name is refused' $refused2 ''

# 11. an account that does not exist is reported, not invented
$ghostPolicy = Join-Path $base 'ghost.json'
@{ name = 'ghost'; roots = @($root); grant = @(@{ identity = 'PFP Does Not Exist'; rights = 'ReadAndExecute' }) } |
    ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ghostPolicy -Encoding UTF8
$ghostPlan = @(& (Join-Path $scripts 'Test-PermissionPolicy.ps1') -Policy $ghostPolicy)
Add-Result 'A missing account is reported' (@($ghostPlan | Where-Object { $_.Action -eq 'CannotResolve' }).Count -ge 1) ''

# ------------------------------------------------------------------ summary
Write-Log ''
Write-Log '=============================== SUMMARY ==============================='
$passCount = @($results | Where-Object { $_.Outcome -eq 'PASS' }).Count
$failCount = @($results | Where-Object { $_.Outcome -eq 'FAIL' }).Count
Write-Log ("{0} checks, {1} passed, {2} failed" -f $results.Count, $passCount, $failCount)
if ($failCount -gt 0) { Write-Log 'FAILED:'; foreach ($f in ($results | Where-Object { $_.Outcome -eq 'FAIL' })) { Write-Log ("  - {0}: {1}" -f $f.Name, $f.Note) } }

$log.ToString() | Set-Content -LiteralPath $OutFile -Encoding UTF8
Write-Log ''
Write-Log "Transcript: $OutFile"

Remove-SmbShare -Name $shareName -Force -ErrorAction SilentlyContinue
foreach ($g in @('PFP Editors')) { & net.exe localgroup $g /delete | Out-Null }
if ($failCount -gt 0) { exit 1 }
