#!/bin/sh
# Undo install.sh (call-risk hardening, 2026-12-01).
#   as fp5:   sh rollback.sh [BACKUP_DIR]       (default: last user backup)
#   as root:  run0 --no-ask-password sh rollback.sh spa BACKUP_DIR
# Restarts only fp5-hfp-modem-bridge (no call). Nothing else is restarted.
set -eu
call_active() {
    R=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
    [ -e "$R/fp5-hfp-audio.json" ] && return 0
    busctl --system call org.ofono /imsd org.ofono.VoiceCallManager GetCalls 2>/dev/null | grep -qi voicecall && return 0
    busctl --system get-property org.freedesktop.ModemManager1 /org/freedesktop/ModemManager1/Modem/0 \
        org.freedesktop.ModemManager1.Modem.Voice Calls 2>/dev/null | grep -q '/Call/' && return 0
    return 1
}
if [ "${1:-}" = spa ]; then
    [ "$(id -u)" = 0 ] || { echo "needs root"; exit 1; }
    B=$2
    DIR=/var/lib/fp5-oot/spa-hfp/spa-0.2/bluez5
    (cd "$B" && sha256sum -c SHA256SUMS)
    cp "$B/libspa-bluez5.so" "$DIR/.libspa-bluez5.so.old"
    chown root:root "$DIR/.libspa-bluez5.so.old"; chmod 0644 "$DIR/.libspa-bluez5.so.old"
    mv -f "$DIR/.libspa-bluez5.so.old" "$DIR/libspa-bluez5.so"
    cp "$B/stock.sha256" /var/lib/fp5-oot/spa-hfp/stock.sha256
    echo "spa overlay restored: $(sha256sum "$DIR/libspa-bluez5.so" | cut -c1-16)… (live at the next WirePlumber start)"
    exit 0
fi
[ "$(id -u)" != 0 ] || { echo "run as fp5"; exit 1; }
B=${1:-$(cat "$HOME/.local/state/fp5-call-risk/last-backup")}
[ -f "$B/manifest.tsv" ] || { echo "no manifest in $B"; exit 1; }
# units first (while their files still exist), then files
while IFS="$(printf '\t')" read -r act a b; do
    if [ "$act" = unit ] && { [ "$b" = absent ] || [ "$b" = disabled ]; }; then
        systemctl --user disable --now "$a" 2>/dev/null || true
    fi
done < "$B/manifest.tsv"
while IFS="$(printf '\t')" read -r act a b; do
    case "$act" in
        restore) mkdir -p "$(dirname "$a")"; cp -a "$B/files/$b" "$a.fp5old.$$"; mv -f "$a.fp5old.$$" "$a" ;;
        remove) rm -f "$a"; rmdir "$(dirname "$a")" 2>/dev/null || true ;;
    esac
done < "$B/manifest.tsv"
systemctl --user daemon-reload
if call_active; then
    echo "BRIDGE NOT RESTARTED: a call is active. After the call: systemctl --user restart fp5-hfp-modem-bridge"
else
    systemctl --user restart fp5-hfp-modem-bridge.service; sleep 3
    echo "bridge: $(systemctl --user is-active fp5-hfp-modem-bridge.service)"
fi
echo "restored from $B. WirePlumber hook/mpris-guard: the old state applies at the next reboot (nothing else restarted)."
