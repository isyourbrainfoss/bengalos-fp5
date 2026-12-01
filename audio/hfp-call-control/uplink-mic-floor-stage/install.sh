#!/bin/sh
# FP5 HFP uplink mic floor (bengalos-fp5 fix/hfp-uplink-mic-floor).
# Run as fp5, no root/run0. Does not write under /var/lib/fp5-oot.
# Updates only the staged fp5_hfp_audio.py used by the already-installed
# speaker-floor / transport-retry drop-in. Restarts ONLY
# fp5-hfp-modem-bridge, and only when no call is active. Does not restart
# WirePlumber, PipeWire, bluetooth, ModemManager, callaudiod or IMS.
#   sh install.sh
# Undo: sh rollback.sh
set -eu
S=$(cd "$(dirname "$0")" && pwd)
STAGING=${FP5_STAGING:-$HOME/.local/share/fp5-hfp-staging-speaker-floor}
BKROOT=${FP5_BACKUP_ROOT:-$HOME/.local/state/fp5-hfp-uplink-mic-floor}
DROP_DIR=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/fp5-hfp-modem-bridge.service.d
DROP=$DROP_DIR/fp5-speaker-floor.conf
RUNTIME=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
# Installed transport-retry module this fix is written against.
EXPECT_BEFORE=3ffab64daba38c6f58add2bddc734df0eb455ac11ddaeea4a6cdabef9a7ce18a

[ "$(id -u)" != 0 ] || { echo "run as fp5, not root"; exit 1; }
[ "$(id -un)" = fp5 ] || [ -n "${FP5_ALLOW_OTHER_USER:-}" ] || { echo "run as fp5"; exit 1; }
cd "$S"
sha256sum -c SHA256SUMS
python3 -m py_compile fp5_hfp_audio.py
NEW_SHA=$(cut -d' ' -f1 SHA256SUMS)

# Refuse during a call (state file, oFono, or ModemManager Voice).
if [ -e "$RUNTIME/fp5-hfp-audio.json" ]; then
    echo "car audio is routed for a call right now: install after the call"; exit 1
fi
if busctl --system call org.ofono /imsd org.ofono.VoiceCallManager GetCalls 2>/dev/null | grep -qi voicecall; then
    echo "an IMS call is active: install after the call"; exit 1
fi
if busctl --system get-property org.freedesktop.ModemManager1 \
        /org/freedesktop/ModemManager1/Modem/0 \
        org.freedesktop.ModemManager1.Modem.Voice Calls 2>/dev/null | grep -q '/Call/'; then
    echo "a CS call is active: install after the call"; exit 1
fi

# The live module is the staged copy the drop-in already runs.
LIVE=$STAGING/fp5_hfp_audio.py
if [ ! -f "$LIVE" ]; then
    echo "no staged fp5_hfp_audio.py at $LIVE (transport-retry / speaker-floor not installed?)"; exit 1
fi
HAVE=$(sha256sum "$LIVE" | awk '{print $1}')
if [ "$HAVE" = "$NEW_SHA" ]; then
    echo "already installed: $LIVE $NEW_SHA"
    exit 0
fi
if [ "$HAVE" != "$EXPECT_BEFORE" ]; then
    echo "refusing: installed sha is $HAVE, expected $EXPECT_BEFORE (the 30 Nov transport-retry module). Not overwriting an unexpected file."
    exit 1
fi
echo "installed sha matches transport-retry ($EXPECT_BEFORE)"

ts=$(date +%Y%m%dT%H%M%S)
D=$BKROOT/backup-$ts
mkdir -p "$D" "$STAGING" "$DROP_DIR"
cp -a "$LIVE" "$D/fp5_hfp_audio.py"
if [ -x "$STAGING/fp5-hfp-modem-bridge" ]; then
    cp -a "$STAGING/fp5-hfp-modem-bridge" "$D/fp5-hfp-modem-bridge"
fi
if [ -f "$DROP" ]; then cp -a "$DROP" "$D/fp5-speaker-floor.conf"; fi
install -m 0755 "$S/rollback.sh" "$D/rollback.sh"
install -m 0755 "$S/rollback.sh" "$STAGING/rollback-uplink-mic-floor.sh"
(cd "$D" && sha256sum * > SHA256SUMS.before)
echo "$D" > "$S/last-backup"
echo "$D" > "$STAGING/last-backup-uplink-mic-floor"
echo "backup ($D):"
cat "$D/SHA256SUMS.before"

install -m 0644 "$S/fp5_hfp_audio.py" "$LIVE"
GOT=$(sha256sum "$LIVE" | awk '{print $1}')
if [ "$GOT" != "$NEW_SHA" ]; then
    echo "verify failed: $LIVE is $GOT, expected $NEW_SHA; restoring backup"
    cp -a "$D/fp5_hfp_audio.py" "$LIVE"
    exit 1
fi

if [ -z "${FP5_NO_RESTART:-}" ]; then
    systemctl --user daemon-reload
    systemctl --user restart fp5-hfp-modem-bridge
    sleep 3
    systemctl --user is-active fp5-hfp-modem-bridge
fi
echo "installed audio: $(sha256sum "$LIVE")"
echo "expected       : $NEW_SHA  fp5_hfp_audio.py"
echo "rollback: sh $S/rollback.sh"
