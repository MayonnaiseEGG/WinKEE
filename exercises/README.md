# Exercises

The lab ships one fixture rather than a set of solved exploits: a DeviceIoControl
harness that lets you reach a chosen vulnerable code path in HEVD with the debugger
attached.

## hevd-ioctl

```
hevd-ioctl.exe -f 0x800 -m 3 -t 0x22 -s 0x800 -b 0x41
hevd-ioctl.exe -c 0x222003 -s 0x800 -v
```

| Flag | Meaning |
|---|---|
| `-c code` | literal IOCTL code, hex or decimal |
| `-f function` | function number, converted with `-t` and `-m` |
| `-t devtype` | device type for the conversion (HEVD uses `0x22`, not `0x800`) |
| `-m method` | `0` buffered, `1` in-direct, `2` out-direct, `3` neither (HEVD uses `3`) |
| `-s size` | input buffer size, filled with `-b` |
| `-o size` | output buffer size, defaults to the input size |
| `-v` | dump the first 64 bytes of each buffer |

Build with `build.cmd` from a Developer Command Prompt.

Always check the computed code against `Common.h` in the HEVD source. The tool prints
what it is about to send, so a wrong code shows up before it reaches the driver.

## A working loop

1. `.\lab.ps1 run` and let WinDbg catch the initial break, then `g` to boot.
2. On the debugger, set a breakpoint on the dispatch routine you care about:
   ```
   bp HEVD!TriggerBufferOverflowStack
   g
   ```
3. Copy `hevd-ioctl.exe` to the debuggee and run it with the code for that path.
4. WinDbg breaks inside the driver with your buffer in place. Inspect the stack and
   the arguments, then decide what to send instead.
5. Broke the machine on purpose? `.\lab.ps1 reset` and start again from a clean target.

The account to attack from is `labuser` (`LabUser!123`), which is a plain member of
`Users`. `vagrant` is an administrator, so running the harness as `vagrant` will not
exercise a privilege boundary.

## Suggested order

Start with the stack overflow paths while you get comfortable with the debugger, then
the pool overflow and the arbitrary write paths, which need more care about what the
target looks like when the driver touches it. The point of each one is the same: learn
what the vulnerable function does to memory by watching it do it.
