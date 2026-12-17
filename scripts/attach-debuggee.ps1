<#
.SYNOPSIS
    Starts a kernel debugging session from inside the debugger VM.

.DESCRIPTION
    WinDbg has to run in the guest's interactive console session: a process started
    over WinRM lands in session 0 and is invisible on the VirtualBox window. This
    script therefore registers a scheduled task that runs as the logged-on user and
    starts it, which puts the WinDbg window on the visible desktop.

    Start the listener before the target boots, otherwise the initial break is missed
    and the target just carries on booting.

.EXAMPLE
    .\attach-debuggee.ps1 -Transport net

.EXAMPLE
    .\attach-debuggee.ps1 -Transport serial -ComPort COM2
#>
[CmdletBinding()]
param(
    [ValidateSet('net', 'serial')]
    [string]$Transport,

    [int]$KdPort,
    [string]$KdKey,
    [string]$ComPort = 'COM2',
    [string]$InitScript = 'C:\lab\windbg\init.txt',
    [switch]$NoInit,
    [switch]$Stop
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$StateFile = 'C:\lab\state\debugger.json'
$TaskName = 'WinKEE-WinDbg'

function Write-LabLog {
    param([string]$Message)
    Write-Host ('[{0:HH:mm:ss}] {1}' -f (Get-Date), $Message)
}

function Stop-WinDbgSession {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($task) {
        Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    }

    Get-Process -Name 'windbg', 'windbgx', 'WinDbgX' -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
}

Stop-WinDbgSession

if ($Stop) {
    Write-LabLog 'stopped any running WinDbg session'
    return
}

$state = $null
if (Test-Path -LiteralPath $StateFile) {
    $state = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
}

if (-not $Transport) {
    $Transport = if ($state) { $state.transport } else { 'net' }
}

if ($Transport -eq 'net') {
    if (-not $KdPort -and $state) { $KdPort = [int]$state.kdPort }
    if (-not $KdPort) { $KdPort = 50000 }
    if (-not $KdKey -and $state) { $KdKey = [string]$state.kdKey }

    if (-not $KdKey) {
        throw 'No KDNET key available. Pass -KdKey or provision the debugger VM first.'
    }
}

$winDbg = if ($state) { $state.windbg } else { $null }
if (-not $winDbg -or -not (Test-Path -LiteralPath $winDbg)) {
    $winDbg = Get-Command 'windbg.exe' -ErrorAction SilentlyContinue
    if ($winDbg) {
        $winDbg = $winDbg.Source
    }
    else {
        $appx = Get-AppxPackage -Name 'Microsoft.WinDbg' -ErrorAction SilentlyContinue
        if ($appx) {
            $winDbg = Join-Path $appx.InstallLocation 'WinDbgX.exe'
        }
    }
}

if (-not $winDbg -or -not (Test-Path -LiteralPath $winDbg)) {
    throw 'WinDbg was not found. Re-provision the debugger VM or install WinDbg manually.'
}

$connection = if ($Transport -eq 'net') {
    "net:port=$KdPort,key=$KdKey"
}
else {
    "com:port=$ComPort,baud=115200"
}

$argumentList = [System.Collections.Generic.List[string]]::new()
$argumentList.Add('-k')
$argumentList.Add($connection)

if (-not $NoInit -and (Test-Path -LiteralPath $InitScript)) {
    $argumentList.Add('-c')
    $argumentList.Add("`$`$><$InitScript")
}

$arguments = $argumentList -join ' '

$interactiveUser = $null
try {
    $interactiveUser = (Get-CimInstance -ClassName Win32_ComputerSystem).UserName
}
catch {
    $interactiveUser = $null
}

if (-not $interactiveUser) {
    $interactiveUser = "$env:COMPUTERNAME\vagrant"
    Write-LabLog "no console session detected, scheduling as $interactiveUser anyway"
}

Write-LabLog "transport $Transport"
Write-LabLog "  $connection"
Write-LabLog "  WinDbg $winDbg"
Write-LabLog "  as $interactiveUser"

$action = New-ScheduledTaskAction -Execute $winDbg -Argument $arguments `
    -WorkingDirectory 'C:\lab\windbg'
$principal = New-ScheduledTaskPrincipal -UserId $interactiveUser -LogonType Interactive -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew

Register-ScheduledTask -TaskName $TaskName -Action $action -Principal $principal `
    -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $TaskName

Start-Sleep -Seconds 3
$running = Get-Process -Name 'windbg', 'windbgx', 'WinDbgX' -ErrorAction SilentlyContinue

if (-not $running) {
    Write-LabLog 'warn: WinDbg did not appear within 3 seconds, check the debugger VM desktop'
    Write-LabLog '      the task exists as WinKEE-WinDbg, its history shows why it failed'
    return
}

Write-LabLog "WinDbg is running as process $($running[0].Id)"

if ($Transport -eq 'net') {
    Write-LabLog ''
    Write-LabLog 'The listener is waiting for the target to boot.'
    Write-LabLog 'Boot or reboot the debuggee now: lab.ps1 run does this for you.'
}
else {
    Write-LabLog ''
    Write-LabLog 'Serial: the target must boot after this listener, or WinDbg will'
    Write-LabLog 'sit in a reconnect loop until the next reboot.'
}
