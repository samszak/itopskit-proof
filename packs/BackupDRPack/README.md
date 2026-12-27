# ITOpsKit Backup and Disaster Recovery Audit

Nine read-only PowerShell scripts that answer the question a backup report never answers on its own: if this
server died right now, what would actually come back?

It reads the backup jobs, the shadow copies, the VSS writers, the target capacity and the Active Directory
restore window, proves a restore point can be read by opening one, and writes one HTML report with a findings
list and the data behind it.

Nothing in this pack starts, stops, changes or deletes a backup. Every script reads and reports.

## Requirements

- Windows Server 2012 R2 or later, or Windows 10 and 11 for the client-side checks
- Windows PowerShell 5.1 or PowerShell 7
- An elevated session for the backup log, VSS writers and the restore proof
- Windows Server Backup installed for the job-history checks (`Install-WindowsFeature Windows-Server-Backup`).
  Without it the rest of the pack still runs.
- An English-language OS for the VSS writer check, which reads `vssadmin list writers` output
- Domain membership for the system state restore window check. Without it that one check reports Unknown.

## Quick start

```powershell
# the whole audit, one report
.\New-BackupDRReport.ps1 -Path C:\Reports\BackupDR

# or one check at a time
.\Test-BackupEnvironment.ps1
.\Get-BackupJobReport.ps1
.\Test-BackupFreshness.ps1 -MaxAgeHours 26
.\Get-ShadowCopyReport.ps1
.\Get-VssWriterReport.ps1
.\Test-BackupTargetCapacity.ps1 -Target 'D:\','\\nas01\backups'
.\Test-SystemStateRestoreWindow.ps1
.\Test-RestorePointReadability.ps1 -Volume 'C:\' -FilePath 'Windows\System32\drivers\etc\hosts'
```

Every script returns objects, so they pipe and export. Every one that reports also takes `-OutputPath` and
writes a CSV.

## What each script does

| Script | Question it answers |
|---|---|
| `Test-BackupEnvironment.ps1` | Can this machine be audited at all, and is anything missing before I trust the rest? |
| `Get-BackupJobReport.ps1` | When did the last backup succeed, how old is it, and why did the last one fail? |
| `Test-BackupFreshness.ps1` | Is any backup source older than the threshold, or has it never succeeded? |
| `Get-ShadowCopyReport.ps1` | How many restore points exist per volume, and is shadow storage about to run out? |
| `Get-VssWriterReport.ps1` | Is any VSS writer failed, and does that writer matter for a server restore? |
| `Test-BackupTargetCapacity.ps1` | Is the backup target reachable, and is it about to fill up? |
| `Test-SystemStateRestoreWindow.ps1` | Is the newest system state backup still inside the AD tombstone lifetime, or has the restore window closed? |
| `Test-RestorePointReadability.ps1` | Can a restore point actually be read, and does the content match the point in time it claims? |
| `New-BackupDRReport.ps1` | All of the above, in one HTML report plus CSVs, exit code 2 on a High finding |

## The report

`report.html` is self-contained: no internet, no CDN, no JavaScript, so it opens on a server with no browser
extensions and can be attached to a ticket or handed to an auditor. Alongside it:

- `findings.csv` every finding with severity and the remediation
- `summary.json` machine, domain, counts and exit code, for monitoring
- `BackupJobs.csv`, `BackupFreshness.csv`, `ShadowCopies.csv`, `VssWriters.csv`, `BackupTargets.csv`,
  `RestoreWindow.csv`, `RestoreProof.csv`, `BackupEnvironment.csv`

Exit codes: `0` no High findings, `2` at least one High finding, `1` from an individual check that failed.

## What this pack does not prove

- It does not test a bare-metal restore, a Hyper-V or VMware restore, or a third-party product's own restore
  path. It proves that a shadow copy can be read and that the backup metadata says what it says.
- It does not read the contents of a Windows Server Backup image, a Veeam repository or any other product's
  store. On a server backed up by Veeam, Veritas or another product with its own repository, the job history,
  freshness, system state and restore proof rows report `Unknown` with the reason, not a failure: Windows Server
  Backup has no history there, and those checks only read Windows Server Backup and Windows shadow copies. To make
  the restore window exact, pass the date of your newest domain controller backup with `-SystemStateBackupDate`,
  and point `-Target` at the volume that holds your repository. The VSS writer, shadow storage, environment and
  tombstone lifetime checks apply unchanged, and the VSS writer check is usually where a failing Veeam or Veritas
  job shows itself first.
- The VSS writer check parses `vssadmin` output, so it needs an English OS.
- The restore window check needs domain membership and a system state backup it can see in `wbadmin`.

Where a check cannot see the truth it says Unknown rather than passing.

## Licence

Commercial licence: unlimited servers in one organisation, client servers included for MSPs.

Part of ITOpsKit: https://samirwave838.gumroad.com/l/itopskit-bundle
