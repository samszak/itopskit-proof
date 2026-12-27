#Requires -Version 5.1
<#
.SYNOPSIS
    Checks whether this machine can be backed up and audited: the backup feature, the services it needs, and
    whether the session has the rights to read any of it.
.DESCRIPTION
    Read-only. Reports one row per check with PASS, WARN or FAIL, so you know before the other checks run
    whether a result means "nothing is backed up" or "I could not look". Exits with code 1 when any check fails.
.PARAMETER OutputPath
    Optional folder. When set, the rows are also written to BackupEnvironment.csv there.
.EXAMPLE
    .\Test-BackupEnvironment.ps1
.EXAMPLE
    .\Test-BackupEnvironment.ps1 -OutputPath C:\Reports
.OUTPUTS
    One object per check: Check, Result, Detail, Value.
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

$rows = New-Object 'System.Collections.Generic.List[object]'

function Add-Row {
    param([string]$Check, [string]$Result, [string]$Detail, $Value)
    $script:rows.Add([pscustomobject]@{
        Check  = $Check
        Result = $Result
        Detail = $Detail
        Value  = $Value
    })
}

# Operating system
try {
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    Add-Row -Check 'Operating system' -Result 'PASS' -Detail $os.Caption -Value $os.Version
} catch {
    Add-Row -Check 'Operating system' -Result 'FAIL' -Detail "Could not read Win32_OperatingSystem: $($_.Exception.Message)" -Value $null
}

# PowerShell version
if ($PSVersionTable.PSVersion.Major -ge 5) {
    Add-Row -Check 'PowerShell version' -Result 'PASS' -Detail "PowerShell $($PSVersionTable.PSVersion)" -Value $PSVersionTable.PSVersion.ToString()
} else {
    Add-Row -Check 'PowerShell version' -Result 'FAIL' -Detail "PowerShell $($PSVersionTable.PSVersion) is too old. This pack needs 5.1 or later." -Value $PSVersionTable.PSVersion.ToString()
}

# Elevation
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$elevated = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($elevated) {
    Add-Row -Check 'Elevated session' -Result 'PASS' -Detail 'Running as administrator' -Value $true
} else {
    Add-Row -Check 'Elevated session' -Result 'WARN' -Detail 'Not elevated. The backup job history and VSS writers usually need an administrator to read.' -Value $false
}

# Volume Shadow Copy service
try {
    $vss = Get-Service -Name VSS -ErrorAction Stop
    $state = $vss.Status.ToString()
    $start = (Get-CimInstance -ClassName Win32_Service -Filter "Name='VSS'" -ErrorAction SilentlyContinue).StartMode
    if ($state -eq 'Running') {
        Add-Row -Check 'Volume Shadow Copy service' -Result 'PASS' -Detail "VSS is $state, start mode $start" -Value $state
    } else {
        Add-Row -Check 'Volume Shadow Copy service' -Result 'FAIL' -Detail "VSS is $state (start mode $start). Shadow copies and most backup products need it running." -Value $state
    }
} catch {
    Add-Row -Check 'Volume Shadow Copy service' -Result 'FAIL' -Detail "Could not read the VSS service: $($_.Exception.Message)" -Value $null
}

# Windows Server Backup feature
Import-Module WindowsServerBackup -ErrorAction SilentlyContinue
$wbCmd = Get-Command -Name Get-WBSummary -ErrorAction SilentlyContinue
if ($wbCmd) {
    Add-Row -Check 'Windows Server Backup feature' -Result 'PASS' -Detail 'The WindowsServerBackup module is available' -Value $true
} else {
    $wbadmin = Get-Command -Name wbadmin.exe -ErrorAction SilentlyContinue
    if ($wbadmin) {
        Add-Row -Check 'Windows Server Backup feature' -Result 'WARN' -Detail 'wbadmin.exe is present but the WindowsServerBackup module is not. Job history is read from wbadmin output instead of objects.' -Value $false
    } else {
        Add-Row -Check 'Windows Server Backup feature' -Result 'WARN' -Detail 'Windows Server Backup is not installed. The pack still audits VSS, freshness of any backup source and target capacity.' -Value $false
    }
}

# Backup event log
try {
    $log = Get-WinEvent -ListLog 'Microsoft-Windows-Backup' -ErrorAction Stop
    if ($log.RecordCount -gt 0) {
        Add-Row -Check 'Backup event log' -Result 'PASS' -Detail "Microsoft-Windows-Backup has $($log.RecordCount) records" -Value $log.RecordCount
    } else {
        Add-Row -Check 'Backup event log' -Result 'WARN' -Detail 'The backup log exists but is empty. No Windows backup has ever run on this machine.' -Value 0
    }
} catch {
    Add-Row -Check 'Backup event log' -Result 'WARN' -Detail 'The Microsoft-Windows-Backup log is not present. It appears when Windows Server Backup runs for the first time.' -Value $null
}

# Shadow copy storage provider
try {
    $storage = Get-CimInstance -ClassName Win32_ShadowStorage -ErrorAction Stop
    $count = @($storage).Count
    if ($count -gt 0) {
        Add-Row -Check 'Shadow copy storage' -Result 'PASS' -Detail "$count volume(s) have shadow storage configured" -Value $count
    } else {
        Add-Row -Check 'Shadow copy storage' -Result 'WARN' -Detail 'No volume has shadow storage configured, so there are no restore points to audit' -Value 0
    }
} catch {
    Add-Row -Check 'Shadow copy storage' -Result 'WARN' -Detail "Could not read Win32_ShadowStorage: $($_.Exception.Message)" -Value $null
}

# Active Directory, only to say whether the restore window check can run
try {
    Add-Type -AssemblyName System.DirectoryServices -ErrorAction Stop
    $root = [ADSI]"LDAP://RootDSE"
    $config = $root.configurationNamingContext[0]
    Add-Row -Check 'Active Directory reachable' -Result 'PASS' -Detail "Configuration naming context $config" -Value $config
} catch {
    Add-Row -Check 'Active Directory reachable' -Result 'WARN' -Detail 'Not a domain member, or AD is not reachable. The system state restore window check will report Unknown.' -Value $null
}

$rows | ForEach-Object { $_ }

if ($OutputPath) {
    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $csv = Join-Path $OutputPath 'BackupEnvironment.csv'
    $rows | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    Write-Verbose "Wrote $csv"
}

if (@($rows | Where-Object { $_.Result -eq 'FAIL' }).Count -gt 0) { exit 1 }
