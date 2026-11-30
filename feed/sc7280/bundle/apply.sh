#!/bin/sh
# Called by install.sh through run0. One root shell. No reboot, no sysext
# refresh, no service restart. Logs go to the backup directory and are
# scrubbed of IP addresses, MAC addresses, and long digit runs.
set -eu
VER=0.26.1127.2
PREV=0.26.1124.3
DIR=${1:?bundle dir}
if [ "$(id -u)" != 0 ]; then
    echo "apply.sh must run as root via install.sh" >&2
    exit 1
fi
TS=$(date +%Y%m%d-%H%M%S)
BAK=/var/lib/fp5-backup/${TS}-update-${VER}
mkdir -p "$BAK"
LOG=$BAK/apply.log
: > "$LOG"

scrub() {
    sed -E \
        -e 's/\b([0-9]{1,3}\.){3}[0-9]{1,3}\b/[ip]/g' \
        -e 's/\b([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b/[mac]/g' \
        -e 's/\b[0-9]{8,}\b/[num]/g'
}
say() {
    printf '%s\n' "$*" | scrub | tee -a "$LOG"
}
runlog() {
    # stdout/stderr of a command, scrubbed, appended. Returns the command status.
    set +e
    out=$("$@" 2>&1)
    rc=$?
    set -e
    printf '%s\n' "$out" | scrub >> "$LOG"
    return "$rc"
}

say "apply start $VER backup $BAK"
# systemd-sysupdate is not in root's PATH on BengalOS (/usr/lib/systemd/). Resolve it once.
SYSUPDATE=$(command -v systemd-sysupdate 2>/dev/null || true)
[ -n "$SYSUPDATE" ] || SYSUPDATE=/usr/lib/systemd/systemd-sysupdate
[ -x "$SYSUPDATE" ] || { say "systemd-sysupdate not found"; exit 1; }
say "sysupdate binary $SYSUPDATE"

# waydroid.transfer stays masked on this phone (Waydroid sysext was placed by
# hand since 25.11), so sysupdate will not fetch it. The sysext is version-
# locked (VERSION_ID), so ship the published 1127.2 raw in the bundle and
# place it after a successful update. Verify it before any write.
WD=BengalOS-waydroid-sysext_${VER}.raw
WD_SHA=cce4321aa3a02b31d1e542d5487db48074c714182955b33681cda9ab4d8ee959
got=$(sha256sum "$DIR/waydroid/$WD" 2>/dev/null | awk '{print $1}')
[ "$got" = "$WD_SHA" ] || { say "bundle $WD missing or sha256 mismatch"; exit 1; }

# Backup the live transfer dir and the ESP loader names. rollback.sh restores
# only the transfer dir. It does not delete a slot or a UKI.
mkdir -p "$BAK/sysupdate.d"
cp -a /etc/sysupdate.d/. "$BAK/sysupdate.d/" 2>/dev/null || true
ESP=$(bootctl --print-esp-path 2>/dev/null || true)
if [ -z "$ESP" ] || [ ! -d "$ESP/EFI/Linux" ]; then
    for cand in /efi /boot /boot/efi; do
        if [ -d "$cand/EFI/Linux" ]; then ESP=$cand; break; fi
    done
fi
[ -n "$ESP" ] && [ -d "$ESP/EFI/Linux" ] || { say "ESP Linux dir not found"; exit 1; }
find "$ESP/EFI/Linux" -maxdepth 1 -type f -printf '%f\n' | scrub | sort > "$BAK/efi-linux-names.txt"
prev_uki=$(find "$ESP/EFI/Linux" -maxdepth 1 -type f -name "BengalOS_${PREV}_*" | head -1)
if [ -z "$prev_uki" ]; then
    say "previous UKI $PREV not on the ESP"
    exit 1
fi
sha256sum "$prev_uki" | awk '{print $1}' > "$BAK/prev-uki.sha256"
cat > "$BAK/rollback.sh" << EOF
#!/bin/sh
# Restore /etc/sysupdate.d from this backup. Does not reboot and does not
# delete the $VER slot or UKI.
set -eu
rm -rf /etc/sysupdate.d
mkdir -p /etc/sysupdate.d
cp -a "$BAK/sysupdate.d/." /etc/sysupdate.d/
echo ROLLBACK_TRANSFERS_OK
EOF
chmod 0755 "$BAK/rollback.sh"

