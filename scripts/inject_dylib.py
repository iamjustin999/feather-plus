#!/usr/bin/env python3
"""Add a (weak) LC_LOAD_DYLIB load command to a Mach-O binary, in place.

usage: inject_dylib.py BINARY LOAD_PATH [--strong]

Works on thin and fat 64-bit little-endian Mach-O files (arm64/arm64e/x86_64).
The new command goes into the padding between the load commands and the first
section, so nothing else in the file moves. The binary must be re-signed after.
Used by the Makefile (EXTRA_DYLIBS) to bundle dylibs into Feather's own IPA.
"""
import struct
import sys

MH_MAGIC_64 = 0xFEEDFACF
FAT_MAGIC = 0xCAFEBABE
FAT_MAGIC_64 = 0xCAFEBABF
LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC
LC_LOAD_WEAK_DYLIB = 0x80000018
DYLIB_COMMANDS = (LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, 0x8000001F, 0x80000023)


def _inject_slice(data: bytearray, base: int, load_path: str, cmd: int) -> str:
    magic, = struct.unpack_from("<I", data, base)
    if magic != MH_MAGIC_64:
        raise ValueError(f"slice at {base:#x} is not a 64-bit little-endian Mach-O")

    ncmds, sizeofcmds = struct.unpack_from("<II", data, base + 16)
    header_size = 32
    first_section = None
    p = base + header_size

    for _ in range(ncmds):
        c, csize = struct.unpack_from("<II", data, p)
        if c in DYLIB_COMMANDS:
            name_off, = struct.unpack_from("<I", data, p + 8)
            name = bytes(data[p + name_off:p + csize]).split(b"\0")[0].decode()
            if name == load_path:
                return "already present"
        if c == LC_SEGMENT_64:
            nsects, = struct.unpack_from("<I", data, p + 64)
            for s in range(nsects):
                sect = p + 72 + s * 80
                offset, = struct.unpack_from("<I", data, sect + 48)
                if offset and (first_section is None or offset < first_section):
                    first_section = offset
        p += csize

    name = load_path.encode() + b"\0"
    cmdsize = (24 + len(name) + 7) & ~7
    end_of_cmds = header_size + sizeofcmds
    if first_section is None:
        raise ValueError("no sections found")
    if end_of_cmds + cmdsize > first_section:
        raise ValueError(
            f"not enough header padding ({first_section - end_of_cmds} bytes free, {cmdsize} needed)"
        )

    command = struct.pack("<IIIIII", cmd, cmdsize, 24, 2, 0x10000, 0x10000) + name
    command += b"\0" * (cmdsize - len(command))
    start = base + end_of_cmds
    if any(data[start:start + cmdsize]):
        raise ValueError("header padding is not empty")

    data[start:start + cmdsize] = command
    struct.pack_into("<II", data, base + 16, ncmds + 1, sizeofcmds + cmdsize)
    return "injected"


def inject(path: str, load_path: str, strong: bool = False) -> None:
    cmd = LC_LOAD_DYLIB if strong else LC_LOAD_WEAK_DYLIB
    with open(path, "rb") as f:
        data = bytearray(f.read())

    magic, = struct.unpack_from(">I", data, 0)
    if magic in (FAT_MAGIC, FAT_MAGIC_64):
        count, = struct.unpack_from(">I", data, 4)
        results = []
        for i in range(count):
            if magic == FAT_MAGIC:
                _, _, offset, _, _ = struct.unpack_from(">iiIII", data, 8 + i * 20)
            else:
                _, _, offset, _, _, _ = struct.unpack_from(">iiQQII", data, 8 + i * 32)
            results.append(_inject_slice(data, offset, load_path, cmd))
    else:
        results = [_inject_slice(data, 0, load_path, cmd)]

    with open(path, "wb") as f:
        f.write(data)
    print(f"{path}: {load_path}: {', '.join(results)}")


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    inject(sys.argv[1], sys.argv[2], strong="--strong" in sys.argv[3:])
