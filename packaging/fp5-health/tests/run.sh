#!/bin/sh
# fp5-health tests. A temp root only. No session bus, no phone, no real units.
set -eu
export PYTHONDONTWRITEBYTECODE=1

PKG=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
ROOT=$(CDPATH= cd -- "$PKG/../.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "TEST FAIL: $*" >&2; exit 1; }
say() { echo "ok: $*"; }

python3 - "$PKG/fp5-health" << 'PY' || fail "health script calls a forbidden tool"
import sys
text = open(sys.argv[1], encoding="utf-8").read()
body = text.split('"""', 2)[-1]
for bad in ("run0", "journalctl", "gsettings", "systemctl", "sysext"):
    if bad in body:
        raise SystemExit(bad)
PY
grep -q 'OnStartupSec=3min' "$PKG/fp5-health.timer" || fail "timer missing OnStartupSec"
grep -q 'WantedBy=timers.target' "$PKG/fp5-health.timer" || fail "timer not wanted by timers.target"
grep -q 'Type=oneshot' "$PKG/fp5-health.service" || fail "service is not oneshot"
grep -q 'WantedBy=' "$PKG/fp5-health.service" && fail "service must not be wanted by the session"
sh -n "$PKG/install.sh" || fail "install.sh syntax"
sh -n "$PKG/rollback.sh" || fail "rollback.sh syntax"
chmod 755 "$PKG/fp5-health" "$PKG/install.sh" "$PKG/rollback.sh"
say "units and scripts stay user-scoped"

# --- fake phone: spa overlay present, stock hash mismatch, no env file ---
FAKE=$TMP/root
HOME_D=$TMP/home
RUN=$TMP/run
PROC=$TMP/proc
STATE=$HOME_D/.local/state/fp5-health
NOTE=$TMP/notify.log
MAN=$TMP/manifest.yaml
mkdir -p "$FAKE/usr/lib" "$FAKE/etc" "$FAKE/var/lib" \
  "$FAKE/usr/lib/aarch64-linux-gnu/spa-0.2/bluez5" \
  "$FAKE/var/lib/fp5-oot/spa-hfp/spa-0.2/bluez5" \
  "$RUN" "$PROC" "$HOME_D"
printf 'ID=bengalos\nVERSION_ID=0.26.1128.1\n' > "$FAKE/usr/lib/os-release"
cp "$FAKE/usr/lib/os-release" "$FAKE/etc/os-release"
printf 'live-plugin\n' > "$FAKE/usr/lib/aarch64-linux-gnu/spa-0.2/bluez5/libspa-bluez5.so"
printf 'overlay-plugin\n' > "$FAKE/var/lib/fp5-oot/spa-hfp/spa-0.2/bluez5/libspa-bluez5.so"
printf '/usr/lib/aarch64-linux-gnu/spa-0.2\n' > "$FAKE/var/lib/fp5-oot/spa-hfp/sysdir"
printf '0000000000000000000000000000000000000000000000000000000000000000\n' > "$FAKE/var/lib/fp5-oot/spa-hfp/stock.sha256"
printf 'marker\n' > "$FAKE/var/lib/fp5-health-marker"
cat > "$MAN" << 'EOF'
schema: 1
items:
  - id: health-ok-marker
    name: "marker"
    why: "test"
    where: "test"
    upstreamable: no
    scope: on-device
    required: true
    status_on_phone_20261126: present
    checks:
      - kind: exists
        path: /var/lib/fp5-health-marker
EOF

export HOME=$HOME_D
export XDG_RUNTIME_DIR=$RUN
export FP5_HEALTH_ROOT=$FAKE
export FP5_HEALTH_MANIFEST=$MAN
export FP5_HEALTH_PROC=$PROC
export FP5_HEALTH_STATE_DIR=$STATE
export FP5_HEALTH_NOTIFY_LOG=$NOTE
export FP5_HEALTH_NOTIFY_CMD='printf "%s\n" "$1" >> "$FP5_HEALTH_NOTIFY_LOG"'
unset DBUS_SESSION_BUS_ADDRESS || true

run_health() {
  set +e
  out=$("$PKG/fp5-health")
  rc=$?
  set -e
}

assert_json() {
  python3 - "$STATE/status.json" "$@" << 'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
want = {}
has = []
for arg in sys.argv[2:]:
    key, val = arg.split("=", 1)
    if key == "has":
        has.append(val)
    else:
        want[key] = val
if "ok" in want:
    assert doc["ok"] is (want["ok"] == "true"), doc["ok"]
if "notified" in want:
    assert doc["notified"] is (want["notified"] == "true"), doc["notified"]
if "check_exit" in want:
    assert doc["check_exit"] == int(want["check_exit"]), doc["check_exit"]
if "nfail" in want:
    assert len(doc["failures"]) == int(want["nfail"]), doc["failures"]
for item in has:
    ident, kind = item.split(":")
    hits = [f for f in doc["failures"] if f["id"] == ident and f["kind"] == kind]
    assert hits, doc["failures"]
    assert hits[0]["summary"]
for key in ("ok", "ts", "version_id", "kernel", "required_passed", "required_missing",
            "required_skipped", "failures", "notified", "check_exit"):
    assert key in doc, key
assert doc["version_id"] == "0.26.1128.1", doc["version_id"]
assert doc["ts"].startswith("20") and ("+" in doc["ts"] or doc["ts"].endswith("Z"))
# no user path, address, or serial in the summaries
blob = " ".join(f["summary"] for f in doc["failures"])
for bad in ("/home/", "192.168.", "@"):
    assert bad not in blob, blob
PY
}

run_health
[ "$rc" = 1 ] || fail "disabled spa exit $rc: $out"
assert_json ok=false notified=true check_exit=0 nfail=1 has=spa-guard:disabled
[ "$(wc -l < "$NOTE")" = 1 ] || fail "expected one notify, got: $(cat "$NOTE")"
grep -qx 'FP5 fix disabled: car calling (PipeWire patch). Grok Bot notified.' "$NOTE" || fail "spa notify text: $(cat "$NOTE")"
sig1=$(cat "$STATE/last-notified")
[ "$sig1" = "spa-guard disabled" ] || fail "signature: $(printf %q "$sig1")"
say "spa-guard disable notifies once"

run_health
[ "$rc" = 1 ] || fail "second run exit $rc"
assert_json ok=false notified=false check_exit=0 nfail=1 has=spa-guard:disabled
[ "$(wc -l < "$NOTE")" = 1 ] || fail "second run notified again: $(cat "$NOTE")"
[ "$(cat "$STATE/last-notified")" = "$sig1" ] || fail "signature changed on the same failure"
say "same failure signature does not notify again"

# change the set: spa healthy, obexd binary present, running cmdline is stock
LIVE_SHA=$(sha256sum "$FAKE/usr/lib/aarch64-linux-gnu/spa-0.2/bluez5/libspa-bluez5.so" | awk '{print $1}')
printf '%s\n' "$LIVE_SHA" > "$FAKE/var/lib/fp5-oot/spa-hfp/stock.sha256"
printf 'SPA_PLUGIN_DIR=/var/lib/fp5-oot/spa-hfp/spa-0.2\n' > "$RUN/fp5-hfp-spa.env"
mkdir -p "$FAKE/var/lib/fp5-oot/coverart"
printf '#!/bin/sh\nexec obexd-"$V" "$@"\n' > "$FAKE/var/lib/fp5-oot/coverart/obexd"
printf '#!/bin/sh\nexit 0\n' > "$FAKE/var/lib/fp5-oot/coverart/obexd-0.26.1128.1"
chmod 755 "$FAKE/var/lib/fp5-oot/coverart/obexd" "$FAKE/var/lib/fp5-oot/coverart/obexd-0.26.1128.1"
mkdir -p "$PROC/42" "$PROC/7"
printf '%s\0' /usr/bin/true > "$PROC/7/cmdline"
printf '%s\0%s\0' /usr/libexec/bluetooth/obexd --unix > "$PROC/42/cmdline"
run_health
[ "$rc" = 1 ] || fail "obexd fallback exit $rc: $out"
assert_json ok=false notified=true check_exit=0 nfail=1 has=obexd-selector:disabled
[ "$(wc -l < "$NOTE")" = 2 ] || fail "changed set did not notify: $(cat "$NOTE")"
tail -1 "$NOTE" | grep -qx 'FP5 fix disabled: car cover art (obexd fallback). Grok Bot notified.' || fail "obexd notify text: $(tail -1 "$NOTE")"
say "stock obexd cmdline notifies once as a new failure set"

# success: no selector, spa still matches, signature cleared, no notify
rm -rf "$FAKE/var/lib/fp5-oot/coverart" "$PROC/42"
run_health
[ "$rc" = 0 ] || fail "success exit $rc: $out"
assert_json ok=true notified=false check_exit=0 nfail=0
[ "$(wc -l < "$NOTE")" = 2 ] || fail "success notified: $(cat "$NOTE")"
[ ! -e "$STATE/last-notified" ] || fail "success left last-notified in place"
[ "$(cat "$STATE/last-failure.txt")" = "ok" ] || fail "last-failure on success: $(cat "$STATE/last-failure.txt")"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["required_passed"]==1 and d["required_missing"]==0 and d["kernel"]==sys.argv[2]' \
  "$STATE/status.json" "$(uname -r)" || fail "success counts or kernel"
say "success clears the signature and does not notify"

# recurrence of the spa failure notifies again
printf 'ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff\n' > "$FAKE/var/lib/fp5-oot/spa-hfp/stock.sha256"
rm -f "$RUN/fp5-hfp-spa.env"
run_health
[ "$rc" = 1 ] || fail "recurrence exit $rc: $out"
assert_json ok=false notified=true nfail=1 has=spa-guard:disabled
[ "$(wc -l < "$NOTE")" = 3 ] || fail "recurrence did not notify: $(cat "$NOTE")"
say "a cleared signature notifies again when the failure returns"

# mixed sysext VERSION_ID, with spa still disabled: a new id notifies
mkdir -p "$FAKE/usr/lib/extension-release.d"
cat > "$FAKE/usr/lib/extension-release.d/extension-release.fp5-modemmanager_0.26.1111.1" << 'EOF'
ID=bengalos
VERSION_ID=0.26.1111.1
EOF
cat > "$FAKE/usr/lib/extension-release.d/extension-release.waydroid_0.26.1128.1" << 'EOF'
ID=bengalos
VERSION_ID=0.26.1128.1
EOF
run_health
[ "$rc" = 1 ] || fail "mismatch exit $rc: $out"
assert_json ok=false notified=true has=extension-version:mismatch has=spa-guard:disabled
[ "$(wc -l < "$NOTE")" = 4 ] || fail "mismatch did not notify"
tail -1 "$NOTE" | grep -qx 'FP5 fixes failed (2). Grok Bot notified.' || fail "multi notify text: $(tail -1 "$NOTE")"
say "mixed fp5 sysext VERSION_ID is a mismatch and notifies"

# Drop the mixed sysext files so this case is only the spa guard.
rm -rf "$FAKE/usr/lib/extension-release.d"
# Second stock line matches. Env must name that dir, and the plugin must be there.
mkdir -p "$FAKE/var/lib/fp5-oot/spa-hfp/spa-1.6.12/spa-0.2/bluez5"
printf 'overlay-1612\n' > "$FAKE/var/lib/fp5-oot/spa-hfp/spa-1.6.12/spa-0.2/bluez5/libspa-bluez5.so"
printf '%s  pipewire-1.6.11-2  spa-0.2\n%s  pipewire-1.6.12-1  spa-1.6.12/spa-0.2\n' \
  ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff "$LIVE_SHA" \
  > "$FAKE/var/lib/fp5-oot/spa-hfp/stock.sha256"
printf 'SPA_PLUGIN_DIR=/var/lib/fp5-oot/spa-hfp/spa-1.6.12/spa-0.2\n' > "$RUN/fp5-hfp-spa.env"
run_health
[ "$rc" = 0 ] || fail "second stock line exit $rc: $out"
assert_json ok=true notified=false nfail=0
[ "$(wc -l < "$NOTE")" = 4 ] || fail "second stock line notified: $(cat "$NOTE")"
say "second stock line with spa-1.6.12 env is healthy"
printf 'SPA_PLUGIN_DIR=/var/lib/fp5-oot/spa-hfp/spa-0.2\n' > "$RUN/fp5-hfp-spa.env"
run_health
[ "$rc" = 1 ] || fail "wrong overlay dir exit $rc: $out"
assert_json ok=false notified=true nfail=1 has=spa-guard:disabled
[ "$(wc -l < "$NOTE")" = 5 ] || fail "wrong overlay dir did not notify"
say "env for the other dir is spa-guard disabled"

# --- rollback removes units from a fake HOME and restores a previous timer ---
H=$TMP/user
LOG=$TMP/systemctl.log
mkdir -p "$H/.config/systemd/user" "$H/.local/bin"
printf 'OLD\n' > "$H/.config/systemd/user/fp5-health.timer"
cat > "$H/systemctl" << 'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$FP5_HEALTH_SYSTEMCTL_LOG"
exit 0
EOF
chmod 755 "$H/systemctl"
export HOME=$H
export FP5_HEALTH_SYSTEMCTL=$H/systemctl
export FP5_HEALTH_SYSTEMCTL_LOG=$LOG
export FP5_HEALTH_STATE_DIR=$H/.local/state/fp5-health
# install must not run the checker or notify
unset FP5_HEALTH_NOTIFY_CMD || true
"$PKG/install.sh" >/dev/null
[ -x "$H/.local/bin/fp5-health" ] || fail "bin not installed"
grep -q 'OnStartupSec=3min' "$H/.config/systemd/user/fp5-health.timer" || fail "timer not installed"
grep -q 'enable --now fp5-health.timer' "$LOG" || fail "timer was not enabled: $(cat "$LOG")"
grep -q 'daemon-reload' "$LOG" || fail "no daemon-reload"
grep -E 'wireplumber|pipewire|start fp5-health.service' "$LOG" && fail "install touched another unit: $(cat "$LOG")"
BACK=$(find "$H/.local/state/fp5-health" -mindepth 1 -maxdepth 1 -type d -name 'backup-*')
[ -x "$BACK/rollback.sh" ] || fail "backup has no rollback.sh"
[ -f "$BACK/manifest.tsv" ] || fail "backup has no manifest"
# the previous timer was saved
grep -q 'OLD' "$BACK/prev/.config/systemd/user/fp5-health.timer" || fail "previous timer was not backed up"
: > "$LOG"
"$PKG/rollback.sh" >/dev/null
[ ! -e "$H/.local/bin/fp5-health" ] || fail "rollback left the script in place"
[ "$(cat "$H/.config/systemd/user/fp5-health.timer")" = "OLD" ] || fail "rollback did not restore the timer: $(cat "$H/.config/systemd/user/fp5-health.timer")"
[ ! -e "$H/.config/systemd/user/fp5-health.service" ] || fail "rollback left the service unit"
grep -q 'disable --now fp5-health.timer' "$LOG" || fail "rollback did not disable the timer: $(cat "$LOG")"
grep -q 'stop fp5-health.service' "$LOG" || fail "rollback did not stop the health service"
grep -E 'wireplumber|pipewire|stop fp5-' "$LOG" | grep -v 'stop fp5-health.service' && fail "rollback touched another unit: $(cat "$LOG")"
# the copy inside the backup is runnable and only names this backup
grep -q 'fp5-health.timer' "$BACK/rollback.sh" || fail "backup rollback is not the rollback script"
say "rollback restores the previous timer and removes new units"

echo "ALL HEALTH TESTS PASSED"
