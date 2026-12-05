#!/bin/sh
# Fixture tests for the carried-fixes checker. No phone access.
# Real sysext raws are checked read-only when fsck.erofs can be found.
set -eu
export PYTHONDONTWRITEBYTECODE=1
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../../.." && pwd)
CHECK=$ROOT/scripts/check-carried-fixes
FIX=$ROOT/feed/carried-fixes/tests/fixtures
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "TEST FAIL: $*" >&2; exit 1; }
say() { echo "ok: $*"; }


# device-fp5 must keep pulling cameractrl (upstream qcom.conf only matches sdm670/sdm845).
if ! grep -Eq '^[[:space:]]+cameractrl[[:space:]]*$' "$ROOT/image/device-fp5/mkosi.conf"; then
  fail "image/device-fp5/mkosi.conf dropped cameractrl from Packages="
fi
say "device-fp5 mkosi.conf still lists cameractrl"

# --- manifest loads, ids are in the doc, regexes survived the parser ---
python3 - "$ROOT" << 'PY' || fail "manifest/doc assertions"
import importlib.util, re, sys
from pathlib import Path
root = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location("cf", root / "feed/carried-fixes/check_carried_fixes.py")
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
data = m.load_manifest(str(root / "feed/carried-fixes/manifest.yaml"))
doc = (root / "docs/CARRIED-FIXES.md").read_text()
ids = [i["id"] for i in data["items"]]
assert len(ids) == len(set(ids))
missing = [i for i in ids if f"`{i}`" not in doc]
if missing:
    raise SystemExit("doc missing ids: " + " ".join(missing))
own = next(i for i in data["items"] if i["id"] == "ims-kernel-guard")
need = r'^7\.2\.[0-9]+-sc7280-fp5\+$'
if need not in own["checks"][0]["contains"]:
    raise SystemExit("ownership regex was altered by the parser: %r" % (own["checks"][0]["contains"],))
lmk = next(i for i in data["items"] if i["id"] == "waydroid-lmk")["checks"][0]["regex"]
if re.search(lmk, "ro.lmk.use_minfree_levels = false\n") is None:
    raise SystemExit("lmk regex does not match the phone line: %r" % (lmk,))
req = [i["id"] for i in data["items"] if i["required"]]
if "mm-keep-ims-bearer" not in req or len(req) < 40:
    raise SystemExit("required set looks wrong: %s" % len(req))
PY

say "manifest loads and docs name every id"

# --- tree whose ModemManager lacks the spare string ---
set +e
out=$("$CHECK" --tree "$FIX/mm-absent" --only mm-keep-ims-bearer)
rc=$?
set -e
[ "$rc" = 1 ] || fail "absent tree exit $rc (want 1)"
echo "$out" | grep -q 'MISSING: mm-keep-ims-bearer' || fail "absent tree did not name mm-keep-ims-bearer"
echo "$out" | grep -q 'sparing IMS bearer' || fail "absent tree did not say what was expected"
say "absent ModemManager fails mm-keep-ims-bearer"

# --- same shape with the string present ---
out=$("$CHECK" --tree "$FIX/mm-present" --only mm-keep-ims-bearer)
echo "$out" | grep -q 'OK: mm-keep-ims-bearer' || fail "present tree did not pass: $out"
echo "$out" | grep -q 'SUMMARY: required=1 passed=1 missing=0 skipped=0' || fail "present summary: $out"
say "present ModemManager passes mm-keep-ims-bearer"

