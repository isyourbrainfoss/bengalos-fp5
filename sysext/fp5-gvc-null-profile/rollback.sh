#!/bin/sh
# Roll back the gvc NULL-active-profile sysexts. Run as user fp5.
#   sh rollback.sh [--dry-run] [backup-dir]
# Restores the previous fp5-phosh_0.26.1205.1.raw from the backup and
# removes fp5-gsd-media-keys_0.26.1205.1.raw if it was created by install.sh.
# No live refresh; reboot separately: run0 systemctl reboot
set -eu
dry=0; bk=
for a in "$@"; do
  case "$a" in --dry-run) dry=1 ;; *) bk=$a ;; esac
done
[ "$(id -un)" = fp5 ] || { echo "run as user fp5" >&2; exit 1; }
if [ -z "$bk" ]; then
  bk=$(run0 sh -c 'ls -1d /var/lib/fp5-backup/gvc-null-profile-* 2>/dev/null | tail -n1' || true)
fi
[ -n "$bk" ] || { echo "no backup dir found" >&2; exit 1; }
echo "backup: $bk"
run0 cat "$bk/manifest"
if [ "$dry" -eq 1 ]; then echo "dry-run: would restore/remove per manifest; no refresh"; exit 0; fi
run0 sh -c '
set -eu
bk=$1
while read -r action f; do
  case "$action" in
    replaced) cp -p "$bk/$f" "/var/lib/extensions/$f" ;;
    created)  rm -f "/var/lib/extensions/$f" ;;
  esac
done < "$bk/manifest"
sync
' sh "$bk"
echo "Rolled back. Not refreshed. Reboot to activate: run0 systemctl reboot"
