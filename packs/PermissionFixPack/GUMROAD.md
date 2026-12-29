# Gumroad listing copy

Title: ITOpsKit - Permission Fix Pack (PowerShell)
Price: $29
Cover: permission-fix-cover.png

## Description

An audit tells you that Everyone has Full Control on 400 folders, that inheritance is broken on
another 90, and that nobody can say which explicit grants still matter. Changing that by hand is the
part nobody wants to start: one wrong entry and a department loses access to its own files.

This pack does the change. You write the permission policy once, it shows you exactly what it would
change, applies only that, proves the result, and puts every permission back exactly as it was if you
need it to.

It is not an audit. Nothing in this pack produces a findings list. It edits permissions.

WHAT IT DOES IN ONE RUN

- Records the current permissions of every folder, and the share permissions, into one snapshot file.
  That file is the undo point.
- Compares a policy file with the tree and lists every change it would make: which folder, which
  account, which rights and why. Nothing is written.
- Applies the changes, snapshot first, with one journal line per write holding the permission list
  before and after.
- Takes a permission away without taking the account's other rights with it: remove Write from
  Authenticated Users and it keeps its read access.
- Grants what the policy requires and merges with what the account already has instead of replacing it.
- Turns inheritance back on, or freezes the current inherited entries so a folder keeps its own list.
- Reports permissions that point at deleted accounts instead of guessing at them, and removes them only
  when the policy says so.
- Fixes the SMB share permissions that publish each root, not just the folder permissions underneath.
- Re-checks the whole tree against the policy and prints PASS or FAIL per rule with a count of the
  folders still wrong, so you can prove the fix and prove it again next month.
- Writes an HTML report of every change, before and after, for the change record.
- Restores the snapshot exactly: every permission list, including whether inheritance was on.

WHAT IT REFUSES TO DO

- It never opens, moves or deletes a file. Files and their contents are untouched, and the test proves
  it by hashing every one of them before and after.
- It never changes an owner and never touches auditing.
- It will not create an account or invent one. A group it cannot resolve on this machine is reported
  and skipped, not guessed at.
- It refuses a policy that contradicts itself, an unknown right name, or a root that is not there,
  before anything is written.
- It does not quietly break inheritance to remove an inherited entry. When that is about to happen,
  the plan says so.
- It skips the folders you exclude, with everything under them.

READ THIS BEFORE YOU RUN IT

This is a destructive change to production permissions. Run the plan first and read it. Run the apply
with -WhatIf and read that too. Take the snapshot even when you think you do not need it, and test on a
copy of the tree if the tree matters to your business. The pack gives you the plan and the undo; it
cannot know which of those 400 folders your finance team opens every morning.

WHAT IS INCLUDED

6 PowerShell scripts: snapshot, plan, apply, rollback, compliance check, change report. A policy file to
edit. Quick start, script reference, policy reference, a runbook for the change window with an undo
section and a troubleshooting table, and the test harness used to verify the pack.

VERIFIED ON A REAL SERVER

31 checks passed on Windows Server 2022 and Windows Server 2025, under both Windows PowerShell 5.1 and
PowerShell 7. The tree is built for the test: 26 folders, 201 files, inheritance broken, Everyone Full
Control, an explicit grant that has to survive, a deny entry, an entry for a deleted group, an excluded
profile folder and a path of 294 characters.

The run proves that the plan writes nothing, WhatIf writes nothing, the apply fixes what the policy says
and nothing else, all 202 file hashes are unchanged, the excluded folder is byte-identical, a second run
changes nothing, compliance passes every rule it fixed, and rollback restores every descriptor with zero
mismatches. The transcripts are public:
https://github.com/samszak/itopskit-proof/blob/main/docs/permission-fix-run-windows-2022-12.txt
https://github.com/samszak/itopskit-proof/blob/main/docs/permission-fix-run-windows-2025-12.txt

REQUIREMENTS

- Windows Server 2012 R2 or later, or Windows 10 and 11
- Windows PowerShell 5.1 or PowerShell 7
- An account that can read and write permissions on the tree, usually an administrator or a backup operator
- The SmbShare module for the share-level part, which is present on every supported Windows Server. Without
  it the folder permissions still work.
- Accounts that already exist. Local or domain, the pack will not create a group.

WHO IT IS FOR

Sysadmins who have just been handed a permission finding by an auditor, an insurer or a client and have
to actually change hundreds of folders without breaking access. MSPs who need to fix a client's share
tree without buying a per-seat data-access-governance product.

FAQ

Does it change permissions?
Yes. That is the difference between this pack and the audit packs. The audit tells you what is wrong;
this one fixes it.

How do I undo it?
Restore-PermissionSnapshot with the file the run wrote. Add the journal and it restores only the items
that run touched, leaving alone anything you fixed by hand afterwards.

Does it work on a domain?
Yes, for accounts that resolve on the machine running it. A group that does not resolve is reported,
not created.

Does it need internet, modules or a licence key?
No.

Does it touch my files?
No. It changes permission lists and share permissions only.

What about a very large tree?
It works one folder at a time and journals every write. Run the plan first: it tells you the size of the
job before you start.

LICENCE

Unlimited servers in one organisation. Client servers included for MSPs.