# qmapmux passes from the spare string alone, and from the patch alone
out=$("$CHECK" --tree "$FIX/mm-present" --only mm-keep-ims-bearer,mm-qmapmux-1110)
echo "$out" | grep -q 'OK: mm-qmapmux-1110' || fail "spare string did not satisfy qmapmux: $out"
mkdir -p "$TMP/patch/usr/share/doc/fp5-modemmanager" "$TMP/patch/usr/sbin"
printf 'commit 9317cbc4702c7d6283e42a498cd9812e19eeccf3\n' > "$TMP/patch/usr/share/doc/fp5-modemmanager/mm-9317cbc4.patch"
cp "$FIX/mm-absent/usr/sbin/ModemManager" "$TMP/patch/usr/sbin/ModemManager"
set +e
out=$("$CHECK" --tree "$TMP/patch" --only mm-keep-ims-bearer,mm-qmapmux-1110)
rc=$?
set -e
[ "$rc" = 1 ] || fail "patch-only tree exit $rc"
echo "$out" | grep -q 'MISSING: mm-keep-ims-bearer' || fail "patch-only still missing keep-ims"
echo "$out" | grep -q 'OK: mm-qmapmux-1110' || fail "patch did not satisfy qmapmux: $out"
say "qmapmux accepts either the patch or the spare string"

# --- --sysext-dir does not require on-device items; fp5+ skips volte ---
mkdir -p "$TMP/empty"
printf 'not an erofs image\n' > "$TMP/empty/fp5-modemmanager_0.26.1124.3.raw"
set +e
out=$("$CHECK" --sysext-dir "$TMP/empty" --version 0.26.1124.3 --kernel-uname '7.2.8-sc7280-fp5+')
rc=$?
set -e
[ "$rc" = 1 ] || fail "empty sysext dir exit $rc"
echo "$out" | grep -q 'SKIP: fp5-volte-modules' || fail "volte was not skipped on fp5+"
echo "$out" | grep -q 'MISSING: fp5-volte-modules' && fail "volte failed a 1124.3 uname"
echo "$out" | grep -E 'car-hotspot|ticket-box|fp5-ims-units|quiet-hours|fp5-health|fp5-usr-transfers-live' && fail "on-device item leaked into sysext mode"
echo "$out" | grep -q 'SKIP: fp5-pstore-ramoops-image — uki not given' || fail "needs_uki item was not skipped: $out"
echo "$out" | grep -q 'SKIP: fp5-uki-initrd-modules — uki not given' || fail "initrd item was not skipped without --uki: $out"
echo "$out" | grep -q 'MISSING: mm-keep-ims-bearer' || fail "unreadable raw did not fail keep-ims"
echo "$out" | grep -q 'fsck.erofs' || fail "extract failure was not loud: $out"
say "sysext-dir skips on-device items and volte-modules on the fp5+ uname"

# volte-modules is required for the volte uname, and a matching tree passes
set +e
out=$("$CHECK" --sysext-dir "$TMP/empty" --kernel-uname '7.2.8-sc7280-volte20261107+' --only fp5-volte-modules)
rc=$?
set -e
[ "$rc" = 1 ] || fail "volte uname exit $rc"
echo "$out" | grep -q 'MISSING: fp5-volte-modules' || fail "volte uname did not require the sysext: $out"
U=7.2.8-sc7280-volte20261107+
mkdir -p "$TMP/volte/usr/lib/modules/$U" "$TMP/volte/usr/lib/extension-release.d"
printf 'x\n' > "$TMP/volte/usr/lib/modules/$U/modules.dep"
cat > "$TMP/volte/usr/lib/extension-release.d/extension-release.fp5-volte-modules_0.26.1120.1" << 'EOF'
ID=bengalos
ARCHITECTURE=arm64
VERSION_ID=0.26.1120.1
SYSEXT_SCOPE=system
EOF
out=$("$CHECK" --tree "$TMP/volte" --kernel-uname "$U" --only fp5-volte-modules)
echo "$out" | grep -q 'OK: fp5-volte-modules' || fail "volte tree did not pass: $out"
out=$("$CHECK" --tree "$TMP/volte" --kernel-uname '7.2.8-sc7280-fp5+' --only fp5-volte-modules)
echo "$out" | grep -q 'SKIP: fp5-volte-modules' || fail "fp5+ uname did not skip a present tree: $out"
say "volte-modules follows the kernel uname"

