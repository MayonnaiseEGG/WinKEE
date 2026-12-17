<#
.SYNOPSIS
    Turns the debuggee VM into a kernel debugging target.

.DESCRIPTION
    Enables kernel debugging, test signing and a crash dump policy, then installs
    HackSys Extreme Vulnerable Driver so there is something to debug. Every setting
    is written through bcdedit and read back afterwards, because a silent bcdedit
    failure produces a target that simply never reaches the debugger.
#>
[CmdletBinding()]
param(
    [ValidateSet('debugger', 'debuggee')]
    [string]$Role = 'debuggee',

    [ValidateSet('net', 'serial')]
    [string]$Transport = 'net',

    [string]$DebuggerIp = '192.168.56.10',
    [int]$KdPort = 50000,
    [string]$KdKey = '',
    [string]$HevdVersion = 'latest'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$HevdRoot = 'C:\lab\hevd'
$StateFile = 'C:\lab\state\debuggee.json'
$LogFile = 'C:\lab\logs\provision.log'
$ServiceName = 'HEVD'

function Write-LabLog {
    param([string]$Message)

    $line = '[{0:HH:mm:ss}] [debuggee] {1}' -f (Get-Date), $Message
    Write-Host $line
    Add-Content -LiteralPath $LogFile -Value $line -Encoding utf8
}

function Invoke-LabStep {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Action,
        [switch]$Critical
    )

    Write-LabLog "==> $Name"
    try {
        & $Action
    }
    catch {
        if ($Critical) {
            throw "$Name failed: $($_.Exception.Message)"
        }
        Write-LabLog "    warn: $Name failed: $($_.Exception.Message)"
    }
}

function Invoke-BcdEdit {
    param([Parameter(Mandatory)][string[]]$Arguments)

    $output = & bcdedit.exe @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "bcdedit $($Arguments -join ' ') failed: $($output -join ' ')"
    }
    return $output
}

function Get-BootEntry {
    return (& bcdedit.exe /enum '{current}' 2>&1) -join "`n"
}

function Get-DebugSettings {
    return (& bcdedit.exe /dbgsettings 2>&1) -join "`n"
}

Write-LabLog "configuring kernel debugging over $Transport"

if ($Transport -eq 'net' -and -not $KdKey) {
    throw 'KdKey is required for the net transport, run lab.ps1 init to generate one'
}

Write-LabLog "  debugger $($DebuggerIp):$KdPort, key $KdKey"

Invoke-LabStep -Name 'enable kernel debugging' -Critical -Action {
    Invoke-BcdEdit -Arguments @('/debug', 'on') | Out-Null

    if ($Transport -eq 'net') {
        try {
            Invoke-BcdEdit -Arguments @('/dbgsettings', 'net', "hostip=$DebuggerIp",
                                        "port=$KdPort", "key=$KdKey") | Out-Null
        }
        catch {
            Write-LabLog '    dbgsettings rejected, resetting the debugger type first'

            Invoke-BcdEdit -Arguments @('/debug', 'off') | Out-Null
            Invoke-BcdEdit -Arguments @('/dbgsettings', 'net', "hostip=$DebuggerIp",
                                        "port=$KdPort", "key=$KdKey") | Out-Null
            Invoke-BcdEdit -Arguments @('/debug', 'on') | Out-Null
        }
    }
    else {
        try {
            Invoke-BcdEdit -Arguments @('/dbgsettings', 'serial', 'debugport=1',
                                        'baudrate=115200') | Out-Null
        }
        catch {
            Write-LabLog '    dbgsettings rejected, resetting the debugger type first'

            Invoke-BcdEdit -Arguments @('/debug', 'off') | Out-Null
            Invoke-BcdEdit -Arguments @('/dbgsettings', 'serial', 'debugport=1',
                                        'baudrate=115200') | Out-Null
            Invoke-BcdEdit -Arguments @('/debug', 'on') | Out-Null
        }
    }

    Write-LabLog '    debug settings written'
}

Invoke-LabStep -Name 'enable test signing' -Critical -Action {
    $secureBoot = $false
    try {
        $secureBoot = Confirm-SecureBootUEFI -ErrorAction Stop
    }
    catch {
        $secureBoot = $false
    }

    if ($secureBoot) {
        throw 'Secure Boot is on, test signing cannot be enabled. Switch the VM firmware to BIOS or disable Secure Boot'
    }

    Invoke-BcdEdit -Arguments @('/set', '{current}', 'testsigning', 'on') | Out-Null
    Write-LabLog '    testsigning on'
}