# Cover art (docs/CARRIED-FIXES.md fp5-coverart): obexd links libebook/
# libedataserver, whose sonames moved in 0.26.1127.1, so the 20 Nov obexd
# cannot start there. Make /var/lib/fp5-oot/coverart/obexd a selector that
# runs obexd-$VERSION_ID (falls back to stock obexd). The obex unit and its
# drop-ins are not touched and nothing is started or restarted.
CA=/var/lib/fp5-oot/coverart
OLD_OBEXD_SHA=9c407eef3275ae93c3014ebc0c6f14b1b80c5fbca9f50756cfbfc25302c5de44
NEW_OBEXD_SHA=090e06f5efc55b51d0eb7c1199116812e608f21ecc59736acc38a5b4f7fc446a
SEL_SHA=e674c4c370dd99b095a2a7c4dcb17a853cbd45b81b31ad36217e9c0ec54228b1
if [ -d "$CA" ] && [ -e "$CA/obexd" ]; then
    mkdir -p "$BAK/coverart"
    cp -a "$CA/obexd" "$BAK/coverart/obexd"
    cur=$(sha256sum "$CA/obexd" | awk '{print $1}')
    if [ "$cur" = "$OLD_OBEXD_SHA" ]; then
        install -m 0755 "$CA/obexd" "$CA/obexd-$PREV"
    elif [ "$cur" = "$SEL_SHA" ]; then
        :
    else
        say "coverart: $CA/obexd has an unknown sha256; not changing it"
        exit 1
    fi
    got=$(sha256sum "$DIR/coverart/obexd-$VER" | awk '{print $1}')
    [ "$got" = "$NEW_OBEXD_SHA" ] || { say "coverart: bundle obexd-$VER sha256 mismatch"; exit 1; }
    got=$(sha256sum "$DIR/coverart/obexd-selector" | awk '{print $1}')
    [ "$got" = "$SEL_SHA" ] || { say "coverart: bundle selector sha256 mismatch"; exit 1; }
    install -m 0755 "$DIR/coverart/obexd-$VER" "$CA/.obexd-$VER.tmp"
    mv -f "$CA/.obexd-$VER.tmp" "$CA/obexd-$VER"
    install -m 0755 "$DIR/coverart/obexd-selector" "$CA/.obexd.tmp"
    mv -f "$CA/.obexd.tmp" "$CA/obexd"
    cat >> "$BAK/rollback.sh" << EOF
# cover art: put the previous obexd back (selector removed; versioned builds stay)
install -m 0755 "$BAK/coverart/obexd" "$CA/obexd"
echo ROLLBACK_COVERART_OK
EOF
    say "coverart: selector installed, obexd-$PREV and obexd-$VER present"
else
    say "coverart: $CA/obexd not present, skipped"
fi

# Install the bundle transfers over /etc/sysupdate.d. Symlinks (the volte and
# dev masks) are preserved.
find "$DIR/sysupdate.d" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort > "$BAK/installed-names.txt"
# cp -a onto an existing symlink to /dev/null writes THROUGH the symlink and the
# transfer is silently lost (28 Nov 2026: 10/11/12 usr transfers stayed masked, the
# updater installed the UKI and sysexts but no usr -> black screen). Remove each
# destination first, then copy, then verify the usr transfers are regular files.
for n in $(cat "$BAK/installed-names.txt"); do
    rm -f "/etc/sysupdate.d/$n"
done
cp -a "$DIR/sysupdate.d/." /etc/sysupdate.d/
sh "$DIR/check-usr-transfers.sh" /etc/sysupdate.d >> "$LOG" 2>&1 || { say "usr transfer gate failed (see log); nothing downloaded"; exit 1; }
say "usr transfers live"
# The running image still has these masks (volte, dev, waydroid). Keep them even if a copy missed.
ln -sfn /dev/null /etc/sysupdate.d/30-fp5-volte-modules.transfer
ln -sfn /dev/null /etc/sysupdate.d/dev.transfer
ln -sfn /dev/null /etc/sysupdate.d/waydroid.transfer

