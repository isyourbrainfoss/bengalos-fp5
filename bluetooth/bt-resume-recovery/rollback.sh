#!/bin/sh
# Remove fp5-bt-resume-recovery units and files, restoring any pre-install
# backups. Run as root: run0 sh /etc/fp5/bt-resume-recovery/rollback.sh
# Does not restart bluetooth.service or waydroid units, does not unbind
# hci_uart_qca, does not reboot, and does not systemd-sysext refresh.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin

if [ "$(id -u)" -ne 0 ]; then
	echo "fp5-bt-resume-recovery rollback: must run as root (run0 sh rollback.sh)" >&2
	exit 1
fi

DEST_DIR=/etc/fp5/bt-resume-recovery
DEST_SCRIPT=$DEST_DIR/fp5-bt-resume-recovery
DEST_README=$DEST_DIR/README.md
DEST_ROLLBACK=$DEST_DIR/rollback.sh
DEST_HOOK=/etc/systemd/system-sleep/fp5-bt-resume-recovery
DEST_UNIT=/etc/systemd/system/fp5-bt-resume-recovery.service
DEST_WATCH=/etc/systemd/system/fp5-bt-resume-recovery-watch.service
STATE=/var/lib/fp5-bt-resume-recovery
BACKUP=
if [ -f "$STATE/last-backup" ]; then
	BACKUP=$(cat "$STATE/last-backup")
fi

log() { echo "fp5-bt-resume-recovery rollback: $*"; }

restore() {
	_dest=$1
	_rel=$2
	if [ -n "$BACKUP" ] && [ -e "$BACKUP/$_rel" ]; then
		mkdir -p "$(dirname "$_dest")"
		cp -a "$BACKUP/$_rel" "$_dest"
		log "restored $_dest from $BACKUP/$_rel"
		return 0
	fi
	if [ -e "$_dest" ] || [ -L "$_dest" ]; then
		rm -f "$_dest"
		log "removed $_dest"
	fi
}

systemctl stop fp5-bt-resume-recovery.service 2>/dev/null || true
systemctl stop fp5-bt-resume-recovery-watch.service 2>/dev/null || true
systemctl disable fp5-bt-resume-recovery-watch.service 2>/dev/null || true

restore "$DEST_HOOK" etc-systemd-system-sleep-fp5-bt-resume-recovery
restore "$DEST_UNIT" etc-systemd-system-fp5-bt-resume-recovery.service
restore "$DEST_WATCH" etc-systemd-system-fp5-bt-resume-recovery-watch.service
restore "$DEST_SCRIPT" etc-fp5-fp5-bt-resume-recovery
restore "$DEST_README" etc-fp5-README.md
# Remove our rollback last, after restoring a previous one if any.
if [ -n "$BACKUP" ] && [ -e "$BACKUP/etc-fp5-rollback.sh" ]; then
	cp -a "$BACKUP/etc-fp5-rollback.sh" "$DEST_ROLLBACK"
	log "restored $DEST_ROLLBACK"
else
	rm -f "$DEST_ROLLBACK"
	log "removed $DEST_ROLLBACK"
fi
rmdir "$DEST_DIR" 2>/dev/null || true

systemctl daemon-reload
systemctl reset-failed fp5-bt-resume-recovery.service 2>/dev/null || true
systemctl reset-failed fp5-bt-resume-recovery-watch.service 2>/dev/null || true

log "removed. bluetooth.service and waydroid units were not restarted."
log "state left in $STATE (last-cycle / last-notify / last-backup); delete that directory by hand if you want a clean slate."
