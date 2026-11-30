#!/bin/sh
# Undo the HFP transport-retry install: restore the previous staged
# fp5_hfp_audio.py (and the staged bridge copy if it was backed up).
# Leaves /var/lib/fp5-oot untouched. Restarts only fp5-hfp-modem-bridge.
# Usage: sh rollback.sh [backup-dir]
set -eu
S=$(cd "$(dirname "$0")" && pwd)
STAGING=${FP5_STAGING:-$HOME/.local/share/fp5-hfp-staging-speaker-floor}
D=${1:-}
if [ -z "$D" ]; then
    if [ -f "$S/last-backup" ]; then D=$(cat "$S/last-backup")
    elif [ -f "$STAGING/last-backup-transport-retry" ]; then D=$(cat "$STAGING/last-backup-transport-retry")
    fi
fi
[ -n "$D" ] && [ -d "$D" ] || { echo "no backup dir (pass it as the first argument)"; exit 1; }
[ -f "$D/SHA256SUMS.before" ] && (cd "$D" && sha256sum -c SHA256SUMS.before)

if [ -f "$D/fp5_hfp_audio.py" ]; then
    cp -a "$D/fp5_hfp_audio.py" "$STAGING/fp5_hfp_audio.py"
fi
if [ -f "$D/fp5-hfp-modem-bridge" ]; then
    cp -a "$D/fp5-hfp-modem-bridge" "$STAGING/fp5-hfp-modem-bridge"
fi

if [ -z "${FP5_NO_RESTART:-}" ]; then
    systemctl --user daemon-reload
    systemctl --user restart fp5-hfp-modem-bridge
    sleep 3
    systemctl --user is-active fp5-hfp-modem-bridge
    exe=$(systemctl --user show -p ExecStart --value fp5-hfp-modem-bridge | awk '{print $1}')
    echo "ExecStart is now $exe"
fi
echo "oot files were never changed. Restored staged audio from $D"
