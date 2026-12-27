#Requires -Version 5.1
<#
.SYNOPSIS
    Runs every check in the pack and writes one HTML report, the CSV data behind it, and a findings list.
.DESCRIPTION
    Read-only. Runs the checks in order, collects their objects, and writes:
      report.html        self-contained, no internet, no CDN, no JavaScript
      findings.csv       one row per finding, with the remediation
      summary.json       counts and machine identity for monitoring
      BackupJobs.csv, BackupFreshness.csv, ShadowCopies.csv, VssWriters.csv, BackupTargets.csv,
      RestoreWindow.csv, RestoreProof.csv, BackupEnvironment.csv
    Exits with code 2 when at least one High finding exists, so an RMM can alert on it.
.PARAMETER Path
    Output folder. Default .\ITOpsKit-BackupDR
.PARAMETER Volume
    Volume to prove a restore point on. Default C:\
.PARAMETER MaxAgeHours
    Freshness threshold in hours. Default 26.
.PARAMETER Target
    Backup target paths to check for capacity. Optional.
.PARAMETER FileToProve
    File inside the volume to read back out of the shadow copy. Default Windows\System32\drivers\etc\hosts
.EXAMPLE
    .\New-BackupDRReport.ps1
.EXAMPLE
    .\New-BackupDRReport.ps1 -Path D:\Reports\BackupDR -Volume D:\ -MaxAgeHours 8 -Target 'E:\','\\nas01\backups'
.OUTPUTS
    Writes files to -Path and returns the summary object.
.LINK
    https://samirwave838.gumroad.com/l/itopskit-bundle
#>
[CmdletBinding()]
param(
    [string]$Path = (Join-Path (Get-Location) 'ITOpsKit-BackupDR'),
    [string]$Volume = 'C:\',
    [ValidateRange(1, 8760)][int]$MaxAgeHours = 26,
    [string[]]$Target,
    [string]$FileToProve = 'Windows\System32\drivers\etc\hosts',
    [ValidateRange(0, 100000)][int]$MinFreeGB = 20,
    [ValidateRange(1, 100)][int]$MinFreePercent = 10
)

if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    throw 'This pack audits Windows Server backup. It only runs on Windows.'
}

if (-not (Test-Path -LiteralPath $Path)) { New-Item -ItemType Directory -Path $Path -Force | Out-Null }

$here = $PSScriptRoot
$remediation = @{
    'Operating system'                    = 'This pack needs Windows. Nothing to fix on a Windows machine.'
    'PowerShell version'                  = 'Upgrade to Windows PowerShell 5.1 or PowerShell 7.'
    'Elevated session'                    = 'Run the report from an elevated prompt so the backup log and VSS writers can be read.'
    'Volume Shadow Copy service'          = 'Start the Volume Shadow Copy service and set it to Manual at minimum. Most backup products depend on it.'
    'Windows Server Backup feature'       = 'Install it with: Install-WindowsFeature Windows-Server-Backup. The pack still audits VSS without it.'
    'Backup event log'                    = 'No Windows backup has run on this machine. Check that a backup product is installed and scheduled.'
    'Shadow copy storage'                 = 'No volume has shadow storage. Configure it, or check that the backup product creates its own snapshots.'
    'Active Directory reachable'          = 'Expected on a member server. Without AD the restore window check reports Unknown.'
    'Backup freshness'                    = 'Read the last failure reason in BackupJobs.csv, fix it, then run a manual backup and confirm it completes.'
    'System state restore window'         = 'Take a system state backup now, and keep the interval well below the tombstone lifetime.'
    'Shadow copy storage pressure'        = 'Resize the shadow storage (vssadmin resize shadowstorage) or shorten retention. At the maximum the oldest restore points are deleted.'
    'VSS writer'                          = 'Restart the service behind the failed writer, then re-run. A writer stuck in waiting-for-completion usually clears after a service restart, not a reboot.'
    'Backup target'                       = 'Free space on the target or move the target. A full target stops keeping new backups without failing loudly.'
    'Restore proof'                       = 'A copy that cannot be read is not a backup. Take a new shadow copy and re-run; if it still fails, check the volume for errors.'
}

