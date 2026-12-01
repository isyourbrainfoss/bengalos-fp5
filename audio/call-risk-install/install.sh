#!/bin/sh
# FP5 call-risk hardening (bengalos-fp5 fix/call-risk-hardening, 2026-12-01).
# One script, two parts:
#   as fp5:              sh install.sh            user files (files.tsv), units, bridge restart
#   as root (fp5ops):    run0 --no-ask-password sh install.sh spa /path/libspa-bluez5.so.chld
#                        patched libspa-bluez5 with 0003 (AT+CHLD=0), atomic rename
# Never restarts WirePlumber, PipeWire, bluetooth, ModemManager or IMS; no
# reboot. Restarts ONLY fp5-hfp-modem-bridge, and only with no call.
# Every file it writes is backed up first; rollback.sh undoes both parts.
set -eu
S=$(cd "$(dirname "$0")" && pwd)
A=$(cd "$S/.." && pwd)
TS=$(date +%Y%m%dT%H%M%S)
SPA_SHA=5a889baf795b1493cfacf54cacb151222306d5069a156ee85eed638223c9dd71
STOCK_SHA=fb77317b6a8e4d54185ee597c3e7c823fb48d8bddba3d3c1d413f017c3a62690

call_active() {  # 0 = a call is up (or routed); never prints numbers
    R=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}
    [ -e "$R/fp5-hfp-audio.json" ] && return 0
    busctl --system call org.ofono /imsd org.ofono.VoiceCallManager GetCalls 2>/dev/null | grep -qi voicecall && return 0
    busctl --system get-property org.freedesktop.ModemManager1 /org/freedesktop/ModemManager1/Modem/0 \
        org.freedesktop.ModemManager1.Modem.Voice Calls 2>/dev/null | grep -q '/Call/' && return 0
    return 1
}

spa() {
    [ "$(id -u)" = 0 ] || { echo "spa part needs root (fp5ops: run0 --no-ask-password sh $0 spa FILE)"; exit 1; }
    NEW=$1
    OOT=/var/lib/fp5-oot/spa-hfp
    DIR=$OOT/spa-0.2/bluez5
    PLUGIN=$DIR/libspa-bluez5.so
    [ "$(sha256sum "$NEW" | cut -d' ' -f1)" = "$SPA_SHA" ] || { echo "new plugin hash mismatch"; exit 1; }
    SYS=$(cat "$OOT/sysdir")
    [ "$(sha256sum "$SYS/bluez5/libspa-bluez5.so" | cut -d' ' -f1)" = "$STOCK_SHA" ] || { echo "system plugin is not 1.6.11-2 stock: refusing"; exit 1; }
    grep -q "$STOCK_SHA" "$OOT/stock.sha256" || { echo "stock.sha256 does not match: refusing"; exit 1; }
    B=/var/lib/fp5-backup/spa-hfp-chld-$TS
    mkdir -p "$B"
    cp -a "$PLUGIN" "$B/libspa-bluez5.so"
    cp -a "$OOT/stock.sha256" "$B/stock.sha256"
    cp "$S/rollback.sh" "$B/rollback.sh"
    (cd "$B" && sha256sum libspa-bluez5.so stock.sha256 > SHA256SUMS)
    # atomic: WirePlumber keeps its mapping of the old inode until it restarts
    cp "$NEW" "$DIR/.libspa-bluez5.so.new"
    chown root:root "$DIR/.libspa-bluez5.so.new"; chmod 0644 "$DIR/.libspa-bluez5.so.new"
    sync "$DIR/.libspa-bluez5.so.new" 2>/dev/null || sync
    mv -f "$DIR/.libspa-bluez5.so.new" "$PLUGIN"
    echo "spa overlay: $(sha256sum "$PLUGIN" | cut -c1-16)… (live at the next WirePlumber start = reboot)"
    echo "backup: $B   rollback: run0 --no-ask-password sh $B/rollback.sh spa $B"
}

user() {
    [ "$(id -u)" != 0 ] || { echo "user part: run as fp5"; exit 1; }
    B=$HOME/.local/state/fp5-call-risk/backup-$TS
    mkdir -p "$B/files"
    : > "$B/manifest.tsv"
    # 1. verify sources
    python3 -m py_compile "$A/hfp-call-control/fp5_hfp_audio.py" "$A/hfp-call-control/fp5-hfp-modem-bridge" \
        "$A/car-buttons/fp5-car-mpris-guard" "$A/call-health/fp5-call-health" "$A/call-health/fp5-quiet-hours-apply"
    rm -rf "$A/hfp-call-control/__pycache__" "$A/car-buttons/__pycache__" "$A/call-health/__pycache__"
    # 2. back up every destination (restore) or note it as new (remove)
    grep -v '^#' "$S/files.tsv" | while IFS="$(printf '\t')" read -r src dest mode note; do
        [ -n "$src" ] || continue
        d=$(echo "$dest" | sed "s|^~|$HOME|")
        key=$(echo "$d" | sed "s|^$HOME/||; s|/|__|g")
        if [ -e "$d" ]; then cp -a "$d" "$B/files/$key"; printf 'restore\t%s\t%s\n' "$d" "$key" >> "$B/manifest.tsv"
        else printf 'remove\t%s\t-\n' "$d" >> "$B/manifest.tsv"; fi
    done
    for u in fp5-call-health.timer fp5-resume-check.service fp5-quiet-hours-login.service; do
        printf 'unit\t%s\t%s\n' "$u" "$(systemctl --user is-enabled "$u" 2>/dev/null || echo absent)" >> "$B/manifest.tsv"
    done
    cp "$S/rollback.sh" "$B/rollback.sh"
    (cd "$B/files" && sha256sum * > ../SHA256SUMS.before 2>/dev/null || true)
    echo "$B" > "$HOME/.local/state/fp5-call-risk/last-backup"
    echo "backup: $B ($(wc -l < "$B/manifest.tsv") entries)"
    # 3. install (atomic per file: temp in the same dir + rename)
    grep -v '^#' "$S/files.tsv" | while IFS="$(printf '\t')" read -r src dest mode note; do
        [ -n "$src" ] || continue
        d=$(echo "$dest" | sed "s|^~|$HOME|")
        mkdir -p "$(dirname "$d")"
        cp "$A/$src" "$d.fp5new.$$"; chmod "$mode" "$d.fp5new.$$"; mv -f "$d.fp5new.$$" "$d"
    done
    # 4. units (no restart of anything running except the bridge below)
    systemctl --user daemon-reload
    systemctl --user enable fp5-call-health.timer fp5-resume-check.service fp5-quiet-hours-login.service
    systemctl --user start fp5-call-health.timer fp5-resume-check.service
    systemctl --user start fp5-quiet-hours-login.service || true
    # 5. bridge: restart only with no call
    if call_active; then
        echo "BRIDGE NOT RESTARTED: a call is active. After the call: systemctl --user restart fp5-hfp-modem-bridge"
    else
        systemctl --user restart fp5-hfp-modem-bridge.service
        sleep 3
        echo "bridge: $(systemctl --user is-active fp5-hfp-modem-bridge.service)"
    fi
    systemctl --user start fp5-call-health.service || true
    echo "rollback: sh $B/rollback.sh"
}

case "${1:-user}" in
    spa) shift; spa "$@" ;;
    user) user ;;
    *) echo "usage: $0 [user] | spa FILE"; exit 2 ;;
esac
