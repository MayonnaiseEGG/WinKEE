<#
.SYNOPSIS
    Cleanup pass before Packer shuts the build VM down and packages it as a box.
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Write-Log {
    param([string]$Message)
    Write-Host ('[{0:HH:mm:ss}] {1}' -f (Get-Date), $Message)
}

function Invoke-Step {
    param([string]$Name, [scriptblock]$Action)

    Write-Log "==> $Name"
    try {
        & $Action
        Write-Log '    ok'
    }
    catch {
        Write-Log "    FAILED: $($_.Exception.Message)"
    }
}

Write-Log 'WinKEE finalize starting'

Invoke-Step 'Assert base box has no kernel debug settings' {
    $enum = & bcdedit.exe /enum "{current}" 2>&1 | Out-String
    if ($enum -match '(?im)^\s*debug\s+Yes') {
        throw 'the base box still has kernel debugging enabled, that would leak into both roles'
    }
    if ($enum -match '(?im)^\s*testsigning\s+Yes') {
        throw 'the base box still has test signing enabled'
    }
}

Invoke-Step 'Re-assert autologon' {
    $winlogon = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    Set-ItemProperty -Path $winlogon -Name 'AutoAdminLogon' -Value '1' -Type String
    Set-ItemProperty -Path $winlogon -Name 'DefaultUserName' -Value 'vagrant' -Type String
    Set-ItemProperty -Path $winlogon -Name 'DefaultPassword' -Value 'vagrant' -Type String
    Set-ItemProperty -Path $winlogon -Name 'DefaultDomainName' -Value $env:COMPUTERNAME -Type String
}

Invoke-Step 'Clear event logs' {
    foreach ($log in Get-WinEvent -ListLog * -ErrorAction SilentlyContinue |
                       Where-Object { $_.RecordCount -gt 0 -and $_.IsEnabled }) {
        try {
            [void][System.Diagnostics.Eventing.Reader.EventLogSession]::GlobalSession.ClearLog($log.LogName)
        }
        catch {
        }
    }
}

Invoke-Step 'Clear temporary files' {
    $paths = @("$env:TEMP", 'C:\Windows\Temp', 'C:\Users\vagrant\AppData\Local\Temp')
    foreach ($path in $paths) {
        if (Test-Path -LiteralPath $path) {
            Get-ChildItem -LiteralPath $path -Force -ErrorAction SilentlyContinue |
                Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-Item -LiteralPath 'C:\winkee-bootstrap.log' -Force -ErrorAction SilentlyContinue
}

Invoke-Step 'Remove the provisioning floppy reference' {
    Remove-Item -LiteralPath 'C:\Windows\Setup\Scripts\SetupComplete.cmd' -Force -ErrorAction SilentlyContinue
}

Write-Log 'WinKEE finalize finished'
