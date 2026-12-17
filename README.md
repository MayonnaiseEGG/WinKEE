# WinKEE

Automated Windows kernel debugging and exploitation lab. Two VirtualBox VMs on a
Windows host: a **debugger** running WinDbg and a **debuggee** that boots with kernel
debugging enabled, a vulnerable driver loaded, and a clean snapshot to rewind to.

The goal is that a full lab session is one command, and getting back to a pristine
target after a bugcheck is one more.

```powershell
.\lab.ps1 init                    # generate config, create a KDNET key
.\lab.ps1 iso -Url '<direct ISO link>'
.\lab.ps1 box                     # build the Windows base box once
.\lab.ps1 up                      # create both VMs and arm the target
.\lab.ps1 run                     # WinDbg listening, target reboots into it
```

On a Linux host the commands are identical, through `./lab.sh`:

```bash
./lab.sh init && ./lab.sh iso -Url '<direct ISO link>' && ./lab.sh box
./lab.sh up && ./lab.sh run
```

After a crash, `.\lab.ps1 reset` restores the snapshot and re-attaches.

## What you get

| | |
|---|---|
| **debugger VM** | WinDbg, symbol server configured, local symbol cache, HEVD symbols, Sysinternals, WinDbg startup script with the kernel commands worth knowing |
| **debuggee VM** | kernel debugging on, test signing on, kernel dumps to `%SystemRoot%\MEMORY.DMP`, HEVD installed as a boot-start driver, `labuser` standard account for privilege escalation practice |
| **the loop** | `up`, `run`, `reset` — snapshot-backed, no manual VM fiddling, health-checked so a misconfigured target is reported instead of silently ignored |

## Requirements

| Component | Version | Notes |
|---|---|---|
| Host | Windows 10/11 or Linux | Windows runs `lab.ps1` directly; Linux runs `lab.sh`, which executes the same `lab.ps1` under PowerShell 7 |
| VirtualBox | 7.x | 6.1 is untested; the graphics and USB settings assume 7 |
| Vagrant | 2.4+ | |
| Packer | 1.9+ | only needed for `box` |
| PowerShell | 7+ on Linux, 5.1+ on Windows | `lab.sh` finds `pwsh` for you and explains how to install it if absent |
| RAM | 10 GB free | 6 GB debugger + 4 GB debuggee |
| Disk | 60 GB free | ISO ~5 GB, two guests, one base box |
| Windows media | evaluation ISO | see below |

### Linux host

```bash
# Debian/Ubuntu
sudo apt-get install -y virtualbox vagrant
sudo apt-get install -y powershell          # from the Microsoft package repository

# Packer is a single binary
curl -fsSL https://releases.hashicorp.com/packer/1.11.2/packer_1.11.2_linux_amd64.zip \
  | sudo unzip -o -d /usr/local/bin packer && sudo chmod +x /usr/local/bin/packer

./lab.sh doctor
```

VirtualBox needs its kernel module after every kernel upgrade, and `doctor` says so when
it is missing:

```bash
sudo modprobe vboxdrv        # or: sudo /sbin/vboxconfig
```

Both hosts run the same guests, the same base box and the same `config/lab.json`, so a
lab created on one can be reasoned about on the other. Only the serial transport differs
between them; see [docs/TRANSPORTS.md](docs/TRANSPORTS.md).

Both guests are 64-bit; the debuggee is Windows 10 Enterprise Evaluation.

### About the ISO

Microsoft serves evaluation images from a link that expires, so it cannot be pinned in
this repository. `lab.ps1 iso` therefore takes the current direct link:

1. Open <https://www.microsoft.com/en-us/evalcenter/evaluate-windows-10-enterprise>
2. Start the download and copy the final `.iso` URL from your browser's download list
3. `.\lab.ps1 iso -Url '<that link>'`