Invoke-LabStep -Name 'apply kernel developer boot options' -Action {
    Invoke-BcdEdit -Arguments @('/set', '{current}', 'nointegritychecks', 'on') | Out-Null
    Write-LabLog '    nointegritychecks on'
}

Invoke-LabStep -Name 'keep the F8 boot menu available' -Action {
    try {
        Invoke-BcdEdit -Arguments @('/set', '{current}', 'bootmenupolicy', 'Legacy') | Out-Null
        Write-LabLog '    legacy boot menu on, F8 still works if a driver breaks boot'
    }
    catch {
        Write-LabLog '    bootmenupolicy not settable on this build, continuing'
    }
}

Invoke-LabStep -Name 'disable paging of kernel code and data' -Action {
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' `
        -Name 'DisablePagingExecutive' -Value 1 -Type DWord
    Write-LabLog '    DisablePagingExecutive set, kernel pages stay resident for the debugger'
}

Invoke-LabStep -Name 'configure a kernel crash dump' -Critical -Action {
    $crash = 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl'
    Set-ItemProperty -Path $crash -Name 'CrashDumpEnabled' -Value 2 -Type DWord
    Set-ItemProperty -Path $crash -Name 'DumpFile' -Value '%SystemRoot%\MEMORY.DMP' -Type ExpandString
    Set-ItemProperty -Path $crash -Name 'AlwaysKeepMemoryDump' -Value 1 -Type DWord
    Set-ItemProperty -Path $crash -Name 'AutoReboot' -Value 0 -Type DWord
    Set-ItemProperty -Path $crash -Name 'Overwrite' -Value 1 -Type DWord

    $computer = Get-CimInstance -ClassName Win32_ComputerSystem
    if (-not $computer.AutomaticManagedPagefile) {
        Set-CimInstance -InputObject $computer -Property @{ AutomaticManagedPagefile = $true }
    }
    Write-LabLog '    kernel dump to %SystemRoot%\MEMORY.DMP'
}

