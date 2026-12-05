#!/bin/sh
# Incremental update of the modem PS watchdog only (binary + unit).
# Does not touch the NetworkManager dispatcher, ModemManager, NetworkManager,
# fp5-ims, mobile data, crash/APSS watchdogs, or fp5-periodic-wake.
# ONE root step: run0 sh update-watchdog.sh --apply
# Without --apply: verifies the bundle and prints what would change.
# Rollback restores the previous binary and unit and restarts the service
# (it stays enabled). No MM/NM/fp5-ims restart.
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
APPLY=0; [ "${1:-}" = "--apply" ] && APPLY=1
WDDIR=/var/lib/fp5-oot/modem-watchdog
WD=$WDDIR/fp5-modem-ps-watchdog
UNIT=/etc/systemd/system/fp5-modem-ps-watchdog.service
TS=$(date +%Y%m%dT%H%M%S)
B=/var/lib/fp5-backup/20261205-modem-2g-nudge

echo "== verify bundle"
(cd "$HERE" && sha256sum -c SHA256SUMS)
python3 -c "import sys; compile(open(sys.argv[1]).read(), sys.argv[1], 'exec')" "$HERE/fp5-modem-ps-watchdog"
grep -q 'log_rat_if_changed' "$HERE/fp5-modem-ps-watchdog" || { echo "bundle watchdog has no RAT log"; exit 1; }
grep -q 'class Nudger' "$HERE/fp5-modem-ps-watchdog" || { echo "bundle watchdog has no 2G+hotspot nudge"; exit 1; }
grep -q '^Documentation=https://github.com/isyourbrainfoss/bengalos-fp5$' "$HERE/fp5-modem-ps-watchdog.service" \
  || { echo "bundle unit Documentation= is not a single URL"; exit 1; }
echo "bundle ok"
if [ "$APPLY" != 1 ]; then
  echo "== dry run (no changes). Would:"
  echo "  back up $WD and $UNIT to $B/$TS/"
  echo "  install watchdog -> $WD, unit -> $UNIT, daemon-reload, restart service only"
  exit 0
fi
[ "$(id -u)" = 0 ] || { echo "run as root: run0 sh $0 --apply"; exit 1; }
[ -e "$WD" ] || { echo "missing current watchdog $WD (this is an update, not a first install)"; exit 1; }
[ -e "$UNIT" ] || { echo "missing current unit $UNIT"; exit 1; }

echo "== backup -> $B/$TS"
mkdir -p "$B/$TS"; chmod 700 "$B" "$B/$TS"
cp -a "$WD" "$B/$TS/fp5-modem-ps-watchdog.before"
cp -a "$UNIT" "$B/$TS/fp5-modem-ps-watchdog.service.before"
(cd "$B/$TS" && sha256sum * > SHA256SUMS.before)
cat > "$B/$TS/rollback.sh" <<RB
#!/bin/sh
# Roll back the 5 Dec 2026 2G+hotspot nudge watchdog update ($TS). Run as root.
# Restores the previous binary and unit and restarts only this service.
set -eu
install -m 0755 "$B/$TS/fp5-modem-ps-watchdog.before" "$WD"
install -m 0644 "$B/$TS/fp5-modem-ps-watchdog.service.before" "$UNIT"
systemctl daemon-reload
systemctl restart fp5-modem-ps-watchdog.service
sleep 2
systemctl is-active fp5-modem-ps-watchdog.service
echo rolled back
RB
chmod 700 "$B/$TS/rollback.sh"

echo "== install watchdog (binary + unit only)"
install -o root -g root -m 0755 "$HERE/fp5-modem-ps-watchdog" "$WD"
install -o root -g root -m 0644 "$HERE/fp5-modem-ps-watchdog.service" "$UNIT"
systemctl daemon-reload
systemctl restart fp5-modem-ps-watchdog.service
sleep 3
echo "== verify"
systemctl is-active fp5-modem-ps-watchdog.service
sha256sum "$WD" "$UNIT" | tee "$B/$TS/installed.sha256"
journalctl -u fp5-modem-ps-watchdog.service -n 15 --no-pager -o short-iso
echo "backup: $B/$TS"
echo "rollback: run0 sh $B/$TS/rollback.sh"