The downloader validates the ISO9660 signature and records the SHA256 in
`packer/iso.lock.json`, so a redirect to an HTML error page fails immediately instead of
producing a 4 GB text file and an unreadable Vagrant error twenty minutes later. If you
already have the ISO, drop it in `downloads\` and run `.\lab.ps1 init`.

The evaluation image expires after 90 days. Rebuilding with `.\lab.ps1 box -Force` is
the cheapest fix; the lab is snapshot-based, so normal use does not age the target.

## Commands

Every command exists on both hosts: `lab.ps1 <command>` on Windows, `./lab.sh <command>`
on Linux.

| Command | What it does |
|---|---|
| `init` | create `config/lab.json`, generate a KDNET key |
| `iso -Url <link>` | download and verify the evaluation ISO |
| `box [-Force]` | build and register the Windows base box |
| `up` | start both VMs, reboot the target to arm kernel debugging, verify, snapshot |
| `run` | start the WinDbg listener, then reboot the target into it |
| `attach` | start the WinDbg listener only, for an already-booted target |
| `reset [-Name x]` | restore a snapshot and attach again |
| `snapshot -Name x` | snapshot the debuggee |
| `status` | VM state plus the effective debug configuration |
| `halt`, `destroy -Force`, `clean -Force` | shut down, delete VMs, delete VMs and ISO |
| `doctor` | check host prerequisites |
| `config` | print and validate `config/lab.json` |

Options: `-Transport net|serial` overrides the transport for one run, `-Headless` runs
without VM windows.

## How it works

```
        Windows host  (VirtualBox + Vagrant)
        ───────────────────────────────────────────────────────
         ┌──────────────────┐          ┌──────────────────┐
         │    DEBUGGER      │  KDNET   │    DEBUGGEE      │
         │ 192.168.56.10    │◄────────►│ 192.168.56.11    │
         │                  │  :50000  │                  │
         │  WinDbg ─────────┼──────────┤  ntoskrnl + HEVD │
         │  symbols         │  serial  │  testsigning     │
         └──────────────────┘  pipe    └──────────────────┘
                  │                             │
                  └──── host-only network ──────┘
```

The debugger runs **inside a VM** rather than on the host so that a debuggee bugcheck
cannot take your working environment with it, and so the whole pair is reproducible.

`config/lab.json` is the single source of truth for the IPs, the KDNET key and the
serial pipe path. Both the Vagrantfile and `lab.ps1` read it, so they cannot disagree
about which key the target expects.

Ordering matters and is the reason `lab.ps1` exists rather than a bare Vagrantfile:
**the WinDbg listener must be running before the target boots.** Start the target first
and it boots straight past the initial break, and you end up waiting for an attach that
never happens. `run` starts the listener and only then reloads the debuggee.

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the file layout and the invariants,
[docs/TRANSPORTS.md](docs/TRANSPORTS.md) for KDNET versus serial, and
[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) when a session will not connect.

## Daily loop

```powershell
.\lab.ps1 up        # once per session          (Linux: ./lab.sh up)
.\lab.ps1 run       # target reboots under the debugger, then continues booting
# ... work, crash the target on purpose ...
.\lab.ps1 reset     # clean snapshot, listener re-attached, seconds later
```

WinDbg catches the initial break and then continues automatically, so the target
reaches a normal usable state with the debugger attached. Ctrl+Break in WinDbg stops it
again whenever you want to look around.

Take your own snapshots before a risky experiment, `.\lab.ps1 snapshot -Name before-pool-spray`,
and come back with `.\lab.ps1 reset -Name before-pool-spray`.

## Scope and intent

This builds a lab for **defensive research and learning**: kernel debugging, driver
analysis, and the standard published privilege escalation exercises against
[HackSys Extreme Vulnerable Driver](https://github.com/hacksysteam/HackSysExtremeVulnerableDriver),
a driver that exists to be exploited. It deliberately contains no exploit payloads
beyond a DeviceIoControl harness.

The VMs are on a VirtualBox host-only network with no route to your LAN. Keep it that
way: the target runs with test signing enabled and an intentionally vulnerable kernel
driver, so it is not a machine you want reachable.

## Status

The provisioning, Vagrant topology and lab script are exercised by parsing and logic
tests, but this has not yet been run end to end on a Windows host — that first run is
the real validation. Expect to adjust the ISO link and possibly the WinDbg install path
on first use; [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md) covers the failure modes
worth knowing.
