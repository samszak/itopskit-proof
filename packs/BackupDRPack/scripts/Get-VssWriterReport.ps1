#Requires -Version 5.1
<#
.SYNOPSIS
    Reports the state of every Volume Shadow Copy writer, and which failed ones will make a backup unusable.
.DESCRIPTION
    Read-only. A writer in a failed state is a common reason a backup completes and still cannot be restored:
    the files were captured while a service was mid-write. There is no WMI or CIM class for writer state, so
    this reads vssadmin output, which means the output language has to be English.
.PARAMETER OutputPath
    Optional folder. Writes VssWriters.csv there.
.EXAMPLE
    .\Get-VssWriterReport.ps1
.OUTPUTS
    One object per writer: Writer, WriterId, State, LastError, Healthy, Critical, Status, Detail.
.LINK
    https://samirwave838.gumroad.com/l/itopskit-bundle
#>
[CmdletBinding()]
param(
    [string]$OutputPath
)

if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    throw 'This pack audits Windows Server backup. It only runs on Windows.'
}

$criticalWriters = @(
    'NTDS', 'Active Directory Domain Services', 'FRS', 'DFS Replication',
    'SqlServerWriter', 'WIDWriter', 'IIS Config Writer', 'IIS Metabase Writer',
    'System Writer', 'Registry Writer', 'COM+ REGDB Writer', 'BITS Writer',
    'Certificate Authority', 'WMI Writer', 'Shadow Copy Optimization Writer'
)

$raw = & vssadmin.exe list writers 2>&1
$text = ($raw | Out-String)
if ($text -match 'No writers found') {
    Write-Warning 'vssadmin reported no writers. That usually means the Volume Shadow Copy service is stopped.'
}

$chunks = [regex]::Split($text, '(?m)^\s*Writer name:\s*')
$result = New-Object 'System.Collections.Generic.List[object]'

foreach ($chunk in $chunks) {
    if ($chunk -notmatch '\S') { continue }
    $nameMatch = [regex]::Match($chunk, '^(?<name>[^\r\n]+)')
    $name = $nameMatch.Groups['name'].Value.Trim().Trim([char]39).Trim([char]34).Trim()
    if (-not $name -or $name -match '^vssadmin') { continue }

    $id = ([regex]::Match($chunk, 'Writer Id:\s*(\{[0-9A-Fa-f\-]+\})')).Groups[1].Value
    $state = ([regex]::Match($chunk, 'State:\s*(?<v>[^\r\n]+)')).Groups['v'].Value.Trim()
    $state = ($state -replace '^\[\d+\]\s*', '')
    $lastError = ([regex]::Match($chunk, 'Last error:\s*(?<v>[^\r\n]+)')).Groups['v'].Value.Trim()

    $healthy = ($state -match 'Stable') -and ($lastError -match 'No error' -or [string]::IsNullOrWhiteSpace($lastError))
    $critical = @($criticalWriters | Where-Object { $name -like "*$_*" }).Count -gt 0

    $status = 'OK'
    $detail = "State $state"
    if (-not $healthy) {
        $status = if ($critical) { 'High' } else { 'Medium' }
        $detail = "State $state, last error: $lastError"
    }

    $result.Add([pscustomobject]@{
        Writer    = $name
        WriterId  = $id
        State     = $state
        LastError = $lastError
        Healthy   = $healthy
        Critical  = $critical
        Status    = $status
        Detail    = $detail
    })
}

if ($result.Count -eq 0) {
    $result.Add([pscustomobject]@{
        Writer    = '(none found)'
        WriterId  = $null
        State     = 'Unknown'
        LastError = $null
        Healthy   = $false
        Critical  = $true
        Status    = 'Unknown'
        Detail    = 'vssadmin returned no writers. Check that the Volume Shadow Copy service is running and that the session is elevated.'
    })
}

$result | ForEach-Object { $_ }

if ($OutputPath) {
    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $csv = Join-Path $OutputPath 'VssWriters.csv'
    $result | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    Write-Verbose "Wrote $csv"
}
