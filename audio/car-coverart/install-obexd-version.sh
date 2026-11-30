#!/bin/sh
# Replace only the versioned coverart obexd (obexd-$VERSION_ID) used by
# the selector at /var/lib/fp5-oot/coverart/obexd. Keeps BIP cover art,
# OPP, FTP, MAP and the existing drop-ins. Does not touch bluetoothd,
# fp5-coverart-prepare, WirePlumber, PipeWire or bluetooth.service.
#
#   run0 sh install-obexd-version.sh
#   run0 sh install-obexd-version.sh --restart-obex
#
# --restart-obex restarts the user obex.service only when no Bluetooth
# device is connected and no call is active. Otherwise the file is
# staged and restart is skipped.
set -eu

RESTART=0
for a in "$@"; do
	if [ "$a" = "--restart-obex" ]; then
		RESTART=1
	fi
done

if [ "$(id -u)" != 0 ]; then
	echo "ABORT: run as root: run0 sh install-obexd-version.sh [--restart-obex]"
	exit 2
fi

HERE=$(CDPATH= cd "$(dirname "$0")" && pwd)
OOT=/var/lib/fp5-oot/coverart
USER_NAME=${FP5_USER:-fp5}
uid=$(id -u "$USER_NAME" 2>/dev/null || true)
STAMP=$(date +%Y%m%dT%H%M%S)
B=${FP5_OBEXD_BACKUP:-/var/lib/fp5-backup/${STAMP}-coverart-pbap}

VERSION_ID=${FP5_VERSION_ID:-}
if [ -z "$VERSION_ID" ]; then
	VERSION_ID=$(sed -n 's/^VERSION_ID=//p' /usr/lib/os-release | tr -d '"')
fi
if [ -z "$VERSION_ID" ]; then
	echo "ABORT: cannot read VERSION_ID"
	exit 2
fi

SRC=
for p in \
	"$HERE/obexd-$VERSION_ID" \
	"$HERE/obexd" \
	"$HERE/obexd-0.26.1127.2"
do
	if [ -f "$p" ]; then
		SRC=$p
		break
	fi
done
if [ -z "$SRC" ]; then
	echo "ABORT: no obexd binary next to this script"
	exit 2
fi

DEST="$OOT/obexd-$VERSION_ID"
RB_SH=
if [ -f "$HERE/rollback-obexd-version.sh" ]; then
	RB_SH="$HERE/rollback-obexd-version.sh"
fi

python3 - "$SRC" <<'PY'
import sys
b = open(sys.argv[1], "rb").read()
if b[:4] != b"\x7fELF" or b[18] != 183 or b[4] != 2:
    sys.exit("ABORT: %s is not an arm64 ELF" % sys.argv[1])
need = (b"AVRCP Cover Art server", b"fp5-coverart-prepare", b"mpris:artUrl",
        b"X-IRMC-CALL-DATETIME")
missing = [n.decode() for n in need if n not in b]
if missing:
    sys.exit("ABORT: obexd missing strings: %s" % ", ".join(missing))
print("elf: arm64 ok, cover-art and pbap-history strings present")
PY

# Redacted safety check: counts only, never addresses, names or numbers.
safety_py=$(mktemp)
cat > "$safety_py" << 'PY'
import subprocess, re, sys

def run(cmd):
    try:
        return subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL, timeout=8)
    except Exception:
        return None

connected = None
out = run(["bluetoothctl", "devices", "Connected"])
if out is not None:
    connected = len([ln for ln in out.splitlines() if ln.strip().startswith("Device ")])
else:
    # Unknown state must not look like "idle".
    connected = -1

calls = 0
mm = run(["busctl", "--system", "tree", "org.freedesktop.ModemManager1"])
if mm:
    calls = len(re.findall(r"/Call/\d+", mm))

print("bt_connected=%s" % connected)
print("mm_calls=%s" % calls)
if calls > 0:
    sys.exit(11)
if connected < 0:
    sys.exit(12)
if connected > 0:
    sys.exit(10)
sys.exit(0)
PY
set +e
python3 "$safety_py"
check_rc=$?
set -e
rm -f "$safety_py"

