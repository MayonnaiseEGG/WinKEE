<#
.SYNOPSIS
    Downloads the Windows evaluation ISO and records its SHA256 so Packer builds are
    reproducible.

.DESCRIPTION
    Microsoft serves the evaluation ISOs from a content delivery network behind a
    short-lived link, so the URL in config/lab.json has to be refreshed from time to
    time. This script therefore never trusts that a download succeeded: it checks the
    ISO9660 signature at the expected offsets, which catches the common failure mode
    where a redirect lands on an HTML sign-in or "download has expired" page.

    The resulting hash is written to packer/iso.lock.json and fed to packer build.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Url,
    [Parameter(Mandatory)][string]$OutFile,
    [string]$Sha256 = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$lockFile = Join-Path $PSScriptRoot '..' 'packer' 'iso.lock.json'
$lockFile = [System.IO.Path]::GetFullPath($lockFile)

function Get-RealPath {
    param([string]$Path, [string]$Base)

    if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
    return [System.IO.Path]::GetFullPath((Join-Path $Base $Path))
}

function Test-IsoSignature {
    param([string]$Path)

    # ISO9660 primary volume descriptor: "CD001" at sector 16 (offset 0x8001).
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        if ($stream.Length -lt 0x8006) { return $false }

        $buffer = [byte[]]::new(6)
        $stream.Seek(0x8001, [System.IO.SeekOrigin]::Begin) | Out-Null
        $read = $stream.Read($buffer, 0, 6)
        if ($read -ne 6) { return $false }

        $magic = [System.Text.Encoding]::ASCII.GetString($buffer, 1, 5)
        return ($magic -eq 'CD001')
    }
    finally {
        $stream.Dispose()
    }
}

function Get-FileSha256 {
    param([string]$Path)
    (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Invoke-IsoDownload {
    param([string]$SourceUrl, [string]$Target)

    $partial = "$Target.part"
    if (Test-Path -LiteralPath $partial) { Remove-Item -LiteralPath $partial -Force }

    Write-Host "  downloading $SourceUrl"

    # curl.exe is the Windows binary, curl is what Linux and macOS ship. Either is
    # preferred over Invoke-WebRequest, which buffers the whole file in memory.
    $curl = Get-Command 'curl.exe' -ErrorAction SilentlyContinue
    if (-not $curl) {
        $curl = Get-Command 'curl' -ErrorAction SilentlyContinue
    }

    if ($curl) {
        & $curl.Source --fail --location --retry 3 --retry-delay 5 --continue-at - `
            --output $partial $SourceUrl
        if ($LASTEXITCODE -ne 0) {
            throw "$($curl.Name) failed with exit code $LASTEXITCODE while downloading $SourceUrl"
        }
    }
    else {
        Invoke-WebRequest -Uri $SourceUrl -OutFile $partial -UseBasicParsing -MaximumRedirection 10
    }

    Move-Item -LiteralPath $partial -Destination $Target -Force
}

$repoRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$target = Get-RealPath -Path $OutFile -Base $repoRoot

$parent = Split-Path -Parent $target
if ($parent -and -not (Test-Path -LiteralPath $parent)) {
    New-Item -ItemType Directory -Path $parent -Force | Out-Null
}

if (Test-Path -LiteralPath $target) {
    Write-Host "  found existing $target"

    if (Test-IsoSignature -Path $target) {
        $existingHash = Get-FileSha256 -Path $target

        if ($Sha256 -and ($existingHash -ne $Sha256.ToLowerInvariant())) {
            throw "Existing ISO hash $existingHash does not match the expected $Sha256. Delete $target and retry."
        }

        Write-Host "  reusing it, sha256 $existingHash"
        [pscustomobject]@{
            url      = $Url
            sha256   = $existingHash
            file     = $target
            bytes    = (Get-Item -LiteralPath $target).Length
            complete = $true
        } | ConvertTo-Json | Set-Content -LiteralPath $lockFile -Encoding utf8

        Write-Host "  wrote $lockFile"
        return
    }

    Write-Host '  existing file is not a valid ISO image, discarding it'
    Remove-Item -LiteralPath $target -Force
}

if (-not $Url) {
    throw @'
No ISO URL is configured.

Microsoft publishes the evaluation images through a rotating link, so it cannot be
pinned in this repository. Get the current direct link:

  1. Open https://www.microsoft.com/en-us/evalcenter/evaluate-windows-10-enterprise
  2. Start the download and copy the final ISO URL from your browser's download list
  3. Run:  .\lab.ps1 iso -Url '<the direct link>'

Alternatively drop the ISO into downloads\ and re-run .\lab.ps1 init.
'@
}

Invoke-IsoDownload -SourceUrl $Url -Target $target

if (-not (Test-IsoSignature -Path $target)) {
    $head = Get-Content -LiteralPath $target -TotalCount 5 -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $target -Force

    throw @"
The downloaded file is not an ISO image. The server returned something else, most
likely an HTML page because the evaluation link expired.

First bytes were:
$($head -join "`n")

Re-copy a fresh direct link from
https://www.microsoft.com/en-us/evalcenter/evaluate-windows-10-enterprise and retry.
"@
}

$hash = Get-FileSha256 -Path $target
if ($Sha256 -and ($hash -ne $Sha256.ToLowerInvariant())) {
    throw "Downloaded ISO hash $hash does not match the expected $Sha256."
}

$size = (Get-Item -LiteralPath $target).Length
Write-Host ("  ok: {0:n1} GiB, sha256 {1}" -f ($size / 1GB), $hash)

[pscustomobject]@{
    url      = $Url
    sha256   = $hash
    file     = $target
    bytes    = $size
    complete = $true
} | ConvertTo-Json | Set-Content -LiteralPath $lockFile -Encoding utf8

Write-Host "  wrote $lockFile"
