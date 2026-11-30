#!/bin/sh
# Rollback for install-obexd-version.sh. Restores the previous
# obexd-$VERSION_ID next to the selector. Does not touch bluetoothd,
# drop-ins, WirePlumber, PipeWire or bluetooth.service.
#
# If this file lives in a backup directory produced by the installer,
# it restores that directory's obexd-*.prev. Otherwise pass
# FP5_OBEXD_BACKUP=/var/lib/fp5-backup/<stamp>-coverart-pbap.
#
#   run0 sh rollback-obexd-version.sh
#   run0 sh rollback-obexd-version.sh --apply
#   run0 sh rollback-obexd-version.sh --apply --restart-obex
set -eu

APPLY=0
RESTART=0
for a in "$@"; do
	case "$a" in
	--apply) APPLY=1 ;;
	--restart-obex) RESTART=1 ;;
	esac
done

HERE=$(CDPATH= cd "$(dirname "$0")" && pwd)
OOT=/var/lib/fp5-oot/coverart
USER_NAME=${FP5_USER:-fp5}
uid=$(id -u "$USER_NAME" 2>/dev/null || true)
VERSION_ID=${FP5_VERSION_ID:-}
if [ -z "$VERSION_ID" ]; then
	VERSION_ID=$(sed -n 's/^VERSION_ID=//p' /usr/lib/os-release | tr -d '"')
fi
B=${FP5_OBEXD_BACKUP:-}
if [ -z "$B" ]; then
	if [ -f "$HERE/obexd-${VERSION_ID}.prev" ]; then
		B=$HERE
	fi
fi
PREV=
if [ -n "$B" ] && [ -f "$B/obexd-${VERSION_ID}.prev" ]; then
	PREV="$B/obexd-${VERSION_ID}.prev"
fi
DEST="$OOT/obexd-$VERSION_ID"

echo "fp5-coverart-pbap rollback"
echo "  restore $PREV"
echo "  to      $DEST"
if [ "$APPLY" != 1 ]; then
	echo "Dry run. Nothing changed. Re-run with --apply to restore the previous obexd."
	echo "Add --restart-obex only when no Bluetooth device is connected and no call is active."
	exit 0
fi

if [ "$(id -u)" != 0 ]; then
	echo "ABORT: run as root: run0 sh $0 --apply"
	exit 2
fi
if [ -z "$PREV" ] || [ ! -f "$PREV" ]; then
	echo "ABORT: no previous binary found"
	exit 2
fi

install -m 755 "$PREV" "$DEST"
echo "restored $DEST"
sha256sum "$DEST"

if [ "$RESTART" != 1 ]; then
	echo "NOT restarted. The running process is unchanged until user obex.service is restarted."
	exit 0
fi

# Same conservative check as the installer (counts only).
set +e
python3 - << 'PY'
import subprocess, re, sys

def run(cmd):
    try:
        return subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL, timeout=8)
    except Exception:
        return None

out = run(["bluetoothctl", "devices", "Connected"])
connected = -1 if out is None else len([ln for ln in out.splitlines() if ln.strip().startswith("Device ")])
mm = run(["busctl", "--system", "tree", "org.freedesktop.ModemManager1"]) or ""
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
check_rc=$?
set -e
if [ "$check_rc" != 0 ]; then
	echo "STAGED only: not restarting obex.service (Bluetooth connected, a call is active, or state unknown)."
	exit 0
fi
if [ -z "$uid" ] || [ ! -d "/run/user/$uid" ]; then
	echo "STAGED only: no session for $USER_NAME; cannot restart user obex."
	exit 0
fi
echo "Restarting user obex.service (bluetoothd / WirePlumber / PipeWire are not touched)."
env XDG_RUNTIME_DIR=/run/user/$uid \
	DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$uid/bus \
	runuser -u "$USER_NAME" -- systemctl --user restart obex.service
echo "rollback applied and obex restarted"
