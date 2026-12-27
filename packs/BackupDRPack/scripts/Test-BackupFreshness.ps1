#Requires -Version 5.1
<#
.SYNOPSIS
    Compares the age of the last successful backup against a threshold, and says which sources are stale.
.DESCRIPTION
    Read-only. Takes the output of Get-BackupJobReport, or runs it when nothing is piped in. A source with no
    successful run is reported as NEVER rather than as a very old date, because the two need different fixes.
.PARAMETER MaxAgeHours
    Hours after which a backup counts as stale. Default 26, which allows a daily backup an hour of slack.
.PARAMETER InputObject
    Objects from Get-BackupJobReport. Optional.
.PARAMETER OutputPath
    Optional folder. Writes BackupFreshness.csv there.
.EXAMPLE
    .\Test-BackupFreshness.ps1
.EXAMPLE
    .\Get-BackupJobReport.ps1 | .\Test-BackupFreshness.ps1 -MaxAgeHours 8
.OUTPUTS
    One object per source: Source, LastSuccess, AgeHours, MaxAgeHours, Status, Severity, Detail.
.LINK
    https://samirwave838.gumroad.com/l/itopskit-bundle
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 8760)][int]$MaxAgeHours = 26,
    [Parameter(ValueFromPipeline = $true)][object[]]$InputObject,
    [string]$OutputPath
)

begin {
    if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
        throw 'This pack audits Windows Server backup. It only runs on Windows.'
    }
    $jobs = New-Object 'System.Collections.Generic.List[object]'
}

process {
    if ($InputObject) { foreach ($o in $InputObject) { $jobs.Add($o) } }
}

end {
    if ($jobs.Count -eq 0) {
        $jobs.AddRange(@(& (Join-Path $PSScriptRoot 'Get-BackupJobReport.ps1')))
    }

    $result = New-Object 'System.Collections.Generic.List[object]'
    foreach ($job in $jobs) {
        $age = $job.AgeHours
        $status = 'OK'
        $severity = 'None'
        $detail = "Last success $($job.LastSuccess)"
        if (-not $job.LastSuccess -and $job.Status -eq 'Unknown') {
            $status = 'UNKNOWN'
            $severity = 'Low'
            $detail = 'Windows Server Backup has no history on this machine, so this check cannot judge the age of a backup. If the server is backed up by another product, that product keeps its own record.'
        } elseif (-not $job.LastSuccess) {
            $status = 'NEVER'
            $severity = 'High'
            $detail = 'No successful backup recorded for this source.'
        } elseif ($null -ne $age -and $age -gt $MaxAgeHours) {
            $status = 'STALE'
            $severity = 'High'
            $detail = "Last success was $age hours ago, beyond the $MaxAgeHours hour threshold."
        } elseif ($null -eq $age) {
            $status = 'UNKNOWN'
            $severity = 'Medium'
            $detail = 'The age of the last success could not be calculated.'
        }

        $result.Add([pscustomobject]@{
            Source      = $job.Source
            LastSuccess = $job.LastSuccess
            AgeHours    = $age
            MaxAgeHours = $MaxAgeHours
            Status      = $status
            Severity    = $severity
            Detail      = $detail
        })
    }

    $result | ForEach-Object { $_ }

    if ($OutputPath) {
        if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
        $csv = Join-Path $OutputPath 'BackupFreshness.csv'
        $result | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
        Write-Verbose "Wrote $csv"
    }

    if (@($result | Where-Object { $_.Status -eq 'NEVER' -or $_.Status -eq 'STALE' }).Count -gt 0) { exit 1 }
}
