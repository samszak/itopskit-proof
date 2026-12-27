# Runbook: what to do with each finding

Work top to bottom. High findings are the ones that mean a restore would fail or already has.

## Restore proof: High

**What it means:** a shadow copy exists but the file inside it could not be read, or no shadow copy exists at all.
The copy is listed, but it is not usable.

**What to do:**
1. Confirm the file exists on the live volume at the same path. A file created after the copy was taken is not in
   the copy, and that is not a failure of the copy.
2. Take a new shadow copy and re-run:
   `wmic shadowcopy call create Volume='C:\'`
3. If the new copy also fails to read, check the volume for errors: `chkdsk C: /scan` (online, read-only).
4. If this server uses a third-party backup product, run that product's own restore test on a file. This pack
   cannot do that for you: it opens Windows shadow copies, and Veeam and Veritas keep their restore points in
   their own repository. On such a server this row reports Unknown with that reason, which is not a failure.

**How to confirm:** re-run `Test-RestorePointReadability.ps1` and get Status OK with a hash.

## System state restore window: High

**What it means:** the newest system state backup is older than the Active Directory tombstone lifetime. Restoring
it would reintroduce objects that were deleted and have already been reanimated, which is how a domain ends up with
duplicate identities and replication that will not settle.

**What to do:**
1. Take a system state backup now: `wbadmin start systemstatebackup -backupTarget:D: -quiet`
2. Change the backup schedule so the gap can never reach the tombstone lifetime. Daily is normal; anything beyond
   half the lifetime is a gamble.
3. If the window has already closed and you need to restore, read Microsoft's guidance on restoring a domain
   controller past the tombstone lifetime before you start. It is a documented, risky procedure.

**How to confirm:** `Test-SystemStateRestoreWindow.ps1` returns Status OK with UsedPercentOfWindow below 75.

## Backup freshness: High (STALE or NEVER)

**What it means:** the last successful backup is older than the threshold, or there has never been one.

**What to do:**
1. Read `LastFailureReason` in `BackupJobs.csv`. That is the message the backup engine wrote, not a guess.
2. Fix the stated cause. The usual ones: the target is full or offline, a VSS writer is failed, the volume is out
   of shadow storage, or the scheduled task runs under an account whose password changed.
3. Run a backup by hand and watch it complete before you trust the schedule again.
4. Check the scheduled task itself, not just the backup: a task that has not run in a month looks the same as a
   backup that has not run in a month.

**How to confirm:** `Test-BackupFreshness.ps1` returns OK for every source.

## VSS writer: High or Medium

**What it means:** a writer is not in a stable state, or reports an error. The backup may complete and still
contain files from a service that was mid-write. High means the writer matters for a server restore (NTDS, FRS,
SQL, IIS, System, Registry); Medium means it does not.

**What to do:**
1. Identify the service behind the writer. NTDS is Active Directory Domain Services, FRS is File Replication
   Service, SqlServerWriter is SQL Server, IIS Config Writer is W3SVC.
2. Restart that service, not the server. Most stuck writers clear on a service restart.
3. Re-run `Get-VssWriterReport.ps1`.
4. If it stays failed, check the Application log for the VSS and writer events at the same time, and see whether
   the service is actually running.

**How to confirm:** the writer shows State Stable and Last error No error.

## Shadow copy storage pressure: High or Medium

**What it means:** the volume has used most or all of its shadow storage maximum. When it hits the maximum, the
oldest restore points are deleted to make room, so your retention quietly shrinks.

**What to do:**
1. See the numbers: `vssadmin list shadowstorage`
2. Resize, leaving room on the volume: `vssadmin resize shadowstorage /for=C: /on=C: /maxsize=20%`
3. If you do not need long retention on that volume, delete old copies instead:
   `vssadmin delete shadows /for=C: /oldest`
4. Remember that shadow storage and the backup target are two different things. Freeing one does not free the other.

**How to confirm:** `Get-ShadowCopyReport.ps1` shows UsedPercentOfMax below the warning threshold.

## Backup target: High

**What it means:** the target is not reachable, or free space is below the thresholds. A full target stops keeping
new backups without failing loudly.

**What to do:**
1. Check the path and credentials: `Test-Path \\nas01\backups`
2. Free space, or point the backup at a larger target.
3. If the target is a network share, confirm that the account the backup runs as can still write to it. A password
   change on a service account is the usual cause of a share that suddenly cannot be written.

**How to confirm:** `Test-BackupTargetCapacity.ps1` shows Reachable True and Status OK.

## Environment findings

- **Volume Shadow Copy service FAIL:** start it, set it to Manual at minimum. Most backup products need it.
- **Elevated session WARN:** re-run from an elevated prompt, otherwise the backup log and writers cannot be read.
- **Windows Server Backup WARN:** install it if Windows backups are what this server uses. If another product does
  the backups, this warning is expected.
- **Active Directory reachable WARN:** expected on a member server or workgroup machine. The restore window check
  will report Unknown.

## When everything is OK

Keep the report. A clean report from before an incident is the evidence that the backup was working when it
mattered, and the same report after a change is how you show the change did not break it.
