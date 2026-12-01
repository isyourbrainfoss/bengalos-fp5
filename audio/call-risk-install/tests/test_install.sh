#!/bin/sh
# Sandbox test of install.sh + rollback.sh (user part): fake HOME, fake
# systemctl/busctl. Checks: every pre-existing file is backed up and restored
# byte-identical, new files are removed again, the bridge restart is skipped
# while a call is active, and units enabled by the install are disabled.
set -eu
HERE=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME=$T/home XDG_RUNTIME_DIR=$T/run
mkdir -p "$HOME/.local/bin" "$HOME/.local/share/fp5-hfp-staging-speaker-floor" "$HOME/.local/share/fp5-health" \
         "$HOME/.config/systemd/user" "$XDG_RUNTIME_DIR" "$T/bin"
echo old-bridge > "$HOME/.local/share/fp5-hfp-staging-speaker-floor/fp5-hfp-modem-bridge"
echo old-audio > "$HOME/.local/share/fp5-hfp-staging-speaker-floor/fp5_hfp_audio.py"
echo old-guard > "$HOME/.local/bin/fp5-car-mpris-guard"
echo old-manifest > "$HOME/.local/share/fp5-health/manifest.yaml"
(cd "$HOME" && find . -type f | sort | xargs sha256sum) > "$T/before"
cat > "$T/bin/systemctl" <<'S'
#!/bin/sh
echo "systemctl $*" >> "$FAKE_LOG"
case "$*" in *is-enabled*) echo disabled; exit 1 ;; *is-active*) echo active ;; esac
exit 0
S
cat > "$T/bin/busctl" <<'S'
#!/bin/sh
exit 1
S
chmod +x "$T/bin/"*
export PATH=$T/bin:$PATH FAKE_LOG=$T/log
fail() { echo "FAIL $*"; exit 1; }

# 1. install with no call: files in place, bridge restarted
sh "$HERE/install.sh" > "$T/out1" 2>&1 || { cat "$T/out1"; fail install; }
cmp -s "$HOME/.local/share/fp5-hfp-staging-speaker-floor/fp5_hfp_audio.py" "$HERE/../hfp-call-control/fp5_hfp_audio.py" || fail "audio not installed"
[ -f "$HOME/.local/share/wireplumber/scripts/fp5/ring-to-speaker.lua" ] || fail "lua not installed"
[ -f "$HOME/.config/systemd/user/obex.service.d/60-fp5-memprot.conf" ] || fail "memprot not installed"
[ -x "$HOME/.local/bin/fp5-call-health" ] || fail "call-health not executable"
grep -q "restart fp5-hfp-modem-bridge.service" "$T/log" || fail "bridge not restarted"
grep -q "restart wireplumber\|restart pipewire\|restart bluetooth\|reboot" "$T/log" && fail "restarted something else"
grep -q "enable fp5-call-health.timer fp5-resume-check.service fp5-quiet-hours-login.service" "$T/log" || fail "units not enabled"
echo "PASS install (no call): files, units, bridge restart only"

# 2. rollback: byte-identical restore, new files gone, units disabled
: > "$T/log"
sh "$(cat "$HOME/.local/state/fp5-call-risk/last-backup")/rollback.sh" > "$T/out2" 2>&1 || { cat "$T/out2"; fail rollback; }
(cd "$HOME" && find . -type f -not -path "./.local/state/fp5-call-risk/*" | sort | xargs sha256sum) > "$T/after"
diff "$T/before" "$T/after" || fail "rollback not byte-identical"
grep -q "disable --now fp5-call-health.timer" "$T/log" || fail "timer not disabled"
echo "PASS rollback: byte-identical, new files removed, units disabled"

# 3. install during a call: no bridge restart
: > "$T/log"
echo '{}' > "$XDG_RUNTIME_DIR/fp5-hfp-audio.json"
sh "$HERE/install.sh" > "$T/out3" 2>&1 || { cat "$T/out3"; fail "install during call"; }
grep -q "restart fp5-hfp-modem-bridge" "$T/log" && fail "bridge restarted during a call"
grep -q "BRIDGE NOT RESTARTED" "$T/out3" || fail "no notice"
echo "PASS install during a call: bridge left alone"