Invoke-LabStep -Name 'create a standard user to attack from' -Action {
    $existing = Get-LocalUser -Name 'labuser' -ErrorAction SilentlyContinue
    if (-not $existing) {
        $password = ConvertTo-SecureString 'LabUser!123' -AsPlainText -Force
        New-LocalUser -Name 'labuser' -Password $password -PasswordNeverExpires `
            -Description 'unprivileged account for privilege escalation practice' | Out-Null
        Write-LabLog '    labuser created, password LabUser!123, member of Users only'
    }
    else {
        Write-LabLog '    labuser already exists'
    }
}

$hevdPath = $null
$hevdPdb = $null

Invoke-LabStep -Name 'download HackSys Extreme Vulnerable Driver' -Critical -Action {
    if (-not (Test-Path -LiteralPath $HevdRoot)) {
        New-Item -ItemType Directory -Path $HevdRoot -Force | Out-Null
    }

    $headers = @{ 'User-Agent' = 'WinKEE'; 'Accept' = 'application/vnd.github+json' }
    $releaseUri = if ($HevdVersion -eq 'latest') {
        'https://api.github.com/repos/hacksysteam/HackSysExtremeVulnerableDriver/releases/latest'
    }
    else {
        "https://api.github.com/repos/hacksysteam/HackSysExtremeVulnerableDriver/releases/tags/$HevdVersion"
    }

    $release = Invoke-RestMethod -Uri $releaseUri -Headers $headers -UseBasicParsing
    $asset = $release.assets | Where-Object { $_.name -like '*.zip' } | Select-Object -First 1

    if (-not $asset) {
        throw "release $($release.tag_name) has no zip asset"
    }

    $zipPath = Join-Path $HevdRoot 'hevd.zip'
    Write-LabLog "    downloading $($asset.name) from $($release.tag_name)"
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath -UseBasicParsing

    $extract = Join-Path $HevdRoot 'package'
    if (Test-Path -LiteralPath $extract) {
        Remove-Item -LiteralPath $extract -Recurse -Force
    }
    Expand-Archive -LiteralPath $zipPath -DestinationPath $extract -Force

    $sys = Get-ChildItem -LiteralPath $extract -Recurse -Filter 'HEVD.sys' -File | Select-Object -First 1
    if (-not $sys) {
        throw 'the release zip does not contain HEVD.sys'
    }

    $target = Join-Path $HevdRoot 'HEVD.sys'
    Copy-Item -LiteralPath $sys.FullName -Destination $target -Force

    $pdb = Get-ChildItem -LiteralPath $extract -Recurse -Filter 'HEVD.pdb' -File | Select-Object -First 1
    if ($pdb) {
        $pdbTarget = Join-Path $HevdRoot 'HEVD.pdb'
        Copy-Item -LiteralPath $pdb.FullName -Destination $pdbTarget -Force
        Write-LabLog "    pdb saved to $pdbTarget"
    }
    else {
        Write-LabLog '    warn: no HEVD.pdb in the release, symbols will be partial'
    }

    Remove-Item -LiteralPath $zipPath -Force
    Write-LabLog "    driver saved to $target"
}

$hevdPath = Join-Path $HevdRoot 'HEVD.sys'
$hevdPdb = Join-Path $HevdRoot 'HEVD.pdb'
if (-not (Test-Path -LiteralPath $hevdPdb)) { $hevdPdb = $null }

Invoke-LabStep -Name 'register the HEVD kernel service' -Critical -Action {
    $service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
    if ($service) {
        & sc.exe stop $ServiceName | Out-Null
        & sc.exe delete $ServiceName | Out-Null
        Start-Sleep -Seconds 2
    }

    $create = & sc.exe create $ServiceName type= kernel start= system `
        binPath= $hevdPath DisplayName= 'HackSys Extreme Vulnerable Driver' 2>&1

    if ($LASTEXITCODE -ne 0) {
        throw "sc create failed: $($create -join ' ')"
    }

    & sc.exe description $ServiceName 'Intentionally vulnerable driver, WinKEE lab target' | Out-Null
    Write-LabLog "    service $ServiceName registered as start=system"
}

Invoke-LabStep -Name 'try to load the driver now' -Action {
    $start = & sc.exe start $ServiceName 2>&1
    if ($LASTEXITCODE -eq 0) {
        Write-LabLog '    driver loaded'
    }
    else {
        Write-LabLog '    driver did not load yet, expected until the reboot activates test signing'
        $start | Select-Object -First 3 | ForEach-Object { Write-LabLog "      $($_)" }
    }
}

Write-LabLog 'verifying the boot configuration'

$bootEntry = Get-BootEntry
$debugSettings = Get-DebugSettings

$problems = [System.Collections.Generic.List[string]]::new()

if ($bootEntry -notmatch '(?im)^\s*debug\s+Yes') {
    $problems.Add('debug is not Yes in the current boot entry')
}
if ($bootEntry -notmatch '(?im)^\s*testsigning\s+Yes') {
    $problems.Add('testsigning is not Yes in the current boot entry')
}

if ($Transport -eq 'net') {
    if ($debugSettings -notmatch '(?im)^\s*debugtype\s+NET') {
        $problems.Add("debugtype is not NET, bcdedit reports: $($debugSettings -replace '\s+', ' ')")
    }
    if ($debugSettings -notmatch ([regex]::Escape($DebuggerIp))) {
        $problems.Add("hostip $DebuggerIp is missing from the debug settings")
    }
    if ($debugSettings -notmatch ([regex]::Escape($KdKey))) {
        $problems.Add('the KDNET key does not match what bcdedit reports')
    }
}
else {
    if ($debugSettings -notmatch '(?im)^\s*debugtype\s+SERIAL') {
        $problems.Add('debugtype is not SERIAL')
    }
}

if ($problems.Count -gt 0) {
    Write-LabLog 'boot configuration problems:'
    foreach ($problem in $problems) {
        Write-LabLog "  - $problem"
    }
    throw "the debuggee is not configured correctly: $($problems -join '; ')"
}

Write-LabLog '    debug and testsigning confirmed in the current boot entry'

$state = [ordered]@{
    role        = 'debuggee'
    hostname    = $env:COMPUTERNAME
    transport   = $Transport
    debuggerIp  = $DebuggerIp
    kdPort      = $KdPort
    kdKey       = $KdKey
    hevdService = $ServiceName
    hevdPath    = $hevdPath
    hevdPdb     = $hevdPdb
    provisioned = (Get-Date).ToString('o')
}

$state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $StateFile -Encoding utf8
Write-LabLog "state written to $StateFile"
Write-LabLog 'debuggee provisioning finished, a reboot is required to arm the debugger'
