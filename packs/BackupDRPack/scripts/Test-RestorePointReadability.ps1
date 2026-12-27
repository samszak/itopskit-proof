#Requires -Version 5.1
<#
.SYNOPSIS
    Proves a restore point can actually be read: mounts the newest shadow copy read-only, reads a file out of it,
    and reports the hash, so you know the copy is not just listed but usable.
.DESCRIPTION
    Read-only against the source volume. A backup that exists is not the same as a backup that restores, and the
    cheapest honest proof is to open the shadow copy and read a file back out of it.

    What this proves: the shadow copy is mountable, the file is readable from it, and the content is what was on
    disk at the time the copy was taken.
    What this does not prove: that a bare-metal restore of the whole server works, that the backup product's own
    restore path works, or that files excluded from VSS are protected. It reads one file, not a system.

    Requires an elevated session. Nothing is written to the source volume; when -ExtractTo is given, the file is
    written to that folder so you can diff it yourself.
.PARAMETER Volume
    Source volume to test, for example C:\. Default C:\.
.PARAMETER FilePath
    Path of the file inside the volume, relative or absolute. Default Windows\System32\drivers\etc\hosts, which
    exists on every Windows installation and rarely changes.
.PARAMETER ShadowId
    A specific shadow copy ID from Get-ShadowCopyReport. Default is the newest copy on the volume.
.PARAMETER ExtractTo
    Optional folder. The file is also written there, from the shadow copy, so it can be compared by hand.
.PARAMETER OutputPath
    Optional folder. Writes RestoreProof.csv there.
.EXAMPLE
    .\Test-RestorePointReadability.ps1
.EXAMPLE
    .\Test-RestorePointReadability.ps1 -Volume 'D:\' -FilePath 'Data\config.xml' -ExtractTo C:\Temp\proof
.OUTPUTS
    One object: Volume, ShadowId, ShadowCreated, FilePath, ShadowBytes, ShadowHash, LiveHash,
    ContentDiffersFromLive, Status, Detail.
.LINK
    https://samirwave838.gumroad.com/l/itopskit-bundle
#>
[CmdletBinding()]
param(
    [string]$Volume = 'C:\',
    [string]$FilePath = 'Windows\System32\drivers\etc\hosts',
    [string]$ShadowId,
    [string]$ExtractTo,
    [string]$OutputPath
)

if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    throw 'This pack audits Windows Server backup. It only runs on Windows.'
}

function Get-Sha256 {
    param([string]$Path)
    try {
        $stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try {
            $sha = [System.Security.Cryptography.SHA256]::Create()
            $hash = $sha.ComputeHash($stream)
            return ([System.BitConverter]::ToString($hash) -replace '-', '')
        } finally {
            $stream.Dispose()
        }
    } catch {
        return $null
    }
}

function Get-VolumeDeviceId {
    param([string]$Path)
    $drive = ($Path -replace '\\', '').TrimEnd(':')
    if ($drive.Length -eq 1) {
        $vol = Get-CimInstance -ClassName Win32_Volume -Filter "DriveLetter='$($drive):'" -ErrorAction SilentlyContinue
        if ($vol) { return $vol.DeviceID }
    }
    return $null
}

if (-not $Volume.EndsWith('\')) { $Volume = $Volume + '\' }
$relative = $FilePath.TrimStart('\')
$deviceId = Get-VolumeDeviceId -Path $Volume

$copy = $null
if ($ShadowId) {
    $copy = Get-CimInstance -ClassName Win32_ShadowCopy -ErrorAction SilentlyContinue |
        Where-Object { $_.ID -eq $ShadowId } | Select-Object -First 1
} else {
    $all = @(Get-CimInstance -ClassName Win32_ShadowCopy -ErrorAction SilentlyContinue)
    if ($deviceId) {
        $copy = $all | Where-Object { $_.VolumeName -eq $deviceId } | Sort-Object { $_.InstallDate } -Descending | Select-Object -First 1
    }
    if (-not $copy) {
        $copy = $all | Where-Object { $_.VolumeName -eq $Volume } | Sort-Object { $_.InstallDate } -Descending | Select-Object -First 1
    }
}

if (-not $copy) {
    $row = [pscustomobject]@{
        Volume                 = $Volume
        ShadowId               = $null
        ShadowCreated          = $null
        FilePath               = $relative
        ShadowBytes            = $null
        ShadowHash             = $null
        LiveHash               = $null
        ContentDiffersFromLive = $null
        Status                 = 'Medium'
        Detail                 = "No Windows shadow copy exists on this volume (volume device id $deviceId), so there is no Windows restore point to prove. If this server is backed up by another product, such as Veeam or Veritas, its restore points are in its own repository and this check cannot see them: run that product's own restore test."
    }
    $row
    if ($OutputPath) {
        if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
        $row | Export-Csv -LiteralPath (Join-Path $OutputPath 'RestoreProof.csv') -NoTypeInformation -Encoding UTF8
    }
    exit 1
}

$created = $null
$rawCreated = $copy.InstallDate
if ($rawCreated -is [datetime]) { $created = $rawCreated }
elseif ($rawCreated) { try { $created = [Management.ManagementDateTimeConverter]::ToDateTime([string]$rawCreated) } catch { $created = $null } }

$device = $copy.DeviceObject.TrimEnd('\')
$shadowPath = "$device\$relative"
$livePath = Join-Path $Volume $relative

$shadowBytes = $null
$shadowHash = $null
$liveHash = $null
$differs = $null

try {
    $item = Get-Item -LiteralPath $shadowPath -ErrorAction Stop
    $shadowBytes = $item.Length
    $shadowHash = Get-Sha256 -Path $shadowPath
} catch {
    $shadowBytes = $null
}

if (Test-Path -LiteralPath $livePath) { $liveHash = Get-Sha256 -Path $livePath }
if ($shadowHash -and $liveHash) { $differs = ($shadowHash -ne $liveHash) }

if ($ExtractTo -and $shadowBytes) {
    if (-not (Test-Path -LiteralPath $ExtractTo)) { New-Item -ItemType Directory -Path $ExtractTo -Force | Out-Null }
    try { Copy-Item -LiteralPath $shadowPath -Destination $ExtractTo -Force -ErrorAction Stop } catch { Write-Warning "Could not extract to $ExtractTo : $($_.Exception.Message)" }
}

$status = 'OK'
$detail = "Read $shadowBytes bytes from the shadow copy and hashed it."
if ($null -eq $shadowBytes) {
    $status = 'High'
    $detail = "The shadow copy exists but $relative could not be read from it. The copy may be incomplete, or the file did not exist when it was taken."
} elseif (-not $shadowHash) {
    $status = 'Medium'
    $detail = 'The file was found in the shadow copy but could not be hashed, so its contents were not verified.'
} elseif ($differs) {
    $detail = "Read $shadowBytes bytes. The content differs from the live file, which is what a real point-in-time copy looks like."
}

$row = [pscustomobject]@{
    Volume                 = $Volume
    ShadowId               = $copy.ID
    ShadowCreated          = $created
    FilePath               = $relative
    ShadowBytes            = $shadowBytes
    ShadowHash             = $shadowHash
    LiveHash               = $liveHash
    ContentDiffersFromLive = $differs
    Status                 = $status
    Detail                 = $detail
}

$row

if ($OutputPath) {
    if (-not (Test-Path -LiteralPath $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
    $row | Export-Csv -LiteralPath (Join-Path $OutputPath 'RestoreProof.csv') -NoTypeInformation -Encoding UTF8
    Write-Verbose "Wrote RestoreProof.csv"
}

if ($status -eq 'High') { exit 1 }
