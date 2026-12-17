<#
.SYNOPSIS
    Baseline configuration applied to both lab VMs.

.DESCRIPTION
    Everything here has to be idempotent: Vagrant re-runs provisioners on
    `vagrant provision` and the resulting state is captured in a snapshot, so any
    step that is not repeatable will corrupt later runs.
#>
[CmdletBinding()]
param(
    [ValidateSet('debugger', 'debuggee')]
    [string]$Role = 'debuggee'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$LogRoot = 'C:\lab\logs'
$LogFile = Join-Path $LogRoot 'provision.log'

function Write-LabLog {
    param([string]$Message)

    $line = '[{0:HH:mm:ss}] [{1}] {2}' -f (Get-Date), $Role, $Message
    Write-Host $line

    if (-not (Test-Path -LiteralPath $LogRoot)) {
        New-Item -ItemType Directory -Path $LogRoot -Force | Out-Null
    }
    Add-Content -LiteralPath $LogFile -Value $line -Encoding utf8
}

function Write-LabStep { param([string]$Message) Write-LabLog "==> $Message" }
function Write-LabOk   { param([string]$Message) Write-LabLog "    ok: $Message" }
function Write-LabWarn { param([string]$Message) Write-LabLog "    warn: $Message" }

function Invoke-LabStep {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Action,
        [switch]$Critical
    )

    Write-LabStep $Name
    try {
        & $Action
    }
    catch {
        if ($Critical) {
            throw "$Name failed: $($_.Exception.Message)"
        }
        Write-LabWarn "$Name failed: $($_.Exception.Message)"
    }
}

function Test-Administrator {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Administrator)) {
    throw 'common.ps1 must run elevated'
}

Write-LabLog "starting common provisioning for role '$Role'"
Write-LabLog "  host $env:COMPUTERNAME, PowerShell $($PSVersionTable.PSVersion)"

Invoke-LabStep -Name 'create lab directories' -Critical -Action {
    foreach ($dir in 'C:\lab', 'C:\lab\state', 'C:\lab\tools', 'C:\lab\scripts',
                     'C:\lab\windbg', 'C:\lab\logs', 'C:\symbols') {
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }
    Write-LabOk 'C:\lab tree ready'
}

Invoke-LabStep -Name 'relax Defender for the lab directories' -Action {
    Set-MpPreference -DisableRealtimeMonitoring $true -ErrorAction Stop
    Set-MpPreference -DisableIOAVProtection $true -ErrorAction SilentlyContinue
    Set-MpPreference -DisableBehaviorMonitoring $true -ErrorAction SilentlyContinue
    Add-MpPreference -ExclusionPath 'C:\lab', 'C:\symbols' -ErrorAction SilentlyContinue
    Write-LabOk 'real-time scanning off for C:\lab and C:\symbols'
}

Invoke-LabStep -Name 'disable Fast Startup and hibernation' -Critical -Action {
    & powercfg.exe /hibernate off | Out-Null
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' `
        -Name 'HiberbootEnabled' -Value 0 -Type DWord
    Write-LabOk 'hiberboot disabled'
}

Invoke-LabStep -Name 'keep the console session awake' -Action {
    & powercfg.exe /change standby-timeout-ac 0 | Out-Null
    & powercfg.exe /change monitor-timeout-ac 0 | Out-Null
    & powercfg.exe /change disk-timeout-ac 0 | Out-Null

    New-Item -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' -Force | Out-Null
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization' `
        -Name 'NoLockScreen' -Value 1 -Type DWord
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' `
        -Name 'InactivityTimeoutSecs' -Value 0 -Type DWord
    Write-LabOk 'the debugger session will not lock while you are away'
}

Invoke-LabStep -Name 'keep autologon so the full screen session always exists' -Critical -Action {
    $winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    Set-ItemProperty -Path $winlogon -Name 'AutoAdminLogon' -Value '1' -Type String
    Set-ItemProperty -Path $winlogon -Name 'DefaultUserName' -Value 'vagrant' -Type String
    Set-ItemProperty -Path $winlogon -Name 'DefaultPassword' -Value 'vagrant' -Type String
    Set-ItemProperty -Path $winlogon -Name 'DefaultDomainName' -Value $env:COMPUTERNAME -Type String
    Remove-ItemProperty -Path $winlogon -Name 'AutoLogonCount' -ErrorAction SilentlyContinue
    Write-LabOk 'autologon enabled'
}

Invoke-LabStep -Name 'never reboot on crash' -Action {
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl' `
        -Name 'AutoReboot' -Value 0 -Type DWord
    Write-LabOk 'AutoReboot off, a bugcheck stays on screen'
}

Invoke-LabStep -Name 'make TLS 1.2 the default for .NET downloads' -Action {
    $base = 'HKLM:\SOFTWARE\Microsoft\.NETFramework\v4.0.30319'
    if (-not (Test-Path -LiteralPath $base)) {
        New-Item -Path $base -Force | Out-Null
    }
    Set-ItemProperty -Path $base -Name 'SchUseStrongCrypto' -Value 1 -Type DWord
    Write-LabOk 'strong crypto enabled'
}

Write-LabLog 'common provisioning finished'
