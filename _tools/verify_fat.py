#!/usr/bin/env python3
"""List and verify the Mach-O architecture slices of an app binary.

Usage: verify_fat.py <binary> [--require arm64e,arm64e.x1]

Handles thin 64-bit Mach-O and 32/64-bit fat Mach-O (big-endian headers).
Exit code 0 only when every required architecture is present.
"""
import argparse
import struct
import sys

FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
MH_MAGIC_64 = 0xFEEDFACF
CPU_TYPE_ARM64 = 0x0100000C
CPU_SUBTYPE_MASK = 0x00FFFFFF
CPU_SUBTYPE_ARM64E = 2
CPU_SUBTYPE_ARM64E_X1 = 12

NAMES = {
    (CPU_TYPE_ARM64, CPU_SUBTYPE_ARM64E): "arm64e",
    (CPU_TYPE_ARM64, CPU_SUBTYPE_ARM64E_X1): "arm64e.x1",
}


def arch_name(cputype, cpusubtype):
    subtype = cpusubtype & CPU_SUBTYPE_MASK
    if (cputype, subtype) in NAMES:
        return NAMES[(cputype, subtype)]
    if cputype == CPU_TYPE_ARM64:
        return "arm64e.subtype%d" % subtype
    return "cputype0x%x.subtype%d" % (cputype, subtype)


def read_slices(data):
    if len(data) < 8:
        raise ValueError("file too small to be a Mach-O")
    magic_be = struct.unpack_from(">I", data, 0)[0]
    if magic_be in (FAT_MAGIC, FAT_MAGIC_64):
        nfat = struct.unpack_from(">I", data, 4)[0]
        if nfat == 0 or nfat > 32:
            raise ValueError("unreasonable fat slice count %d" % nfat)
        slices = []
        if magic_be == FAT_MAGIC:
            entry_fmt, entry_size = ">IIIII", 20
        else:
            entry_fmt, entry_size = ">IIQQII", 32
        for index in range(nfat):
            base = 8 + index * entry_size
            if base + entry_size > len(data):
                raise ValueError("truncated fat header")
            fields = struct.unpack_from(entry_fmt, data, base)
            cputype, cpusubtype, offset, size, align = fields[:5]
            slices.append({
                "cputype": cputype,
                "cpusubtype": cpusubtype,
                "offset": offset,
                "size": size,
                "align": align,
            })
        return "fat", slices
    magic_le = struct.unpack_from("<I", data, 0)[0]
    if magic_le == MH_MAGIC_64:
        cputype, cpusubtype = struct.unpack_from("<II", data, 4)
        return "thin", [{
            "cputype": cputype,
            "cpusubtype": cpusubtype,
            "offset": 0,
            "size": len(data),
            "align": 0,
        }]
    raise ValueError("not a Mach-O or fat Mach-O (first word 0x%08x)" % magic_be)


def validate_slice_header(data, entry):
    offset = entry["offset"]
    if offset + 16 > len(data):
        return "slice offset 0x%x is outside the file" % offset
    magic, cputype, cpusubtype = struct.unpack_from("<III", data, offset)
    if magic != MH_MAGIC_64:
        return "slice at 0x%x is not MH_MAGIC_64 (0x%08x)" % (offset, magic)
    if cputype != entry["cputype"]:
        return "slice at 0x%x cputype mismatch" % offset
    if (cpusubtype & CPU_SUBTYPE_MASK) != (entry["cpusubtype"] & CPU_SUBTYPE_MASK):
        return "slice at 0x%x cpusubtype mismatch" % offset
    return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("binary")
    parser.add_argument("--require", default="arm64e,arm64e.x1",
                        help="comma-separated required architecture names "
                             "(default: arm64e,arm64e.x1)")
    args = parser.parse_args()

    with open(args.binary, "rb") as fh:
        data = fh.read()
    try:
        kind, slices = read_slices(data)
    except ValueError as error:
        print("error: %s" % error, file=sys.stderr)
        return 1

    print("== Mach-O slices ==")
    print("binary=%s format=%s slices=%d" % (args.binary, kind, len(slices)))
    names = []
    problems = []
    for index, entry in enumerate(slices):
        name = arch_name(entry["cputype"], entry["cpusubtype"])
        names.append(name)
        header_problem = validate_slice_header(data, entry)
        if header_problem:
            problems.append(header_problem)
        print("  slice[%d]: %s cputype=0x%08x cpusubtype=0x%08x subtype=%d "
              "offset=0x%x size=%d%s" % (
                  index, name, entry["cputype"], entry["cpusubtype"],
                  entry["cpusubtype"] & CPU_SUBTYPE_MASK, entry["offset"],
                  entry["size"],
                  "  ERROR: " + header_problem if header_problem else ""))
    print("archs: %s" % " ".join(names))

    required = [item.strip() for item in args.require.split(",") if item.strip()]
    missing = [item for item in required if item not in names]
    for item in missing:
        problems.append("missing required architecture: %s" % item)
    if problems:
        for problem in problems:
            print("FAIL: %s" % problem)
        print("required: %s -> FAIL" % ",".join(required))
        return 1
    print("required: %s -> PASS" % ",".join(required))
    return 0


if __name__ == "__main__":
    sys.exit(main())
