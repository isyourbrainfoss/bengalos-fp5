#!/usr/bin/env python3
"""Fail-closed presence check for local FP5 customisations.

Reads feed/carried-fixes/manifest.yaml. Searches file bytes in Python
(the phone has no strings(1)). --online is read-only: no systemctl
start/restart, no sysext refresh, no gsettings writes, no run0.

Exit 0 when every required item in the selected scope passes.
Exit 1 when a required item is missing or unreadable.
Exit 2 on usage or a broken manifest.
"""

import argparse
import errno
import gzip
import hashlib
import json
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

SCOPES = ("sysext", "image", "on-device", "version-conditional")
PHONE_STATUS = ("present", "missing", "not-applicable", "unknown")
PHONE_STATUS_KEY = re.compile(r"^status_on_phone_\d{8}$")


class ManifestError(Exception):
    pass


def phone_status(item):
    """The dated phone snapshot. 26 Nov is the original key; later items use their own date."""
    keys = [k for k in item if PHONE_STATUS_KEY.fullmatch(k)]
    if len(keys) != 1:
        return None
    return item[keys[0]]


def unescape_dquote(s):
    out = []
    i = 0
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s):
            n = s[i + 1]
            if n == "n":
                out.append("\n")
            elif n == "t":
                out.append("\t")
            elif n == "\\":
                out.append("\\")
            elif n == '"':
                out.append('"')
            else:
                out.append("\\")
                out.append(n)
            i += 2
        else:
            out.append(s[i])
            i += 1
    return "".join(out)


def parse_scalar(s):
    s = s.strip()
    if len(s) >= 2 and s[0] == "'" and s[-1] == "'":
        return s[1:-1].replace("''", "'")
    if len(s) >= 2 and s[0] == '"' and s[-1] == '"':
        return unescape_dquote(s[1:-1])
    if s == "true":
        return True
    if s == "false":
        return False
    if s in ("null", "~"):
        return None
    if re.fullmatch(r"-?\d+", s):
        return int(s)
    return s


def split_key(text):
    """Return (key, rest, nested) or None if text is not a key line."""
    in_s = in_d = False
    esc = False
    for i, ch in enumerate(text):
        if in_d and ch == "\\" and not esc:
            esc = True
            continue
        if ch == '"' and not in_s and not esc:
            in_d = not in_d
        elif ch == "'" and not in_d and not esc:
            in_s = not in_s
        elif ch == ":" and not in_s and not in_d and not esc:
            nxt = text[i + 1:i + 2]
            if nxt in ("", " "):
                key = text[:i].strip()
                if not key:
                    raise ManifestError("empty key")
                rest = text[i + 1:].lstrip(" ")
                if rest in ("|", ">"):
                    raise ManifestError("block scalars are not supported; use quotes")
                if rest == "":
                    return key, "", True
                return key, rest, False
        esc = False
    return None


def parse_yaml(text):
    """Indent-based YAML subset: maps, lists, scalars, quotes, comments."""
    lines = []
    for n, raw in enumerate(text.splitlines(), 1):
        if raw.startswith("\t") or (raw[:1] == " " and "\t" in raw[:len(raw) - len(raw.lstrip(" \t"))]):
            raise ManifestError(f"line {n}: tab indent")
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        ind = len(raw) - len(raw.lstrip(" "))
        lines.append((n, ind, raw.strip()))

    def parse_node(idx, min_indent):
        if idx >= len(lines) or lines[idx][1] < min_indent:
            return None, idx
        n, ind, text = lines[idx]
        if text.startswith("- "):
            return parse_list(idx, ind)
        return parse_map(idx, ind)

    def parse_map(idx, ind):
        out = {}
        while idx < len(lines):
            n, i, text = lines[idx]
            if i < ind:
                break
            if i > ind:
                raise ManifestError(f"line {n}: unexpected indent")
            if text.startswith("- "):
                break
            got = split_key(text)
            if got is None:
                raise ManifestError(f"line {n}: expected key")
            key, rest, nested = got
            if nested:
                idx += 1
                val, idx = parse_node(idx, i + 1)
                out[key] = val
            else:
                out[key] = parse_scalar(rest)
                idx += 1
        return out, idx

    def parse_list(idx, ind):
        out = []
        while idx < len(lines):
            n, i, text = lines[idx]
            if i != ind or not text.startswith("- "):
                break
            rest = text[2:]
            got = split_key(rest)
            if got is None:
                out.append(parse_scalar(rest))
                idx += 1
                continue
            item = {}
            key, val, nested = got
            if nested:
                idx += 1
                val, idx = parse_node(idx, ind + 1)
                item[key] = val
            else:
                item[key] = parse_scalar(val)
                idx += 1
            while idx < len(lines) and lines[idx][1] > ind and not lines[idx][2].startswith("- "):
                kn, ki, kt = lines[idx]
                got2 = split_key(kt)
                if got2 is None:
                    raise ManifestError(f"line {kn}: expected key")
                k2, v2, nested2 = got2
                if nested2:
                    idx += 1
                    v2, idx = parse_node(idx, ki + 1)
                    item[k2] = v2
                else:
                    item[k2] = parse_scalar(v2)
                    idx += 1
            out.append(item)
        return out, idx

    if not lines:
        return None
    value, idx = parse_node(0, 0)
    if idx != len(lines):
        raise ManifestError(f"line {lines[idx][0]}: leftover content")
    return value


def load_manifest(path):
    try:
        text = Path(path).read_text(encoding="utf-8")
    except OSError as e:
        raise ManifestError(f"cannot read manifest {path}: {e}") from e
    data = parse_yaml(text)
    if not isinstance(data, dict) or not isinstance(data.get("items"), list):
        raise ManifestError("manifest needs a top-level items list")
    ids = set()
    for item in data["items"]:
        if not isinstance(item, dict):
            raise ManifestError("item is not a map")
        for field in ("id", "name", "why", "where", "upstreamable", "scope", "required"):
            if field not in item:
                raise ManifestError(f"item missing {field}: {item.get('id')}")
        iid = item["id"]
        # Dots are allowed so a version can stay in the id (hfp-spa-1.6.11).
        if not isinstance(iid, str) or not re.fullmatch(r"[a-z0-9]+([.-][a-z0-9]+)*", iid):
            raise ManifestError(f"id is not kebab-case: {iid!r}")
        if iid in ids:
            raise ManifestError(f"duplicate id {iid}")
        ids.add(iid)
        if item["scope"] not in SCOPES:
            raise ManifestError(f"{iid}: bad scope {item['scope']}")
        if item["upstreamable"] not in ("yes", "later", "no"):
            raise ManifestError(f"{iid}: upstreamable must be yes, later, or no")
        status = phone_status(item)
        if status is None:
            raise ManifestError(f"{iid}: need exactly one status_on_phone_YYYYMMDD")
        if status not in PHONE_STATUS:
            raise ManifestError(f"{iid}: bad phone status")
        if not isinstance(item["required"], bool):
            raise ManifestError(f"{iid}: required must be true or false")
        checks = item.get("checks") or []
        if item["required"] and not checks:
            raise ManifestError(f"{iid}: required item has no checks")
        if item["scope"] == "version-conditional" and not item.get("when_kernel_uname"):
            raise ManifestError(f"{iid}: version-conditional needs when_kernel_uname")
        # A required sysext/image item must name the raw. Optional notes
        # (a kernel patch that was never built, a unit inside another sysext)
        # may omit it; they are not fail-closed.
        if (item["required"] and item["scope"] in ("sysext", "image", "version-conditional")
                and not item.get("sysext") and not item.get("needs_uki")):
            raise ManifestError(f"{iid}: needs sysext name")
    return data


