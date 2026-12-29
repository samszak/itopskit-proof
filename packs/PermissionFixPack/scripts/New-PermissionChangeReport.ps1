#Requires -Version 5.1
<#
.SYNOPSIS
    Turns a change journal into a before-and-after HTML report you can attach to a change record.
.DESCRIPTION
    Reads the journal written by Invoke-PermissionFix and the snapshot taken before it, and writes
    one HTML file: what the policy was, how many folders were scanned, what changed, and a table of
    every item with its permissions before and after. The CSV beside it is the same data.

    Nothing is read from the live file system, so the report is a record of what happened, not a
    re-measurement.
.PARAMETER JournalPath
    The .jsonl file written by Invoke-PermissionFix.
.PARAMETER SnapshotPath
    Optional snapshot taken before the run. Adds the scanned count and the original descriptor per item.
.PARAMETER OutputPath
    Folder for the report. Default: the journal's folder.
.PARAMETER Title
    Report title. Default: Permission change report.
.EXAMPLE
    .\New-PermissionChangeReport.ps1 -JournalPath .\PermissionJournal-20261229-130000.jsonl -SnapshotPath .\PermissionSnapshot-20261229-130000.json
.OUTPUTS
    The path of the HTML file and of the CSV beside it.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$JournalPath,
    [string]$SnapshotPath,
    [string]$OutputPath,
    [string]$Title = 'Permission change report'
)

. (Join-Path $PSScriptRoot '_Common.ps1')

if (-not (Test-Path -LiteralPath $JournalPath)) { throw "Journal not found: $JournalPath" }
if (-not $OutputPath) { $OutputPath = Split-Path -Parent (Resolve-Path -LiteralPath $JournalPath).Path }

$entries = New-Object 'System.Collections.Generic.List[object]'
foreach ($line in (Get-Content -LiteralPath $JournalPath)) {
    if ([string]::IsNullOrWhiteSpace($line)) { continue }
    $entries.Add(($line | ConvertFrom-Json))
}

$snapshot = $null
if ($SnapshotPath -and (Test-Path -LiteralPath $SnapshotPath)) {
    $snapshot = Get-Content -LiteralPath $SnapshotPath -Raw | ConvertFrom-Json
}

$ntfs = @($entries | Where-Object { $_.Target -eq 'NTFS' })
$share = @($entries | Where-Object { $_.Target -eq 'Share' })
$changeRows = New-Object 'System.Collections.Generic.List[object]'
foreach ($e in $entries) {
    foreach ($c in @($e.Changes)) {
        $changeRows.Add([pscustomobject]@{ Time = $e.Time; Target = $e.Target; Path = $e.Path; Change = $c; Before = $e.Before; After = $e.After })
    }
}
$byAction = $changeRows | Group-Object { ($_.Change -split ' ')[0] } | Sort-Object Count -Descending

$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'
$computer = if ($snapshot) { $snapshot.Computer } else { $env:COMPUTERNAME }
$scanned = if ($snapshot) { @($snapshot.Items).Count } else { '' }

function HtmlEncode { param([string]$Text) [System.Net.WebUtility]::HtmlEncode($Text) }

$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine('<!DOCTYPE html><html><head><meta charset="utf-8">')
[void]$sb.AppendLine("<title>$(HtmlEncode $Title)</title>")
[void]$sb.AppendLine('<style>')
[void]$sb.AppendLine('body{font-family:Segoe UI,Arial,sans-serif;margin:32px;color:#1d1d1f;background:#fff}')
[void]$sb.AppendLine('h1{font-size:22px;margin:0 0 4px}h2{font-size:16px;margin:28px 0 8px}')
[void]$sb.AppendLine('.sub{color:#666;font-size:13px;margin-bottom:20px}')
[void]$sb.AppendLine('.cards{display:flex;gap:12px;flex-wrap:wrap;margin:18px 0}')
[void]$sb.AppendLine('.card{border:1px solid #e3e3e6;border-radius:8px;padding:12px 16px;min-width:150px}')
[void]$sb.AppendLine('.card .n{font-size:22px;font-weight:600}.card .l{font-size:12px;color:#666;text-transform:uppercase;letter-spacing:.04em}')
[void]$sb.AppendLine('table{border-collapse:collapse;width:100%;font-size:12px;margin-top:8px}')
[void]$sb.AppendLine('th,td{border-bottom:1px solid #ececf0;padding:6px 8px;text-align:left;vertical-align:top}')
[void]$sb.AppendLine('th{background:#f7f7f9;font-weight:600}code{font-family:Consolas,monospace;font-size:11px;word-break:break-all}')
[void]$sb.AppendLine('.ok{color:#0a7d34;font-weight:600}.bad{color:#b3261e;font-weight:600}')
[void]$sb.AppendLine('</style></head><body>')
[void]$sb.AppendLine("<h1>$(HtmlEncode $Title)</h1>")
[void]$sb.AppendLine("<div class='sub'>$computer &middot; generated $stamp &middot; journal $(HtmlEncode (Split-Path -Leaf $JournalPath))</div>")

[void]$sb.AppendLine("<div class='cards'>")
[void]$sb.AppendLine("<div class='card'><div class='n'>$scanned</div><div class='l'>items scanned</div></div>")
[void]$sb.AppendLine("<div class='card'><div class='n'>$($ntfs.Count)</div><div class='l'>folders changed</div></div>")
[void]$sb.AppendLine("<div class='card'><div class='n'>$($share.Count)</div><div class='l'>share changes</div></div>")
[void]$sb.AppendLine("<div class='card'><div class='n'>$($changeRows.Count)</div><div class='l'>individual changes</div></div>")
[void]$sb.AppendLine('</div>')

[void]$sb.AppendLine('<h2>What changed, by kind</h2><table><tr><th>Change</th><th>Count</th></tr>')
foreach ($g in $byAction) {
    [void]$sb.AppendLine("<tr><td>$(HtmlEncode $g.Name)</td><td>$($g.Count)</td></tr>")
}
[void]$sb.AppendLine('</table>')

[void]$sb.AppendLine('<h2>Every change</h2><table><tr><th>Folder or share</th><th>Target</th><th>Change</th><th>Before</th><th>After</th></tr>')
foreach ($r in ($changeRows | Select-Object -First 400)) {
    [void]$sb.AppendLine("<tr><td><code>$(HtmlEncode $r.Path)</code></td><td>$($r.Target)</td><td>$(HtmlEncode $r.Change)</td><td><code>$(HtmlEncode $r.Before)</code></td><td><code>$(HtmlEncode $r.After)</code></td></tr>")
}
[void]$sb.AppendLine('</table>')
if ($changeRows.Count -gt 400) { [void]$sb.AppendLine("<p class='sub'>The table shows the first 400 of $($changeRows.Count) changes. The CSV holds all of them.</p>") }

[void]$sb.AppendLine('</body></html>')

if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
$htmlPath = Join-Path $OutputPath 'PermissionChangeReport.html'
$csvPath = Join-Path $OutputPath 'PermissionChanges.csv'
$sb.ToString() | Set-Content -LiteralPath $htmlPath -Encoding UTF8
$changeRows | Select-Object Time, Target, Path, Change, Before, After | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8

[pscustomobject]@{ HtmlPath = (Resolve-Path -LiteralPath $htmlPath).Path; CsvPath = (Resolve-Path -LiteralPath $csvPath).Path; Changes = $changeRows.Count }
