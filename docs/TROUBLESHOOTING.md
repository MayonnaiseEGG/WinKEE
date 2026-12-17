# Troubleshooting

Work down from the first stage that fails. Each stage leaves its own evidence:
`C:\lab\logs\provision.log` in both guests, and the console output of `lab.ps1`.

## Before anything

```
.\lab.ps1 doctor          # Linux: ./lab.sh doctor
```

This checks the host: VirtualBox and Vagrant on PATH, the host-only adapter for the
configured subnet, whether the box is registered, whether the ISO is present, free disk
and RAM, and whether Hyper-V is stealing VirtualBox's hardware acceleration.

## Box build

| Symptom | Cause | Fix |
|---|---|---|
| `the downloaded file is not an ISO image` | the evaluation link expired and returned HTML | copy a fresh direct link, `.\lab.ps1 iso -Url '<link>'` |
| Packer times out waiting for WinRM | unattend did not apply, or Defender blocked the bootstrap | run `.\lab.ps1 box -Headless:$false` and watch the VM console |
| `packer` not found | not installed | `winget install Hashicorp.Packer` |
| box build exceeds 4 hours | Windows Update running during build | the bootstrap disables `wuauserv`; if you edited it, re-add that step |

The Packer build is the slowest stage. Once the box is registered, `up` clones it with
linked clones and takes a couple of minutes.

## Provisioning

| Symptom | Cause | Fix |
|---|---|---|
| `bcdedit ... failed` in provision.log | not elevated, or Secure Boot | the provisioner runs elevated; if Secure Boot is on, set the VM firmware to BIOS |
| `testsigning is not Yes` | Secure Boot blocked it | switch firmware to BIOS in VirtualBox settings |
| `the KDNET key does not match` | `config/lab.json` changed after provisioning | re-run `.\lab.ps1 up`, which re-provisions |
| `HEVD service is registered but not running` | test signing only takes effect after a reboot | this is expected during provisioning; `lab.ps1 up` reboots and re-checks |
| WinDbg install fails | no Store, no winget, or Add-AppxPackage dependency missing | install WinDbg manually from <https://aka.ms/windbg/download>, then `.\lab.ps1 up` |

## Attaching

| Symptom | Cause | Fix |
|---|---|---|
| WinDbg opens but says `Waiting to reconnect` forever | the target booted before the listener existed, or transport mismatch | `.\lab.ps1 reset -Transport <right one>` |
| no WinDbg window on the debugger desktop | the scheduled task ran before autologon completed | log in to the console once, then `.\lab.ps1 attach` |
| `WinDbg did not appear within 3 seconds` | task ran in the wrong session | check `WinKEE-WinDbg` task history in Task Scheduler |
| target hangs at boot with a `Waiting for debugger` banner | this is correct behaviour when a debugger is attached | press `g` in WinDbg to continue; the startup script normally presses it for you |
| `lab.ps1 run` sits for a long time after the reboot | the target bugchecked during boot and WinDbg is holding it, so WinRM never comes back | look at the debugger VM: `!analyze -v`. `vagrant reload` gives up after `host.bootTimeout` seconds |
| target boots straight to the desktop, no break | listener started after the target | `.\lab.ps1 run` handles the ordering; `attach` alone cannot catch a boot that already happened |

## Symbols

| Symptom | Cause | Fix |
|---|---|---|
| `*** WARNING: Unable to verify timestamp` | symbol mismatch with the running kernel | `.reload /f` in WinDbg |
| `HEVD` shows no symbols | PDB missing or version mismatch | check `C:\lab\hevd\HEVD.pdb` exists on the debugger; it is downloaded from the same release as the driver |
| symbols load very slowly | serial transport, or cold symbol cache | first load always costs more; the cache in `C:\symbols` makes repeat sessions fast |
| `srv*` path not honoured | WinDbg started from a shell with a stale environment | `.sympath` in `windbg/init.txt` sets it per session |

## Snapshot and reset

| Symptom | Cause | Fix |
|---|---|---|
| `snapshot clean already exists` | normal, snapshots are reused | `-Force` replaces it |
| reset restores but WinDbg stays dead | the debugger side is not snapshotted, only the target | expected: `reset` restarts the listener on the debugger |
| driver missing after reset | HEVD was installed as `demand` instead of `system` | re-run provisioning; the service must be `start= system` |

## Linux host

| Symptom | Cause | Fix |
|---|---|---|
| `VBoxManage: not found` or `Kernel driver not installed (rc=-1908)` | the `vboxdrv` module is not loaded, usually after a kernel upgrade | `sudo modprobe vboxdrv`, or `sudo /sbin/vboxconfig` to rebuild it |
| `Could not access the VirtualBox COM object` as a normal user | the user is not in the `vboxusers` group | `sudo usermod -aG vboxusers "$USER"`, then log out and back in |
| `lab.sh: lab.sh needs PowerShell 7` | `pwsh` is not installed | follow the printed instructions, or install the `powershell` package |
| `pwsh` aborts immediately with a globalization or ICU error | a minimal container or distro without ICU | `lab.sh` sets `DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1` automatically; if you call `lab.ps1` directly, set it yourself |
| `vagrant up` fails with no window and no GPU | headless server | `WINKE_HEADLESS=1 ./lab.sh up`, the VMs run without a display |
| serial transport never connects | a stale `/tmp/winkee-kd` socket from a previous run | `lab.sh up` removes it, or delete it by hand; `serialMode: "tcp"` avoids the socket entirely |
| everything is very slow, `dmesg` shows VT-x contention | KVM and VirtualBox cannot both own VT-x | stop the KVM guests, or move the lab to the KVM host instead of sharing it |

On Linux the debugger and debuggee windows come from VirtualBox's own GUI. If you are on
a headless box, run WinDbg inside the debugger VM over RDP instead of expecting a local
window.

## Performance

VirtualBox on a host with Hyper-V enabled runs through the Windows Hypervisor Platform,
which is slower and makes KDNET timing less reliable. For a kernel debugging lab it is
worth disabling Hyper-V / Memory Integrity / WSL2 temporarily while working, if you can.

## Reading the evidence

```powershell
# provisioning log from either guest
vagrant winrm debuggee -c "type C:\lab\logs\provision.log"

# health check on demand
vagrant upload scripts/verify-debuggee.ps1 C:/lab/scripts/verify-debuggee.ps1 debuggee
vagrant winrm debuggee -c "powershell -File C:\lab\scripts\verify-debuggee.ps1"

# what Windows thinks its debug configuration is
vagrant winrm debuggee -c "bcdedit /dbgsettings"
vagrant winrm debuggee -c "bcdedit /enum {current}"
```

If `vagrant winrm` is not available in your Vagrant version, `vagrant powershell -c "..."`
does the same job; `lab.ps1` probes for which one exists and uses that. None of this
changes on Linux: Vagrant talks WinRM to the Windows guests either way.
