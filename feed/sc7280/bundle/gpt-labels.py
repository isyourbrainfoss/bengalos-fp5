#!/usr/bin/env python3
"""Print "<index>\t<partition name>" from a GPT, read-only. Tries 512 and 4096
byte sectors (the nested userdata GPT uses 4 KiB). Index is 1-based (pN)."""
import struct, sys
path = sys.argv[1]
with open(path, "rb") as f:
    for ss in (512, 4096):
        f.seek(ss)
        hdr = f.read(92)
        if hdr[:8] != b"EFI PART":
            continue
        ent_lba, n, esz = struct.unpack_from("<QII", hdr, 72)
        f.seek(ent_lba * ss)
        raw = f.read(n * esz)
        for i in range(n):
            e = raw[i * esz:(i + 1) * esz]
            if e[:16] == b"\0" * 16:
                continue
            name = e[56:128].decode("utf-16-le", "replace").split("\0")[0]
            print(f"{i + 1}\t{name}")
        sys.exit(0)
sys.exit("no GPT header at 512 or 4096")
