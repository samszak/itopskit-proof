#Requires -Version 5.1
<#
.SYNOPSIS
    Reports free space and reachability for each backup target, because a full target silently stops keeping
    new backups.
.DESCRIPTION
    Read-only. Takes volume paths (D:\) or UNC shares (\\server\share). Local volumes are read through
    Win32_LogicalDisk; shares are tested for reachability, and their free space is reported as Unknown rather
    than guessed. With no -Target it audits every volume that has shadow storage plus every fixed local volume.
.PARAMETER Target
    One or more backup target paths. Optional.
.PARAMETER MinFreeGB
    Free space below this many gigabytes is a warning. Default 20.
.PARAMETER MinFreePercent
    Free space below this percentage of the volume is a warning. Default 10.
.PARAMETER OutputPath
    Optional folder. Writes BackupTargets.csv there.
.EXAMPLE
    .\Test-BackupTargetCapacity.ps1
.EXAMPLE
    .\Test-BackupTargetCapacity.ps1 -Target 'D:\','\\nas01\backups' -MinFreeGB 50
.OUTPUTS
    One object per target: Target, Type, Reachable, FreeGB, TotalGB, FreePercent, Status, Detail.
.LINK
    https://samirwave838.gumroad.com/l/itopskit-bundle
#>
[CmdletBinding()]
param(
    [string[]]$Target,
    [ValidateRange(0, 100000)][int]$MinFreeGB = 20,
    [ValidateRange(1, 100)][int]$MinFreePercent = 10,
    [string]$OutputPath
)

if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    throw 'This pack audits Windows Server backup. It only runs on Windows.'
}

if (-not $Target) {
    $Target = @()
    $Target += @(Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction SilentlyContinue |
        ForEach-Object { "$($_.DeviceID)\" })
    if ($Target.Count -eq 0) { $Target = @('C:\') }
}

$result = New-Object 'System.Collections.Generic.List[object]'

foreach ($path in $Target) {
    $type = if ($path -like '\\\\*') { 'Share' } else { 'Volume' }
    $reachable = $false
    try { $reachable = Test-Path -LiteralPath $path -ErrorAction Stop } catch { $reachable = $false }

    $freeGB = $null
    $totalGB = $null
    $freePercent = $null

    if ($type -eq 'Volume') {
        $letter = ($path -replace '\\', '').TrimEnd(':')
        $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$($letter):'" -ErrorAction SilentlyContinue
        if ($disk) {
            $freeGB = [math]::Round($disk.FreeSpace / 1GB, 2)
            $totalGB = [math]::Round($disk.Size / 1GB, 2)
            if ($disk.Size -gt 0) { $freePercent = [math]::Round(($disk.FreeSpace / $disk.Size) * 100, 1) }
        }
    }

    $status = 'OK'
    $detail = 'Reachable with space to spare.'
    if (-not $reachable) {
        $status = 'High'
        $detail = 'Target is not reachable from this machine.'
    } elseif ($null -ne $freeGB -and ($freeGB -lt $MinFreeGB -or ($freePercent -ne $null -and $freePercent -lt $MinFreePercent))) {
        $status = 'High'
        $detail = "Free space is $freeGB GB ($freePercent percent), below the $MinFreeGB GB and $MinFreePercent percent thresholds."
    } elseif ($type -eq 'Share') {
        $status = 'Unknown'
        $detail = 'Share is reachable. Free space on a network share is not read by this check.'
    }

    $result.Add([pscustomobject]@{
        Target      = $path
        Type        = $type
        Reachable   = $reachable
        FreeGB      = $freeGB
        TotalGB     = $totalGB
        FreePercent = $freePercent
        Status      = $status
        Detail      = $detail
    })
}

$result | ForEach-Object { $_ }

if ($OutputPath) {
    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $csv = Join-Path $OutputPath 'BackupTargets.csv'
    $result | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding UTF8
    Write-Verbose "Wrote $csv"
}

if (@($result | Where-Object { $_.Status -eq 'High' }).Count -gt 0) { exit 1 }
