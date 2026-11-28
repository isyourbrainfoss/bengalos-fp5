#!/usr/bin/env python3
"""Fail unless a UKI .initrd unpacks to the kernel-modules archive.

A UKI is a PE. This reads the .initrd section (VirtualSize bytes) and
decompresses it as adjacent zstd frames. A NUL, or any other non-zstd byte,
between frames is a failure. ukify's join_initrds pads each --initrd to 4
bytes with 0x00. When the base initrd is zstd and its length is not a
multiple of 4, that byte sits in front of the kernel-modules frame. zstdcat
stops there ("Unknown frame descriptor") and the modules archive is invisible.
0.26.1127.1 is that UKI: the split kernel-modules-initrd artifact is fine,
and the second frame inside .initrd matches it, but one 0x00 hides it from
auditors. The kernel skips the NUL, so this was NOT the 1127.1 black screen
(that was the masked usr transfers); the gate keeps .initrd auditable.

This checker does not skip NULs the way the kernel's unpack_to_rootfs does.
A kernel-style skip would accept 0.26.1127.1. The gate must not.

The unpacked newc cpio (one archive per frame, concatenated) must contain:

  * a path ending in /modules.dep
  * a path containing dm-verity.ko
  * a path containing panel-raydium-rm692e5.ko
  * a .ko count not more than (100 - min_percent) percent below baseline

Default baseline is 59, the module count in BengalOS_0.26.1124.3.efi.
Default min_percent is 80, so 58 still passes (reed_solomon built-in) and
the 6-module 1127.1 reading fails.

Exit 0 on success, 1 on a failed UKI, 2 on usage or an unreadable file.
"""

from __future__ import annotations

import argparse
import ctypes
import struct
import sys
from pathlib import Path

ZSTD_MAGIC = b"\x28\xb5\x2f\xfd"
NEWC = (b"070701", b"070702")
KO_SUFFIXES = (".ko", ".ko.zst", ".ko.xz", ".ko.gz", ".ko.bz2")


class InitrdError(Exception):
    pass


class ZSTDInBuffer(ctypes.Structure):
    _fields_ = [
        ("src", ctypes.c_void_p),
        ("size", ctypes.c_size_t),
        ("pos", ctypes.c_size_t),
    ]


class ZSTDOutBuffer(ctypes.Structure):
    _fields_ = [
        ("dst", ctypes.c_void_p),
        ("size", ctypes.c_size_t),
        ("pos", ctypes.c_size_t),
    ]


_lib = None


def libzstd():
    global _lib
    if _lib is None:
        lib = ctypes.CDLL("libzstd.so.1")
        lib.ZSTD_createDCtx.restype = ctypes.c_void_p
        lib.ZSTD_freeDCtx.argtypes = [ctypes.c_void_p]
        lib.ZSTD_freeDCtx.restype = ctypes.c_size_t
        lib.ZSTD_decompressStream.argtypes = [
            ctypes.c_void_p,
            ctypes.POINTER(ZSTDOutBuffer),
            ctypes.POINTER(ZSTDInBuffer),
        ]
        lib.ZSTD_decompressStream.restype = ctypes.c_size_t
        lib.ZSTD_isError.argtypes = [ctypes.c_size_t]
        lib.ZSTD_isError.restype = ctypes.c_uint
        lib.ZSTD_getErrorName.argtypes = [ctypes.c_size_t]
        lib.ZSTD_getErrorName.restype = ctypes.c_char_p
        _lib = lib
    return _lib


