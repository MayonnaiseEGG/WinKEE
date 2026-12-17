#!/usr/bin/env bash
#
# WinKEE entrypoint for Linux hosts.
#
# The lab logic lives in lab.ps1 so that a Windows host and a Linux host run exactly
# the same implementation. This wrapper only locates PowerShell 7 and hands over.

set -euo pipefail

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

find_pwsh() {
    local candidate
    for candidate in pwsh pwsh-preview; do
        if command -v "$candidate" >/dev/null 2>&1; then
            command -v "$candidate"
            return 0
        fi
    done

    for candidate in /opt/microsoft/powershell/*/pwsh \
                     /usr/lib/powershell/pwsh \
                     /usr/local/bin/pwsh \
                     /snap/bin/pwsh; do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    return 1
}

if ! pwsh_path="$(find_pwsh)"; then
    cat >&2 <<'EOF'
lab.sh needs PowerShell 7, which runs lab.ps1.

  Debian/Ubuntu   sudo apt-get install -y powershell
  RHEL/Fedora     sudo dnf install -y powershell
  Arch            yay -S powershell-bin
  Any distro      https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-linux

Then run ./lab.sh again.
EOF
    exit 127
fi

# Minimal containers often ship without ICU, which makes pwsh fail before it can run
# anything. Invariant globalization is the documented fix and is harmless otherwise.
# The outer group redirect swallows bash's own "Aborted" job message, which would
# otherwise be printed for the child that this probe expects to fail.
{
    if ! "$pwsh_path" -NoProfile -NonInteractive -Command 'exit 0' >/dev/null 2>&1; then
        export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
    fi
} 2>/dev/null

if [ "$#" -gt 0 ]; then
    case "$1" in
        -h|--help|help) set -- help ;;
    esac
fi

exec "$pwsh_path" -NoProfile -File "$here/lab.ps1" "$@"
