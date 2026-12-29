# Permission Fix Pack

Most file server audits end the same way: a report says `Everyone` has Full Control on 400 folders,
inheritance is broken on another 90, and nobody can say which explicit grants matter. The report gets
filed and nothing changes, because changing permissions across a live share tree by hand is the kind
of job that locks people out of their own files.

This pack does the change. It takes a written permission policy, works out what is wrong, shows you the
exact plan, applies it, proves it took, and can undo the whole run.

It is not an audit. Nothing here produces a findings list for its own sake. It edits permissions.

## What it will not do

- It never opens, moves, renames or deletes a file. Only security descriptors and SMB share permissions change.
- It never changes an owner, and never touches auditing.
- It does not remove an inherited permission by disabling inheritance silently. If a removal needs that, the plan says so.
- It does not guess an account. A group it cannot resolve on this machine is reported, not invented.

## Requirements

- Windows Server 2012 R2 or later, or Windows 10 and 11
- Windows PowerShell 5.1 or PowerShell 7
- An account that can read and write permissions on the target tree (backup operator or local admin)
- The SmbShare module for the share-level checks, which is present on every supported Windows Server.
  Without it the NTFS side still runs.
- Local or domain accounts that already exist. The pack will not create groups.

## Quick start

```powershell
# 1. what would change, with nothing written
.\Test-PermissionPolicy.ps1 -Policy .\policy.example.json | Group-Object Action

# 2. take an undo point by hand, if you want one before you even plan
.\Get-PermissionSnapshot.ps1 -Root 'D:\Shares\Departments' -OutputPath C:\Perm\before.json

# 3. apply, which takes its own undo point first
.\Invoke-PermissionFix.ps1 -Policy .\policy.example.json

# 4. prove it
.\Test-PermissionCompliance.ps1 -Policy .\policy.example.json | Format-Table Target, Rule, Status, Violations

# 5. a report for the change record
.\New-PermissionChangeReport.ps1 -JournalPath .\PermissionJournal-20261229-130000.jsonl -SnapshotPath .\PermissionSnapshot-20261229-130000.json

# 6. and if it went wrong
.\Restore-PermissionSnapshot.ps1 -SnapshotPath .\PermissionSnapshot-20261229-130000.json
```

## The scripts

| Script | What it does | Writes anything |
| --- | --- | --- |
| `Get-PermissionSnapshot.ps1` | Records every folder's security descriptor, and the share permissions, into one JSON file | No |
| `Test-PermissionPolicy.ps1` | Compares the policy with the tree and returns one object per change it would make | No |
| `Invoke-PermissionFix.ps1` | Applies the policy, snapshot first, one journal line per write, `-WhatIf` supported | Yes |
| `Test-PermissionCompliance.ps1` | One PASS or FAIL per rule, with the count of folders still wrong | No |
| `New-PermissionChangeReport.ps1` | HTML and CSV of what changed, for a change record | Report files only |
| `Restore-PermissionSnapshot.ps1` | Puts the recorded permissions back, or only the ones a given run touched | Yes |
| `_Common.ps1` | Shared helpers. Keep it next to the other scripts; they dot-source it | No |

## The policy file

```json
{
  "name": "Department share policy",
  "roots": [ "D:\\Shares\\Departments" ],
  "includeFiles": false,
  "excludePaths": [ "D:\\Shares\\Departments\\Profiles" ],
  "remove": [
    { "identity": "Everyone" },
    { "identity": "Authenticated Users", "rights": "Write, Modify, FullControl" }
  ],
  "grant": [
    { "identity": "BUILTIN\\Users", "rights": "ReadAndExecute, Synchronize", "inheritance": "ContainerInherit, ObjectInherit" }
  ],
  "preserveExplicit": [ "NT AUTHORITY\\SYSTEM", "BUILTIN\\Administrators" ],
  "inheritance": { "mode": "Enable" },
  "removeOrphanedSids": false,
  "share": {
    "removeIdentities": [ "Everyone" ],
    "grant": [ { "identity": "BUILTIN\\Users", "access": "Change" } ]
  }
}
```

- `roots` — the folders to work on. A drive root or a UNC path works.
- `includeFiles` — false by default. Folders carry the inherited permissions; set it to true when files have their own explicit entries.
- `excludePaths` — skipped, with everything under them. Put profiles, quotas and scanning quarantine folders here.
- `remove` — accounts to take off. With `rights` it removes only entries that carry those rights, which is how you take Write away from `Authenticated Users` without touching their read access.
- `grant` — permissions that must exist. If one is missing or narrower than asked, it is widened; existing rights for that account are kept and merged, not replaced.
- `preserveExplicit` — accounts whose own explicit entries must survive everything else.
- `inheritance.mode` — `Enable` turns inheritance back on, `Disable` freezes the current inherited entries as explicit, `Keep` leaves it alone.
- `removeOrphanedSids` — false reports permissions that point at deleted accounts and leaves them. True removes the explicit ones.
- `share` — the SMB share that publishes each root, if there is one. Share rights are Full, Change or Read.

A policy is validated before anything is touched. An identity listed in both `remove` and `preserveExplicit`, an unknown right name, a bad inheritance flag or a missing root stops the run with the reason and changes nothing.

## How a run stays safe

- `Invoke-PermissionFix` takes the snapshot before the first write, in the same command, so an undo point exists even if the run fails on folder 3.
- Every write is appended to a journal with the descriptor before and after it. `Restore-PermissionSnapshot -JournalPath` reverts exactly those items.
- `-WhatIf` gives the same plan without a snapshot or a write.
- A folder that cannot be read is reported and the run continues only with `-ContinueOnError`; without it the run stops rather than half-applying a policy.
- Running the same policy twice changes nothing the second time. That is tested.

## Reading the output

`Test-PermissionPolicy` returns `Path`, `Target` (NTFS or Share), `Action`, `Identity`, `Rights`,
`Inheritance` and `Reason`. Actions are `Remove`, `Grant`, `EnableInheritance`, `DisableInheritance`,
`RevokeShare`, `GrantShare`, plus `Report` (an orphaned permission, left alone), `CannotResolve` (an
account that does not exist here) and `Error` (a folder that could not be read).

`Test-PermissionCompliance` returns `Status` of `PASS`, `FAIL` or `INFO` per rule, with `Violations`
counting the folders still wrong and the first offending path in `Detail`.

## Tested on

Every script runs on Windows Server 2022 and 2025, on Windows PowerShell 5.1 and PowerShell 7, against a
real tree built for the test: broken inheritance, `Everyone` Full Control, an explicit grant that must
survive, an entry pointing at a deleted group, a deny entry, a path over 260 characters, and hundreds of
files. The transcript is in `docs/` of the proof repository, generated by the test itself.
