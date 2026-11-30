#!/bin/sh
# Install fp5-bt-resume-recovery under /etc (survives an A/B usr update).
# Run as root: run0 sh install.sh
#   run0 sh install.sh --dry-run   # print actions only
# Does not: systemd-sysext refresh, restart bluetooth.service, restart
# waydroid units, unbind hci_uart_qca, reboot, or start a recovery cycle.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin

HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
DRY=0
if [ "${1:-}" = --dry-run ]; then
	DRY=1
elif [ $# -ne 0 ]; then
	echo "usage: $0 [--dry-run]" >&2
	exit 2
fi

if [ "$(id -u)" -ne 0 ] && [ "$DRY" != 1 ]; then
	echo "fp5-bt-resume-recovery install: must run as root (run0 sh install.sh)" >&2
	exit 1
fi

SRC_SCRIPT=$HERE/fp5-bt-resume-recovery
SRC_HOOK=$HERE/fp5-bt-resume-recovery-sleep
SRC_UNIT=$HERE/fp5-bt-resume-recovery.service
SRC_WATCH=$HERE/fp5-bt-resume-recovery-watch.service
SRC_README=$HERE/README.md
SRC_ROLLBACK=$HERE/rollback.sh

for f in "$SRC_SCRIPT" "$SRC_HOOK" "$SRC_UNIT" "$SRC_WATCH" "$SRC_README" "$SRC_ROLLBACK"; do
	[ -f "$f" ] || { echo "missing $f" >&2; exit 1; }
done

DEST_DIR=/etc/fp5/bt-resume-recovery
DEST_SCRIPT=$DEST_DIR/fp5-bt-resume-recovery
DEST_README=$DEST_DIR/README.md
DEST_ROLLBACK=$DEST_DIR/rollback.sh
DEST_HOOK=/etc/systemd/system-sleep/fp5-bt-resume-recovery
DEST_UNIT=/etc/systemd/system/fp5-bt-resume-recovery.service
DEST_WATCH=/etc/systemd/system/fp5-bt-resume-recovery-watch.service
STAMP=$(date +%Y%m%d-%H%M%S)
BACKUP=/var/lib/fp5-backup/${STAMP}-bt-resume-recovery

log() { echo "fp5-bt-resume-recovery install: $*"; }

backup_if_exists() {
	_src=$1
	_rel=$2
	[ -e "$_src" ] || [ -L "$_src" ] || return 0
	if [ "$DRY" = 1 ]; then
		log "dry-run: would back up $_src -> $BACKUP/$_rel"
		return 0
	fi
	mkdir -p "$BACKUP/$(dirname "$_rel")"
	cp -a "$_src" "$BACKUP/$_rel"
	log "backed up $_src -> $BACKUP/$_rel"
}

install_file() {
	_src=$1
	_dest=$2
	_mode=$3
	if [ "$DRY" = 1 ]; then
		log "dry-run: would install $_src -> $_dest (mode $_mode)"
		return 0
	fi
	mkdir -p "$(dirname "$_dest")"
	install -m "$_mode" "$_src" "$_dest"
	log "installed $_dest"
}

if [ "$DRY" != 1 ]; then
	mkdir -p "$BACKUP" /var/lib/fp5-bt-resume-recovery
fi

backup_if_exists "$DEST_SCRIPT" etc-fp5-fp5-bt-resume-recovery
backup_if_exists "$DEST_README" etc-fp5-README.md
backup_if_exists "$DEST_ROLLBACK" etc-fp5-rollback.sh
backup_if_exists "$DEST_HOOK" etc-systemd-system-sleep-fp5-bt-resume-recovery
backup_if_exists "$DEST_UNIT" etc-systemd-system-fp5-bt-resume-recovery.service
backup_if_exists "$DEST_WATCH" etc-systemd-system-fp5-bt-resume-recovery-watch.service

install_file "$SRC_SCRIPT" "$DEST_SCRIPT" 755
install_file "$SRC_README" "$DEST_README" 644
install_file "$SRC_ROLLBACK" "$DEST_ROLLBACK" 755
install_file "$SRC_HOOK" "$DEST_HOOK" 755
install_file "$SRC_UNIT" "$DEST_UNIT" 644
install_file "$SRC_WATCH" "$DEST_WATCH" 644

if [ "$DRY" = 1 ]; then
	log "dry-run: would systemctl daemon-reload && enable --now fp5-bt-resume-recovery-watch.service"
	log "dry-run: would not start fp5-bt-resume-recovery.service (no recovery cycle at install)"
	log "dry-run: done"
	exit 0
fi

# Record the backup path so rollback can find it.
printf '%s\n' "$BACKUP" > /var/lib/fp5-bt-resume-recovery/last-backup
cp -a "$SRC_ROLLBACK" "$BACKUP/rollback.sh"
# Rewrite BACKUP= in the installed rollback copy if needed; rollback finds
# the last-backup file itself.

systemctl daemon-reload
systemctl enable --now fp5-bt-resume-recovery-watch.service
# Do not start the oneshot: that would begin a 20 s check now.

log "installed. backup $BACKUP"
log "watch is enabled. The oneshot runs after resume (or a kernel retry), not now."
log "rollback: run0 sh $DEST_ROLLBACK"