function New-Finding {
    param([string]$Severity, [string]$Check, [string]$Target, [string]$Detail, [string]$Action)
    [pscustomobject]@{
        Severity   = $Severity
        Check      = $Check
        Target     = $Target
        Detail     = $Detail
        Remediation = if ($Action) { $Action } else { $remediation[$Check] }
    }
}

$findings = New-Object 'System.Collections.Generic.List[object]'

# 1. Environment
$environment = @(& (Join-Path $here 'Test-BackupEnvironment.ps1') -OutputPath $Path)
foreach ($row in $environment) {
    if ($row.Result -ne 'PASS') {
        $severity = if ($row.Result -eq 'FAIL') { 'High' } else { 'Medium' }
        $findings.Add((New-Finding -Severity $severity -Check $row.Check -Target $env:COMPUTERNAME -Detail $row.Detail))
    }
}

# 2. Backup jobs
$jobs = @(& (Join-Path $here 'Get-BackupJobReport.ps1') -OutputPath $Path)
foreach ($job in $jobs) {
    if ($job.Status -eq 'High') {
        $detail = if ($job.LastFailureReason) { "$($job.Detail) Last failure $($job.LastFailure): $($job.LastFailureReason)" } else { $job.Detail }
        $findings.Add((New-Finding -Severity 'High' -Check 'Backup freshness' -Target $job.Source -Detail $detail))
    } elseif ($job.Status -eq 'Unknown') {
        $findings.Add((New-Finding -Severity 'Low' -Check 'Backup freshness' -Target $job.Source -Detail $job.Detail))
    }
}

# 3. Freshness
$freshness = @($jobs | & (Join-Path $here 'Test-BackupFreshness.ps1') -MaxAgeHours $MaxAgeHours -OutputPath $Path)
foreach ($row in $freshness) {
    if ($row.Status -eq 'STALE' -or $row.Status -eq 'NEVER') {
        $findings.Add((New-Finding -Severity 'High' -Check 'Backup freshness' -Target $row.Source -Detail $row.Detail))
    } elseif ($row.Status -eq 'UNKNOWN') {
        $findings.Add((New-Finding -Severity 'Low' -Check 'Backup freshness' -Target $row.Source -Detail $row.Detail))
    }
}

# 4. Shadow copies
$shadow = @(& (Join-Path $here 'Get-ShadowCopyReport.ps1') -OutputPath $Path)
foreach ($row in $shadow) {
    if ($row.Status -eq 'High' -or $row.Status -eq 'Medium') {
        $findings.Add((New-Finding -Severity $row.Status -Check 'Shadow copy storage pressure' -Target $row.Volume -Detail $row.Detail))
    }
}

# 5. VSS writers
$writers = @(& (Join-Path $here 'Get-VssWriterReport.ps1') -OutputPath $Path)
foreach ($row in $writers) {
    if ($row.Status -eq 'High' -or $row.Status -eq 'Medium') {
        $findings.Add((New-Finding -Severity $row.Status -Check 'VSS writer' -Target $row.Writer -Detail $row.Detail))
    }
}

# 6. Targets
$targets = @(& (Join-Path $here 'Test-BackupTargetCapacity.ps1') -Target $Target -MinFreeGB $MinFreeGB -MinFreePercent $MinFreePercent -OutputPath $Path)
foreach ($row in $targets) {
    if ($row.Status -eq 'High') {
        $findings.Add((New-Finding -Severity 'High' -Check 'Backup target' -Target $row.Target -Detail $row.Detail))
    }
}

# 7. Restore window
$window = @(& (Join-Path $here 'Test-SystemStateRestoreWindow.ps1') -OutputPath $Path)
foreach ($row in $window) {
    if ($row.Status -eq 'High' -or $row.Status -eq 'Medium') {
        $findings.Add((New-Finding -Severity $row.Status -Check 'System state restore window' -Target $(if ($row.Domain) { $row.Domain } else { $env:COMPUTERNAME }) -Detail $row.Detail))
    }
}

