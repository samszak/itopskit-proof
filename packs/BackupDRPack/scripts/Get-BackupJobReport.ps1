#Requires -Version 5.1
<#
.SYNOPSIS
    Reports the last Windows Server Backup result, how old it is, and why the last one failed.
.DESCRIPTION
    Read-only. Prefers the WindowsServerBackup module for structured data, then the backup event log for the
    failure reason, then wbadmin output as a last resort. Nothing is started, stopped or changed.
.PARAMETER Days
    How far back to read the backup event log. Default 30.
.PARAMETER OutputPath
    Optional folder. Writes BackupJobs.csv there.
.EXAMPLE
    .\Get-BackupJobReport.ps1
.EXAMPLE
    .\Get-BackupJobReport.ps1 -Days 90 -OutputPath C:\Reports
.OUTPUTS
    One object per backup source: Source, LastSuccess, AgeHours, NextBackup, Versions, LastFailure,
    LastFailureReason, Status, Detail.
.LINK
    https://samirwave838.gumroad.com/l/itopskit-bundle
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 3650)][int]$Days = 30,
    [string]$OutputPath
)

if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    throw 'This pack audits Windows Server backup. It only runs on Windows.'
}

$result = New-Object 'System.Collections.Generic.List[object]'

$summary = $null
Import-Module WindowsServerBackup -ErrorAction SilentlyContinue
if (Get-Command -Name Get-WBSummary -ErrorAction SilentlyContinue) {
    try { $summary = Get-WBSummary -ErrorAction Stop } catch { $summary = $null }
}

$failure = $null
try {
    $events = Get-WinEvent -LogName 'Microsoft-Windows-Backup' -MaxEvents 400 -ErrorAction Stop |
        Where-Object { $_.TimeCreated -ge (Get-Date).AddDays(-$Days) }
    $failure = $events |
        Where-Object { $_.LevelDisplayName -in @('Error', 'Warning', 'Critical') } |
        Sort-Object TimeCreated -Descending |
        Select-Object -First 1
} catch {
    Write-Verbose "Could not read the backup event log: $($_.Exception.Message)"
}

$failureReason = $null
if ($failure) {
    $failureReason = ($failure.Message -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 3) -join ' '
}
$failureTime = if ($failure) { $failure.TimeCreated } else { $null }

if ($summary) {
    $props = $summary.PSObject.Properties.Name
    $lastSuccess = if ($props -contains 'LastSuccessfulBackupTime') { $summary.LastSuccessfulBackupTime } else { $null }
    $lastBackup = if ($props -contains 'LastBackupTime') { $summary.LastBackupTime } else { $null }
    $target = if ($props -contains 'LastBackupTarget') { $summary.LastBackupTarget } else { $null }
    $versions = if ($props -contains 'NumberOfVersions') { $summary.NumberOfVersions } else { $null }
    $next = if ($props -contains 'NextBackupTime') { $summary.NextBackupTime } else { $null }
    $hr = if ($props -contains 'LastBackupResultHR') { $summary.LastBackupResultHR } else { $null }

    $ageHours = if ($lastSuccess) { [math]::Round(((Get-Date) - $lastSuccess).TotalHours, 1) } else { $null }
    $status = 'OK'
    $detail = 'Windows Server Backup reports a successful run.'
    if (-not $lastSuccess) {
        $status = 'Unknown'
        $detail = 'Windows Server Backup is installed but has no successful run recorded. If this server is backed up by another product, such as Veeam or Veritas, that is expected: this check reads Windows Server Backup only.'
    } elseif ($hr -and $hr -ne 0 -and $lastBackup -and $lastBackup -gt $lastSuccess) {
        $status = 'High'
        $detail = 'The most recent run failed after the last success.'
    }

    $result.Add([pscustomobject]@{
        Source            = if ($target) { $target } else { 'Windows Server Backup' }
        LastSuccess       = $lastSuccess
        AgeHours          = $ageHours
        NextBackup        = $next
        Versions          = $versions
        LastFailure       = $failureTime
        LastFailureReason = $failureReason
        Status            = $status
        Detail            = $detail
    })
} else {
    $wbadmin = Get-Command -Name wbadmin.exe -ErrorAction SilentlyContinue
    if (-not $wbadmin) {
        $result.Add([pscustomobject]@{
            Source            = 'Windows Server Backup'
            LastSuccess       = $null
            AgeHours          = $null
            NextBackup        = $null
            Versions          = $null
            LastFailure       = $failureTime
            LastFailureReason = $failureReason
            Status            = 'Unknown'
            Detail            = 'Windows Server Backup is not installed, so there is no job history to read. If this server is backed up by another product, such as Veeam or Veritas, that is expected: this check reads Windows Server Backup only. The VSS and target checks still apply.'
        })
    } else {
        $out = & wbadmin.exe get versions 2>&1
        $text = ($out | Out-String)
        if ($text -match 'There is no backup|No backup versions') {
            $result.Add([pscustomobject]@{
                Source            = 'Windows Server Backup'
                LastSuccess       = $null
                AgeHours          = $null
                NextBackup        = $null
                Versions          = 0
                LastFailure       = $failureTime
                LastFailureReason = $failureReason
                Status            = 'High'
                Detail            = 'wbadmin reports no backup versions on the configured target.'
            })
        } else {
            $dates = [regex]::Matches($text, '\d{1,2}/\d{1,2}/\d{4}-\d{1,2}:\d{2}') | ForEach-Object { $_.Value } | Sort-Object -Unique
            $last = $null
            foreach ($d in $dates) {
                $parsed = [datetime]::MinValue
                if ([datetime]::TryParse($d, [ref]$parsed)) { if (-not $last -or $parsed -gt $last) { $last = $parsed } }
            }
            $result.Add([pscustomobject]@{
                Source            = 'Windows Server Backup'
                LastSuccess       = $last
                AgeHours          = if ($last) { [math]::Round(((Get-Date) - $last).TotalHours, 1) } else { $null }
                NextBackup        = $null
                Versions          = $dates.Count
                LastFailure       = $failureTime
                LastFailureReason = $failureReason
                Status            = if ($last) { 'OK' } else { 'Unknown' }
                Detail            = 'Read from wbadmin get versions. Parsing is English only; install the WindowsServerBackup module for structured data.'
            })
        }
    }
}

$result | ForEach-Object { $_ }

if ($OutputPath) {
    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $csv = Join-Path $OutputPath 'BackupJobs.csv'
    $result | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    Write-Verbose "Wrote $csv"
}