# --- profile feed skips daily-only phoc; daily does not ---
set +e
out=$("$CHECK" --tree "$FIX/mm-absent" --profile feed --only mm-keep-ims-bearer,fp5-phoc-resume)
rc=$?
set -e
[ "$rc" = 1 ] || fail "feed profile exit $rc"
echo "$out" | grep -q 'MISSING: mm-keep-ims-bearer' || fail "feed profile dropped keep-ims"
echo "$out" | grep -q 'SKIP: fp5-phoc-resume' || fail "feed profile did not skip phoc: $out"
echo "$out" | grep -q 'MISSING: fp5-phoc-resume' && fail "feed profile required phoc"
set +e
out=$("$CHECK" --tree "$FIX/mm-absent" --profile daily --only mm-keep-ims-bearer,fp5-phoc-resume)
rc=$?
set -e
echo "$out" | grep -q 'MISSING: fp5-phoc-resume' || fail "daily profile skipped phoc: $out"
say "profile feed skips phoc; daily requires it"

# --- a tree that passes the daily sysext set, with volte skipped ---
D=$TMP/daily
rel() {
  # $1 sysext name
  mkdir -p "$D/usr/lib/extension-release.d"
  cat > "$D/usr/lib/extension-release.d/extension-release.$1_0.26.1124.3" << EOF
ID=bengalos
ARCHITECTURE=arm64
VERSION_ID=0.26.1124.3
SYSEXT_SCOPE=system
EOF
}
mkdir -p "$D/usr/sbin"
printf 'sparing IMS bearer %%s\n' > "$D/usr/sbin/ModemManager"
rel fp5-frunk-qs
mkdir -p "$D/usr/lib/aarch64-linux-gnu/phosh/plugins"
: > "$D/usr/lib/aarch64-linux-gnu/phosh/plugins/libphosh-plugin-frunk-quick-setting.so"
: > "$D/usr/lib/aarch64-linux-gnu/phosh/plugins/frunk-quick-setting.plugin"
rel fp5-waydroid-fix
mkdir -p "$D/usr/share/glib-2.0/schemas"
printf 'mobi.phosh.phoc\n' > "$D/usr/share/glib-2.0/schemas/gschemas.compiled"
rel fp5-qtee
mkdir -p "$D/usr/libexec/fp5-qtee"
: > "$D/usr/libexec/fp5-qtee/fp5-qtee-broker"
rel fp5-ims-app
mkdir -p "$D/usr/share/polkit-1/actions"
: > "$D/usr/share/polkit-1/actions/net.catcrafts.IMS1.policy"
rel fp5-device
mkdir -p "$D/usr/lib/systemd/system-preset"
printf 'enable 81voltd*\n' > "$D/usr/lib/systemd/system-preset/09-bengalos-fp5.preset"
rel fp5-phoc
mkdir -p "$D/usr/bin"
printf 'Keeping output across session pause\nRe-modesetting existing output after session resume\n' > "$D/usr/bin/phoc"
rel fp5-phosh
mkdir -p "$D/usr/libexec"
printf 'Ignoring invalid scale\n' > "$D/usr/libexec/phosh"
rel fp5-gnome-calls
printf 'calls_pick_tel_default_origin\n' > "$D/usr/bin/gnome-calls"
out=$("$CHECK" --tree "$D" --version 0.26.1124.3 --kernel-uname '7.2.8-sc7280-fp5+' --profile daily)
echo "$out" | grep -q 'MISSING:' && fail "daily fixture failed: $out"
echo "$out" | grep -q 'SKIP: fp5-volte-modules' || fail "daily fixture did not skip volte"
echo "$out" | grep -q 'SKIP: fp5-geni-suspend-irq-image — uki not given' || fail "daily fixture did not skip geni image: $out"
echo "$out" | grep -q 'SUMMARY: required=53 passed=10 missing=0 skipped=43' || fail "daily summary: $out"
echo "$out" | grep -q 'WARN: fp5-gnome-calls-prefer-ims' || fail "expected warn for imsd origin name: $out"
say "daily fixture passes with volte skipped"

# warn does not fail: give gnome-calls the optional string and the summary stays green
printf 'calls_pick_tel_default_origin calls_origin_name_is_imsd\n' > "$D/usr/bin/gnome-calls"
out=$("$CHECK" --tree "$D" --version 0.26.1124.3 --kernel-uname '7.2.8-sc7280-fp5+' --only fp5-gnome-calls-prefer-ims)
echo "$out" | grep -q 'WARN:' && fail "warn fired with both strings: $out"
echo "$out" | grep -q 'OK: fp5-gnome-calls-prefer-ims' || fail "gnome-calls not ok: $out"

