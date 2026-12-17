/*
 * hevd-ioctl.c - DeviceIoControl harness for HackSys Extreme Vulnerable Driver.
 *
 * The point of this tool is to reach a specific vulnerable code path while the
 * debugger is attached, with full control over the IOCTL code and the buffer
 * sizes. Set a breakpoint on the driver dispatch routine, run this on the
 * target, and you land in the vulnerable code with your buffer in place.
 *
 * It contains no payload or privilege escalation logic by design: what to send
 * is the exercise, this is just the plumbing.
 *
 * Build from a Developer Command Prompt, or after vcvars64.bat:
 *     cl /nologo /W4 /O2 /Fe:hevd-ioctl.exe hevd-ioctl.c
 *
 * Read the exact IOCTL code from the driver's Common.h and pass it with -c. When
 * you only have a function number, -f converts it, but the device type and method
 * have to match the driver: HEVD uses device type 0x22 and METHOD_NEITHER, so the
 * familiar stack overflow code is
 *     hevd-ioctl.exe -f 0x800 -m 3 -t 0x22     ->  0x00222003
 * rather than the 0x800/buffered default. Print the computed code and compare it
 * against the header before you trust it.
 */

#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define HEVD_DEVICE   "\\\\.\\HackSysExtremeVulnerableDriver"
#define HEVD_DEVTYPE  0x800u
#define DEFAULT_SIZE  0x800u
#define DEFAULT_FILL  0x41

static void usage(void)
{
    printf(
        "usage: hevd-ioctl [-d device] [-c ioctl] [-f function] [-s inSize] [-o outSize] [-b fill] [-v]\n"
        "\n"
        "  -d device    device path (default %s)\n"
        "  -c ioctl     literal IOCTL code, hex or decimal\n"
        "  -f function  function number, converted to a CTL_CODE with -t and -m and\n"
        "               FILE_ANY_ACCESS; verify the result against the driver header\n"
        "  -t devtype   device type for -f (default 0x%x)\n"
        "  -m method    0=buffered, 1=in-direct, 2=out-direct, 3=neither (default 0)\n"
        "  -s inSize    input buffer size in bytes (default 0x%x)\n"
        "  -o outSize   output buffer size in bytes (default same as input)\n"
        "  -b fill      byte used to fill the input buffer (default 0x%x)\n"
        "  -v           dump the first 64 bytes of the buffers\n"
        "\n"
        "  -c and -f are mutually exclusive; one of them is required.\n",
        HEVD_DEVICE, HEVD_DEVTYPE, DEFAULT_SIZE, DEFAULT_FILL);
}

static DWORD ctl_code(ULONG device_type, ULONG function, ULONG method)
{
    /* CTL_CODE(devtype, function, method, FILE_ANY_ACCESS) */
    return (device_type << 16) | (function << 2) | method;
}

static void dump(const char *label, const unsigned char *data, DWORD size)
{
    DWORD i;
    DWORD limit = size < 64 ? size : 64;

    printf("  %s (%lu bytes):", label, (unsigned long)size);
    for (i = 0; i < limit; i++) {
        if (i % 16 == 0) {
            printf("\n    %04lx  ", (unsigned long)i);
        }
        printf("%02x ", data[i]);
    }
    if (limit < size) {
        printf("\n    ... %lu more bytes", (unsigned long)(size - limit));
    }
    printf("\n");
}

static int parse_ulong(const char *text, unsigned long *value)
{
    char *end = NULL;
    unsigned long parsed;

    if (text == NULL || *text == '\0') {
        return 0;
    }

    parsed = strtoul(text, &end, 0);
    if (end == text || *end != '\0') {
        return 0;
    }

    *value = parsed;
    return 1;
}

