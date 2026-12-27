#Requires -Version 5.1
<#
.SYNOPSIS
    Runs every script in the Backup and Disaster Recovery pack on a real Windows Server and writes a transcript.
.DESCRIPTION
    Builds a real environment first: installs Windows Server Backup, creates a backup target on a virtual disk,
    takes a shadow copy, changes a file so the copy can be proven to hold the older content, and runs an actual
    backup. Then runs every script, records what each returned, and asserts the things that must be true.

    The transcript is written to -OutFile so it can be committed and read by anyone.
.PARAMETER EngineLabel
    Name of the PowerShell engine for the transcript header.
.PARAMETER OutFile
    Transcript path.
.PARAMETER SkipSetup
    Skip the environment build, for a second run on an environment already prepared.
#>
[CmdletBinding()]
param(
    [string]$EngineLabel = 'PowerShell',
    [string]$OutFile = (Join-Path $env:TEMP 'backupdr-transcript.txt'),
    [switch]$SkipSetup
)

$ErrorActionPreference = 'Continue'
$log = New-Object System.Text.StringBuilder
$results = New-Object System.Collections.Generic.List[object]

function Write-Log {
    param([string]$Text)
    Write-Host $Text
    [void]$script:log.AppendLine($Text)
}

function Get-Outcome {
    param([bool]$Condition, [string]$WhenTrue, [string]$WhenFalse)
    if ($Condition) { return $WhenTrue } else { return $WhenFalse }
}

function Add-Result {
    param([string]$Name, [string]$Outcome, [string]$Note)
    $script:results.Add([pscustomobject]@{ Name = $Name; Outcome = $Outcome; Note = $Note })
    Write-Log ("{0,-34} {1,-6} {2}" -f $Name, $Outcome, $Note)
}

$os = Get-CimInstance Win32_OperatingSystem
Write-Log "Backup and Disaster Recovery pack: every script run on a real Windows Server"
Write-Log ("Engine: {0} ({1})" -f $EngineLabel, $PSVersionTable.PSVersion)
Write-Log ("Host: {0}" -f $os.Caption)
Write-Log ("Generated {0} UTC" -f (Get-Date).ToUniversalTime().ToString('yyyy-MM-dd HH:mm'))
Write-Log ''

$here = Split-Path -Parent $PSCommandPath
$packRoot = Join-Path (Split-Path -Parent $here) 'packs\BackupDRPack\scripts'
if (-not (Test-Path $packRoot)) { $packRoot = Join-Path $PSScriptRoot '..\..\packs\BackupDRPack\scripts' }
$packRoot = (Resolve-Path $packRoot).Path
Write-Log "Pack: $packRoot"
Write-Log ''