# --json
"$CHECK" --tree "$FIX/mm-present" --only mm-keep-ims-bearer --json > "$TMP/j"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["summary"]["passed"]==1 and d["summary"]["missing"]==0' "$TMP/j"
say "json summary parses"

# on-device stays skipped without --all-scopes, and is required with it
out=$("$CHECK" --tree "$FIX/mm-present" --only car-hotspot)
echo "$out" | grep -q 'MISSING:' && fail "car-hotspot was required in tree mode: $out"
echo "$out" | grep -q 'SUMMARY: required=1 passed=0 missing=0 skipped=1' || fail "car-hotspot skip summary: $out"
set +e
out=$("$CHECK" --tree "$FIX/mm-present" --all-scopes --only car-hotspot --root "$TMP/noroot")
rc=$?
set -e
[ "$rc" = 1 ] || fail "all-scopes exit $rc"
echo "$out" | grep -q 'MISSING: car-hotspot' || fail "all-scopes did not require car-hotspot: $out"
say "on-device checks stay out of tree mode unless --all-scopes"

# hash mismatch warns and still passes
mkdir -p "$TMP/hash/opt/fp5-imsd/bin"
printf '#!/bin/sh\necho imsd\n' > "$TMP/hash/opt/fp5-imsd/bin/imsd"
chmod +x "$TMP/hash/opt/fp5-imsd/bin/imsd"
for b in imsd-ofonod imsd-pcscf imsd-dialerd imsd-media; do
  cp "$TMP/hash/opt/fp5-imsd/bin/imsd" "$TMP/hash/opt/fp5-imsd/bin/$b"
done
# The exists checks use absolute paths, so --root prefixes them. --all-scopes
# is what makes an on-device item run from --tree.
out=$("$CHECK" --tree "$FIX/mm-present" --all-scopes --only fp5-imsd --root "$TMP/hash")
echo "$out" | grep -q 'OK: fp5-imsd' || fail "imsd files not accepted: $out"
echo "$out" | grep -q 'WARN: fp5-imsd' || fail "hash mismatch did not warn: $out"
say "last_known hash mismatch warns and does not fail"

# carry binary in this repo contains the spare string
mkdir -p "$TMP/carry/usr/sbin"
ln -s "$ROOT/feed/sysext/carry/ModemManager" "$TMP/carry/usr/sbin/ModemManager"
out=$("$CHECK" --tree "$TMP/carry" --only mm-keep-ims-bearer)
echo "$out" | grep -q 'OK: mm-keep-ims-bearer' || fail "carry ModemManager failed the string test: $out"
say "carry ModemManager contains the spare string"

# feed hook is present and the script parses
bash -n "$ROOT/feed/auto/fp5-feed-auto.sh" || fail "fp5-feed-auto.sh syntax"
grep -q 'check-carried-fixes-sysexts' "$ROOT/feed/auto/fp5-feed-auto.sh" || fail "hook missing"
grep -q -- '--profile feed' "$ROOT/feed/auto/fp5-feed-auto.sh" || fail "hook missing --profile feed"
grep -q 'carried-fixes:' "$ROOT/feed/auto/fp5-feed-auto.sh" || fail "hook does not fail closed"
# The sc7280 stop sits after the feed index is fetched and before the hook.
gate=$(grep -n 'feed has switched to sc7280 lineage' "$ROOT/feed/auto/fp5-feed-auto.sh" | head -1 | cut -d: -f1)
hook=$(grep -n 'check-carried-fixes-sysexts' "$ROOT/feed/auto/fp5-feed-auto.sh" | head -1 | cut -d: -f1)
[ -n "$gate" ] && [ -n "$hook" ] && [ "$gate" -lt "$hook" ] || fail "sc7280 stop is not before the carried-fixes hook (gate=$gate hook=$hook)"
grep -q 'BengalOS_\[0-9\]' "$ROOT/feed/auto/fp5-feed-auto.sh" || fail "sc7280 stop regex missing"
SUMS=$TMP/sums
printf '%s\n' 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  BengalOS_0.26.1114.1.efi.xz' > "$SUMS"
if grep -Eq '[[:space:]]BengalOS_[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\.usr\.raw\.xz$' "$SUMS"; then
  fail "efi-only index tripped the sc7280 stop"
