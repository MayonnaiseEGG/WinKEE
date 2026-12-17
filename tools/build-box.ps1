<#
.SYNOPSIS
    Builds the Windows base box that both lab VMs are cloned from.

.DESCRIPTION
    Wraps the Packer build and the following "vagrant box add", so that lab.ps1 only
    has to shell out to one place. Requires Packer and VirtualBox on the host.
#>
[CmdletBinding()]
param(
    [string]$IsoUrl,
    [string]$IsoChecksum,
    [int]$Memory = 4096,
    [int]$Cpus = 4,
    [int]$DiskSizeMb = 81920,
    [switch]$Headless,
    [switch]$Force,
    [switch]$SkipBoxAdd
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$configPath = Join-Path $repoRoot 'config' 'lab.json'
$packerDir = Join-Path $repoRoot 'packer'
$lockPath = Join-Path $packerDir 'iso.lock.json'

function Write-Log {
    param([string]$Message)
    Write-Host ('[{0:HH:mm:ss}] {1}' -f (Get-Date), $Message)
}

function Assert-Command {
    param([string]$Name, [string]$Hint)

    $command = Get-Command $Name -ErrorAction SilentlyContinue
    if (-not $command) {
        throw "$Name is not on PATH. $Hint"
    }
    return $command
}

function Invoke-Native {
    param([string]$FilePath, [string[]]$Arguments, [string]$WorkDirectory)

    Write-Host "  $FilePath $($Arguments -join ' ')"
    Push-Location $WorkDirectory
    try {
        & $FilePath @Arguments
        if ($LASTEXITCODE -ne 0) {
            throw "$FilePath exited with code $LASTEXITCODE"
        }
    }
    finally {
        Pop-Location
    }
}

if (-not (Test-Path -LiteralPath $configPath)) {
    throw "Missing $configPath. Run .\lab.ps1 init first."
}

$config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
$boxName = $config.host.boxName

$packer = Assert-Command -Name 'packer' -Hint 'Install it with: winget install Hashicorp.Packer'
$null = Assert-Command -Name 'VBoxManage' -Hint 'Install VirtualBox 7.x and make sure VBoxManage is on PATH.'
$vagrant = Assert-Command -Name 'vagrant' -Hint 'Install Vagrant 2.4 or newer.'

$existing = & $vagrant.Source box list --machine-readable 2>$null |
    Select-String -SimpleMatch "$boxName," | Select-Object -First 1

if ($existing -and -not $Force) {
    Write-Log "box '$boxName' already exists, nothing to do (use -Force to rebuild)"
    return
}

$isoPath = if ([System.IO.Path]::IsPathRooted($config.iso.file)) {
    $config.iso.file
}
else {
    [System.IO.Path]::GetFullPath((Join-Path $repoRoot $config.iso.file))
}
if (-not (Test-Path -LiteralPath $isoPath)) {
    $url = if ($IsoUrl) { $IsoUrl } else { $config.iso.url }
    Write-Log 'ISO is not downloaded yet, fetching it'
    & (Join-Path $PSScriptRoot 'fetch-iso.ps1') -Url $url -OutFile $config.iso.file -Sha256 $config.iso.sha256
}

if (-not (Test-Path -LiteralPath $lockPath)) {
    throw "Missing $lockPath. Run .\lab.ps1 iso first."
}

$lock = Get-Content -LiteralPath $lockPath -Raw | ConvertFrom-Json
$checksum = if ($IsoChecksum) { $IsoChecksum } else { $lock.sha256 }

if (-not $checksum) {
    throw 'No ISO checksum available. Re-run .\lab.ps1 iso.'
}

Write-Log "building box '$boxName' from $isoPath"

Invoke-Native -FilePath $packer.Source -Arguments @('init', '.') -WorkDirectory $packerDir

$arguments = @(
    'build',
    '-var', "iso_url=$isoPath",
    '-var', "iso_checksum=sha256:$checksum",
    '-var', "memory=$Memory",
    '-var', "cpus=$Cpus",
    '-var', "disk_size_mb=$DiskSizeMb",
    '-var', "headless=$($Headless.IsPresent.ToString().ToLowerInvariant())",
    '.'
)

Invoke-Native -FilePath $packer.Source -Arguments $arguments -WorkDirectory $packerDir

$boxPath = Join-Path $packerDir 'output' 'winkee-win10eval.box'
if (-not (Test-Path -LiteralPath $boxPath)) {
    throw "Packer finished but $boxPath is missing."
}

if ($SkipBoxAdd) {
    Write-Log "box left at $boxPath"
    return
}

Write-Log "registering box '$boxName' with Vagrant"
Invoke-Native -FilePath $vagrant.Source -Arguments @('box', 'add', '--name', $boxName, '--force', $boxPath) -WorkDirectory $repoRoot

Write-Log 'done'