car_or_bt_connected=0
call_active=0
case "$check_rc" in
	0) echo "safety: no connected Bluetooth device, no active call" ;;
	10) echo "safety: a Bluetooth device is connected (address not printed)"
	    car_or_bt_connected=1 ;;
	11) echo "safety: a call is active (details not printed)"
	    call_active=1 ;;
	12) echo "safety: could not read Bluetooth connection state; will not restart"
	    car_or_bt_connected=1 ;;
	*) echo "safety: check failed (rc=$check_rc); will not restart"
	   car_or_bt_connected=1 ;;
esac

if [ ! -x "$OOT/obexd" ]; then
	echo "ABORT: selector $OOT/obexd is missing"
	exit 2
fi

mkdir -p "$B"
if [ -e "$DEST" ]; then
	cp -a "$DEST" "$B/obexd-$VERSION_ID.prev"
fi
{
	echo "version_id=$VERSION_ID"
	echo "src=$SRC"
	echo "dest=$DEST"
	echo "backup=$B"
	date -u +'when=%Y-%m-%dT%H:%M:%SZ'
	sha256sum "$SRC" "$OOT/obexd" 2>/dev/null || true
	if [ -e "$DEST" ]; then
		sha256sum "$DEST" || true
	fi
} > "$B/before.txt"

if [ -n "$RB_SH" ]; then
	cp -a "$RB_SH" "$B/rollback.sh"
	chmod 755 "$B/rollback.sh"
fi
cat > "$B/restore-obexd.sh" << EOS
#!/bin/sh
set -eu
if [ "\$(id -u)" != 0 ]; then
	echo "ABORT: run as root: run0 sh \$0"
	exit 2
fi
PREV="$B/obexd-$VERSION_ID.prev"
DEST="$DEST"
if [ ! -f "\$PREV" ]; then
	echo "ABORT: no previous binary at \$PREV"
	exit 2
fi
install -m 755 "\$PREV" "\$DEST"
echo "restored"
sha256sum "\$DEST"
EOS
chmod 755 "$B/restore-obexd.sh"

install -m 755 "$SRC" "$DEST"
{
	echo "installed $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	sha256sum "$DEST" "$OOT/obexd" "$OOT/bluetoothd" "$OOT/fp5-coverart-prepare"
} | tee "$B/installed.sha256"

echo "staged $DEST"
echo "backup $B"
echo "rollback: run0 sh $B/rollback.sh --apply"
echo "          (or run0 sh $B/restore-obexd.sh)"

user_ctl() {
	env XDG_RUNTIME_DIR=/run/user/$uid \
		DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus \
		runuser -u "$USER_NAME" -- systemctl --user "$@"
}

if [ "$RESTART" != 1 ]; then
	echo "NOT restarted (no --restart-obex). The running obexd is still the previous binary."
	exit 0
fi

if [ "$car_or_bt_connected" = 1 ] || [ "$call_active" = 1 ]; then
	echo "STAGED only: not restarting obex.service (Bluetooth connected, a call is active, or state unknown)."
	echo "When the car is disconnected and no call is in progress:"
	echo "  systemctl --user restart obex.service"
	exit 0
fi

if [ -z "$uid" ] || [ ! -d "/run/user/$uid" ]; then
	echo "STAGED only: no session for $USER_NAME; cannot restart user obex."
	exit 0
fi

echo "Restarting user obex.service (bluetoothd / WirePlumber / PipeWire are not touched)."
user_ctl daemon-reload || true
user_ctl restart obex.service
sleep 1
pid=$(user_ctl show -p MainPID --value obex.service 2>/dev/null || true)
running=$(readlink "/proc/${pid:-0}/exe" 2>/dev/null || echo unknown)
echo "obex MainPID=$pid"
case "$running" in
	"$DEST") echo "new obexd is running" ;;
	"$OOT/obexd")
		# /proc/exe should already be the exec'd versioned binary.
		echo "note: /proc/exe is the selector"
		;;
	*)
		echo "note: exe path unexpected (not printed)"
		;;
esac
if tr '\0' ' ' < "/proc/${pid:-0}/cmdline" 2>/dev/null | grep -q "obexd-$VERSION_ID"; then
	echo "cmdline: versioned obexd-$VERSION_ID"
else
	echo "WARN: running cmdline does not name obexd-$VERSION_ID"
fi
