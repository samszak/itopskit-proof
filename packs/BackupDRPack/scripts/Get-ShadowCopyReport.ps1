#Requires -Version 5.1
<#
.SYNOPSIS
    Inventories shadow copy storage and the restore points on every volume, and says which volumes are close to
    running out of the space that keeps them alive.
.DESCRIPTION
    Read-only. Uses Win32_ShadowStorage and Win32_ShadowCopy, so nothing is parsed out of vssadmin text and the
    numbers are the same ones Disk Management and vssadmin report. A volume with shadow storage allocated at or
    near its maximum stops keeping new restore points, which is the quiet way a backup plan stops working.

    Shadow storage and shadow copies are both keyed by volume device id, so this resolves the drive letter to
    the device id before matching them.
.PARAMETER WarnPercent
    Percentage of the allocated maximum in use that counts as a warning. Default 80.
.PARAMETER CriticalPercent
    Percentage in use that counts as critical. Default 95.
.PARAMETER OutputPath
    Optional folder. Writes ShadowCopies.csv there.
.EXAMPLE
    .\Get-ShadowCopyReport.ps1
.EXAMPLE
    .\Get-ShadowCopyReport.ps1 -WarnPercent 70 -OutputPath C:\Reports
.OUTPUTS
    One object per source volume: Volume, ShadowCopies, OldestCopy, NewestCopy, OldestAgeDays, MaxGB, UsedGB,
    UsedPercentOfMax, Status, Detail.
.LINK
    https://samirwave838.gumroad.com/l/itopskit-bundle
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 100)][int]$WarnPercent = 80,
    [ValidateRange(1, 100)][int]$CriticalPercent = 95,
    [string]$OutputPath
)

if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    throw 'This pack audits Windows Server backup. It only runs on Windows.'
}

$toGB = { param($bytes) if ($null -eq $bytes) { $null } else { [math]::Round(($bytes / 1GB), 2) } }

try {
    $storage = @(Get-CimInstance -ClassName Win32_ShadowStorage -ErrorAction Stop)
} catch {
    throw "Could not read Win32_ShadowStorage. The Volume Shadow Copy service may be stopped. $($_.Exception.Message)"
}

try {
    $copies = @(Get-CimInstance -ClassName Win32_ShadowCopy -ErrorAction Stop)
} catch {
    throw "Could not read Win32_ShadowCopy. $($_.Exception.Message)"
}

$result = New-Object 'System.Collections.Generic.List[object]'
$volumes = @($storage | ForEach-Object { $_.Volume } | Where-Object { $_ })

if ($volumes.Count -eq 0) {
    $result.Add([pscustomobject]@{
        Volume           = '(none)'
        ShadowCopies     = 0
        OldestCopy       = $null
        NewestCopy       = $null
        OldestAgeDays    = $null
        MaxGB            = $null
        UsedGB           = $null
        UsedPercentOfMax = $null
        Status           = 'High'
        Detail           = 'No volume has shadow storage configured, so there are no restore points to audit.'
    })
} else {
    foreach ($volume in $volumes) {
        $deviceId = $volume.DeviceID
        if ($volume.DriveLetter) { $label = $volume.DriveLetter + ':\' } else { $label = $deviceId }

        $store = $storage | Where-Object { $_.Volume.DeviceID -eq $deviceId } | Select-Object -First 1
        $mine = @($copies | Where-Object { $_.VolumeName -eq $deviceId })

        $maxBytes = [double]$store.MaxSpace
        $usedBytes = [double]$store.UsedSpace
        $usedPercent = $null
        if ($maxBytes -gt 0) { $usedPercent = [math]::Round(($usedBytes / $maxBytes) * 100, 1) }

        $dates = @($mine | ForEach-Object {
            $raw = $_.InstallDate
            if ($raw -is [datetime]) { $raw }
            elseif ($raw) { try { [Management.ManagementDateTimeConverter]::ToDateTime([string]$raw) } catch { $null } }
        } | Where-Object { $_ } | Sort-Object)

        $oldest = if ($dates.Count -gt 0) { $dates[0] } else { $null }
        $newest = if ($dates.Count -gt 0) { $dates[-1] } else { $null }
        $ageDays = if ($oldest) { [math]::Round(((Get-Date) - $oldest).TotalDays, 1) } else { $null }

        $status = 'OK'
        $detail = "$($mine.Count) restore point(s)"
        if ($mine.Count -eq 0) {
            $status = 'High'
            $detail = 'Shadow storage exists but there are no restore points on this volume.'
        } elseif ($maxBytes -le 0) {
            $status = 'Medium'
            $detail = 'Shadow storage is unbounded, so it can grow until the volume fills.'
        } elseif ($usedPercent -ge $CriticalPercent) {
            $status = 'High'
            $detail = "Shadow storage is $usedPercent percent of its maximum. Oldest restore points are being deleted to make room."
        } elseif ($usedPercent -ge $WarnPercent) {
            $status = 'Medium'
            $detail = "Shadow storage is $usedPercent percent of its maximum."
        }

        $result.Add([pscustomobject]@{
            Volume           = $label
            ShadowCopies     = $mine.Count
            OldestCopy       = $oldest
            NewestCopy       = $newest
            OldestAgeDays    = $ageDays
            MaxGB            = & $toGB $maxBytes
            UsedGB           = & $toGB $usedBytes
            UsedPercentOfMax = $usedPercent
            Status           = $status
            Detail           = $detail
        })
    }
}

$result | ForEach-Object { $_ }

if ($OutputPath) {
    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $csv = Join-Path $OutputPath 'ShadowCopies.csv'
    $result | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    Write-Verbose "Wrote $csv"
}