int main(int argc, char **argv)
{
    const char *device = HEVD_DEVICE;
    unsigned long ioctl = 0;
    unsigned long fn_number = 0;
    unsigned long in_size = DEFAULT_SIZE;
    unsigned long out_size = DEFAULT_SIZE;
    unsigned long fill = DEFAULT_FILL;
    unsigned long devtype = HEVD_DEVTYPE;
    unsigned long method = 0;
    int have_ioctl = 0;
    int have_function = 0;
    int have_out_size = 0;
    int verbose = 0;
    int i;

    for (i = 1; i < argc; i++) {
        const char *flag = argv[i];
        const char *value = (i + 1 < argc) ? argv[i + 1] : NULL;

        if (strcmp(flag, "-h") == 0 || strcmp(flag, "--help") == 0) {
            usage();
            return 0;
        }
        else if (strcmp(flag, "-v") == 0) {
            verbose = 1;
            continue;
        }
        else if (value == NULL) {
            fprintf(stderr, "error: %s needs a value\n", flag);
            usage();
            return 2;
        }
        else if (strcmp(flag, "-d") == 0) {
            device = value;
        }
        else if (strcmp(flag, "-c") == 0) {
            if (!parse_ulong(value, &ioctl)) {
                fprintf(stderr, "error: cannot parse IOCTL code '%s'\n", value);
                return 2;
            }
            have_ioctl = 1;
        }
        else if (strcmp(flag, "-f") == 0) {
            unsigned long function;

            if (!parse_ulong(value, &function)) {
                fprintf(stderr, "error: cannot parse function number '%s'\n", value);
                return 2;
            }
            fn_number = function;
            have_function = 1;
        }
        else if (strcmp(flag, "-t") == 0) {
            if (!parse_ulong(value, &devtype)) {
                fprintf(stderr, "error: bad device type '%s'\n", value);
                return 2;
            }
        }
        else if (strcmp(flag, "-m") == 0) {
            if (!parse_ulong(value, &method) || method > 3) {
                fprintf(stderr, "error: bad method '%s' (0..3)\n", value);
                return 2;
            }
        }
        else if (strcmp(flag, "-s") == 0) {
            if (!parse_ulong(value, &in_size) || in_size == 0) {
                fprintf(stderr, "error: bad input size '%s'\n", value);
                return 2;
            }
        }
        else if (strcmp(flag, "-o") == 0) {
            if (!parse_ulong(value, &out_size) || out_size == 0) {
                fprintf(stderr, "error: bad output size '%s'\n", value);
                return 2;
            }
            have_out_size = 1;
        }
        else if (strcmp(flag, "-b") == 0) {
            if (!parse_ulong(value, &fill) || fill > 0xff) {
                fprintf(stderr, "error: bad fill byte '%s'\n", value);
                return 2;
            }
        }
        else {
            fprintf(stderr, "error: unknown option '%s'\n", flag);
            usage();
            return 2;
        }

        i++;
    }

    if (have_ioctl && have_function) {
        fprintf(stderr, "error: -c and -f are mutually exclusive\n");
        return 2;
    }

    if (have_function) {
        ioctl = ctl_code(devtype, fn_number, method);
    }

    if (!have_ioctl && !have_function) {
        fprintf(stderr, "error: pass -c or -f\n\n");
        usage();
        return 2;
    }

    if (!have_out_size) {
        out_size = in_size;
    }

    printf("device  %s\n", device);
    printf("ioctl   0x%08lx", ioctl);
    if (have_function) {
        printf("  (from function number)");
    }
    printf("\n");
    printf("input   %lu bytes filled with 0x%02lx\n", in_size, fill);
    printf("output  %lu bytes\n", out_size);

    unsigned char *in_buffer = (unsigned char *)malloc(in_size);
    unsigned char *out_buffer = (unsigned char *)calloc(1, out_size);

    if (in_buffer == NULL || out_buffer == NULL) {
        fprintf(stderr, "error: out of memory\n");
        free(in_buffer);
        free(out_buffer);
        return 1;
    }

    memset(in_buffer, (int)fill, in_size);

    if (verbose) {
        dump("input", in_buffer, (DWORD)in_size);
    }

    HANDLE device_handle = CreateFileA(
        device,
        GENERIC_READ | GENERIC_WRITE,
        0,
        NULL,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        NULL);

    if (device_handle == INVALID_HANDLE_VALUE) {
        fprintf(stderr, "error: CreateFileA(\"%s\") failed, GetLastError=%lu\n",
                device, (unsigned long)GetLastError());
        fprintf(stderr, "       is HEVD loaded? try: sc query HEVD\n");
        free(in_buffer);
        free(out_buffer);
        return 1;
    }

    DWORD returned = 0;
    BOOL ok = DeviceIoControl(
        device_handle,
        (DWORD)ioctl,
        in_buffer,
        (DWORD)in_size,
        out_buffer,
        (DWORD)out_size,
        &returned,
        NULL);

    if (!ok) {
        fprintf(stderr, "DeviceIoControl failed, GetLastError=%lu, bytes returned=%lu\n",
                (unsigned long)GetLastError(), (unsigned long)returned);
    }
    else {
        printf("DeviceIoControl succeeded, %lu bytes returned\n", (unsigned long)returned);
    }

    if (verbose) {
        dump("output", out_buffer, (DWORD)out_size);
    }

    CloseHandle(device_handle);
    free(in_buffer);
    free(out_buffer);

    return ok ? 0 : 1;
}
