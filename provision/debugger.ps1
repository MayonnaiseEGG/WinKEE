<#
.SYNOPSIS
    Turns the debugger VM into a usable kernel debugging workstation.

.DESCRIPTION
    Installs WinDbg, points the symbol environment at the Microsoft symbol server plus
    the local HEVD symbols, and records the debug target details so the attach script
    can start a session without being told anything.
#>
[CmdletBinding()]
param(
    [ValidateSet('debugger', 'debuggee')]
    [string]$Role = 'debugger',

    [ValidateSet('net', 'serial')]
    [string]$Transport = 'net',

    [string]$DebuggeeIp = '192.168.56.11',
    [int]$KdPort = 50000,
    [string]$KdKey = '',
    [string]$HevdVersion = 'latest'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$SymbolCache = 'C:\symbols'
$HevdRoot = 'C:\lab\hevd'
$StateFile = 'C:\lab\state\debugger.json'
$LogFile = 'C:\lab\logs\provision.log'
$SymbolServer = 'https://msdl.microsoft.com/download/symbols'

function Write-LabLog {
    param([string]$Message)

    $line = '[{0:HH:mm:ss}] [debugger] {1}' -f (Get-Date), $Message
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

function Get-WinDbgPath {
    $candidates = @(
        'C:\Program Files (x86)\Windows Kits\10\Debuggers\x64\windbg.exe',
        'C:\Program Files\Windows Kits\10\Debuggers\x64\windbg.exe'
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }

    $onPath = Get-Command 'windbg.exe' -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }

    $appx = Get-ChildItem -Path 'C:\Program Files\WindowsApps' -Filter 'WinDbgX.exe' `
        -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($appx) { return $appx.FullName }

    $store = Get-AppxPackage -Name 'Microsoft.WinDbg' -ErrorAction SilentlyContinue
    if ($store) {
        $exe = Join-Path $store.InstallLocation 'WinDbgX.exe'
        if (Test-Path -LiteralPath $exe) { return $exe }
    }

    return $null
}

Write-LabLog "preparing the debugger for transport $Transport, target $($DebuggeeIp):$KdPort"

Invoke-LabStep -Name 'install WinDbg' -Critical -Action {
    $existing = Get-WinDbgPath
    if ($existing) {
        Write-LabLog "    already installed at $existing"
        return
    }

    $installed = $false
    $winget = Get-Command 'winget' -ErrorAction SilentlyContinue

    if ($winget) {
        Write-LabLog '    trying winget Microsoft.WinDbg'

        & $winget.Source install --id Microsoft.WinDbg --silent --accept-source-agreements `
            --accept-package-agreements --disable-interactivity 2>&1 |
            ForEach-Object { Write-LabLog "      $_" }

        $installed = $null -ne (Get-WinDbgPath)
    }

    if (-not $installed) {
        Write-LabLog '    winget path did not work, downloading the WinDbg app package'

        $bundle = Join-Path $env:TEMP 'windbg.msixbundle'
        Invoke-WebRequest -Uri 'https://aka.ms/windbg/download' -OutFile $bundle -UseBasicParsing

        try {
            Add-AppxPackage -Path $bundle -ForceApplicationCloseOnFailure
        }
        catch {
            Write-LabLog "    Add-AppxPackage failed: $($_.Exception.Message)"
            Write-LabLog '    install WinDbg from https://aka.ms/windbg/download manually'
            throw
        }
    }

    $resolved = Get-WinDbgPath
    if (-not $resolved) {
        throw 'WinDbg still cannot be located after installation'
    }

    Write-LabLog "    installed at $resolved"
}

Invoke-LabStep -Name 'configure the symbol path' -Critical -Action {
    if (-not (Test-Path -LiteralPath $SymbolCache)) {
        New-Item -ItemType Directory -Path $SymbolCache -Force | Out-Null
    }

    $symbolPath = "srv*$SymbolCache*$SymbolServer"

    if (Test-Path -LiteralPath $HevdRoot) {
        $symbolPath = "$symbolPath;$HevdRoot"
    }

    [Environment]::SetEnvironmentVariable('_NT_SYMBOL_PATH', $symbolPath, 'Machine')
    [Environment]::SetEnvironmentVariable('_NT_SYMCACHE_PATH', $SymbolCache, 'Machine')
    [Environment]::SetEnvironmentVariable('_NT_ALT_SYMBOL_PATH', $HevdRoot, 'Machine')

    $env:_NT_SYMBOL_PATH = $symbolPath

    Write-LabLog "    _NT_SYMBOL_PATH=$symbolPath"
}

Invoke-LabStep -Name 'fetch matching HEVD symbols' -Action {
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

    $zipPath = Join-Path $HevdRoot 'hevd-debugger.zip'
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $zipPath -UseBasicParsing

    $extract = Join-Path $HevdRoot 'package'
    if (Test-Path -LiteralPath $extract) {
        Remove-Item -LiteralPath $extract -Recurse -Force
    }
    Expand-Archive -LiteralPath $zipPath -DestinationPath $extract -Force

    $pdb = Get-ChildItem -LiteralPath $extract -Recurse -Filter 'HEVD.pdb' -File | Select-Object -First 1
    if ($pdb) {
        Copy-Item -LiteralPath $pdb.FullName -Destination (Join-Path $HevdRoot 'HEVD.pdb') -Force
        Write-LabLog "    HEVD.pdb from $($release.tag_name) in $HevdRoot"
    }
    else {
        Write-LabLog '    warn: the release has no HEVD.pdb, driver symbols will be missing'
    }

    Remove-Item -LiteralPath $zipPath -Force
    Remove-Item -LiteralPath $extract -Recurse -Force
}

Invoke-LabStep -Name 'install Sysinternals' -Action {
    $suite = 'C:\lab\tools\sysinternals'
    if (Test-Path -LiteralPath (Join-Path $suite 'procexp64.exe')) {
        Write-LabLog '    already present'
        return
    }

    $zip = Join-Path $env:TEMP 'sysinternals.zip'
    Invoke-WebRequest -Uri 'https://download.sysinternals.com/files/SysinternalsSuite.zip' `
        -OutFile $zip -UseBasicParsing
    Expand-Archive -LiteralPath $zip -DestinationPath $suite -Force
    Remove-Item -LiteralPath $zip -Force

    $machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if ($machinePath -notlike "*$suite*") {
        [Environment]::SetEnvironmentVariable('Path', "$machinePath;$suite", 'Machine')
    }

    Write-LabLog "    installed in $suite"
}

$winDbg = Get-WinDbgPath
if (-not $winDbg) {
    throw 'WinDbg is not available, the debugger VM cannot attach without it'
}

$state = [ordered]@{
    role          = 'debugger'
    hostname      = $env:COMPUTERNAME
    transport     = $Transport
    debuggeeIp    = $DebuggeeIp
    kdPort        = $KdPort
    kdKey         = $KdKey
    windbg        = $winDbg
    symbolCache   = $SymbolCache
    symbolPath    = [Environment]::GetEnvironmentVariable('_NT_SYMBOL_PATH', 'Machine')
    classicWindbg = ($winDbg -like '*Windows Kits*')
    provisioned   = (Get-Date).ToString('o')
}

$state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $StateFile -Encoding utf8
Write-LabLog "state written to $StateFile"
Write-LabLog 'debugger provisioning finished'
