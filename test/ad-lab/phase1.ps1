# Runs as SYSTEM at the end of setup, from SetupComplete.cmd.
# Installs AD DS and DNS, promotes this machine to the first domain controller of lab.local,
# registers the phase that continues after the reboot, and restarts.
$ErrorActionPreference = 'Continue'
$dir = 'C:\Windows\Setup\Scripts'
$log = Join-Path $dir 'phase1.log'

# SetupComplete.cmd and the answer file's FirstLogonCommand can both call this script.
# The first caller writes the marker and does the work; the second one leaves.
$marker = Join-Path $dir 'phase1.started'
if (Test-Path -LiteralPath $marker) {
    Add-Content -Path $log -Value "phase1 already started at $((Get-Item $marker).LastWriteTime), leaving"
    exit 0
}
"started $(Get-Date -Format o) on $env:COMPUTERNAME" | Set-Content -Path $marker -Encoding UTF8

function Send-File {
    param([string]$Name, [string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    try {
        Invoke-RestMethod -Uri "http://10.0.2.2:8000/upload?name=$Name" -Method Post -InFile $Path -TimeoutSec 60 | Out-Null
    } catch {
        Add-Content -Path $log -Value "could not send ${Name}: $($_.Exception.Message)"
    }
}

try { Start-Transcript -Path $log -Force | Out-Null } catch { }

Write-Host "phase1 on $env:COMPUTERNAME, $([Environment]::OSVersion.VersionString)"
Write-Host "install: $((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').ProductName) $((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').DisplayVersion)"
Get-NetIPConfiguration | Out-String | Write-Host

Write-Host '--- installing AD-Domain-Services and DNS'
$feature = Install-WindowsFeature -Name AD-Domain-Services, DNS -IncludeManagementTools
Write-Host "Success: $($feature.Success)  RestartNeeded: $($feature.RestartNeeded)"

$password = ConvertTo-SecureString 'Lab!Passw0rd2026' -AsPlainText -Force
Write-Host '--- promoting lab.local'
$promotion = Install-ADDSForest -DomainName 'lab.local' -DomainNetbiosName 'LAB' -InstallDns -SafeModeAdministratorPassword $password -Force -NoRebootOnCompletion -WarningAction SilentlyContinue
Write-Host "promotion: $($promotion.Status) - $($promotion.Message)"

Write-Host '--- registering the continuation task'
schtasks /create /tn LabContinue /sc onstart /ru SYSTEM /rl HIGHEST /f /tr "powershell -NoProfile -ExecutionPolicy Bypass -File $dir\continue.ps1" 2>&1 | Write-Host

try { Stop-Transcript | Out-Null } catch { }
Send-File -Name 'phase1.log' -Path $log
Restart-Computer -Force
