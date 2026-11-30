#!/bin/sh
# Undo a user-level fp5-health install.
#
# Disables and stops fp5-health.timer and fp5-health.service only, restores
# files from a backup (or removes the paths this package installed), then
# reloads the user manager. Does not touch any other unit.
#
#   rollback.sh                  newest ~/.local/state/fp5-health/backup-*
#   rollback.sh BACKUP_DIR       that backup
#   rollback.sh --backup DIR     same
# A copy written into the backup directory restores that backup.
set -eu

if [ "$(id -u)" -eq 0 ]; then
  echo "fp5-health rollback is user-only; refusing root" >&2
  exit 2
fi

: "${HOME:?HOME is not set}"
SC=${FP5_HEALTH_SYSTEMCTL:-systemctl}
STATE=${FP5_HEALTH_STATE_DIR:-$HOME/.local/state/fp5-health}

"$SC" --user disable --now fp5-health.timer || true
"$SC" --user stop fp5-health.service || true

BACK=
if [ "${1:-}" = "--backup" ]; then
  BACK=${2:?backup directory}
elif [ -n "${1:-}" ]; then
  BACK=$1
else
  self=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
  if [ -f "$self/this-backup" ]; then
    BACK=$(cat "$self/this-backup")
  elif [ -d "$STATE" ]; then
    BACK=$(find "$STATE" -mindepth 1 -maxdepth 1 -type d -name 'backup-*' | sort | tail -1 || true)
  fi
fi

if [ -n "$BACK" ] && [ -f "$BACK/manifest.tsv" ]; then
  while IFS=$(printf '\t') read -r path action rel; do
    [ -n "${path:-}" ] || continue
    case "$action" in
      restore)
        mkdir -p "$(dirname "$path")"
        cp -a "$BACK/prev/$rel" "$path"
        ;;
      remove)
        rm -f "$path"
        ;;
      *)
        echo "bad manifest action $action" >&2
        exit 1
        ;;
    esac
  done < "$BACK/manifest.tsv"
else
  rm -f \
    "$HOME/.local/bin/fp5-health" \
    "$HOME/.config/systemd/user/fp5-health.service" \
    "$HOME/.config/systemd/user/fp5-health.timer" \
    "$HOME/.local/share/fp5-health/check_carried_fixes.py" \
    "$HOME/.local/share/fp5-health/manifest.yaml"
fi

"$SC" --user daemon-reload
echo "fp5-health rolled back"