say "systemd-sysupdate list"
rm -f "$BAK/list.raw"
if "$SYSUPDATE" list --json=short > "$BAK/list.raw" 2>&1; then
    :
else
    "$SYSUPDATE" list > "$BAK/list.raw" 2>&1 || { say "systemd-sysupdate list failed"; exit 1; }
fi
scrub < "$BAK/list.raw" > "$BAK/sysupdate-list.txt"
cat "$BAK/sysupdate-list.txt" >> "$LOG"
rm -f "$BAK/list.raw"
say "systemd-sysupdate check-new"
# check-new prints the candidate version on stdout. It must be exactly $VER.
set +e
cand=$("$SYSUPDATE" check-new 2>>"$LOG")
rc=$?
set -e
printf '%s\n' "$cand" | scrub >> "$LOG"
[ "$rc" = 0 ] || { say "check-new did not offer an update"; exit 1; }
cand=$(printf '%s\n' "$cand" | grep -Eo '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | tail -1)
[ "$cand" = "$VER" ] || { say "check-new offers '$cand', not $VER"; exit 1; }
say "check-new offers $VER"

# Newest offered version must be exactly this release. Parse only the list
# output, not the rest of the log. JSON when systemd printed it, otherwise
# the text table. Fail closed if neither yields a version.
python3 - "$BAK/sysupdate-list.txt" "$VER" << 'PY' || { say "newest available is not $VER"; exit 1; }
import json, re, sys
path, want = sys.argv[1], sys.argv[2]
text = open(path, encoding="utf-8", errors="replace").read()
vers = []
data = None
for line in text.splitlines():
    line = line.strip()
    if line.startswith("{") and '"all"' in line:
        try:
            obj = json.loads(line)
        except Exception:
            continue
        if isinstance(obj.get("all"), list):
            data = [{"version": str(v)} for v in obj["all"]]
if data is None:
    try:
        start = text.find("[")
        end = text.rfind("]")
        data = json.loads(text[start:end + 1]) if start >= 0 and end > start else None
    except Exception:
        data = None
if isinstance(data, list) and data and isinstance(data[0], dict) and "version" in data[0]:
    for row in data:
        if row.get("available") is False:
            continue
        if row.get("incomplete") is True:
            continue
        vers.append(str(row["version"]))
else:
    for line in text.splitlines():
        low = line.lower()
        if "incomplete" in low:
            continue
        m = re.search(r"\b(\d+\.\d+\.\d+\.\d+)\b", line)
        if m:
            vers.append(m.group(1))
if want not in vers:
    raise SystemExit("version not in the list")
def key(v):
    return tuple(int(x) for x in v.split("."))
newest = sorted(set(vers), key=key)[-1]
if newest != want:
    raise SystemExit("newest %s" % newest)
print("newest", newest)
PY

# The selected version must bring usr, usr-verity and usr-verity-sig, not only
# a UKI and sysexts (28 Nov 2026 black screen). Fail closed before any write.
rm -f "$BAK/list-ver.raw"
"$SYSUPDATE" list "$VER" > "$BAK/list-ver.raw" 2>&1 || { say "systemd-sysupdate list $VER failed"; exit 1; }
scrub < "$BAK/list-ver.raw" > "$BAK/sysupdate-list-$VER.txt"; rm -f "$BAK/list-ver.raw"
cat "$BAK/sysupdate-list-$VER.txt" >> "$LOG"
for want in usr-verity-sig usr-verity usr; do
    grep -Eq "(BengalOS_${VER}\.${want}\.raw|[[:space:]]${want}[[:space:]])" "$BAK/sysupdate-list-$VER.txt" \
        || grep -Eq "\.${want}\.raw" "$BAK/sysupdate-list-$VER.txt" \
        || { say "list $VER shows no $want resource; refusing a UKI-only update"; exit 1; }
done
say "list $VER shows usr, usr-verity, usr-verity-sig"
# Slot labels straight from the on-disk GPT of the root device (lsblk and
# by-partlabel come from udev and can be stale or empty for loop partitions).
USRSRC=$(findmnt -n -o SOURCE /usr | grep "^/dev/" | head -1)  # /usr also shows the sysext overlay
ROOTDEV=/dev/$(lsblk -no PKNAME "$USRSRC" | head -1)
USRIDX=$(printf '%s' "$USRSRC" | grep -Eo '[0-9]+$')
python3 "$DIR/gpt-labels.py" "$ROOTDEV" > "$BAK/gpt-before.txt" || { say "cannot read GPT of $ROOTDEV"; exit 1; }
grep -qx "${USRIDX}	BengalOS-${PREV}" "$BAK/gpt-before.txt" || { say "running /usr is not on a BengalOS-${PREV} slot"; exit 1; }
say "gpt before: running /usr on p${USRIDX} BengalOS-${PREV}"
say "systemd-sysupdate update"
if ! runlog "$SYSUPDATE" update; then
    say "systemd-sysupdate update failed"
    exit 1
fi

# New UKI is on the ESP, with a boot counter in the name, and the previous
# UKI bytes are unchanged.
new_uki=$(find "$ESP/EFI/Linux" -maxdepth 1 -type f -name "BengalOS_${VER}_*+*" | head -1 || true)
[ -n "$new_uki" ] || { say "new UKI with a boot counter is missing"; exit 1; }
now=$(sha256sum "$prev_uki" | awk '{print $1}')
was=$(cat "$BAK/prev-uki.sha256")
[ "$now" = "$was" ] || { say "previous UKI bytes changed"; exit 1; }
say "uki new=present previous=unchanged"

# Slot labels from the on-disk GPT. The running /usr slot and every
# BengalOS-${PREV}* entry must be byte-for-byte the same name as before.
python3 "$DIR/gpt-labels.py" "$ROOTDEV" > "$BAK/gpt-after.txt" || { say "cannot read GPT after update"; exit 1; }
for suf in "" -v -vs; do
    cut -f2 "$BAK/gpt-after.txt" | grep -qx "BengalOS-${VER}${suf}" || { say "usr slot label BengalOS-${VER}${suf} missing after update"; exit 1; }
done
grep -qx "${USRIDX}	BengalOS-${PREV}" "$BAK/gpt-after.txt" || { say "running /usr slot p${USRIDX} label changed"; exit 1; }
grep -P "\tBengalOS-${PREV}(-v|-vs)?\$" "$BAK/gpt-before.txt" > "$BAK/prev-before.txt" || true
grep -P "\tBengalOS-${PREV}(-v|-vs)?\$" "$BAK/gpt-after.txt" > "$BAK/prev-after.txt" || true
[ -s "$BAK/prev-before.txt" ] && cmp -s "$BAK/prev-before.txt" "$BAK/prev-after.txt" || { say "previous slot ${PREV} entries changed"; exit 1; }
say "gpt after: $(grep -E "BengalOS-${VER}(-v|-vs)?\$" "$BAK/gpt-after.txt" | tr '\t\n' ': ')"
say "slots new=present previous=present"

install -m 0444 "$DIR/waydroid/$WD" "/var/lib/extensions/.$WD.tmp"
mv -f "/var/lib/extensions/.$WD.tmp" "/var/lib/extensions/$WD"
cat >> "$BAK/rollback.sh" << EOF
# waydroid sysext placed by apply.sh (not by sysupdate)
rm -f "/var/lib/extensions/$WD"
echo ROLLBACK_WAYDROID_OK
EOF
say "waydroid sysext $VER placed (transfer stays masked)"

ext=0
for name in \
    fp5-modemmanager fp5-frunk-qs fp5-phoc fp5-phosh fp5-gnome-calls \
    fp5-waydroid-fix fp5-device fp5-ims-app fp5-qtee BengalOS-waydroid-sysext
do
    f=/var/lib/extensions/${name}_${VER}.raw
    if [ -f "$f" ]; then
        say "extension present $name"
    else
        say "extension missing $name"
        ext=1
    fi
done
[ "$ext" = 0 ] || exit 1

say "APPLY_OK $VER"