fi
printf '%s\n' 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  BengalOS_0.26.1114.1.usr-verity.raw.xz' >> "$SUMS"
if grep -Eq '[[:space:]]BengalOS_[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\.usr\.raw\.xz$' "$SUMS"; then
  fail "usr-verity name tripped the sc7280 stop"
fi
printf '%s\n' 'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc  BengalOS_0.26.1127.1.usr.raw.xz' >> "$SUMS"
grep -Eq '[[:space:]]BengalOS_[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+\.usr\.raw\.xz$' "$SUMS" || fail "usr.raw.xz did not trip the sc7280 stop"
say "fp5-feed-auto.sh hook parses and stops on a sc7280 usr"

# stage-release.sh calls the checker with --uki and fail-closes before upload
bash -n "$ROOT/feed/sc7280/stage-release.sh" || fail "stage-release.sh syntax"
python3 - "$ROOT/feed/sc7280/stage-release.sh" << 'PY' || fail "stage-release gate shape"
import sys
text = open(sys.argv[1]).read()
assert text.startswith("#!/bin/bash\n")
head, _, _rest = text.partition("fail()")
if "set -euo pipefail" not in head:
    raise SystemExit("pipefail is not set before fail()")
c = text.find('"$CHECK" --sysext-dir')
d = text.find('echo "DRYRUN_OK')
u = text.find("gh release upload")
if not (0 < c < d < u):
    raise SystemExit("checker is not before DRYRUN_OK and upload: %s %s %s" % (c, d, u))
block = text[c:d]
for needle in ("--profile daily", '--uki "$UKI"', "--kernel-uname", "| tee ", "|| fail "):
    if needle not in block:
        raise SystemExit("sysext gate missing %r" % needle)
if "7.2.8-sc7280-fp5+" not in text:
    raise SystemExit("kernel uname default missing")
if "CHECK_FAILED" not in text:
    raise SystemExit("no CHECK_FAILED")
# --publish is after the gates. The upload is the only gh release upload.
if text.find("--publish") < 0:
    raise SystemExit("no --publish")
PY
say "stage-release.sh fail-closes on the daily --uki checker"

# --uki omitted skips needs_uki items (exit 0: a skip is not a failure)
mkdir -p "$TMP/nouki"
out=$("$CHECK" --sysext-dir "$TMP/nouki" --version 0.26.1124.3 \
  --kernel-uname '7.2.8-sc7280-fp5+' --profile daily \
  --only fp5-pstore-ramoops-image,fp5-uki-initrd-modules)
echo "$out" | grep -q 'SKIP: fp5-pstore-ramoops-image — uki not given' || fail "pstore image not skipped: $out"
echo "$out" | grep -q 'SKIP: fp5-uki-initrd-modules — uki not given' || fail "initrd not skipped: $out"
echo "$out" | grep -q 'MISSING:' && fail "needs_uki items failed without --uki: $out"
echo "$out" | grep -q 'SUMMARY: required=2 passed=0 missing=0 skipped=2' || fail "needs_uki skip summary: $out"
say "--uki omitted skips needs_uki items"

# A small synthetic PE is enough to parse .cmdline. A realistic UKI is not required.
python3 - "$TMP/oops.efi" << 'PY' || fail "could not write synthetic UKI"
import struct, sys
sections = [(b".cmdline", b"panic=10 oops=panic pstore.backend=ramoops mem_sleep_default=s2idle\x00")]
e_lfanew = 0x80
dos = bytearray(e_lfanew)
dos[0:2] = b"MZ"
struct.pack_into("<I", dos, 0x3C, e_lfanew)
coff = bytearray(20)
struct.pack_into("<HH", coff, 0, 0xAA64, len(sections))
struct.pack_into("<H", coff, 16, 0)
raw = e_lfanew + 4 + 20 + 40 * len(sections)
headers = bytearray()
blobs = []
for name, blob in sections:
    h = bytearray(40)
    h[0:len(name)] = name
    struct.pack_into("<IIII", h, 8, len(blob), 0x1000, len(blob), raw)
    headers += h
    blobs.append(blob)
    raw += len(blob)