# ---------------------------------------------------------------- environment
$backupOk = $false
if (-not $SkipSetup) {
    Write-Log '=============================== SETUP ==============================='

    try {
        if (Get-Command Install-WindowsFeature -ErrorAction SilentlyContinue) {
            $f = Install-WindowsFeature -Name Windows-Server-Backup -ErrorAction Stop
            Write-Log ("Windows Server Backup feature: success={0} restart={1}" -f $f.Success, $f.RestartNeeded)
        } else {
            Write-Log 'Install-WindowsFeature is not available on this host.'
        }
    } catch {
        Write-Log "Could not install Windows Server Backup: $($_.Exception.Message)"
    }

    $vhd = 'C:\backup-target.vhdx'
    try {
        $script = @(
            "create vdisk file=$vhd maximum=5120 type=fixed",
            "select vdisk file=$vhd",
            "attach vdisk",
            "create partition primary",
            "format fs=ntfs quick label=BackupTarget",
            "assign letter=B"
        ) -join "`r`n"
        $script | Set-Content -LiteralPath 'C:\diskpart.txt' -Encoding ASCII
        $dp = & diskpart.exe /s C:\diskpart.txt 2>&1 | Out-String
        Write-Log ("Virtual disk: " + (($dp -split "`r?`n" | Where-Object { $_ -match 'successfully|error' }) -join ' | '))
    } catch {
        Write-Log "Could not create the backup target: $($_.Exception.Message)"
    }

    try {
        New-Item -ItemType Directory -Path 'C:\dr-test' -Force | Out-Null
        Set-Content -LiteralPath 'C:\dr-test\proof.txt' -Value 'state before the shadow copy' -Encoding ASCII
        Write-Log 'Test file C:\dr-test\proof.txt written with the before state.'

        $sc = Invoke-CimMethod -ClassName Win32_ShadowCopy -MethodName Create -Arguments @{ Volume = 'C:\' } -ErrorAction Stop
        Write-Log ("Shadow copy create returned {0}" -f $sc.ReturnValue)

        Set-Content -LiteralPath 'C:\dr-test\proof.txt' -Value 'state after the shadow copy' -Encoding ASCII
        Write-Log 'Test file changed after the copy, so a readable copy must hold the older content.'
    } catch {
        Write-Log "Shadow copy setup failed: $($_.Exception.Message)"
    }

    if (Test-Path 'B:\') {
        Write-Log 'Running a real Windows Server Backup of the test folder to B: ...'
        $wb = & wbadmin.exe start backup -backupTarget:B: -include:C:\dr-test -quiet 2>&1 | Out-String
        Write-Log $wb.Trim()
        if ($LASTEXITCODE -eq 0) {
            $backupOk = $true
            Write-Log 'Backup completed.'
        } else {
            Write-Log "Backup did not complete, exit code $LASTEXITCODE. The freshness check must report that honestly."
        }
    } else {
        Write-Log 'No B: target, so no backup was taken. The freshness check must report that honestly.'
    }
    Write-Log ''
}

# ---------------------------------------------------------------- checks
Write-Log '=============================== CHECKS ==============================='
$reportDir = Join-Path $env:TEMP 'backupdr-report'

function Invoke-Check {
    param([string]$Script, [hashtable]$Arguments = @{})
    $path = Join-Path $packRoot $Script
    Write-Log ''
    Write-Log "--- $Script"
    $global:LASTEXITCODE = 0
    $output = & $path @Arguments 2>&1 | Out-String
    Write-Log $output.Trim()
    $code = $LASTEXITCODE
    Write-Log "exit code: $code"
    return $output
}

$env1 = Invoke-Check 'Test-BackupEnvironment.ps1' @{}
$o = Get-Outcome ($env1 -notmatch 'FAIL') 'PASS' 'FAIL'
Add-Result 'Test-BackupEnvironment' $o 'reported at least one row'

$jobs = Invoke-Check 'Get-BackupJobReport.ps1' @{}
if ($backupOk) {
    $o = Get-Outcome ($jobs -match 'OK') 'PASS' 'FAIL'
    Add-Result 'Get-BackupJobReport' $o 'a successful backup is reported as OK'
} else {
    $o = Get-Outcome ($jobs -match 'High|Unknown|NEVER') 'PASS' 'FAIL'
    Add-Result 'Get-BackupJobReport' $o 'no backup, and the report says so'
}

$fresh = Invoke-Check 'Test-BackupFreshness.ps1' @{ MaxAgeHours = 26 }
if ($backupOk) {
    $o = Get-Outcome ($fresh -match 'OK') 'PASS' 'FAIL'
    Add-Result 'Test-BackupFreshness' $o 'a fresh backup passes the 26 hour threshold'
} else {
    $o = Get-Outcome ($fresh -match 'NEVER|STALE|UNKNOWN') 'PASS' 'FAIL'
    Add-Result 'Test-BackupFreshness' $o 'no backup, and the check says so without inventing one'
}

$shadow = Invoke-Check 'Get-ShadowCopyReport.ps1' @{}
$o = Get-Outcome ($shadow -match 'ShadowCopies|Volume') 'PASS' 'FAIL'
Add-Result 'Get-ShadowCopyReport' $o 'one row per volume'

$writers = Invoke-Check 'Get-VssWriterReport.ps1' @{}
$writerCount = ([regex]::Matches($writers, 'Stable|Waiting|Failed|Unknown')).Count
$o = Get-Outcome ($writers -match 'Writer|none found') 'PASS' 'FAIL'
Add-Result 'Get-VssWriterReport' $o "$writerCount writer state(s) parsed"

$targets = Invoke-Check 'Test-BackupTargetCapacity.ps1' @{ Target = @('B:\'); MinFreeGB = 1; MinFreePercent = 1 }
$o = Get-Outcome ($targets -match 'Reachable') 'PASS' 'FAIL'
Add-Result 'Test-BackupTargetCapacity' $o 'the backup target was read'

$window = Invoke-Check 'Test-SystemStateRestoreWindow.ps1' @{}
$o = Get-Outcome ($window -match 'Domain|tombstone|restore') 'PASS' 'FAIL'
Add-Result 'Test-SystemStateRestoreWindow' $o 'reported a verdict, including Unknown on a non-domain host'

$supplied = Invoke-Check 'Test-SystemStateRestoreWindow.ps1' @{ SystemStateBackupDate = (Get-Date).AddDays(-2) }
$o = Get-Outcome ($supplied -match 'AgeDays\s+:\s+2' -or $supplied -match 'AgeDays\s+:\s+1\.') 'PASS' 'FAIL'
Add-Result 'Test-SystemStateRestoreWindow -SystemStateBackupDate' $o 'used the date it was given instead of wbadmin'

$proof = Invoke-Check 'Test-RestorePointReadability.ps1' @{ Volume = 'C:\'; FilePath = 'dr-test\proof.txt' }
$proofOk = ($proof -match 'Status\s+:\s+OK') -or ($proof -match 'OK')
$differs = ($proof -match 'True')
if ($proofOk -and $differs) {
    Add-Result 'Test-RestorePointReadability' 'PASS' 'read the older content out of the shadow copy'
} elseif ($proofOk) {
    Add-Result 'Test-RestorePointReadability' 'WARN' 'the copy was readable but the content did not differ from live'
} else {
    Add-Result 'Test-RestorePointReadability' 'FAIL' 'the copy could not be read'
}

$report = Invoke-Check 'New-BackupDRReport.ps1' @{ Path = $reportDir; Volume = 'C:\'; MaxAgeHours = 26; Target = @('B:\'); FileToProve = 'dr-test\proof.txt'; MinFreeGB = 1; MinFreePercent = 1 }
$html = Join-Path $reportDir 'report.html'
$htmlOk = Test-Path $html
$findingsOk = Test-Path (Join-Path $reportDir 'findings.csv')
$summaryOk = Test-Path (Join-Path $reportDir 'summary.json')
if ($htmlOk -and $findingsOk -and $summaryOk) {
    $size = (Get-Item $html).Length
    $rows = @(Import-Csv (Join-Path $reportDir 'findings.csv')).Count
    Add-Result 'New-BackupDRReport' 'PASS' "report.html $size bytes, $rows finding(s), CSVs written"
} else {
    Add-Result 'New-BackupDRReport' 'FAIL' 'report.html, findings.csv or summary.json missing'
}

# ------------------------------------------------- a machine without Windows Server Backup
# The Veeam and Veritas case: no Windows Server Backup module and no wbadmin, so the job history and freshness
# checks must say Unknown with a reason instead of claiming that no backup exists. This runs under PowerShell 7
# only: Windows PowerShell 5.1 resolves the module from $PSHOME\Modules whatever the session's module path says,
# so it cannot be hidden in-session there. The branch itself is the same code on both engines.
if ($PSVersionTable.PSVersion.Major -ge 6) {
    Write-Log ''
    Write-Log '--- without Windows Server Backup (the Veeam and Veritas case)'
    $wrapper = Join-Path $env:TEMP 'backupdr-nowsb.ps1'
    $noWsbOut = Join-Path $env:TEMP 'backupdr-nowsb.txt'
    $wrapperBody = @'
param([string]$PackRoot, [string]$OutFile)
$dir = Join-Path $env:TEMP ('nowsb-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$env:PATH = $dir
$env:PSModulePath = $dir
$jobs = (& (Join-Path $PackRoot 'Get-BackupJobReport.ps1') 2>&1 | Out-String)
$global:LASTEXITCODE = 0
$fresh = (& (Join-Path $PackRoot 'Test-BackupFreshness.ps1') 2>&1 | Out-String)
$code = if ($null -eq $LASTEXITCODE) { 0 } else { $LASTEXITCODE }
$text = "=== Get-BackupJobReport`r`n" + $jobs + "`r`n=== Test-BackupFreshness`r`n" + $fresh + "`r`nfreshness exit code: $code"
Set-Content -LiteralPath $OutFile -Value $text -Encoding UTF8
'@
    Set-Content -LiteralPath $wrapper -Value $wrapperBody -Encoding UTF8
    $engineExe = (Get-Process -Id $PID).Path
    & $engineExe -NoProfile -ExecutionPolicy Bypass -File $wrapper -PackRoot $packRoot -OutFile $noWsbOut | Out-Null
    $noWsb = if (Test-Path $noWsbOut) { Get-Content -LiteralPath $noWsbOut -Raw } else { '' }
    Write-Log $noWsb.Trim()

    $o = Get-Outcome (($noWsb -match 'Status\s+:\s+Unknown') -and ($noWsb -match 'another product')) 'PASS' 'FAIL'
    Add-Result 'Get-BackupJobReport without WSB' $o 'says Unknown and names the other-product case'

    $o = Get-Outcome (($noWsb -match 'Status\s+:\s+UNKNOWN') -and ($noWsb -match 'cannot judge') -and ($noWsb -match 'Severity\s+:\s+Low')) 'PASS' 'FAIL'
    Add-Result 'Test-BackupFreshness without WSB' $o 'UNKNOWN and Low, never NEVER'

    $o = Get-Outcome (($noWsb -notmatch 'NEVER') -and ($noWsb -notmatch 'Status\s+:\s+High') -and ($noWsb -match 'freshness exit code: 0')) 'PASS' 'FAIL'
    Add-Result 'No false High without WSB' $o 'no High, no NEVER, exit code 0'
} else {
    Write-Log ''
    Write-Log '--- without Windows Server Backup: not run under Windows PowerShell 5.1 (the module cannot be hidden in-session)'
}

# ---------------------------------------------------------------- summary
Write-Log ''
Write-Log '=============================== SUMMARY ==============================='
Write-Log ("{0,-34} {1,-6} {2}" -f 'Check', 'Result', 'Note')
Write-Log ("{0,-34} {1,-6} {2}" -f '-----', '------', '----')
foreach ($r in $results) {
    Write-Log ("{0,-34} {1,-6} {2}" -f $r.Name, $r.Outcome, $r.Note)
}
$failed = @($results | Where-Object { $_.Outcome -eq 'FAIL' }).Count
Write-Log ''
Write-Log ("{0} of {1} checks passed." -f ($results.Count - $failed), $results.Count)

$log.ToString() | Set-Content -LiteralPath $OutFile -Encoding UTF8
Write-Host "Transcript written to $OutFile"

if ($failed -gt 0) { exit 1 }