# 8. Restore proof
$proof = @(& (Join-Path $here 'Test-RestorePointReadability.ps1') -Volume $Volume -FilePath $FileToProve -OutputPath $Path)
foreach ($row in $proof) {
    if ($row.Status -ne 'OK') {
        $findings.Add((New-Finding -Severity $row.Status -Check 'Restore proof' -Target $row.Volume -Detail $row.Detail))
    }
}

$findings | Export-Csv -LiteralPath (Join-Path $Path 'findings.csv') -NoTypeInformation -Encoding UTF8

$counts = @{
    High   = @($findings | Where-Object { $_.Severity -eq 'High' }).Count
    Medium = @($findings | Where-Object { $_.Severity -eq 'Medium' }).Count
    Low    = @($findings | Where-Object { $_.Severity -eq 'Low' }).Count
}

$summary = [pscustomobject]@{
    ComputerName = $env:COMPUTERNAME
    Domain       = $window[0].Domain
    GeneratedAt  = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    PowerShell   = $PSVersionTable.PSVersion.ToString()
    Volume       = $Volume
    MaxAgeHours  = $MaxAgeHours
    Findings     = $counts
    ExitCode     = if ($counts.High -gt 0) { 2 } else { 0 }
}
$summary | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $Path 'summary.json') -Encoding UTF8

function ConvertTo-HtmlRows {
    param($Rows, [string[]]$Columns)
    if (-not $Rows -or $Rows.Count -eq 0) { return '<tr><td colspan="99" class="empty">No rows</td></tr>' }
    $sb = New-Object System.Text.StringBuilder
    foreach ($r in $Rows) {
        [void]$sb.Append('<tr>')
        foreach ($c in $Columns) {
            $v = $r.$c
            if ($null -eq $v) { $v = '' }
            [void]$sb.Append('<td>' + [System.Net.WebUtility]::HtmlEncode([string]$v) + '</td>')
        }
        [void]$sb.Append('</tr>')
    }
    $sb.ToString()
}

function ConvertTo-HtmlTable {
    param([string]$Title, $Rows, [string[]]$Columns)
    $head = ($Columns | ForEach-Object { "<th>$_</th>" }) -join ''
    "<h2>$Title</h2><table><thead><tr>$head</tr></thead><tbody>$(ConvertTo-HtmlRows -Rows $Rows -Columns $Columns)</tbody></table>"
}

$findingRows = foreach ($f in ($findings | Sort-Object @{Expression={ switch ($_.Severity) { 'High' {1} 'Medium' {2} 'Low' {3} default {4} } }}, Check)) {
    $class = switch ($f.Severity) { 'High' { 'sev-high' } 'Medium' { 'sev-medium' } 'Low' { 'sev-low' } default { '' } }
    "<tr class=""$class""><td>$($f.Severity)</td><td>$([System.Net.WebUtility]::HtmlEncode($f.Check))</td><td>$([System.Net.WebUtility]::HtmlEncode([string]$f.Target))</td><td>$([System.Net.WebUtility]::HtmlEncode($f.Detail))</td><td>$([System.Net.WebUtility]::HtmlEncode([string]$f.Remediation))</td></tr>"
}

$verdict = if ($counts.High -gt 0) { 'This server has backup problems that would stop a restore.' }
    elseif ($counts.Medium -gt 0) { 'No High findings, but there are warnings to clear.' }
    else { 'No findings. The checks that could run all passed.' }

