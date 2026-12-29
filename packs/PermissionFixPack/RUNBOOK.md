# Permission Fix Pack runbook

The order to do this in on a real file server, and what to do when a step says no.

## Before the change window

1. **Know what the tree is for.** Which groups should read it, which should write, which folders are
   deliberately different. The policy is a written statement of that; if nobody can write it down, that
   is the first problem to fix, not the permissions.
2. **Take a copy of the ACLs, not of the data.**
   `.\Get-PermissionSnapshot.ps1 -Root 'D:\Shares' -OutputPath \\backup\acl\before.json`
   A few hundred folders takes seconds. Keep the file with the change record.
3. **Check the share mapping.** `Get-SmbShare | Where-Object Path -like 'D:\Shares*'`. A root that is
   not shared has no share permissions to fix, and the pack will simply skip that part.
4. **Run the plan and read it.**
   `.\Test-PermissionPolicy.ps1 -Policy .\policy.json -OutputPath C:\Perm\plan`
   Group by action. If the removal count is far higher than you expect, the policy is too broad: narrow
   `roots`, add `excludePaths`, or put the sensitive folder in `preserveExplicit`.
5. **Send the plan to whoever owns the data.** That is the point of having a plan: it is a list someone
   else can say yes to.

## The change

```powershell
.\Invoke-PermissionFix.ps1 -Policy .\policy.json -ContinueOnError -Verbose
```

- The snapshot is taken inside this command, before the first write.
- `-ContinueOnError` keeps going when one folder cannot be read. Without it the run stops at the first
  failure, which is the right default for a small tree and the wrong one for a 40,000 folder tree.
- The journal path is printed at the end. Keep it.

## After the change

```powershell
.\Test-PermissionCompliance.ps1 -Policy .\policy.json -OutputPath C:\Perm\after
.\New-PermissionChangeReport.ps1 -JournalPath .\PermissionJournal-*.jsonl -SnapshotPath .\PermissionSnapshot-*.json
```

Every rule should read PASS. A FAIL on `No orphaned permissions` is expected when
`removeOrphanedSids` is false: those entries point at accounts that no longer exist and the pack reports
them rather than guessing whether they still matter.

Then have one real user open a file they use every day. A permission change that passes every check and
breaks one department's Monday morning is still a failed change.

## Undo

```powershell
# everything the run touched
.\Restore-PermissionSnapshot.ps1 -SnapshotPath .\PermissionSnapshot-20261229-130000.json -JournalPath .\PermissionJournal-20261229-130000.jsonl

# everything in the tree, back to the state before the run
.\Restore-PermissionSnapshot.ps1 -SnapshotPath .\PermissionSnapshot-20261229-130000.json
```

Rollback restores the permission list and the inheritance flag. It does not restore an owner, because
the pack never changes one.

## When something goes wrong

| What you see | What it means | What to do |
| --- | --- | --- |
| `This account does not exist here` (`CannotResolve`) | The policy names a group that is not on this machine, usually a domain group on a workgroup server, or a typo | Check the name with `Get-LocalGroup` or `Get-ADGroup`, fix the policy, run the plan again. Nothing was written for that rule. |
| `Error` on a folder, `Access denied` | The account running the pack cannot read that folder's permissions | Run elevated, or as an account with backup rights. The run skips it and the compliance check will show it as a violation. |
| The plan wants to remove a permission you need | The rule is too broad, or the account should be in `preserveExplicit` | Add it to `preserveExplicit`, or give the remove rule a `rights` list so only those rights are taken away. |
| `inheritance.mode` is `Enable` but an inherited entry has to go | You cannot remove an inherited permission and keep inheritance on at the same time | Either keep inheritance on and grant the parent correctly, or set `Disable` and accept that the folder now carries its own list. The plan tells you when this happens. |
| Compliance still FAILs after the apply | Something re-applied inheritance from the parent, or the policy has a rule the tree cannot satisfy | Re-run the plan: it shows what is still wrong and where. |
| The pack refuses the policy | A validation problem: unknown right name, an account both removed and preserved, a missing root | The error names the rule. Nothing was touched. |

## Notes for a very large tree

- Leave `includeFiles` off unless files have their own explicit entries. Folders carry the policy.
- `excludePaths` is checked per folder, so excluding a parent skips everything under it.
- The pack works one folder at a time on purpose: a failure leaves a known point to resume from, and the
  journal tells you exactly where it stopped.
