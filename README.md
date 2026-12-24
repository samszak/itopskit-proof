# The Active Directory Admin Pack, run against a live domain

This repository holds the proof of the test, not the product. The pack itself is sold separately.

On 24 December 2026 all 13 files of the pack were run against a real Active Directory domain that was
built from nothing on a GitHub-hosted Ubuntu runner:

- Microsoft's Windows Server 2025 Datacenter Evaluation VHDX, converted to qcow2 and booted under QEMU
  with KVM
- the answer file and the first-boot scripts written into the image before the first boot
- promoted to the first domain controller of a fresh `lab.local` forest
- four OUs, four users, two groups, three computers, a locked account, a 30-day password age and a
  5-attempt lockout policy
- **13 of 13 scripts passed with no errors**

`docs/ad-pack-live-domain-transcripts.txt` is the full transcript: the summary table, the promotion log
from phase 1, and the output of every script.

## Repeating it

- `test/ad-lab/` is the harness: the answer file (`unattend-vhd.xml`), `phase1.ps1` which installs AD DS
  and promotes the forest, `continue.ps1` which builds the directory and runs the pack, `collector.py`
  which receives the transcripts over HTTP, and `SetupComplete.cmd` which starts it all.
- `.github/workflows/ad-lab-vhd.yml` is the runner: it downloads Microsoft's evaluation VHDX, converts
  it, mounts it with ntfs-3g over qemu-nbd, injects the harness, boots the VM with QEMU and KVM, and
  uploads the transcripts and screenshots as artifacts.

The pack scripts are not in this repository. Put your copy at `packs/ActiveDirectoryAdminPack/scripts/`
and dispatch the workflow: it will run them exactly as it ran the originals.

## About the password in the harness

`phase1.ps1`, `continue.ps1` and `unattend-vhd.xml` contain `Lab!Passw0rd2026`. It is the throwaway
password for the domain controller the workflow builds for about forty minutes on a runner and then
throws away, and it is the only credential in this repository. It unlocks nothing that still exists.

## The Windows Maintenance Pack, same idea

`docs/windows-maintenance-pack-run.txt` is the other pack, run on a real Windows Server 2025 runner on
24 December 2026: every one of its 13 scripts under PowerShell 7.6 and again under Windows PowerShell
5.1, 26 runs, 26 passing. The reports and the scripts that only read ran as they are; the three that
change the machine ran with `-WhatIf`. The harness for it is `.github/workflows/real-windows-test.yml`
in this repository, and it expects the pack at `packs/WindowsMaintenancePack/scripts/`.

That run found a real bug too: `Test-Environment.ps1` reported "Running on Windows: FAIL" under
Windows PowerShell 5.1, because it asked `$IsWindows`, which only exists in PowerShell 7, and PowerShell
reads `-and` and `-or` left to right. It asks the operating system now. Fixed in 1.1.1 and re-tested.

## What the run does not prove

- The five change scripts ran with `-WhatIf`. They planned their changes, printed them and logged them,
  and nothing in the test directory was modified. The seven read scripts ran for real.
- The domain was built that morning, so it has almost no history. One user signed in during the run, and
  the stale report correctly left that account out while flagging the three that never had. Every
  password was set the same day, so the expiry report shows four accounts with 29 days left. An
  administrator cannot fake older dates on Server 2025: the SAM owns `lastLogonTimestamp` and rejects
  writes to it, and a backdated `pwdLastSet` is rejected too.
- One domain controller, one functional level, no trusts, no fine-grained password policies beyond the
  default, no Exchange and no Entra Connect.
