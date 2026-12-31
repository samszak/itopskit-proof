# ITOpsKit

I write PowerShell for Windows admins. This repository is the proof behind the packs I sell: the transcript of
every test run, and the report screenshots. The scripts themselves are in the packs, not here.

The packs are sold on Gumroad. The free module is on the PowerShell Gallery.

## The free module

```powershell
Install-Module ITOpsKit -Scope CurrentUser
```

Three read-only checks a support engineer runs first:

| Command | What it answers |
|---|---|
| `Get-SystemHealthReport` | Is this PC slow because of RAM, disk, CPU or something running on it? |
| `Get-EventLogDigest` | Is there one real problem in the logs, or fifty noisy ones? |
| `Test-PendingReboot` | Is Windows waiting for a reboot, and which check proves it? |

MIT licensed, no dependencies, no telemetry. https://www.powershellgallery.com/packages/ITOpsKit

The module also lists the paid packs from the console, so you can read a pack page without hunting for it:

```powershell
Show-ITOpsKitPack
```

## Free sample

Two of those three checks, written out as plain scripts you can read before installing anything, are free:
https://gumroad.com/l/plnxky

## The packs

Six audit packs, $19 each, $59 for all six (the six bought separately are $114): https://gumroad.com/l/itopskit-bundle

Two packs are sold on their own because they do a job instead of writing a report: PC Swap and Disk Cleanup.