body = bytes(dos) + b"PE\x00\x00" + bytes(coff) + bytes(headers) + b"".join(blobs)
open(sys.argv[1], "wb").write(body)
PY
set +e
out=$("$CHECK" --tree "$TMP/nouki" --uki "$TMP/oops.efi" --only fp5-pstore-ramoops-image)
rc=$?
set -e
[ "$rc" = 1 ] || fail "oops=panic UKI exit $rc (want 1): $out"
echo "$out" | grep -q 'MISSING: fp5-pstore-ramoops-image' || fail "oops UKI did not fail the image item: $out"
echo "$out" | grep -q 'oops=panic' || fail "oops UKI did not name the forbidden token: $out"
say "synthetic UKI cmdline with oops=panic fails fp5-pstore-ramoops-image"

# uki-linux: the geni suspend mask symbol, and a skip when --uki is omitted
out=$("$CHECK" --sysext-dir "$TMP/nouki" --version 0.26.1124.3 \
  --kernel-uname '7.2.8-sc7280-fp5+' --profile daily \
  --only fp5-geni-suspend-irq-image)
echo "$out" | grep -q 'SKIP: fp5-geni-suspend-irq-image — uki not given' || fail "geni image not skipped: $out"
echo "$out" | grep -q 'SUMMARY: required=1 passed=0 missing=0 skipped=1' || fail "geni skip summary: $out"
say "fp5-geni-suspend-irq-image skips without --uki"

python3 - "$TMP/geni-ok.efi" "$TMP/geni-miss.efi" << 'PY' || fail "could not write geni UKIs"
import struct, sys
def pe(path, blob):
    sections = [(b".linux", blob)]
    e_lfanew = 0x80
    dos = bytearray(e_lfanew)
    dos[0:2] = b"MZ"
    struct.pack_into("<I", dos, 0x3C, e_lfanew)
    coff = bytearray(20)
    struct.pack_into("<HH", coff, 0, 0xAA64, len(sections))
    struct.pack_into("<H", coff, 16, 0)
    raw = e_lfanew + 4 + 20 + 40 * len(sections)
    headers = bytearray()
    blobs = []
    for name, body in sections:
        h = bytearray(40)
        h[0:len(name)] = name
        struct.pack_into("<IIII", h, 8, len(body), 0x1000, len(body), raw)
        headers += h
        blobs.append(body)
        raw += len(body)
    open(path, "wb").write(bytes(dos) + b"PE\x00\x00" + bytes(coff) + bytes(headers) + b"".join(blobs))
pe(sys.argv[1], b"kallsyms qcom_geni_serial_mask_irq_for_suspend\x00")
pe(sys.argv[2], b"kallsyms qcom_geni_serial_isr\x00")
PY
out=$("$CHECK" --tree "$TMP/nouki" --uki "$TMP/geni-ok.efi" --only fp5-geni-suspend-irq-image)
echo "$out" | grep -q 'OK: fp5-geni-suspend-irq-image' || fail "geni symbol UKI did not pass: $out"
say "uki-linux finds qcom_geni_serial_mask_irq_for_suspend"
set +e
out=$("$CHECK" --tree "$TMP/nouki" --uki "$TMP/geni-miss.efi" --only fp5-geni-suspend-irq-image)
rc=$?
set -e
[ "$rc" = 1 ] || fail "geni-miss exit $rc: $out"
echo "$out" | grep -q 'MISSING: fp5-geni-suspend-irq-image' || fail "geni-miss did not fail: $out"
echo "$out" | grep -q 'qcom_geni_serial_mask_irq_for_suspend' || fail "geni-miss did not name the symbol: $out"
say "uki-linux fails when the mask symbol is absent"

