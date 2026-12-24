# Runs as SYSTEM at startup after the promotion reboot.
# Waits for the directory, builds a small but real set of objects, runs every AD pack script, sends the
# transcripts to the collector on the host, and marks the run done.
$ErrorActionPreference = 'Continue'
$dir = 'C:\Windows\Setup\Scripts'
$log = Join-Path $dir 'phase2.log'

function Send-File {
    param([string]$Name, [string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    for ($i = 0; $i -lt 5; $i++) {
        try {
            Invoke-RestMethod -Uri "http://10.0.2.2:8000/upload?name=$Name" -Method Post -InFile $Path -TimeoutSec 120 | Out-Null
            return
        } catch {
            Start-Sleep -Seconds 10
        }
    }
    Add-Content -Path $log -Value "could not send ${Name}"
}

try { Start-Transcript -Path $log -Force | Out-Null } catch { }

# The scheduled task is onstart: wait until the domain answers.
$domain = $null
for ($i = 0; $i -lt 90; $i++) {
    try {
        Import-Module ActiveDirectory -ErrorAction Stop
        $domain = Get-ADDomain -ErrorAction Stop
        break
    } catch {
        Write-Host "waiting for the directory: $($_.Exception.Message)"
        Start-Sleep -Seconds 10
    }
}
if (-not $domain) {
    Write-Host 'the directory never answered'
    try { Stop-Transcript | Out-Null } catch { }
    Send-File -Name 'phase2.log' -Path $log
    'FAILED: no directory' | Set-Content -Path (Join-Path $dir 'DONE.txt')
    Send-File -Name 'DONE' -Path (Join-Path $dir 'DONE.txt')
    exit 1
}

Write-Host "domain: $($domain.DNSRoot)  mode: $($domain.DomainMode)  DC: $($env:COMPUTERNAME)"
Get-ADDomainController | Format-List Name, Domain, IsGlobalCatalog, OperatingSystem | Out-String | Write-Host

# --- a small directory worth reporting on ---------------------------------
$base = $domain.DistinguishedName
try {
    New-ADOrganizationalUnit -Name 'Lab' -Path $base -ProtectedFromAccidentalDeletion $false -ErrorAction Stop
    New-ADOrganizationalUnit -Name 'Users' -Path "OU=Lab,$base" -ProtectedFromAccidentalDeletion $false -ErrorAction Stop
    New-ADOrganizationalUnit -Name 'Computers' -Path "OU=Lab,$base" -ProtectedFromAccidentalDeletion $false -ErrorAction Stop
    New-ADOrganizationalUnit -Name 'Disabled' -Path "OU=Lab,$base" -ProtectedFromAccidentalDeletion $false -ErrorAction Stop
    Write-Host 'created OUs'
} catch { Write-Host "OU creation: $($_.Exception.Message)" }

$pw = ConvertTo-SecureString 'Lab!Passw0rd2026' -AsPlainText -Force
$people = @(
    @{ Name = 'Sara Adel'; Sam = 'sadel'; Dept = 'IT'; Title = 'Systems Administrator'; Days = 5 },
    @{ Name = 'Omar Fathy'; Sam = 'ofathy'; Dept = 'Finance'; Title = 'Accountant'; Days = 400 },
    @{ Name = 'Nada Hosny'; Sam = 'nhosny'; Dept = 'HR'; Title = 'Recruiter'; Days = 120 },
    @{ Name = 'Khaled Sami'; Sam = 'ksami'; Dept = 'IT'; Title = 'Helpdesk'; Days = 30 }
)
foreach ($p in $people) {
    try {
        $user = New-ADUser -Name $p.Name -SamAccountName $p.Sam -UserPrincipalName "$($p.Sam)@lab.local" `
            -Path "OU=Users,OU=Lab,$base" -Department $p.Dept -Title $p.Title `
            -AccountPassword $pw -Enabled $true -ChangePasswordAtLogon $false -ErrorAction Stop -PassThru
        $stamp = (Get-Date).AddDays(-1 * $p.Days)
        # lastLogonTimestamp and pwdLastSet are SAM-owned attributes, so they are written one at a time:
        # a refusal on one must not take the other down with it.
        try {
            $user | Set-ADUser -Replace @{ lastLogonTimestamp = $stamp.ToFileTime() } -ErrorAction Stop
            Write-Host "  lastLogonTimestamp set to $($stamp.ToString('yyyy-MM-dd'))"
        } catch { Write-Host "  lastLogonTimestamp refused: $($_.Exception.Message)" }
        try {
            $user | Set-ADUser -Replace @{ pwdLastSet = $stamp.ToFileTime() } -ErrorAction Stop
            Write-Host "  pwdLastSet set to $($stamp.ToString('yyyy-MM-dd'))"
        } catch { Write-Host "  pwdLastSet refused: $($_.Exception.Message)" }
        Write-Host "created $($p.Sam)"
    } catch { Write-Host "user $($p.Sam): $($_.Exception.Message)" }
}

try {
    New-ADGroup -Name 'Lab-Admins' -SamAccountName 'Lab-Admins' -GroupScope Global -GroupCategory Security -Path "OU=Users,OU=Lab,$base" -ErrorAction Stop
    Add-ADGroupMember -Identity 'Lab-Admins' -Members 'sadel', 'ksami' -ErrorAction Stop
    New-ADGroup -Name 'Lab-Finance' -SamAccountName 'Lab-Finance' -GroupScope Global -GroupCategory Security -Path "OU=Users,OU=Lab,$base" -ErrorAction Stop
    Add-ADGroupMember -Identity 'Lab-Finance' -Members 'ofathy' -ErrorAction Stop
    Add-ADGroupMember -Identity 'Domain Admins' -Members 'sadel' -ErrorAction Stop
    Write-Host 'created groups and memberships'
} catch { Write-Host "groups: $($_.Exception.Message)" }

$machines = @(
    @{ Name = 'LABPC01'; OS = 'Windows 10 Pro'; Version = '10.0 (19045)' },
    @{ Name = 'LABPC02'; OS = 'Windows 11 Pro'; Version = '10.0 (22631)' },
    @{ Name = 'LABSRV01'; OS = 'Windows Server 2016 Standard'; Version = '10.0 (14393)' }
)
foreach ($m in $machines) {
    try {
        New-ADComputer -Name $m.Name -SamAccountName $m.Name -Path "OU=Computers,OU=Lab,$base" -Enabled $true -ErrorAction Stop
        # The stale-computer report reads the operating system to place the machine in its lifecycle.
        try {
            Set-ADComputer -Identity $m.Name -Replace @{ operatingSystem = $m.OS; operatingSystemVersion = $m.Version } -ErrorAction Stop
        } catch { Write-Host "  operating system on $($m.Name): $($_.Exception.Message)" }
        Write-Host "created computer $($m.Name) ($($m.OS))"
    } catch { Write-Host "computer $($m.Name): $($_.Exception.Message)" }
}

# A stale computer: last logon a year ago.
try {
    $pc = Get-ADComputer -Identity 'LABPC02'
    $pc | Set-ADComputer -Replace @{ lastLogonTimestamp = (Get-Date).AddDays(-400).ToFileTime() } -ErrorAction Stop
    Write-Host 'aged LABPC02 by 400 days'
} catch { Write-Host "aging computer: $($_.Exception.Message)" }

# A locked account to unlock.
# A new forest never locks accounts out (threshold 0), so set a policy first, then fail the bind for real.
try {
    # A 30 day maximum age is what most organisations run, and it gives the expiry report something to
    # report the same day: every password set today expires in 30 days.
    Set-ADDefaultDomainPasswordPolicy -Identity $domain.DNSRoot -LockoutThreshold 5 `
        -LockoutDuration (New-TimeSpan -Minutes 30) -LockoutObservationWindow (New-TimeSpan -Minutes 30) `
        -MaxPasswordAge (New-TimeSpan -Days 30) -ErrorAction Stop
    Write-Host 'password policy: 30 day maximum age, lockout 5 attempts for 30 minutes'
} catch { Write-Host "lockout policy: $($_.Exception.Message)" }
try {
    $bad = ConvertTo-SecureString 'definitely-not-it-1!' -AsPlainText -Force
    foreach ($n in 1..8) {
        try {
            $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$($domain.DNSRoot)", "LAB\nhosny", $bad)
            $null = $entry.NativeObject   # a bind is what counts the bad password
        } catch { }
    }
    $locked = (Get-ADUser nhosny -Properties LockedOut).LockedOut
    if (-not $locked) {
        Set-ADUser nhosny -Replace @{ lockoutTime = (Get-Date).ToFileTime() } -ErrorAction Stop
        $locked = (Get-ADUser nhosny -Properties LockedOut).LockedOut
    }
    Write-Host "nhosny locked out: $locked"
} catch { Write-Host "lockout: $($_.Exception.Message)" }

# A real sign-in, so the directory fills in lastLogonTimestamp itself. An administrator cannot write
# that attribute on Server 2025 (the SAM owns it), but a logon can.
try {
    $cred = New-Object System.Management.Automation.PSCredential('LAB\sadel', $pw)
    $session = New-PSSession -ComputerName $env:COMPUTERNAME -Credential $cred -ErrorAction Stop
    Remove-PSSession -Session $session
    Start-Sleep -Seconds 3
    $signedIn = Get-ADUser sadel -Properties LastLogonDate
    Write-Host "sadel signed in, LastLogonDate now: $($signedIn.LastLogonDate)"
} catch { Write-Host "sadel sign-in: $($_.Exception.Message)" }

# A csv for Sync-ADGroupMembership. The script reads a SamAccountName column, so the header matters.
# nhosny is not in the group yet, so the run has one member to plan.
$csv = Join-Path $dir 'members.csv'
@'
SamAccountName
sadel
nhosny
'@ | Set-Content -Path $csv -Encoding ASCII

# --- run every script in the pack ----------------------------------------
$scriptDir = Join-Path $dir 'scripts'
$results = @()
$cases = @(
    @{ Name = 'Test-Environment'; Params = @{}; Mode = 'run' },
    @{ Name = 'Test-ADHealth'; Params = @{}; Mode = 'run' },
    @{ Name = 'Get-ADStaleUserReport'; Params = @{ DaysInactive = 90 }; Mode = 'run' },
    @{ Name = 'Get-ADStaleComputerReport'; Params = @{ DaysInactive = 90 }; Mode = 'run' },
    @{ Name = 'Get-ADPasswordExpiryReport'; Params = @{ DaysAhead = 45 }; Mode = 'run' },
    @{ Name = 'Get-ADPasswordPolicyReport'; Params = @{}; Mode = 'run' },
    @{ Name = 'Get-ADPrivilegedAccessReport'; Params = @{}; Mode = 'run' },
    @{ Name = 'Get-ADGroupMembershipReport'; Params = @{ Identity = 'Lab-Admins' }; Mode = 'run' },
    @{ Name = 'Unlock-ADAccountBulk'; Params = @{ Identity = @('nhosny') }; Mode = 'whatif' },
    @{ Name = 'Disable-ADStaleUser'; Params = @{ DaysInactive = 90; SamAccountName = @('ofathy'); TargetOU = "OU=Disabled,OU=Lab,$base" }; Mode = 'whatif' },
    @{ Name = 'Set-ADUserOffboarding'; Params = @{ Identity = 'ofathy'; TargetOU = "OU=Disabled,OU=Lab,$base" }; Mode = 'whatif' },
    @{ Name = 'New-ADUserOnboarding'; Params = @{ FirstName = 'Test'; LastName = 'Starter'; OrganizationalUnit = "OU=Users,OU=Lab,$base"; Department = 'IT'; Title = 'Lab'; Group = @('Lab-Admins') }; Mode = 'whatif' },
    @{ Name = 'Sync-ADGroupMembership'; Params = @{ GroupName = 'Lab-Admins'; CsvPath = $csv }; Mode = 'whatif' }
)

foreach ($case in $cases) {
    $path = Join-Path $scriptDir ($case.Name + '.ps1')
    $out = Join-Path $dir ($case.Name + '.txt')
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('=' * 78)
    $lines.Add("$($case.Name)  mode=$($case.Mode)")
    $lines.Add('=' * 78)
    $lines.Add("PowerShell : $($PSVersionTable.PSVersion)")
    $lines.Add("Machine    : $env:COMPUTERNAME")
    if (-not (Test-Path -LiteralPath $path)) {
        $lines.Add('SCRIPT NOT FOUND')
        $lines | Set-Content -Path $out -Encoding UTF8
        Send-File -Name ($case.Name + '.txt') -Path $out
        $results += [pscustomobject]@{ Script = $case.Name; Result = 'MISSING'; Errors = 0 }
        continue
    }
    $params = @{}
    foreach ($k in $case.Params.Keys) { $params[$k] = $case.Params[$k] }
    if ($case.Mode -eq 'whatif') { $params['WhatIf'] = $true }
    $caught = $null
    $raw = @()
    $started = Get-Date
    # 6>&1 matters: these scripts report through Write-Host, which is the information stream,
    # and without it the transcript would come back empty.
    try { $raw = & $path @params 6>&1 2>&1 } catch { $caught = $_ }
    $seconds = [int]((Get-Date) - $started).TotalSeconds
    $errors = @($raw | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
    $output = @($raw | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    if ($output.Count -gt 0) { foreach ($l in (($output | Out-String -Width 200) -split "`r?`n")) { $lines.Add($l) } }
    foreach ($e in $errors) { $lines.Add("ERROR: $($e.Exception.Message)") }
    if ($caught) { $lines.Add("THREW: $($caught.Exception.Message)") }
    $result = if ($caught -or $errors.Count -gt 0) { 'FAIL' } else { 'PASS' }
    $lines.Add('')
    $lines.Add("Duration   : ${seconds}s")
    $lines.Add("Errors     : $($errors.Count)")
    $lines.Add("Result     : $result")
    $lines | Set-Content -Path $out -Encoding UTF8
    Send-File -Name ($case.Name + '.txt') -Path $out
    $results += [pscustomobject]@{ Script = $case.Name; Mode = $case.Mode; Result = $result; Errors = $errors.Count; Seconds = $seconds }
}

$summary = $results | Format-Table -AutoSize | Out-String -Width 160
Write-Host $summary
$summary | Set-Content -Path (Join-Path $dir 'summary.txt') -Encoding UTF8
Send-File -Name 'summary.txt' -Path (Join-Path $dir 'summary.txt')

try { Stop-Transcript | Out-Null } catch { }
Send-File -Name 'phase2.log' -Path $log

$failed = @($results | Where-Object { $_.Result -ne 'PASS' }).Count
"done, failed=$failed" | Set-Content -Path (Join-Path $dir 'DONE.txt') -Encoding UTF8
Send-File -Name 'DONE' -Path (Join-Path $dir 'DONE.txt')
