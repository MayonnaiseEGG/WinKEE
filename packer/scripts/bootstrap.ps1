<#
.SYNOPSIS
    First-boot configuration for the WinKEE base box.

.DESCRIPTION
    Runs from the answer-file floppy at the first logon of the build, before Packer
    takes over over WinRM. Everything here has to be safe for both roles, because the
    same box is cloned into the debugger and the debuggee. Role-specific kernel
    settings live in provision\debuggee.ps1 and provision\debugger.ps1.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$logFile = 'C:\winkee-bootstrap.log'

function Write-Log {
    param([string]$Message)
    $line = '[{0:HH:mm:ss}] {1}' -f (Get-Date), $Message
    Write-Host $line
    Add-Content -LiteralPath $logFile -Value $line -Encoding utf8
}

function Invoke-Step {
    param([string]$Name, [scriptblock]$Action)

    Write-Log "==> $Name"
    try {
        & $Action
        Write-Log "    ok"
    }
    catch {
        Write-Log "    FAILED: $($_.Exception.Message)"
    }
}

Write-Log 'WinKEE bootstrap starting'
Write-Log "  computer: $env:COMPUTERNAME"
Write-Log "  user:     $env:USERNAME"

Invoke-Step 'Disable Defender real-time protection' {
    Set-MpPreference -DisableRealtimeMonitoring $true -ErrorAction Stop
    Set-MpPreference -DisableIOAVProtection $true -ErrorAction SilentlyContinue
    Set-MpPreference -DisableBehaviorMonitoring $true -ErrorAction SilentlyContinue
    Set-MpPreference -DisableScriptScanning $true -ErrorAction SilentlyContinue
    Add-MpPreference -ExclusionPath 'C:\lab', 'C:\symbols', 'C:\ProgramData\WinKEE' -ErrorAction SilentlyContinue
}

Invoke-Step 'Disable hibernation and Fast Startup' {
    & powercfg.exe /hibernate off
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' `
        -Name 'HiberbootEnabled' -Value 0 -Type DWord
}

Invoke-Step 'Disable sleep and display timeouts' {
    & powercfg.exe /change standby-timeout-ac 0
    & powercfg.exe /change hibernate-timeout-ac 0
    & powercfg.exe /change monitor-timeout-ac 0
    & powercfg.exe /change disk-timeout-ac 0
    & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_BUTTONS LIDACTION 0
}

Invoke-Step 'Disable lock screen and screensaver' {
    New-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' -Force | Out-Null
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' `
        -Name 'NoLockScreen' -Value 1 -Type DWord

    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' `
        -Name 'InactivityTimeoutSecs' -Value 0 -Type DWord

    & reg.exe add 'HKCU\Control Panel\Desktop' /v ScreenSaveActive /t REG_SZ /d 0 /f | Out-Null
}

Invoke-Step 'Keep the autologon session alive' {
    $winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    Set-ItemProperty -Path $winlogon -Name 'AutoAdminLogon' -Value '1' -Type String
    Set-ItemProperty -Path $winlogon -Name 'DefaultUserName' -Value 'vagrant' -Type String
    Set-ItemProperty -Path $winlogon -Name 'DefaultPassword' -Value 'vagrant' -Type String
    Set-ItemProperty -Path $winlogon -Name 'DefaultDomainName' -Value $env:COMPUTERNAME -Type String
    Remove-ItemProperty -Path $winlogon -Name 'AutoLogonCount' -ErrorAction SilentlyContinue
}

Invoke-Step 'Enable Remote Desktop' {
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' `
        -Name 'fDenyTSConnections' -Value 0 -Type DWord
    & netsh.exe advfirewall firewall set rule group='remote desktop' new enable=Yes | Out-Null
}

Invoke-Step 'Disable Windows Update service' {
    & sc.exe config wuauserv start= disabled | Out-Null
    & sc.exe stop wuauserv | Out-Null
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' `
        -Name 'NoAutoRebootWithLoggedOnUsers' -Value 1 -Type DWord -ErrorAction SilentlyContinue
}

Invoke-Step 'Crash control and page file' {
    $crash = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'
    Set-ItemProperty -Path $crash -Name 'AutoReboot' -Value 0 -Type DWord
    Set-ItemProperty -Path $crash -Name 'AlwaysKeepMemoryDump' -Value 1 -Type DWord
    Set-ItemProperty -Path $crash -Name 'CrashDumpEnabled' -Value 2 -Type DWord
    Set-ItemProperty -Path $crash -Name 'DumpFile' -Value '%SystemRoot%\MEMORY.DMP' -Type ExpandString
    Set-ItemProperty -Path $crash -Name 'LogEvent' -Value 1 -Type DWord

    $cs = Get-CimInstance -ClassName Win32_ComputerSystem
    if (-not $cs.AutomaticManagedPagefile) {
        Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true }
    }
}

Invoke-Step 'Silence Windows Error Reporting popups' {
    New-Item -Path 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' -Force | Out-Null
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' `
        -Name 'Disabled' -Value 1 -Type DWord
    Disable-WindowsErrorReporting -ErrorAction SilentlyContinue | Out-Null
}

Invoke-Step 'Disable System Restore shadow copies' {
    & vssadmin.exe delete shadows /all /quiet 2>&1 | Out-Null
    & sc.exe config VSS start= disabled | Out-Null
}

Invoke-Step 'Create lab directories' {
    foreach ($dir in 'C:\lab', 'C:\lab\state', 'C:\lab\tools', 'C:\lab\scripts',
                     'C:\lab\windbg', 'C:\symbols') {
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }
}

Invoke-Step 'Verify WinRM is reachable' {
    $service = Get-Service -Name WinRM
    if ($service.Status -ne 'Running') {
        Start-Service -Name WinRM
    }
    & winrm.exe set winrm/config/service '@{AllowUnencrypted="true"}' | Out-Null
    & winrm.exe set winrm/config/service/auth '@{Basic="true"}' | Out-Null
}

Write-Log 'WinKEE bootstrap finished'
