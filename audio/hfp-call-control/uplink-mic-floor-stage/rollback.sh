#!/bin/sh
# Undo uplink-mic-floor install.sh: restore the previous staged
# fp5_hfp_audio.py. Leaves /var/lib/fp5-oot untouched. Restarts only
# fp5-hfp-modem-bridge, and only when no call is active.
# Usage: sh rollback.sh [backup-dir]
set -eu
S=$(cd "$(dirname "$0")" && pwd)
STAGING=${FP5_STAGING:-$HOME/.local/share/fp5-hfp-staging-speaker-floor}
RUNTIME=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
D=${1:-}
if [ -z "$D" ]; then
    if [ -f "$S/last-backup" ]; then D=$(cat "$S/last-backup")
    elif [ -f "$STAGING/last-backup-uplink-mic-floor" ]; then D=$(cat "$STAGING/last-backup-uplink-mic-floor")
    fi
fi
[ -n "$D" ] && [ -d "$D" ] || { echo "no backup dir (pass it as the first argument)"; exit 1; }
[ -f "$D/SHA256SUMS.before" ] && (cd "$D" && sha256sum -c SHA256SUMS.before)
[ -f "$D/fp5_hfp_audio.py" ] || { echo "backup has no fp5_hfp_audio.py"; exit 1; }

if [ -e "$RUNTIME/fp5-hfp-audio.json" ]; then
    echo "car audio is routed for a call right now: rollback after the call"; exit 1
fi
if busctl --system call org.ofono /imsd org.ofono.VoiceCallManager GetCalls 2>/dev/null | grep -qi voicecall; then
    echo "an IMS call is active: rollback after the call"; exit 1
fi

cp -a "$D/fp5_hfp_audio.py" "$STAGING/fp5_hfp_audio.py"
if [ -f "$D/fp5-hfp-modem-bridge" ]; then
    cp -a "$D/fp5-hfp-modem-bridge" "$STAGING/fp5-hfp-modem-bridge"
fi
echo "restored audio: $(sha256sum "$STAGING/fp5_hfp_audio.py")"

if [ -z "${FP5_NO_RESTART:-}" ]; then
    systemctl --user daemon-reload
    systemctl --user restart fp5-hfp-modem-bridge
    sleep 3
    systemctl --user is-active fp5-hfp-modem-bridge
    exe=$(systemctl --user show -p ExecStart --value fp5-hfp-modem-bridge | awk '{print $1}')
    echo "ExecStart is now $exe"
fi
echo "oot files were never changed. Restored staged audio from $D"