# --- real raws, read-only, when fsck.erofs works ---
setup_fsck() {
  if command -v fsck.erofs >/dev/null 2>&1; then
    return 0
  fi
  desk=/home/kb/repos/grok_build/fp5/internal-install/upstream-sc7280/recipes/build-sc7280-fp5-immutable/mkosi.tools
  if [ -n "${FSCK_EROFS:-}" ] && [ -x "$FSCK_EROFS" ]; then
    real=$FSCK_EROFS
    libdir=""
  elif [ -x "$desk/usr/bin/fsck.erofs" ]; then
    real=$desk/usr/bin/fsck.erofs
    libdir=$desk/usr/lib/x86_64-linux-gnu
  else
    return 1
  fi
  mkdir -p "$TMP/bin"
  cat > "$TMP/bin/fsck.erofs" << EOF
#!/bin/sh
${libdir:+export LD_LIBRARY_PATH="$libdir\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"}
exec "$real" "\$@"
EOF
  chmod +x "$TMP/bin/fsck.erofs"
  PATH="$TMP/bin:$PATH"
  export PATH
}

ART=/home/kb/repos/grok_build/fp5/internal-install/upstream-sc7280/artifacts/sysext/0.26.1124.3
KEEP=/home/kb/volte-suspend-20261121/mm-build/sysext-out/0.26.1120.1-keepims
if setup_fsck; then
  if [ -f "$ART/fp5-modemmanager_0.26.1124.3.raw" ]; then
    set +e
    out=$("$CHECK" --sysext-dir "$ART" --version 0.26.1124.3 --kernel-uname '7.2.8-sc7280-fp5+')
    rc=$?
    set -e
    [ "$rc" = 1 ] || fail "1124.3 artifacts exit $rc (want 1): $out"
    echo "$out" | grep -q 'MISSING: mm-keep-ims-bearer' || fail "1124.3 raw did not fail keep-ims: $out"
    for id in mm-qmapmux-1110 fp5-frunk-qs fp5-waydroid-fix fp5-qtee fp5-ims-app fp5-device fp5-phoc-resume fp5-phosh-invalid-scale fp5-gnome-calls-prefer-ims; do
      echo "$out" | grep -q "OK: $id" || fail "1124.3 expected OK $id: $out"
    done
    echo "$out" | grep -q 'SKIP: fp5-volte-modules' || fail "1124.3 did not skip volte: $out"
    echo "$out" | grep -E 'car-hotspot|ticket-box' && fail "1124.3 required an on-device item"
    say "1124.3 sysext dir fails only mm-keep-ims-bearer"
  else
    echo "SKIP: 1124.3 artifact dir not present"
  fi
  if [ -f "$KEEP/fp5-modemmanager_0.26.1120.1.raw" ]; then
    out=$("$CHECK" --sysext-dir "$KEEP" --only mm-keep-ims-bearer)
    echo "$out" | grep -q 'OK: mm-keep-ims-bearer' || fail "keepims raw failed the string test: $out"
    say "1120.1 keepims raw passes mm-keep-ims-bearer"
  else
    echo "SKIP: keepims raw not present"
  fi
else
  echo "SKIP: fsck.erofs not available; real raws were not extracted"
fi

# --- exact sha256 and active-or-wanted (fp5-coverart style) ---
R="$TMP/cov"; mkdir -p "$R/var/lib/x" "$R/.carried-fixes/units/user"
printf 'good\n' > "$R/var/lib/x/bin"; chmod +x "$R/var/lib/x/bin"
GOOD=$(printf 'good\n' | sha256sum | awk '{print $1}')
cat > "$TMP/cov.yaml" << EOF
schema: 1
items:
  - id: cov-test
    name: "cov"
    why: "test"
    where: "test"
    upstreamable: no
    scope: on-device
    required: true
    status_on_phone_20261126: present
    checks:
      - kind: exists
        path: /var/lib/x/bin
        executable: true
        sha256: "$GOOD"
      - kind: unit
        name: obex.service
        user: true
        state: active-or-wanted