def pe_sections(data: bytes) -> list[tuple[str, bytes]]:
    """Every PE section, VirtualSize bytes (not the file-alignment tail)."""
    if len(data) < 0x40 or data[:2] != b"MZ":
        raise InitrdError("not a PE")
    e_lfanew = struct.unpack_from("<I", data, 0x3C)[0]
    if e_lfanew + 24 > len(data) or data[e_lfanew:e_lfanew + 4] != b"PE\0\0":
        raise InitrdError("no PE signature")
    coff = e_lfanew + 4
    nsec = struct.unpack_from("<H", data, coff + 2)[0]
    size_opt = struct.unpack_from("<H", data, coff + 16)[0]
    sec_off = coff + 20 + size_opt
    out = []
    for i in range(nsec):
        off = sec_off + i * 40
        if off + 40 > len(data):
            raise InitrdError("section table truncated")
        name = data[off:off + 8].split(b"\0", 1)[0].decode("ascii", "replace")
        vsize, _va, rawsize, rawptr = struct.unpack_from("<IIII", data, off + 8)
        if rawptr > len(data):
            raise InitrdError(f"section {name} pointer is past EOF")
        size = vsize or rawsize
        if rawsize and size > rawsize:
            size = rawsize
        if rawptr + size > len(data):
            raise InitrdError(f"section {name} exceeds the file")
        out.append((name, data[rawptr:rawptr + size]))
    return out


def decompress_zstd_frames(blob: bytes) -> bytes:
    """Decompress adjacent zstd frames. A gap is an error. A zero tail is not.

    Trailing 0x00 bytes are the PE file alignment, or ukify's pad after the
    last member. A 0x00 that is followed by another frame is the 1127.1 bug.
    """
    if not blob.startswith(ZSTD_MAGIC):
        raise InitrdError("initrd does not start with a zstd frame")
    lib = libzstd()
    dctx = lib.ZSTD_createDCtx()
    if not dctx:
        raise InitrdError("ZSTD_createDCtx failed")
    out_chunks: list[bytes] = []
    outbuf = ctypes.create_string_buffer(1 << 20)
    raw = bytearray(blob)
    # Keep the bytearray alive for the whole call. The input pointer is into it.
    pinned = ctypes.c_char.from_buffer(raw)
    base = ctypes.addressof(pinned)
    pos = 0
    n = len(raw)
    try:
        while pos < n:
            if raw[pos:pos + 4] != ZSTD_MAGIC:
                if raw[pos:].count(0) == n - pos:
                    break
                nxt = raw[pos:pos + 8]
                raise InitrdError(
                    f"gap at compressed offset {pos}: next bytes {nxt.hex()} "
                    "(zstd frames must be adjacent; a NUL here hides the next archive)"
                )
            inp = ZSTDInBuffer(base + pos, n - pos, 0)
            while True:
                outp = ZSTDOutBuffer(ctypes.addressof(outbuf), len(outbuf), 0)
                ret = lib.ZSTD_decompressStream(dctx, ctypes.byref(outp), ctypes.byref(inp))
                if outp.pos:
                    out_chunks.append(outbuf.raw[:outp.pos])
                if lib.ZSTD_isError(ret):
                    err = lib.ZSTD_getErrorName(ret)
                    name = err.decode() if err else "unknown"
                    raise InitrdError(f"zstd error at compressed offset {pos}+{inp.pos}: {name}")
                if ret == 0:
                    break
                if inp.pos >= (n - pos) and outp.pos == 0:
                    raise InitrdError(f"truncated zstd frame at compressed offset {pos}")
            if inp.pos == 0:
                raise InitrdError(f"zstd consumed nothing at compressed offset {pos}")
            pos += inp.pos
    finally:
        lib.ZSTD_freeDCtx(dctx)
        del pinned
    return b"".join(out_chunks)