$html = @"
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Backup and disaster recovery report - $($env:COMPUTERNAME)</title>
<style>
body{font-family:-apple-system,Segoe UI,Roboto,Helvetica,Arial,sans-serif;margin:0;background:#f6f7f9;color:#12181f}
header{background:#0d1826;color:#fff;padding:24px 32px}
header h1{margin:0 0 6px;font-size:22px}
header p{margin:2px 0;color:#c9d3de;font-size:13px}
main{padding:24px 32px 64px;max-width:1200px}
.cards{display:flex;gap:12px;margin:18px 0 24px;flex-wrap:wrap}
.card{background:#fff;border:1px solid #e2e6ec;border-radius:8px;padding:14px 18px;min-width:120px}
.card .n{font-size:26px;font-weight:700}
.card .l{font-size:11px;letter-spacing:.08em;text-transform:uppercase;color:#6b7a8c}
.high .n{color:#d93025}.medium .n{color:#b06000}.low .n{color:#1a73e8}
h2{font-size:15px;margin:28px 0 8px;text-transform:uppercase;letter-spacing:.06em;color:#45525f}
table{width:100%;border-collapse:collapse;background:#fff;border:1px solid #e2e6ec;font-size:13px}
th{text-align:left;background:#f0f2f5;padding:8px 10px;font-size:11px;text-transform:uppercase;letter-spacing:.05em;color:#5b6875}
td{padding:8px 10px;border-top:1px solid #eef1f4;vertical-align:top}
tr.sev-high td:first-child{color:#d93025;font-weight:700}
tr.sev-medium td:first-child{color:#b06000;font-weight:700}
.empty{color:#7e8c9e;font-style:italic}
footer{margin-top:32px;color:#6b7a8c;font-size:12px}
</style></head><body>
<header>
<h1>Backup and disaster recovery report</h1>
<p>$($env:COMPUTERNAME) &middot; $($window[0].Domain) &middot; generated $($summary.GeneratedAt) &middot; PowerShell $($summary.PowerShell)</p>
<p>$verdict</p>
</header>
<main>
<div class="cards">
<div class="card high"><div class="n">$($counts.High)</div><div class="l">High</div></div>
<div class="card medium"><div class="n">$($counts.Medium)</div><div class="l">Medium</div></div>
<div class="card low"><div class="n">$($counts.Low)</div><div class="l">Low</div></div>
</div>
<h2>Findings</h2>
<table><thead><tr><th>Severity</th><th>Check</th><th>Target</th><th>What was found</th><th>What to do</th></tr></thead>
<tbody>$($findingRows -join '')</tbody></table>
$(ConvertTo-HtmlTable -Title 'Backup environment' -Rows $environment -Columns @('Check','Result','Detail','Value'))
$(ConvertTo-HtmlTable -Title 'Backup jobs' -Rows $jobs -Columns @('Source','LastSuccess','AgeHours','NextBackup','Versions','LastFailure','Status'))
$(ConvertTo-HtmlTable -Title 'Freshness' -Rows $freshness -Columns @('Source','LastSuccess','AgeHours','MaxAgeHours','Status'))
$(ConvertTo-HtmlTable -Title 'Shadow copies' -Rows $shadow -Columns @('Volume','ShadowCopies','OldestCopy','NewestCopy','OldestAgeDays','MaxGB','UsedGB','UsedPercentOfMax','Status'))
$(ConvertTo-HtmlTable -Title 'VSS writers' -Rows $writers -Columns @('Writer','State','LastError','Critical','Status'))
$(ConvertTo-HtmlTable -Title 'Backup targets' -Rows $targets -Columns @('Target','Type','Reachable','FreeGB','TotalGB','FreePercent','Status'))
$(ConvertTo-HtmlTable -Title 'System state restore window' -Rows $window -Columns @('Domain','EffectiveWindowDays','NewestSystemStateBackup','AgeDays','UsedPercentOfWindow','Status'))
$(ConvertTo-HtmlTable -Title 'Restore proof' -Rows $proof -Columns @('Volume','ShadowCreated','FilePath','ShadowBytes','ShadowHash','LiveHash','ContentDiffersFromLive','Status'))
<footer>Read-only. Generated by the ITOpsKit Backup and Disaster Recovery Audit pack. What this report does not prove: that a bare-metal restore works, or that a third-party backup product's own restore path works.</footer>
</main></body></html>
"@

$reportPath = Join-Path $Path 'report.html'
$html | Set-Content -LiteralPath $reportPath -Encoding UTF8

Write-Host "Report: $reportPath"
Write-Host "High $($counts.High), Medium $($counts.Medium), Low $($counts.Low)"

$summary

if ($counts.High -gt 0) { exit 2 }
