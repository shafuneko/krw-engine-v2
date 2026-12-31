#!/usr/bin/env python3
"""Patch a thin arm64e Mach-O's CPU subtype from 2 (arm64e) to 12 (arm64e.x1).

Mirrors shafuneko/jinsb tools/make_fat.sh: the app is built once with
ARCHS=arm64e, then a copy of the executable is patched to CPU subtype 12 and
lipo-created into a two-slice binary. Systems whose binaries are arm64e.x1
(iPhone Duo / iPhone 18) run the x1 slice with the system's shared-region
addresses; other arm64e devices run the plain arm64e slice.
"""
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
CPU_SUBTYPE_ARM64E = 2
CPU_SUBTYPE_ARM64E_X1 = 12


def main():
    if len(sys.argv) != 2:
        print("usage: make_x1_slice.py <thin-arm64e-macho>", file=sys.stderr)
        return 2
    path = sys.argv[1]
    with open(path, "rb") as fh:
        data = bytearray(fh.read())
    if len(data) < 32:
        print("error: file too small to be a Mach-O", file=sys.stderr)
        return 1
    magic, cputype = struct.unpack_from("<II", data, 0)
    if magic != MH_MAGIC_64 or cputype != CPU_TYPE_ARM64:
        print("error: not a thin arm64/arm64e Mach-O "
              "(magic=0x%08x cputype=0x%08x)" % (magic, cputype),
              file=sys.stderr)
        return 1
    subtype = struct.unpack_from("<I", data, 8)[0]
    low = subtype & 0x00FFFFFF
    if low != CPU_SUBTYPE_ARM64E:
        print("error: not arm64e (cpusubtype=%d)" % low, file=sys.stderr)
        return 1
    new_subtype = (subtype & 0xFF000000) | CPU_SUBTYPE_ARM64E_X1
    struct.pack_into("<I", data, 8, new_subtype)
    with open(path, "wb") as fh:
        fh.write(data)
    print("patched %s: cpusubtype %d -> %d (arm64e.x1)" %
          (path, low, CPU_SUBTYPE_ARM64E_X1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
