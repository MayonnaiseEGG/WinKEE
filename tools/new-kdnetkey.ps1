<#
.SYNOPSIS
    Generates a KDNET debugging key that bcdedit and WinDbg both accept.

.DESCRIPTION
    bcdedit /dbgsettings net requires a key in the form a.b.c.d where each group is
    hexadecimal, contains at most eight digits and does not start with a zero. The
    all-zero group is rejected as well, which is why the generator never emits one.
#>
[CmdletBinding()]
param(
    [int]$Groups = 4
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function New-KdNetKey {
    param([int]$GroupCount = 4)

    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $parts = [System.Collections.Generic.List[string]]::new()
        $buffer = [byte[]]::new(2)

        while ($parts.Count -lt $GroupCount) {
            $rng.GetBytes($buffer)
            $value = ([int]$buffer[0] -shl 8) -bor [int]$buffer[1]

            if ($value -eq 0) { continue }

            $digits = '{0:x}' -f $value
            if ($digits[0] -eq '0') { continue }

            $parts.Add($digits)
        }

        return ($parts -join '.')
    }
    finally {
        $rng.Dispose()
    }
}

New-KdNetKey -GroupCount $Groups
