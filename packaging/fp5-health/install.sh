#!/bin/sh
# Install fp5-health into this user's ~/.local and ~/.config. No root, no run0.
#
# Copies the script, the user units, and the carried-fixes checker into the
# user account. Previous files are saved under
# ~/.local/state/fp5-health/backup-<timestamp>/.
#
# Enables fp5-health.timer only. It does not start fp5-health.service by
# name, and it does not restart WirePlumber, PipeWire, or any other unit.
#
# If this user manager has already been up for 3 minutes, systemd treats
# OnStartupSec=3min as elapsed. `enable --now` then runs the check once
# during install, and a failure can notify. That is the timer elapsing, not
# a second service this script starts. To install without that run:
#   systemctl --user enable fp5-health.timer
# and leave --now off until the next login.
set -eu

if [ "$(id -u)" -eq 0 ]; then
  echo "fp5-health install is user-only; refusing root" >&2
  exit 2
fi

HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
REPO=$(CDPATH= cd -- "$HERE/../.." && pwd)
: "${HOME:?HOME is not set}"
SC=${FP5_HEALTH_SYSTEMCTL:-systemctl}
STATE=${FP5_HEALTH_STATE_DIR:-$HOME/.local/state/fp5-health}
STAMP=$(date +%Y%m%dT%H%M%S)
BACK=$STATE/backup-$STAMP
n=0
while [ -e "$BACK" ]; do
  n=$((n + 1))
  BACK=$STATE/backup-${STAMP}-$n
done
mkdir -p "$BACK/prev" "$HOME/.local/bin" "$HOME/.config/systemd/user" "$HOME/.local/share/fp5-health"
: > "$BACK/manifest.tsv"

install_one() {
  src=$1
  dest=$2
  rel=${dest#"$HOME"/}
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    mkdir -p "$BACK/prev/$(dirname "$rel")"
    cp -a "$dest" "$BACK/prev/$rel"
    printf '%s\trestore\t%s\n' "$dest" "$rel" >> "$BACK/manifest.tsv"
  else
    printf '%s\tremove\t%s\n' "$dest" "$rel" >> "$BACK/manifest.tsv"
  fi
  cp -a "$src" "$dest"
}

install_one "$HERE/fp5-health" "$HOME/.local/bin/fp5-health"
chmod 755 "$HOME/.local/bin/fp5-health"
install_one "$HERE/fp5-health.service" "$HOME/.config/systemd/user/fp5-health.service"
install_one "$HERE/fp5-health.timer" "$HOME/.config/systemd/user/fp5-health.timer"
install_one "$REPO/feed/carried-fixes/check_carried_fixes.py" "$HOME/.local/share/fp5-health/check_carried_fixes.py"
install_one "$REPO/feed/carried-fixes/manifest.yaml" "$HOME/.local/share/fp5-health/manifest.yaml"
cp "$HERE/rollback.sh" "$BACK/rollback.sh"
chmod 755 "$BACK/rollback.sh"
printf '%s\n' "$BACK" > "$BACK/this-backup"

"$SC" --user daemon-reload
"$SC" --user enable --now fp5-health.timer
echo "installed fp5-health; timer enabled; backup $BACK"
echo "install does not start fp5-health.service itself"
