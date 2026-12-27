#Requires -Version 5.1
<#
.SYNOPSIS
    Compares the age of the newest system state backup with the Active Directory tombstone lifetime, which is
    the point after which a restored domain controller can no longer be trusted.
.DESCRIPTION
    Read-only. Restoring a system state backup older than the tombstone lifetime does not just lose recent
    changes: it reintroduces objects that were deleted and already reanimated, which is how a domain ends up
    with duplicate identities and replication that will not settle. This check reads tombstoneLifetime and
    msDS-DeletedObjectLifetime from the directory itself, and the newest system state version from wbadmin.
    It reports Unknown rather than guessing when either side cannot be read.
.PARAMETER SystemStateBackupDate
    The newest system state backup, when you know it and wbadmin cannot be read. Optional.
.PARAMETER WarnPercentOfWindow
    Percentage of the window used that counts as a warning. Default 75.
.PARAMETER OutputPath
    Optional folder. Writes RestoreWindow.csv there.
.EXAMPLE
    .\Test-SystemStateRestoreWindow.ps1
.EXAMPLE
    .\Test-SystemStateRestoreWindow.ps1 -SystemStateBackupDate (Get-Date).AddDays(-30)
.OUTPUTS
    One object: Domain, TombstoneDays, DeletedObjectLifetimeDays, NewestSystemStateBackup, AgeDays, WindowDays,
    UsedPercentOfWindow, Status, Detail.
.LINK
    https://samirwave838.gumroad.com/l/itopskit-bundle
#>
[CmdletBinding()]
param(
    [datetime]$SystemStateBackupDate,
    [ValidateRange(1, 100)][int]$WarnPercentOfWindow = 75,
    [string]$OutputPath
)

if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    throw 'This pack audits Windows Server backup. It only runs on Windows.'
}

$domain = $null
$tombstone = $null
$deletedLifetime = $null

try {
    Add-Type -AssemblyName System.DirectoryServices -ErrorAction Stop
    $root = [ADSI]'LDAP://RootDSE'
    $configNC = $root.configurationNamingContext[0]
    $domain = $root.defaultNamingContext[0]
    $ds = [ADSI]("LDAP://CN=Directory Service,CN=Windows NT,CN=Services,$configNC")
    if ($ds.tombstoneLifetime) { $tombstone = [int]$ds.tombstoneLifetime[0] }
    if ($ds.msDS_DeletedObjectLifetime) { $deletedLifetime = [int]$ds.msDS_DeletedObjectLifetime[0] }
} catch {
    Write-Verbose "Could not read the directory service object: $($_.Exception.Message)"
}

$effectiveLifetime = if ($deletedLifetime -and $deletedLifetime -gt 0) { $deletedLifetime } elseif ($tombstone) { $tombstone } else { $null }

$newest = $SystemStateBackupDate
$anyVersion = $false
if (-not $newest) {
    $wbadmin = Get-Command -Name wbadmin.exe -ErrorAction SilentlyContinue
    if ($wbadmin) {
        try {
            $text = (& wbadmin.exe get versions 2>&1 | Out-String)
            $lines = $text -split "`r?`n"
            foreach ($line in $lines) {
                if ($line -match '\d{1,2}/\d{1,2}/\d{4}-\d{1,2}:\d{2}') { $anyVersion = $true }
            }
            for ($i = 0; $i -lt $lines.Count; $i++) {
                if ($lines[$i] -match 'System State' -or $lines[$i] -match 'SystemState') {
                    $stamp = [regex]::Match($lines[$i], '\d{1,2}/\d{1,2}/\d{4}-\d{1,2}:\d{2}')
                    if ($stamp.Success) {
                        $parsed = [datetime]::MinValue
                        if ([datetime]::TryParse($stamp.Value, [ref]$parsed)) {
                            if (-not $newest -or $parsed -gt $newest) { $newest = $parsed }
                        }
                    }
                }
            }
        } catch {
            Write-Verbose "wbadmin could not be read: $($_.Exception.Message)"
        }
    }
}

$ageDays = if ($newest) { [math]::Round(((Get-Date) - $newest).TotalDays, 1) } else { $null }
$usedPercent = if ($ageDays -and $effectiveLifetime) { [math]::Round(($ageDays / $effectiveLifetime) * 100, 1) } else { $null }

$status = 'Unknown'
$detail = 'Neither the tombstone lifetime nor the newest system state backup could be read.'
if (-not $domain) {
    $detail = 'This machine is not a domain member, so there is no tombstone lifetime to compare against.'
} elseif (-not $effectiveLifetime) {
    $detail = 'The directory service object could not be read. Run as a domain user with read access to the Configuration naming context.'
} elseif (-not $newest -and -not $anyVersion) {
    $status = 'Unknown'
    $detail = 'No Windows Server Backup system state version was found on this machine, so the age of the newest domain controller backup could not be read. If this domain is backed up by another product, pass -SystemStateBackupDate with the date of the newest backup and this comparison becomes exact.'
} elseif (-not $newest) {
    $status = 'High'
    $detail = 'Windows Server Backup has versions on this machine, but none of them contains System State, so it holds no domain controller restore point.'
} elseif ($ageDays -ge $effectiveLifetime) {
    $status = 'High'
    $detail = "The newest system state backup is $ageDays days old and the tombstone lifetime is $effectiveLifetime days. Restoring it would reintroduce deleted objects: the restore window is closed."
} elseif ($usedPercent -ge $WarnPercentOfWindow) {
    $status = 'Medium'
    $detail = "The newest system state backup is $ageDays of the $effectiveLifetime day window ($usedPercent percent). Take a new system state backup before it closes."
} else {
    $status = 'OK'
    $detail = "The newest system state backup is $ageDays days old, inside the $effectiveLifetime day tombstone lifetime."
}

$row = [pscustomobject]@{
    Domain                     = $domain
    TombstoneDays              = $tombstone
    DeletedObjectLifetimeDays  = $deletedLifetime
    EffectiveWindowDays        = $effectiveLifetime
    NewestSystemStateBackup    = $newest
    AgeDays                    = $ageDays
    UsedPercentOfWindow        = $usedPercent
    Status                     = $status
    Detail                     = $detail
}

$row

if ($OutputPath) {
    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $csv = Join-Path $OutputPath 'RestoreWindow.csv'
    $row | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    Write-Verbose "Wrote $csv"
}

if ($status -eq 'High') { exit 1 }