| Pack | Scripts | What it finds |
|---|---|---|
| [Windows Maintenance](https://gumroad.com/l/zinxsgu) | 12 | Disk space, patches, services, event logs, pending reboot, temp cleanup, support bundle |
| [Active Directory Admin](https://gumroad.com/l/zhjdrs) | 12 | Stale users and computers, password expiry and policy, privileged groups, leavers, bulk unlock |
| [DHCP and DNS Reporting](https://gumroad.com/l/dns-dhcp-audit) | 8 | Scopes near full, zones accepting unsecured updates, stale records, dead DNS servers clients use |
| [Certificate Expiry and IIS Binding Audit](https://gumroad.com/l/cert-iis-audit) | 5 | Certificates about to expire, bindings pointing at missing certificates, what each HTTPS endpoint serves |
| [File Server Access Audit](https://gumroad.com/l/file-server-access-audit) | 5 | Share and NTFS permissions, deleted accounts that still hold access, who has access to what |
| [Backup and Disaster Recovery Audit](https://gumroad.com/l/backup-dr-audit) | 9 | Backup job age and last failure, shadow copy age and storage, VSS writer state, target capacity, system state restore window, and a restore proof that reads a file out of a shadow copy |
| [PC Swap](https://gumroad.com/l/pc-swap) | 2 | Carries a Windows profile to a new PC (files, Outlook signatures, bookmarks, mapped drives), then names every file, signature, bookmark and drive that did not arrive |
| [Disk Cleanup](https://gumroad.com/l/disk-cleanup) | 2 | Clears seven named junk locations and old user profiles, refuses junctions and system folders, and reports the bytes each target gave back |

Every pack is read-only where it can be and takes `-WhatIf` where it changes something. Each one writes an HTML
report plus CSV, and exits with code 2 when a High finding exists so an RMM can alert on it.

## What was actually run

### Disk Cleanup Pack, on two real Windows images

30 checks, 30 passed, on Windows Server 2022 and again on Windows Server 2025, under PowerShell 7.4.6. The run
plants junk in the real locations on a live machine, then checks the three things that matter.

The read-only report measures it and deletes nothing. The dry run measures it again, writes its journal and
still deletes nothing. The real run removes every planted file, leaves a file sitting behind a junction in the
same folder untouched, deletes the 200-day-old profile, keeps the 10-day-old one, keeps a profile whose folder
is a junction, and leaves a file that is younger than the age limit alone. Then the guard rails: a target that
is a junction is refused with the reason, an excluded target is reported as excluded, an invented target name
is rejected before anything runs, and `cmd.exe` is still there afterwards.

- Windows Server 2022: [`docs/disk-cleanup-powershell-7-windows-2022.txt`](docs/disk-cleanup-powershell-7-windows-2022.txt)
- Windows Server 2025: [`docs/disk-cleanup-powershell-7-windows-2025.txt`](docs/disk-cleanup-powershell-7-windows-2025.txt)

### PC Swap Pack, on two real Windows images

31 checks, 31 passed, on Windows Server 2022 and again on Windows Server 2025, under PowerShell 7.4.6. Two real
profile trees, built on the runner: an old profile with five files across Documents, Desktop and Pictures, two
Outlook signature files, three bookmarks and a mapped drive, and a new profile missing some of it.

The run covers the verifier finding the mess (missing files, a truncated file, a same-size different file, two
missing bookmark URLs, a missing mapped drive, both missing signatures), `-WhatIf` copying nothing, the copy
leaving every conflict alone, the journal, and the verifier reading clean afterwards except for the conflicts it
refused to overwrite. The `-ReplaceIfSmaller` switch is covered too.

- Windows Server 2022: [`docs/pc-swap-powershell-7-windows-2022.txt`](docs/pc-swap-powershell-7-windows-2022.txt)
- Windows Server 2025: [`docs/pc-swap-powershell-7-windows-2025.txt`](docs/pc-swap-powershell-7-windows-2025.txt)

The free edition of the same verifier ran 13 checks with 13 passing on both images:
[`docs/pc-swap-free-powershell-7-windows-2022.txt`](docs/pc-swap-free-powershell-7-windows-2022.txt),
[`docs/pc-swap-free-powershell-7-windows-2025.txt`](docs/pc-swap-free-powershell-7-windows-2025.txt).

### Active Directory Admin Pack, on a live domain

Windows Server 2025 Datacenter Evaluation, built from Microsoft's own evaluation image on a GitHub runner under
QEMU with KVM, promoted to the first domain controller of a fresh `lab.local` forest with four OUs, four users,
two groups, three computers, a locked account, a 30-day password age and a 5-attempt lockout policy.

```
Script                       Mode   Result Errors Seconds
------                       ----   ------ ------ -------
Test-Environment             run    PASS        0       3
Test-ADHealth                run    PASS        0       6
Get-ADStaleUserReport        run    PASS        0       1
Get-ADStaleComputerReport    run    PASS        0       1
Get-ADPasswordExpiryReport   run    PASS        0       0
Get-ADPasswordPolicyReport   run    PASS        0       0
Get-ADPrivilegedAccessReport run    PASS        0       9
Get-ADGroupMembershipReport  run    PASS        0       1
Unlock-ADAccountBulk         whatif PASS        0       1
Disable-ADStaleUser          whatif PASS        0       0
Set-ADUserOffboarding        whatif PASS        0       0
New-ADUserOnboarding         whatif PASS        0       1
Sync-ADGroupMembership       whatif PASS        0       1
```

13 of 13 passed. Full transcript: [`docs/ad-pack-live-domain-transcripts.txt`](docs/ad-pack-live-domain-transcripts.txt).

### Windows Maintenance Pack, on a real Windows Server 2025 runner

Every script under PowerShell 7.6 and again under Windows PowerShell 5.1: 13 scripts, 26 runs, 26 passing.

```
Clear-PrintQueue             PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Clear-SafeTemp               PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Export-InstalledSoftware     PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Get-DiskSpaceReport          PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Get-EventLogDigest           PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Get-StartupInventory         PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Get-SystemHealthReport       PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Get-UpdateStatus             PowerShell 7: PASS  Windows PowerShell 5.1: PASS
New-SupportBundle            PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Repair-StoppedService        PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Test-Environment             PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Test-NetworkPath             PowerShell 7: PASS  Windows PowerShell 5.1: PASS
Test-PendingReboot           PowerShell 7: PASS  Windows PowerShell 5.1: PASS
```

Full transcript: [`docs/windows-maintenance-pack-run.txt`](docs/windows-maintenance-pack-run.txt).

### DHCP and DNS Reporting Pack

70 checks passed on Windows Server 2025 and Windows Server 2022, under PowerShell 5.1 and 7, against a lab with
three real scopes and six real zones.

![DHCP and DNS report](docs/img/dns-dhcp-report.png)

### Certificate Expiry and IIS Binding Audit

53 checks passed on Windows Server 2025 and Windows Server 2022, under PowerShell 5.1 and 7.

![Certificate and IIS report](docs/img/cert-iis-report.png)

### File Server Access Audit

25 checks passed on Windows Server 2025 and Windows Server 2022, under PowerShell 5.1 and 7.

![File Server Access report](docs/img/file-access-report.png)

### Backup and Disaster Recovery Pack

Two runs on a GitHub-hosted Windows Server 2022 runner, one under PowerShell 7.6.11 and one under Windows
PowerShell 5.1. 9 of 9 checks passed in both.

The restore proof is the part that matters: the harness writes a file, takes a shadow copy, changes the live
file, then mounts the shadow copy read-only and reads the file back out of it. The bytes come back and the hash
differs from the live file, so the copy really holds the earlier content:

```
ShadowHash             : 1E8DEABE25D95D433FCA8E0D96DB4CE006E3EE61DAA5BD9250A80B4630A43B5D
LiveHash               : DC047964AC6BE0C3E0067BD068578BC9B9715FC771C6DE1A7812588ABFE989E4
ContentDiffersFromLive : True
Status                 : OK
```

Full transcript, including the warnings the run printed:
[`docs/backup-dr-pack-windows-server-transcripts.txt`](docs/backup-dr-pack-windows-server-transcripts.txt).

## What these runs do not prove

- The scripts that change something ran with `-WhatIf`: they planned their changes, printed them and logged
  them, and nothing was modified. The read-only scripts ran for real.
- The domain was built that morning, so it has almost no history. One user signed in during the run, and the
  stale report correctly left that account out while flagging the three that never had.
- One domain controller, one functional level, no trusts, no fine-grained password policies beyond the default,
  no Exchange and no Entra Connect.
- The restore proof shows a shadow copy can be read and holds earlier content. It does not test a bare-metal
  restore, a hypervisor restore, or a third-party backup product's own restore path.
- The Backup and DR pack reads Windows Server Backup and Windows shadow copies. On a server backed up by Veeam,
  Veritas or another product with its own repository, the job history, freshness, system state and restore proof
  rows report `Unknown` with that reason rather than a failure. Pass `-SystemStateBackupDate` and `-Target` to make
  the restore window and the target check exact for that server.
- Every pack was tested on Windows Server. Windows 10 and 11 are supported for the client-side scripts, but the
  transcripts here are server runs.

## Repeating a run

The harnesses are not published: the packs are sold, and a harness is the pack. What is published is the record
each run produced, linked in every section above. A buyer who wants a run repeated on their own image can ask.

## Licence

The packs are sold with a commercial licence: unlimited machines in one organisation, client servers included for
MSPs. The free module and the sample scripts are MIT.