def iter_cpio_names(blob: bytes):
    """Yield names from concatenated newc cpio archives.

    Zeros between archives are the 4-byte alignment of an uncompressed member.
    That skip is only on the decompressed stream. The compressed stream is
    handled by decompress_zstd_frames and does not skip gaps.
    """
    pos = 0
    n = len(blob)
    while pos < n:
        if blob[pos:pos + 1] == b"\0":
            while pos < n and blob[pos:pos + 1] == b"\0":
                pos += 1
            continue
        if pos + 110 > n or blob[pos:pos + 6] not in NEWC:
            raise InitrdError(
                f"cpio magic at decompressed offset {pos}: {blob[pos:pos + 6]!r}"
            )
        hdr = blob[pos:pos + 110]
        try:
            filesize = int(hdr[6 + 6 * 8:6 + 7 * 8], 16)
            namesize = int(hdr[6 + 11 * 8:6 + 12 * 8], 16)
        except ValueError as e:
            raise InitrdError(f"bad cpio header at {pos}") from e
        pos += 110
        if namesize < 1 or pos + namesize > n:
            raise InitrdError(f"cpio name truncated at {pos}")
        name = blob[pos:pos + namesize].split(b"\0", 1)[0].decode("utf-8", "replace")
        pos += namesize
        pos = (pos + 3) & ~3
        if pos + filesize > n:
            raise InitrdError(f"cpio file {name} truncated")
        pos += filesize
        pos = (pos + 3) & ~3
        yield name


def classify(names) -> dict:
    mods = []
    firmware = []
    has_dep = False
    has_verity = False
    has_bufio = False
    has_panel = False
    for name in names:
        base = name.rsplit("/", 1)[-1]
        if name.endswith("/modules.dep") or name == "modules.dep":
            has_dep = True
        if "dm-verity.ko" in name:
            has_verity = True
        if "dm-bufio.ko" in name:
            has_bufio = True
        if "panel-raydium-rm692e5.ko" in name:
            has_panel = True
        if base.endswith(KO_SUFFIXES):
            mods.append(name)
        if "/firmware/" in f"/{name}" or name.startswith("firmware/"):
            firmware.append(name)
    return {
        "modules": mods,
        "module_count": len(mods),
        "firmware": firmware,
        "has_dep": has_dep,
        "has_verity": has_verity,
        "has_bufio": has_bufio,
        "has_panel": has_panel,
    }


def unpack_initrd(section: bytes) -> bytes:
    if section.startswith(ZSTD_MAGIC):
        return decompress_zstd_frames(section)
    if section[:6] in NEWC:
        return section
    raise InitrdError(
        f"initrd starts with {section[:4].hex()}, not zstd or newc cpio"
    )


def _text(blob: bytes) -> str:
    return blob.split(b"\0", 1)[0].decode("utf-8", "replace")


def inspect_uki(path: Path) -> dict:
    data = path.read_bytes()
    sections = pe_sections(data)
    initrds = [blob for name, blob in sections if name == ".initrd"]
    if not initrds:
        raise InitrdError(f"{path} has no .initrd section")
    section = initrds[0]
    unpacked = unpack_initrd(section)
    info = classify(iter_cpio_names(unpacked))
    info["initrd_bytes"] = len(section)

    def first(name: str) -> str:
        for sec_name, blob in sections:
            if sec_name == name:
                return _text(blob)
        return ""

    info["cmdline"] = first(".cmdline")
    info["osrel"] = first(".osrel")
    info["uname"] = first(".uname")
    reg = bytes.fromhex("00000000a90000000000000000200000")
    info["dtb_ramoops"] = any(
        b"ramoops@a9000000" in blob and reg in blob
        for name, blob in sections
        if name == ".dtbauto"
    )
    return info


def needles_missing(info: dict, require: list[str]) -> list[str]:
    missing = []
    for needle in require:
        if needle == "modules.dep":
            if not info["has_dep"]:
                missing.append("modules.dep")
        elif needle == "dm-verity":
            if not info["has_verity"]:
                missing.append("dm-verity.ko")
        elif needle == "panel-raydium-rm692e5":
            if not info["has_panel"]:
                missing.append("panel-raydium-rm692e5.ko")
        elif needle == "dm-bufio":
            if not info["has_bufio"]:
                missing.append("dm-bufio.ko")
        else:
            # Generic substring against module and firmware paths.
            hay = info["modules"] + info["firmware"]
            if not any(needle in n for n in hay):
                missing.append(needle)
    return missing


