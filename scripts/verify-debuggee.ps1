<#
.SYNOPSIS
    Confirms that the debuggee is actually armed for kernel debugging.

.DESCRIPTION
    Runs inside the debuggee after the reboot that activates the boot configuration.
    Provisioning can succeed while the target still boots normally, for example when
    bcdedit silently ignored a setting or the driver refused to load, so this script
    re-reads the live state and fails loudly instead of leaving a target that quietly
    never reaches the debugger.
#>
[CmdletBinding()]
param(
    [switch]$RequireDriver,
    [string]$StateFile = 'C:\lab\state\debuggee.json'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Result {
    param([bool]$Ok, [string]$Message)

    if ($Ok) {
        Write-Host "  PASS  $Message" -ForegroundColor Green
    }
    else {
        Write-Host "  FAIL  $Message" -ForegroundColor Red
    }
}

if (-not (Test-Path -LiteralPath $StateFile)) {
    Write-Host 'debuggee.json is missing, provisioning did not complete' -ForegroundColor Red
    exit 1
}

$state = Get-Content -LiteralPath $StateFile -Raw | ConvertFrom-Json
$bootEntry = (& bcdedit.exe /enum '{current}' 2>&1) -join "`n"
$debugSettings = (& bcdedit.exe /dbgsettings 2>&1) -join "`n"

$failures = 0

Write-Host 'debuggee health check'
Write-Host "  transport $($state.transport)"

$checks = @(
    @{ name = 'kernel debugging enabled';           ok = ($bootEntry -match '(?im)^\s*debug\s+Yes') }
    @{ name = 'test signing enabled';               ok = ($bootEntry -match '(?im)^\s*testsigning\s+Yes') }
)

if ($state.transport -eq 'net') {
    $checks += @{ name = "debugger type is NET"; ok = ($debugSettings -match '(?im)^\s*debugtype\s+NET') }
    $checks += @{ name = "hostip is $($state.debuggerIp)"; ok = ($debugSettings -match ([regex]::Escape($state.debuggerIp))) }
    $checks += @{ name = "port is $($state.kdPort)"; ok = ($debugSettings -match "(?im)^\s*port\s+$($state.kdPort)\s*$") }
    $checks += @{ name = 'KDNET key matches provisioning'; ok = ($debugSettings -match ([regex]::Escape($state.kdKey))) }
}
else {
    $checks += @{ name = 'debugger type is SERIAL'; ok = ($debugSettings -match '(?im)^\s*debugtype\s+SERIAL') }
    $checks += @{ name = 'serial debug port is 1'; ok = ($debugSettings -match '(?im)^\s*debugport\s+1\s*$') }
}

$service = Get-Service -Name $state.hevdService -ErrorAction SilentlyContinue
$driverCheck = @{
    name = "HEVD service is running"
    ok   = ($service -and $service.Status -eq 'Running')
}

if ($RequireDriver) {
    $checks += $driverCheck
}

foreach ($check in $checks) {
    Write-Result -Ok $check.ok -Message $check.name
    if (-not $check.ok) { $failures++ }
}

if ($service -and $service.Status -eq 'Running') {
    Write-Result -Ok $true -Message 'HEVD is loaded, the lab target is ready'
}
elseif ($RequireDriver) {
    Write-Result -Ok $false -Message 'HEVD did not load, check testsigning and the driver signature'
}
else {
    $serviceState = if ($service) { $service.Status } else { 'not registered' }
    Write-Host "  NOTE  HEVD is not loaded yet ($serviceState), it loads on the next boot" -ForegroundColor Yellow
}

if ($failures -gt 0) {
    Write-Host ''
    Write-Host "$failures check(s) failed" -ForegroundColor Red
    Write-Host 'WIN KEE VERIFY FAILED'
    exit 1
}

Write-Host 'WIN KEE VERIFY OK'
exit 0