EOF
printf 'neither\n' > "$R/.carried-fixes/units/user/obex.service.runtime"
set +e
out=$("$CHECK" --manifest "$TMP/cov.yaml" --tree "$R" --all-scopes --root "$R")
rc=$?
set -e
[ "$rc" = 1 ] || fail "D-Bus-only obex passed (rc $rc): $out"
echo "$out" | grep -q 'no WantedBy' || fail "active-or-wanted message missing: $out"
for st in active wanted; do
  printf '%s\n' "$st" > "$R/.carried-fixes/units/user/obex.service.runtime"
  out=$("$CHECK" --manifest "$TMP/cov.yaml" --tree "$R" --all-scopes --root "$R") || fail "obex $st failed: $out"
done
printf 'bad\n' > "$R/var/lib/x/bin"
set +e
out=$("$CHECK" --manifest "$TMP/cov.yaml" --tree "$R" --all-scopes --root "$R")
rc=$?
set -e
[ "$rc" = 1 ] || fail "wrong sha256 passed: $out"
echo "$out" | grep -q 'expected' || fail "sha mismatch not reported: $out"
say "exact sha256 fails on a changed binary; obex must be active or wanted"

# --- ${VERSION_ID} paths follow os-release under the root ---
V="$TMP/ver"; mkdir -p "$V/usr/lib" "$V/var/lib/y"
printf 'ID=bengalos\nVERSION_ID=0.26.1127.1\n' > "$V/usr/lib/os-release"
cat > "$TMP/ver.yaml" << 'EOF'
schema: 1
items:
  - id: ver-test
    name: "ver"
    why: "test"
    where: "test"
    upstreamable: no
    scope: on-device
    required: true
    status_on_phone_20261126: present
    checks:
      - kind: bytes
        path: /var/lib/y/obexd-${VERSION_ID}
        contains:
          - "AVRCP Cover Art server"
EOF
set +e
out=$("$CHECK" --manifest "$TMP/ver.yaml" --tree "$V" --all-scopes --root "$V")
rc=$?
set -e
[ "$rc" = 1 ] || fail "missing per-version obexd passed: $out"
printf 'x AVRCP Cover Art server x\n' > "$V/var/lib/y/obexd-0.26.1124.3"
set +e
"$CHECK" --manifest "$TMP/ver.yaml" --tree "$V" --all-scopes --root "$V" >/dev/null
rc=$?
set -e
[ "$rc" = 1 ] || fail "an obexd for another version satisfied the running version"
cp "$V/var/lib/y/obexd-0.26.1124.3" "$V/var/lib/y/obexd-0.26.1127.1"
out=$("$CHECK" --manifest "$TMP/ver.yaml" --tree "$V" --all-scopes --root "$V") || fail "per-version obexd failed: $out"
say "\${VERSION_ID} paths follow the running image"

# a /dev/null mask is not a live usr transfer
M=$TMP/mask
mkdir -p "$M/etc/sysupdate.d"
for f in 11-usr-verity.transfer 12-usr.transfer 20-uki.transfer; do
  printf 'MatchPattern=x\n' > "$M/etc/sysupdate.d/$f"
done
printf 'MatchPartitionType=usr-verity\nusr-verity.raw.xz\n' > "$M/etc/sysupdate.d/11-usr-verity.transfer"
printf 'MatchPartitionType=usr\nusr.raw.xz\n' > "$M/etc/sysupdate.d/12-usr.transfer"
printf 'efi.xz\n' > "$M/etc/sysupdate.d/20-uki.transfer"
ln -s /dev/null "$M/etc/sysupdate.d/10-usr-verity-sig.transfer"
set +e
out=$("$CHECK" --tree "$M" --all-scopes --root "$M" --only fp5-usr-transfers-live)
rc=$?
set -e
[ "$rc" = 1 ] || fail "masked usr transfer exit $rc: $out"
echo "$out" | grep -q 'not a regular file' || fail "dev-null mask was accepted: $out"
say "/dev/null transfer mask fails fp5-usr-transfers-live"

echo "ALL TESTS PASSED"