def evaluate(path: Path, baseline: int, min_percent: int, require: list[str]) -> tuple[bool, str, dict]:
    if baseline < 1:
        raise InitrdError("baseline must be >= 1")
    if not 1 <= min_percent <= 100:
        raise InitrdError("min_percent must be 1..100")
    info = inspect_uki(path)
    need = (baseline * min_percent + 99) // 100  # ceil, so 59 * 80% => 48
    # Integer ceil: (59*80 + 99) // 100 = (4720+99)//100 = 48. Yes.
    missing = needles_missing(info, require)
    count = info["module_count"]
    problems = []
    if count < need:
        problems.append(f"modules={count} need>={need} baseline={baseline}")
    if missing:
        problems.append("missing " + ", ".join(missing))
    if problems:
        return False, "FAIL " + "; ".join(problems), info
    line = f"OK modules={count} baseline={baseline} need>={need}"
    return True, line, info


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(prog="check-uki-initrd.py", description=__doc__)
    p.add_argument("uki", type=Path, help="UKI (PE) to check")
    p.add_argument("--baseline", type=int, default=59, help="reference .ko count (default 59)")
    p.add_argument("--min-percent", type=int, default=80, help="minimum percent of baseline (default 80)")
    p.add_argument(
        "--require",
        action="append",
        default=None,
        help="required path substring (repeatable). Default: modules.dep, dm-verity, panel-raydium-rm692e5",
    )
    p.add_argument("--firmware-from", type=Path, help="fail if any firmware path in this UKI is absent")
    p.add_argument("--show", action="store_true", help="also print cmdline, osrel, uname, dtb, firmware count")
    args = p.parse_args(argv)
    require = args.require or ["modules.dep", "dm-verity", "panel-raydium-rm692e5"]
    if not args.uki.is_file():
        print(f"FAIL unreadable {args.uki}", file=sys.stderr)
        return 2
    try:
        ok, line, info = evaluate(args.uki, args.baseline, args.min_percent, require)
    except (OSError, InitrdError) as e:
        print(f"FAIL {e}")
        return 1
    print(line)
    if args.firmware_from:
        if not args.firmware_from.is_file():
            print(f"FAIL firmware reference missing: {args.firmware_from}", file=sys.stderr)
            return 2
        try:
            ref = inspect_uki(args.firmware_from)
        except (OSError, InitrdError) as e:
            print(f"FAIL firmware reference: {e}")
            return 1
        have = set(info["firmware"])
        missing_fw = sorted(set(ref["firmware"]) - have)
        if missing_fw:
            print(f"FAIL firmware missing {len(missing_fw)} path(s) from {args.firmware_from.name}")
            for name in missing_fw[:30]:
                print(f"FAIL firmware {name}")
            if len(missing_fw) > 30:
                print(f"FAIL firmware ... {len(missing_fw) - 30} more")
            ok = False
        else:
            print(f"OK firmware {len(have)} paths cover {args.firmware_from.name} ({len(ref['firmware'])})")
    if args.show:
        print("uname:", info.get("uname", "").strip())
        for ln in (info.get("osrel") or "").splitlines():
            if ln.startswith(("ID=", "VERSION_ID=", "VARIANT_ID=", "IMAGE_ID=")):
                print("osrel:", ln)
        cmd = info.get("cmdline") or ""
        print("cmdline:", cmd)
        print("dtb_ramoops:", "yes" if info.get("dtb_ramoops") else "no")
        print("firmware_count:", len(info["firmware"]))
        for needle in ("dm-bufio.ko", "dm-verity.ko", "panel-raydium-rm692e5.ko", "panel-novatek-nt37701.ko"):
            hit = any(needle in n for n in info["modules"])
            print(f"has {needle}: {'yes' if hit else 'no'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