RAW_RE = re.compile(r"^(?P<name>.+)_(?P<ver>\d+\.\d+\.\d+\.\d+)\.raw(?:\.xz)?$")


def index_raws(directory):
    by_name = {}
    try:
        entries = list(Path(directory).iterdir())
    except OSError as e:
        raise ManifestError(f"cannot read sysext dir {directory}: {e}") from e
    for p in entries:
        if not p.is_file():
            continue
        m = RAW_RE.match(p.name)
        if not m:
            continue
        slot = by_name.setdefault(m.group("name"), {}).setdefault(m.group("ver"), {})
        kind = "xz" if p.name.endswith(".xz") else "raw"
        slot[kind] = p
    return by_name


def ver_key(v):
    return tuple(int(x) for x in v.split("."))


def pick_raw(by_name, name, version):
    vers = by_name.get(name) or {}
    if not vers:
        return None, None
    if version:
        if version not in vers:
            return None, None
        chosen = version
    else:
        chosen = sorted(vers, key=ver_key)[-1]
    slot = vers[chosen]
    return slot.get("raw") or slot.get("xz"), chosen


class Extractor:
    def __init__(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="carried-fixes-")
        self.cache = {}

    def close(self):
        try:
            self.tmp.cleanup()
        except OSError:
            pass

    def materialize(self, path):
        if not str(path).endswith(".xz"):
            return path, None
        xz = shutil.which("xz")
        if not xz:
            return None, "xz not found; cannot decompress " + path.name
        out = Path(self.tmp.name) / path.name[:-3]
        try:
            with open(out, "wb") as fh:
                r = subprocess.run([xz, "-dc", str(path)], stdout=fh, stderr=subprocess.PIPE)
        except OSError as e:
            return None, f"xz failed: {e}"
        if r.returncode != 0:
            err = r.stderr.decode("utf-8", "replace").strip().splitlines()
            return None, "xz decompress failed" + (f" ({err[-1]})" if err else "")
        return out, None

    def get(self, raw_path):
        key = str(raw_path)
        if key in self.cache:
            return self.cache[key]
        raw, err = self.materialize(Path(raw_path))
        if err:
            self.cache[key] = (None, err)
            return None, err
        dest = Path(self.tmp.name) / ("x-" + Path(raw).name)
        dest.mkdir(parents=True, exist_ok=True)
        fsck = shutil.which("fsck.erofs")
        if not fsck:
            msg = "fsck.erofs not found; cannot extract " + Path(raw_path).name
            self.cache[key] = (None, msg)
            return None, msg
        r = subprocess.run([fsck, f"--extract={dest}", str(raw)],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if r.returncode != 0:
            blob = (r.stderr or r.stdout or b"").decode("utf-8", "replace").strip().splitlines()
            tail = blob[-1] if blob else "extract failed"
            if len(tail) > 180:
                tail = tail[:180] + "..."
            msg = f"fsck.erofs failed for {Path(raw_path).name} ({tail})"
            self.cache[key] = (None, msg)
            return None, msg
        self.cache[key] = (dest, None)
        return dest, None


def expand_path(path, home):
    xdg = os.environ.get("XDG_CONFIG_HOME") or str(Path(home) / ".config")
    path = path.replace("${HOME}", str(home)).replace("${XDG_CONFIG_HOME}", xdg)
    if path.startswith("~/"):
        path = str(home) + path[1:]
    return path


def under_root(system_root, abs_path):
    p = Path(abs_path)
    if system_root == Path("/"):
        return p
    return system_root / str(p).lstrip("/")


def find_rel(base, rel):
    rel = rel.lstrip("/")
    first = base / rel
    if first.exists():
        return first
    if rel.startswith("usr/"):
        second = base / rel[4:]
        if second.exists():
            return second
    return first


def classify_stat(path, executable=False):
    try:
        st = path.stat()
    except FileNotFoundError:
        return "missing"
    except PermissionError:
        return "unreadable"
    except OSError as e:
        if e.errno in (errno.EACCES, errno.EPERM):
            return "unreadable"
        return "missing"
    if not stat.S_ISREG(st.st_mode):
        return "not-a-file"
    if executable and not (st.st_mode & 0o111):
        return "not-executable"
    return "ok"


def read_bytes(path):
    try:
        return path.read_bytes(), None
    except PermissionError:
        return None, "unreadable"
    except OSError as e:
        if e.errno in (errno.EACCES, errno.EPERM):
            return None, "unreadable"
        return None, "unreadable" if e.errno == errno.EACCES else "missing"


def sha_prefix(path):
    data, err = read_bytes(path)
    if err:
        return None, err
    return hashlib.sha256(data).hexdigest(), None


def release_errors(text, version):
    got = {}
    for ln in text.splitlines():
        ln = ln.strip()
        if not ln or ln.startswith("#") or "=" not in ln:
            continue
        k, v = ln.split("=", 1)
        got[k] = v
    errs = []
    if got.get("ID") != "bengalos":
        errs.append("extension-release ID is not bengalos")
    if got.get("ARCHITECTURE") != "arm64":
        errs.append("extension-release ARCHITECTURE is not arm64")
    vid = got.get("VERSION_ID")
    if not vid:
        errs.append("extension-release VERSION_ID missing")
    elif version and vid != version:
        errs.append(f"extension-release VERSION_ID {vid} != {version}")
    scope = got.get("SYSEXT_SCOPE", "")
    if "system" not in scope.split():
        errs.append("extension-release SYSEXT_SCOPE does not include system")
    return errs


def find_releases(base, sysext):
    hits = []
    for rel in (f"usr/lib/extension-release.d/extension-release.{sysext}_*",
                f"lib/extension-release.d/extension-release.{sysext}_*"):
        hits.extend(base.glob(rel))
    # Stable order, unique.
    uniq = []
    seen = set()
    for h in hits:
        if h not in seen:
            seen.add(h)
            uniq.append(h)
    return uniq


def dropin_dirs(system_root, unit):
    rels = [
        f"etc/systemd/system/{unit}.d",
        f"usr/lib/systemd/system/{unit}.d",
        f"lib/systemd/system/{unit}.d",
        f"run/systemd/system/{unit}.d",
    ]
    return [system_root / r for r in rels]


def unit_state(name, user, system_root):
    """Read-only enabled/masked query. Never starts a unit."""
    if system_root != Path("/"):
        kind = "user" if user else "system"
        p = system_root / ".carried-fixes" / "units" / kind / name
        st = classify_stat(p)
        if st == "unreadable":
            return "unreadable"
        if st != "ok":
            return "not-found"
        try:
            return p.read_text(encoding="utf-8").strip().splitlines()[0].strip()
        except PermissionError:
            return "unreadable"
        except OSError:
            return "not-found"
    cmd = ["systemctl"]
    if user:
        cmd.append("--user")
    cmd += ["is-enabled", name]
    try:
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    except OSError as e:
        return f"error:{e}"
    text = (r.stdout or "").strip()
    if not text:
        err = (r.stderr or "").strip()
        if "permission" in err.lower() or "access denied" in err.lower() or "polkit" in err.lower():
            return "unreadable"
        if "Failed to connect" in err or "not been booted" in err:
            return "error:" + err.splitlines()[0] if err else "error:systemctl"
        return "not-found"
    return text.splitlines()[0].strip()


ENABLED_STATES = {"enabled", "enabled-runtime", "alias", "linked", "linked-runtime"}
MASKED_STATES = {"masked", "masked-runtime"}


def gsettings_get(schema, key, system_root):
    if system_root != Path("/"):
        p = system_root / ".carried-fixes" / "gsettings" / schema / key
        st = classify_stat(p)
        if st == "unreadable":
            return None, "unreadable"
        if st != "ok":
            return None, "missing"
        try:
            return p.read_text(encoding="utf-8").strip().strip("'").strip('"'), None
        except PermissionError:
            return None, "unreadable"
    try:
        r = subprocess.run(["gsettings", "get", schema, key],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    except OSError as e:
        return None, f"gsettings: {e}"
    if r.returncode != 0:
        err = (r.stderr or r.stdout or "").strip()
        if "permission" in err.lower():
            return None, "unreadable"
        return None, err.splitlines()[0] if err else "gsettings failed"
    return r.stdout.strip().strip("'").strip('"'), None


class Ctx:
    def __init__(self, mode, base, system_root, version, kernel_uname, home, raw_note, uki=None):
        self.mode = mode
        self.base = base
        self.system_root = system_root
        self.version = version
        self.kernel_uname = kernel_uname
        self.home = home
        self.raw_note = raw_note  # error string, or None if base is usable
        self.uki = Path(uki) if uki else None
        self._uki_sections = None


def running_version(ctx):
    """VERSION_ID for ${VERSION_ID} paths: --version, else os-release under the root."""
    if ctx.version:
        return ctx.version
    for rel in ("usr/lib/os-release", "etc/os-release"):
        p = under_root(ctx.system_root, "/" + rel)
        try:
            for line in p.read_text(encoding="utf-8").splitlines():
                if line.startswith("VERSION_ID="):
                    return line.split("=", 1)[1].strip().strip('"')
        except OSError:
            continue
    return None


def locate(ctx, path):
    if "${VERSION_ID}" in path:
        v = running_version(ctx)
        if not v:
            return None
        path = path.replace("${VERSION_ID}", v)
    path = expand_path(path, ctx.home)
    if path.startswith("/"):
        return under_root(ctx.system_root, path)
    if ctx.base is None:
        return None
    return find_rel(ctx.base, path)


def check_extension_release(item, ctx):
    if ctx.raw_note:
        return "missing", ctx.raw_note
    hits = find_releases(ctx.base, item["sysext"])
    if not hits:
        return "missing", f"extension-release.{item['sysext']}_* missing under {ctx.base}"
    # Prefer the file whose VERSION_ID matches, else the only file.
    problems = []
    for hit in hits:
        data, err = read_bytes(hit)
        if err == "unreadable":
            return "unreadable", f"extension-release unreadable: {hit}"
        if err:
            problems.append(f"{hit.name}: {err}")
            continue
        text = data.decode("utf-8", "replace")
        errs = release_errors(text, ctx.version)
        if not errs:
            return "ok", ""
        problems.append(f"{hit.name}: " + "; ".join(errs))
    return "missing", "; ".join(problems)


def check_bytes(check, ctx, one_of=False):
    if ctx.raw_note and ctx.mode == "sysext":
        return "missing", ctx.raw_note, None
    paths = check.get("paths") if one_of else [check.get("path")]
    needles = [str(x) for x in (check.get("contains") or [])]
    warn_needles = [str(x) for x in (check.get("warn_contains") or [])]
    absent_needles = [str(x) for x in (check.get("absent") or [])]
    tried = []
    unreadable = []
    for rel in paths:
        if not rel:
            continue
        path = locate(ctx, rel)
        if path is None:
            tried.append(rel)
            continue
        st = classify_stat(path)
        if st == "unreadable":
            unreadable.append(str(path))
            continue
        if st != "ok":
            tried.append(str(path))
            continue
        data, err = read_bytes(path)
        if err == "unreadable":
            unreadable.append(str(path))
            continue
        if err or data is None:
            tried.append(str(path))
            continue
        missing = [n for n in needles if n.encode("utf-8") not in data]
        if missing:
            # Report the payload path from the manifest. The extract directory
            # is temporary and is gone by the time a human reads the line.
            tried.append(f"{rel} lacks {missing[0]!r}" + (f" (+{len(missing)-1})" if len(missing) > 1 else ""))
            continue
        # `absent`: the bytes must NOT be present (a removed behaviour: the old
        # binary still has the string, the patched one does not).
        present = [n for n in absent_needles if n.encode("utf-8") in data]
        if present:
            tried.append(f"{rel} still contains {present[0]!r}" + (f" (+{len(present)-1})" if len(present) > 1 else ""))
            continue
        warn = None
        if warn_needles and not any(n.encode("utf-8") in data for n in warn_needles):
            warn = f"{path} has the required marker but not {warn_needles[0]!r}"
        return "ok", "", warn
    if unreadable and not tried:
        return "unreadable", "unreadable: " + unreadable[0], None
    if one_of:
        msg = "none of " + ", ".join(str(p) for p in paths) + f" contain {needles[0]!r}"
    else:
        msg = "; ".join(tried) if tried else "path missing"
    if unreadable:
        msg += "; unreadable: " + unreadable[0]
        if not tried:
            return "unreadable", msg, None
    return "missing", msg, None


def sha_full(path):
    h = hashlib.sha256()
    try:
        with open(path, "rb") as fh:
            for chunk in iter(lambda: fh.read(1024 * 1024), b""):
                h.update(chunk)
    except PermissionError:
        return None, "unreadable"
    except OSError as e:
        return None, str(e)
    return h.hexdigest(), None


def unit_active_or_wanted(name, user, system_root):
    """Read-only: 'active', 'wanted', 'neither', or 'unreadable'/'error:...'.

    Never starts a unit. Tree mode reads .carried-fixes/units/<kind>/<name>.runtime
    (first line 'active', 'wanted' or 'neither').
    """
    if system_root != Path("/"):
        kind = "user" if user else "system"
        p = system_root / ".carried-fixes" / "units" / kind / (name + ".runtime")
        st = classify_stat(p)
        if st == "unreadable":
            return "unreadable"
        if st != "ok":
            return "neither"
        try:
            return (p.read_text(encoding="utf-8").strip().splitlines() or ["neither"])[0].strip()
        except PermissionError:
            return "unreadable"
    base = ["systemctl"] + (["--user"] if user else [])
    try:
        r = subprocess.run(base + ["is-active", name], stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, text=True)
        if (r.stdout or "").strip() == "active":
            return "active"
        r = subprocess.run(base + ["show", "-p", "WantedBy", "--value", name],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    except OSError as e:
        return f"error:{e}"
    err = (r.stderr or "").lower()
    if r.returncode != 0 and ("permission" in err or "access denied" in err):
        return "unreadable"
    return "wanted" if (r.stdout or "").strip() else "neither"


def check_exists(check, ctx):
    if ctx.raw_note and ctx.mode == "sysext" and not str(check.get("path", "")).startswith(("/", "~", "${")):
        return "missing", ctx.raw_note, None
    path = locate(ctx, check["path"])
    if path is None:
        return "missing", f"{check['path']} not in this tree", None
    st = classify_stat(path, executable=bool(check.get("executable")))
    if st == "unreadable":
        return "unreadable", f"unreadable: {path}", None
    if st == "missing":
        return "missing", f"missing {path}", None
    if st == "not-a-file":
        return "missing", f"not a regular file: {path}", None
    if st == "not-executable":
        return "missing", f"not executable: {path}", None
    exact = check.get("sha256")
    if exact:
        digest, err = sha_full(path)
        if err == "unreadable":
            return "unreadable", f"unreadable: {path}", None
        if digest != str(exact).lower():
            return "missing", f"sha256 of {path} is {(digest or '?')[:12]}..., expected {str(exact)[:12]}...", None
    warn = None
    prefix = check.get("last_known_sha256_prefix")
    if prefix:
        digest, err = sha_prefix(path)
        if err == "unreadable":
            return "unreadable", f"unreadable: {path}", None
        if digest and not digest.startswith(prefix.lower()):
            warn = f"sha256 of {path} starts {digest[:len(prefix)]} (last_known {prefix}); not a failure"
    return "ok", "", warn


def check_text(check, ctx):
    if ctx.raw_note and ctx.mode == "sysext" and not str(check.get("path", "")).startswith(("/", "~", "${")):
        return "missing", ctx.raw_note, None
    path = locate(ctx, check["path"])
    if path is None:
        return "missing", f"{check['path']} not in this tree", None
    st = classify_stat(path, executable=bool(check.get("executable")))
    if st == "unreadable":
        return "unreadable", f"unreadable: {path}", None
    if st == "missing":
        return "missing", f"missing {path}", None
    if st == "not-executable":
        return "missing", f"not executable: {path}", None
    if st != "ok":
        return "missing", f"not a regular file: {path}", None
    data, err = read_bytes(path)
    if err:
        return ("unreadable" if err == "unreadable" else "missing"), f"{err}: {path}", None
    # Text checks compare decoded text. Binary-safe contains uses the bytes check.
    text = data.decode("utf-8", "replace")
    missing = [str(n) for n in (check.get("contains") or []) if str(n) not in text]
    if missing:
        return "missing", f"{path} lacks {missing[0]!r}", None
    if check.get("regex"):
        if re.search(check["regex"], text) is None:
            return "missing", f"{path} does not match the expected pattern", None
    exact = check.get("sha256")
    if exact and hashlib.sha256(data).hexdigest() != str(exact).lower():
        return "missing", f"sha256 of {path} is not {str(exact)[:12]}...", None
    warn = None
    prefix = check.get("last_known_sha256_prefix")
    if prefix:
        digest = hashlib.sha256(data).hexdigest()
        if not digest.startswith(str(prefix).lower()):
            warn = f"sha256 of {path} starts {digest[:len(str(prefix))]} (last_known {prefix}); not a failure"
    return "ok", "", warn


def check_kernel_modules(item, ctx):
    if ctx.raw_note:
        return "missing", ctx.raw_note
    uname = ctx.kernel_uname
    if not uname:
        return "missing", "kernel uname unknown"
    rels = [f"usr/lib/modules/{uname}", f"lib/modules/{uname}"]
    base = None
    for rel in rels:
        p = find_rel(ctx.base, rel) if ctx.base is not None else None
        if p is not None and p.is_dir():
            base = p
            break
    if base is None:
        return "missing", f"no module tree usr/lib/modules/{uname} in {item['sysext']}"
    for name in ("modules.dep", "modules.dep.bin"):
        f = base / name
        st = classify_stat(f)
        if st == "ok":
            try:
                if f.stat().st_size > 0:
                    return "ok", ""
            except PermissionError:
                return "unreadable", f"unreadable: {f}"
        elif st == "unreadable":
            return "unreadable", f"unreadable: {f}"
    return "missing", f"{base} has no non-empty modules.dep"


def check_unit(check, ctx):
    name = check["name"]
    user = bool(check.get("user"))
    want = check.get("state", "enabled")
    where = ("user" if user else "system") + " unit " + name
    if want == "active-or-wanted":
        st = unit_active_or_wanted(name, user, ctx.system_root)
        if st == "unreadable" or st.startswith("error:"):
            return "unreadable", f"{where} ({st[6:] if st.startswith('error:') else 'permission'})"
        if st in ("active", "wanted"):
            return "ok", ""
        return "missing", f"{where} is not active and has no WantedBy (D-Bus activation only; nothing starts it after boot)"
    state = unit_state(name, user, ctx.system_root)
    if state == "unreadable" or state.startswith("error:"):
        detail = state[6:] if state.startswith("error:") else "permission"
        return "unreadable", f"{where} ({detail})"
    if want == "enabled":
        if state in ENABLED_STATES:
            return "ok", ""
        return "missing", f"{where} is {state}, expected enabled"
    if want == "masked":
        if state in MASKED_STATES:
            return "ok", ""
        return "missing", f"{where} is {state}, expected masked"
    if want == "present":
        if state not in ("not-found", ""):
            return "ok", ""
        return "missing", f"{where} not found"
    return "missing", f"bad unit state {want}"


def check_dropin(check, ctx):
    unit = check["unit"]
    needles = [str(x) for x in (check.get("contains") or [])]
    filename = check.get("filename")
    saw_unreadable = False
    found_name = False
    for d in dropin_dirs(ctx.system_root, unit):
        try:
            if not d.is_dir():
                continue
            files = list(d.iterdir())
        except PermissionError:
            saw_unreadable = True
            continue
        except OSError as e:
            if e.errno in (errno.EACCES, errno.EPERM):
                saw_unreadable = True
            continue
        for f in files:
            if filename and f.name != filename:
                continue
            if not f.is_file():
                continue
            found_name = True
            data, err = read_bytes(f)
            if err == "unreadable":
                saw_unreadable = True
                continue
            if data is None:
                continue
            if filename and not needles:
                if len(data) > 0:
                    return "ok", ""
                continue
            text = data.decode("utf-8", "replace")
            if all(n in text for n in needles):
                return "ok", ""
    if filename and not found_name:
        if saw_unreadable:
            return "unreadable", f"drop-in dir for {unit} not readable"
        return "missing", f"{filename} not in {unit}.d"
    if saw_unreadable and not found_name:
        return "unreadable", f"drop-in dir for {unit} not readable"
    shown = needles[0] if needles else filename or unit
    return "missing", f"no {unit} drop-in contains {shown!r}"


def check_gsettings(check, ctx):
    val, err = gsettings_get(check["schema"], check["key"], ctx.system_root)
    label = f"{check['schema']} {check['key']}"
    if err == "unreadable":
        return "unreadable", f"unreadable gsettings {label}", None
    if err or val is None:
        return "missing", f"gsettings {label}: {err or 'missing'}", None
    want = str(check["equals"])
    severity = check.get("severity", "fail")
    if val != want:
        msg = f"gsettings {label} is {val!r}, expected {want!r}"
        if severity == "warn":
            return "ok", "", msg
        return "missing", msg, None
    return "ok", "", None


def pe_sections(data):
    """Return (name, bytes) for each PE section. Name is the 8-byte header name."""
    if len(data) < 0x40 or data[:2] != b"MZ":
        raise ValueError("not a PE")
    e_lfanew = struct.unpack_from("<I", data, 0x3C)[0]
    if e_lfanew + 24 > len(data) or data[e_lfanew:e_lfanew + 4] != b"PE\0\0":
        raise ValueError("no PE signature")
    coff = e_lfanew + 4
    nsec = struct.unpack_from("<H", data, coff + 2)[0]
    size_opt = struct.unpack_from("<H", data, coff + 16)[0]
    sec_off = coff + 20 + size_opt
    out = []
    for i in range(nsec):
        off = sec_off + i * 40
        if off + 40 > len(data):
            raise ValueError("section table truncated")
        name = data[off:off + 8].split(b"\0", 1)[0].decode("ascii", "replace")
        _vsize, _va, rawsize, rawptr = struct.unpack_from("<IIII", data, off + 8)
        if rawptr + rawsize > len(data):
            raise ValueError(f"section {name} exceeds the file")
        out.append((name, data[rawptr:rawptr + rawsize]))
    return out


def zstd_decompress(payload):
    try:
        import zstandard
    except ImportError:
        zstandard = None
    if zstandard is not None:
        return zstandard.ZstdDecompressor().decompress(payload)
    r = subprocess.run(["zstd", "-dc"], input=payload, capture_output=True)
    if r.returncode != 0:
        raise ValueError("zstd decompress failed")
    return r.stdout


def decompress_kernel(blob):
    """EFI zboot (gzip or zstd) or a bare gzip Image. Otherwise the bytes as-is."""
    if len(blob) >= 28 and blob[:4] == b"MZ\x00\x00" and blob[4:8] == b"zimg":
        off, size = struct.unpack_from("<II", blob, 8)
        comp = blob[24:blob.find(b"\0", 24)].decode("ascii", "replace")
        payload = blob[off:off + size]
        if comp == "gzip":
            return gzip.decompress(payload)
        if comp == "zstd":
            return zstd_decompress(payload)
        raise ValueError(f"zboot compression {comp}")
    if blob[:2] == b"\x1f\x8b":
        return gzip.decompress(blob)
    return blob


def ikconfig_text(blob):
    raw = decompress_kernel(blob)
    start = raw.find(b"IKCFG_ST")
    if start < 0:
        return None
    end = raw.find(b"IKCFG_ED", start + 8)
    if end < 0:
        return None
    return gzip.decompress(raw[start + 8:end]).decode("utf-8", "replace")


def uki_sections(ctx):
    if ctx._uki_sections is not None:
        return ctx._uki_sections, None
    if ctx.uki is None:
        return None, "uki not given"
    data, err = read_bytes(ctx.uki)
    if err or data is None:
        return None, err or f"cannot read {ctx.uki}"
    try:
        secs = pe_sections(data)
    except ValueError as e:
        return None, f"{ctx.uki} is not a PE UKI ({e})"
    ctx._uki_sections = secs
    return secs, None


def check_uki_cmdline(check, ctx):
    secs, err = uki_sections(ctx)
    if err:
        return "missing", err, None
    blobs = [b for name, b in secs if name == ".cmdline"]
    if not blobs:
        return "missing", "UKI has no .cmdline section", None
    # The first .cmdline is the default profile. A later debug profile must not count.
    text = blobs[0].split(b"\0", 1)[0].decode("utf-8", "replace")
    tokens = text.split()
    for needle in [str(x) for x in (check.get("contains") or [])]:
        if needle not in tokens:
            return "missing", f"default cmdline lacks {needle!r}", None
    for needle in [str(x) for x in (check.get("absent") or [])]:
        if needle in text:
            return "missing", f"default cmdline contains forbidden {needle!r}", None
    return "ok", "", None


def check_uki_dtb(check, ctx):
    secs, err = uki_sections(ctx)
    if err:
        return "missing", err, None
    blobs = [b for name, b in secs if name == ".dtbauto"]
    if not blobs:
        return "missing", "UKI has no .dtbauto section", None
    needles = [str(x).encode("utf-8") for x in (check.get("contains") or [])]
    reg = b""
    if check.get("reg_hex"):
        try:
            reg = bytes.fromhex(str(check["reg_hex"]))
        except ValueError:
            return "missing", "reg_hex is not hex", None
    for blob in blobs:
        if all(n in blob for n in needles) and (not reg or reg in blob):
            return "ok", "", None
    return "missing", "no .dtbauto contains the ramoops node at 0xa9000000 (2 MiB)", None


def check_uki_initrd(check, ctx):
    """Strict zstd unpack of the UKI .initrd. A NUL between frames fails."""
    if ctx.uki is None:
        return "missing", "uki not given", None
    script = Path(__file__).resolve().parent.parent / "sc7280" / "check-uki-initrd.py"
    if not script.is_file():
        return "missing", f"initrd gate missing: {script}", None
    baseline = int(check.get("baseline") or 59)
    percent = int(check.get("min_percent") or 80)
    cmd = [
        sys.executable, str(script), str(ctx.uki),
        "--baseline", str(baseline), "--min-percent", str(percent),
    ]
    for needle in check.get("require") or ["modules.dep", "dm-verity", "panel-raydium-rm692e5"]:
        cmd.extend(["--require", str(needle)])
    try:
        r = subprocess.run(cmd, capture_output=True, text=True)
    except OSError as e:
        return "unreadable", f"initrd gate: {e}", None
    text = (r.stdout or "").strip() or (r.stderr or "").strip() or f"exit {r.returncode}"
    first = text.splitlines()[0]
    if r.returncode == 0:
        return "ok", "", None
    return "missing", first, None


def check_uki_linux(check, ctx):
    """Search the decompressed UKI .linux image for byte strings.

    EFI zboot (gzip or zstd) is unpacked. A bare Image is searched as-is.
    Kallsyms names of non-inlined built-in functions are in that image.
    """
    secs, err = uki_sections(ctx)
    if err:
        return "missing", err, None
    blobs = [b for name, b in secs if name == ".linux"]
    if not blobs:
        return "missing", "UKI has no .linux section", None
    try:
        raw = decompress_kernel(blobs[0])
    except (OSError, ValueError, EOFError, gzip.BadGzipFile) as e:
        return "missing", f"UKI .linux: {e}", None
    for needle in [str(x) for x in (check.get("contains") or [])]:
        if needle.encode("utf-8") not in raw:
            return "missing", f".linux lacks {needle!r}", None
    for needle in [str(x) for x in (check.get("absent") or [])]:
        if needle.encode("utf-8") in raw:
            return "missing", f".linux contains forbidden {needle!r}", None
    return "ok", "", None


def check_uki_kconfig(check, ctx):
    needles = [str(x) for x in (check.get("contains") or [])]
    sources = []
    uname = ctx.kernel_uname or ""
    rels = []
    if uname:
        rels.extend([
            f"usr/lib/modules/{uname}/config",
            f"lib/modules/{uname}/config",
            f"boot/config-{uname}",
        ])
    if ctx.base is not None:
        for rel in rels:
            path = locate(ctx, rel)
            if path is None or classify_stat(path) != "ok":
                continue
            data, err = read_bytes(path)
            if err or data is None:
                return ("unreadable" if err == "unreadable" else "missing"), f"{rel}: {err}", None
            sources.append((rel, data.decode("utf-8", "replace")))
            break
    secs, err = uki_sections(ctx)
    if err and ctx.uki is not None:
        return "missing", err, None
    if secs is not None:
        linux = next((b for name, b in secs if name == ".linux"), None)
        if linux is None:
            if not sources:
                return "missing", "UKI has no .linux section and no modules config", None
        else:
            try:
                text = ikconfig_text(linux)
            except (OSError, ValueError, EOFError, gzip.BadGzipFile) as e:
                return "missing", f"UKI kernel config: {e}", None
            if text:
                sources.append((".linux IKCFG", text))
            elif not sources:
                return "missing", "UKI kernel has no IKCFG and the tree has no modules config", None
    if not sources:
        return "missing", "no modules config and no IKCFG in the UKI kernel", None
    for label, text in sources:
        missing = [n for n in needles if n not in text]
        if missing:
            return "missing", f"{label} lacks {missing[0]!r}", None
    return "ok", "", None


def repo_root():
    """Checkout that contains the patch files. None when the checker was copied alone."""
    here = Path(__file__).resolve()
    if here.name != "check_carried_fixes.py" or here.parent.name != "carried-fixes":
        return None
    cand = here.parents[2]
    if (cand / "feed/carried-fixes/manifest.yaml").is_file():
        return cand
    return None


def patch_delta_bytes(path):
    """Added and removed patch lines only, so a context-only retarget stays the same set."""
    lines = []
    text = path.read_text(encoding="utf-8", errors="replace")
    for line in text.splitlines():
        if line.startswith("+++") or line.startswith("---"):
            continue
        if line.startswith("+") or line.startswith("-"):
            lines.append(line)
    return ("\n".join(lines) + "\n").encode("utf-8")


def patch_dir_sha(directory):
    h = hashlib.sha256()
    patches = sorted(Path(directory).glob("*.patch"))
    if not patches:
        return None
    for p in patches:
        h.update(p.name.encode("utf-8") + b"\n")
        h.update(patch_delta_bytes(p))
    return h.hexdigest()


def check_spa_overlay(check, ctx):
    """Each stock plugin hash must load the overlay built from one patch set.

    In a repo checkout the patch directories and the build record must carry
    that set. A staged record from a different set fails here. On the phone
    the checker is copied without the patches, so only the pinned hashes run.
    The running system plugin selects one build. That overlay must match.
    Another build's file, if it is already on disk, must match too.
    """
    builds = check.get("builds") or []
    if not isinstance(builds, list) or not builds:
        return "missing", "spa-overlay has no builds", None
    want_set = str(check.get("patch_set_sha256") or "").lower()
    want_id = str(check.get("patch_set_id") or "")
    if not want_set or not want_id:
        return "missing", "spa-overlay missing patch_set_id or patch_set_sha256", None
    root = repo_root()
    if root is not None:
        dirs = check.get("patch_dirs") or []
        if not isinstance(dirs, list) or not dirs:
            return "missing", "spa-overlay missing patch_dirs", None
        for rel in dirs:
            d = root / str(rel)
            if not d.is_dir():
                return "missing", f"patch dir missing: {rel}", None
            got = patch_dir_sha(d)
            if got != want_set:
                return "missing", (
                    f"patch set {rel} is {(got or '?')[:12]}..., expected {want_set[:12]}..."
                ), None
        rec_rel = check.get("build_record")
        if not rec_rel:
            return "missing", "spa-overlay missing build_record", None
        rec_path = Path(str(rec_rel))
        if not rec_path.is_absolute():
            rec_path = root / rec_path
        if not rec_path.is_file():
            return "missing", f"build record missing: {rec_rel}", None
        try:
            rec = parse_yaml(rec_path.read_text(encoding="utf-8"))
        except (OSError, ManifestError) as e:
            return "missing", f"build record: {e}", None
        if not isinstance(rec, dict):
            return "missing", "build record is not a map", None
        if str(rec.get("patch_set_id") or "") != want_id:
            return "missing", "build record patch_set_id does not match the manifest", None
        if str(rec.get("patch_set_sha256") or "").lower() != want_set:
            return "missing", "build record patch set is not the phone overlay's patch set", None
        rec_over = rec.get("overlays") or []
        if not isinstance(rec_over, list):
            return "missing", "build record overlays is not a list", None
        by_stock = {}
        for row in rec_over:
            if not isinstance(row, dict):
                return "missing", "build record overlay is not a map", None
            by_stock[str(row.get("stock_sha256") or "").lower()] = str(
                row.get("overlay_sha256") or ""
            ).lower()
        for b in builds:
            st = str(b.get("stock_sha256") or "").lower()
            ov = str(b.get("overlay_sha256") or "").lower()
            if by_stock.get(st) != ov:
                return "missing", f"staged overlay for stock {st[:12]}... is not the manifest pin", None
    sys_path = locate(
        ctx,
        check.get("sys_plugin") or "/usr/lib/aarch64-linux-gnu/spa-0.2/bluez5/libspa-bluez5.so",
    )
    if sys_path is None or classify_stat(sys_path) != "ok":
        return "missing", "system libspa-bluez5.so missing", None
    have, err = sha_full(sys_path)
    if err:
        return "unreadable", f"unreadable: {sys_path}", None
    match = None
    for b in builds:
        if str(b.get("stock_sha256") or "").lower() == have:
            match = b
            break
    if match is None:
        return "missing", f"system libspa-bluez5.so {have[:12]}... is not a pinned stock build", None
    stock_file = locate(ctx, check.get("stock_file") or "/var/lib/fp5-oot/spa-hfp/stock.sha256")
    if stock_file is None or classify_stat(stock_file) != "ok":
        return "missing", "stock.sha256 missing", None
    data, err = read_bytes(stock_file)
    if err or data is None:
        return ("unreadable" if err == "unreadable" else "missing"), f"stock.sha256: {err}", None
    rel = str(match.get("rel") or "")
    if "/bluez5/" not in rel:
        return "missing", "build rel has no bluez5 component", None
    plugin_dir = rel.split("/bluez5/", 1)[0]
    found_line = False
    line_dir = None
    for line in data.decode("utf-8", "replace").splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        parts = s.split()
        if not parts or parts[0].lower() != have:
            continue
        found_line = True
        if len(parts) >= 3:
            line_dir = parts[2]
        break
    if not found_line:
        return "missing", "stock.sha256 does not list the running stock plugin hash", None
    if line_dir is None:
        if plugin_dir != "spa-0.2":
            return "missing", "stock.sha256 line has no overlay dir for a non-default build", None
    elif line_dir != plugin_dir:
        return "missing", f"stock.sha256 overlay dir {line_dir} is not {plugin_dir}", None
    oot = str(check.get("oot") or "/var/lib/fp5-oot/spa-hfp").rstrip("/")
    overlay_path = locate(ctx, oot + "/" + rel)
    if overlay_path is None or classify_stat(overlay_path) != "ok":
        return "missing", f"overlay missing for this stock hash: {oot}/{rel}", None
    odig, err = sha_full(overlay_path)
    if err:
        return "unreadable", f"unreadable: {overlay_path}", None
    want_ov = str(match.get("overlay_sha256") or "").lower()
    if odig != want_ov:
        return "missing", (
            f"overlay sha256 is {odig[:12]}..., expected {want_ov[:12]}... for this stock plugin"
        ), None
    body, err = read_bytes(overlay_path)
    if err or body is None:
        return "unreadable", f"unreadable: {overlay_path}", None
    for needle in check.get("contains") or []:
        if str(needle).encode("utf-8") not in body:
            return "missing", f"overlay lacks {needle!r}", None
    for b in builds:
        if b is match:
            continue
        brel = str(b.get("rel") or "")
        other = locate(ctx, oot + "/" + brel)
        if other is None or classify_stat(other) != "ok":
            continue
        dig, err = sha_full(other)
        if err:
            return "unreadable", f"unreadable: {other}", None
        if dig != str(b.get("overlay_sha256") or "").lower():
            return "missing", f"other overlay {brel} is {dig[:12]}..., not the pinned hash", None
    return "ok", "", None


def run_check(item, check, ctx):
    kind = check.get("kind")
    warn = None
    if kind == "extension-release":
        state, msg = check_extension_release(item, ctx)
    elif kind == "bytes":
        state, msg, warn = check_bytes(check, ctx, one_of=False)
    elif kind == "bytes-one-of":
        state, msg, warn = check_bytes(check, ctx, one_of=True)
    elif kind == "exists":
        state, msg, warn = check_exists(check, ctx)
    elif kind == "text":
        state, msg, warn = check_text(check, ctx)
    elif kind == "kernel-modules":
        state, msg = check_kernel_modules(item, ctx)
    elif kind == "unit":
        state, msg = check_unit(check, ctx)
    elif kind == "dropin":
        state, msg = check_dropin(check, ctx)
    elif kind == "spa-overlay":
        state, msg, _ = check_spa_overlay(check, ctx)
    elif kind == "gsettings":
        state, msg, warn = check_gsettings(check, ctx)
    elif kind == "uki-cmdline":
        state, msg, warn = check_uki_cmdline(check, ctx)
    elif kind == "uki-dtb":
        state, msg, warn = check_uki_dtb(check, ctx)
    elif kind == "uki-kconfig":
        state, msg, warn = check_uki_kconfig(check, ctx)
    elif kind == "uki-initrd":
        state, msg, warn = check_uki_initrd(check, ctx)
    elif kind == "uki-linux":
        state, msg, warn = check_uki_linux(check, ctx)
    else:
        state, msg = "missing", f"unknown check kind {kind}"
    return state, msg, warn


def eval_item(item, ctx):
    rows = [run_check(item, c, ctx) for c in (item.get("checks") or [])]
    match = item.get("match") or "all"
    warns = [w for _s, _m, w in rows if w]
    if match == "any":
        if any(s == "ok" for s, _m, _w in rows):
            return "ok", "", [w for s, _m, w in rows if s == "ok" and w]
        msgs = [m for s, m, _w in rows if m]
        state = "unreadable" if rows and all(s == "unreadable" for s, _m, _w in rows) else "missing"
        if any(s == "unreadable" for s, _m, _w in rows) and not any(s == "missing" for s, _m, _w in rows):
            state = "unreadable"
        return state, " ; ".join(msgs), []
    bad = [(s, m) for s, m, _w in rows if s != "ok"]
    if bad:
        if any(s == "unreadable" for s, _m in bad):
            # Permission failure wins the prefix; include the other reasons.
            msgs = [m for _s, m in bad if m]
            return "unreadable", " ; ".join(msgs), []
        msgs = [m for _s, m in bad if m]
        return "missing", " ; ".join(msgs), []
    return "ok", "", warns


def decide(item, args):
    """Return ('run', None) or ('skip', reason)."""
    scope = item["scope"]
    profiles = item.get("profiles") or ["daily"]
    if scope == "on-device":
        if args.mode == "online" or args.all_scopes:
            return "run", None
        return "skip", "scope on-device"
    if scope == "version-conditional":
        if args.profile not in profiles:
            return "skip", f"profile {args.profile}"
        uname = args.kernel_uname
        wanted = [str(x) for x in item.get("when_kernel_uname") or []]
        if not uname:
            return "skip", "kernel uname unknown"
        if uname not in wanted:
            return "skip", f"kernel {uname} does not use this module tree"
        return "run", None
    if scope in ("sysext", "image"):
        if args.profile not in profiles:
            return "skip", f"profile {args.profile}"
        if item.get("needs_uki") and not args.uki:
            return "skip", "uki not given"
        return "run", None
    return "skip", f"scope {scope}"


def read_os_release(system_root):
    for rel in ("etc/os-release", "usr/lib/os-release"):
        p = system_root / rel
        try:
            text = p.read_text(encoding="utf-8")
        except OSError:
            continue
        for ln in text.splitlines():
            if ln.startswith("VERSION_ID="):
                return ln.split("=", 1)[1].strip().strip('"')
    return None


def kernel_uname_live():
    try:
        r = subprocess.run(["uname", "-r"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    except OSError:
        return None
    if r.returncode != 0:
        return None
    return r.stdout.strip() or None


def fmt_list(data, as_json):
    rows = []
    for item in data["items"]:
        rows.append({
            "id": item["id"],
            "scope": item["scope"],
            "required": bool(item["required"]),
            "status_on_phone_20261126": phone_status(item),
            "upstreamable": item["upstreamable"],
            "profiles": item.get("profiles") or [],
            "name": item["name"],
            "why": item["why"],
            "where": item["where"],
            "branch": item.get("branch"),
            "commit": item.get("commit"),
        })
    if as_json:
        json.dump({"items": rows}, sys.stdout, indent=2)
        sys.stdout.write("\n")
        return
    print("id\tscope\trequired\tphone_20261126\tupstreamable\tname")
    for r in rows:
        req = "yes" if r["required"] else "no"
        print(f"{r['id']}\t{r['scope']}\t{req}\t{r['status_on_phone_20261126']}\t{r['upstreamable']}\t{r['name']}")


def main(argv):
    p = argparse.ArgumentParser(prog="check-carried-fixes")
    p.add_argument("--sysext-dir", help="directory of fp5-*_VERSION.raw and/or .raw.xz")
    p.add_argument("--image-dir", help="same checks as --sysext-dir (sysext + image scope)")
    p.add_argument("--tree", help="already-extracted root or usr tree")
    p.add_argument("--online", action="store_true", help="running system, read-only")
    p.add_argument("--list", action="store_true", help="print the inventory")
    p.add_argument("--manifest", help="manifest path (default: next to this file)")
    p.add_argument("--version", help="VERSION_ID the extension-release must match")
    p.add_argument("--kernel-uname", help="kernel uname -r (volte-modules gate)")
    p.add_argument("--json", action="store_true")
    p.add_argument("--profile", choices=("daily", "feed"), default="daily",
                   help="daily = full daily-driver set (default); feed = sysexts fp5-feed-auto builds")
    p.add_argument("--only", action="append", default=[], help="check only these ids (repeatable, commas ok)")
    p.add_argument("--all-scopes", action="store_true",
                   help="also run on-device checks from --sysext-dir/--tree")
    p.add_argument("--root", help="prefix for absolute paths (tests). Still read-only.")
    p.add_argument("--uki", help="UKI path for image-level checks (cmdline, DTB, kernel config, initrd)")
    args = p.parse_args(argv)

    only = []
    for chunk in args.only:
        only.extend([x for x in chunk.split(",") if x])
    args.only = set(only)

    manifest = args.manifest or str(Path(__file__).with_name("manifest.yaml"))
    try:
        data = load_manifest(manifest)
    except ManifestError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 2

    if args.list and not (args.sysext_dir or args.image_dir or args.tree or args.online):
        fmt_list(data, args.json)
        return 0

    modes = [m for m, flag in (("sysext", args.sysext_dir or args.image_dir),
                               ("tree", args.tree), ("online", args.online)) if flag]
    if len(modes) != 1:
        p.error("choose one of --sysext-dir, --image-dir, --tree, --online (or --list)")
    args.mode = modes[0]
    if args.sysext_dir and args.image_dir:
        p.error("pass only one of --sysext-dir and --image-dir")

    system_root = Path(args.root) if args.root else Path("/")
    home = Path(os.environ.get("HOME") or "/home/fp5")
    if args.mode == "online" and not args.kernel_uname:
        args.kernel_uname = kernel_uname_live()
    if args.mode == "online" and not args.version:
        args.version = read_os_release(system_root)

    sysext_dir = args.sysext_dir or args.image_dir
    by_name = {}
    extractor = Extractor()
    try:
        if args.mode == "sysext":
            by_name = index_raws(sysext_dir)
        results = []
        for item in data["items"]:
            if not item["required"]:
                continue
            if args.only and item["id"] not in args.only:
                continue
            action, reason = decide(item, args)
            if action == "skip":
                # Scope skips stay in the count only. Profile and version skips are printed.
                loud = (item["scope"] == "version-conditional"
                        or (reason or "").startswith("profile")
                        or (reason or "").startswith("uki "))
                results.append({"id": item["id"], "state": "skip", "message": reason, "loud": loud})
                continue
            ctx = make_ctx(item, args, by_name, extractor, system_root, home)
            state, msg, warns = eval_item(item, ctx)
            results.append({"id": item["id"], "state": state, "message": msg, "warns": warns, "loud": False})
    finally:
        extractor.close()

    passed = sum(1 for r in results if r["state"] == "ok")
    missing = sum(1 for r in results if r["state"] in ("missing", "unreadable"))
    skipped = sum(1 for r in results if r["state"] == "skip")
    required = passed + missing + skipped

    lines = []
    for r in results:
        if r["state"] == "ok":
            lines.append(f"OK: {r['id']}")
            for w in r.get("warns") or []:
                lines.append(f"WARN: {r['id']} — {w}")
        elif r["state"] == "missing":
            lines.append(f"MISSING: {r['id']} — {r['message']}")
        elif r["state"] == "unreadable":
            lines.append(f"UNREADABLE: {r['id']} — {r['message']}")
        elif r["state"] == "skip" and r.get("loud"):
            lines.append(f"SKIP: {r['id']} — {r['message']}")
    summary = f"SUMMARY: required={required} passed={passed} missing={missing} skipped={skipped}"
    lines.append(summary)

    if args.json:
        json.dump({
            "summary": {"required": required, "passed": passed, "missing": missing, "skipped": skipped},
            "profile": args.profile,
            "results": [{k: v for k, v in r.items() if k != "loud"} for r in results],
        }, sys.stdout, indent=2)
        sys.stdout.write("\n")
    else:
        for ln in lines:
            print(ln)
    return 1 if missing else 0


def make_ctx(item, args, by_name, extractor, system_root, home):
    version = args.version
    uki = args.uki
    if item.get("needs_uki"):
        base = Path(args.tree) if args.mode == "tree" else None
        return Ctx(args.mode, base, system_root, version, args.kernel_uname, home, None, uki)
    if args.mode == "online":
        return Ctx("online", system_root, system_root, version, args.kernel_uname, home, None, uki)
    if args.mode == "tree":
        return Ctx("tree", Path(args.tree), system_root, version, args.kernel_uname, home, None, uki)
    raw, picked = pick_raw(by_name, item.get("sysext"), version)
    if raw is None:
        ver = f" for {version}" if version else ""
        note = f"sysext {item.get('sysext')}_{{VERSION}}.raw{ver} not in the directory"
        return Ctx("sysext", None, system_root, version, args.kernel_uname, home, note, uki)
    dest, err = extractor.get(raw)
    # Release must match the raw we opened, and --version when given (pick already filtered).
    use_version = version or picked
    if err:
        return Ctx("sysext", None, system_root, use_version, args.kernel_uname, home, err, uki)
    return Ctx("sysext", dest, system_root, use_version, args.kernel_uname, home, None, uki)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
