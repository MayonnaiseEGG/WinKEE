@echo off
rem Build the HEVD DeviceIoControl harness with MSVC.
rem Run this from a Developer Command Prompt, or call vcvars64.bat first:
rem   "C:\Program Files\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"

setlocal

where cl >nul 2>nul
if errorlevel 1 (
    echo cl.exe is not on PATH.
    echo Open a Developer Command Prompt, or run vcvars64.bat, then try again.
    exit /b 1
)

cl /nologo /W4 /O2 /Fe:hevd-ioctl.exe hevd-ioctl.c
if errorlevel 1 (
    echo Build failed.
    exit /b 1
)

echo.
echo Built hevd-ioctl.exe
echo.
echo Examples:
echo   hevd-ioctl.exe -f 0x800 -m 3 -t 0x22 -s 0x800 -b 0x41
echo   hevd-ioctl.exe -c 0x222003 -s 0x800 -v
echo.
echo Confirm the code against the driver's Common.h before running it.

endlocal
