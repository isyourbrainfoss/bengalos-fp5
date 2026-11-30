#!/bin/sh
# Non-destructive tests for fp5-bt-resume-recovery. No root, no real
# adapter, no notifications. Exit 0 only when every case passes.
set -eu
PATH=/usr/sbin:/usr/bin:/sbin:/bin
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
SCRIPT=$HERE/fp5-bt-resume-recovery
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "TEST FAIL: $*" >&2; exit 1; }
say() { echo "ok: $*"; }

[ -x "$SCRIPT" ] || fail "script not executable"

export FP5_BT_RUNDIR=$TMP/run
export FP5_BT_STATEDIR=$TMP/state
export FP5_BT_LOGGER=
export FP5_BT_SLEEP=$TMP/bin/sleep
export FP5_BT_BUSCTL=$TMP/bin/busctl
export FP5_BT_BLUETOOTHCTL=$TMP/bin/bluetoothctl
export FP5_BT_RFKILL=$TMP/bin/rfkill
export FP5_BT_JOURNALCTL=$TMP/bin/journalctl
export FP5_BT_SYSTEMCTL=$TMP/bin/systemctl
export FP5_BT_NOTIFY_SEND=$TMP/bin/notify-send
export FP5_BT_RUNUSER=$TMP/bin/runuser
export FP5_BT_ID=$TMP/bin/id
mkdir -p "$TMP/bin" "$FP5_BT_RUNDIR" "$FP5_BT_STATEDIR"

# sleep is a no-op so --delay is fast even if a test forgets --delay=0
printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/sleep"
printf '#!/bin/sh\nexit 1\n' >"$TMP/bin/id"
printf '#!/bin/sh\necho "unexpected runuser" >&2; exit 1\n' >"$TMP/bin/runuser"
printf '#!/bin/sh\necho "unexpected notify-send" >&2; exit 1\n' >"$TMP/bin/notify-send"
printf '#!/bin/sh\necho "unexpected bluetoothctl" >&2; exit 1\n' >"$TMP/bin/bluetoothctl"
printf '#!/bin/sh\necho "unexpected rfkill $*" >&2; echo rfkill >>"$FP5_BT_STATEDIR/rfkill.log"; exit 1\n' >"$TMP/bin/rfkill"
printf '#!/bin/sh\necho "systemctl $*" >>"$FP5_BT_STATEDIR/systemctl.log"; exit 0\n' >"$TMP/bin/systemctl"
# default journal: no signature
printf '#!/bin/sh\nexit 0\n' >"$TMP/bin/journalctl"
# default busctl: Powered=true
cat >"$TMP/bin/busctl" <<'EOF'
#!/bin/sh
# mock busctl. POWERED_FILE selects the property.
f=${POWERED_FILE:-}
if [ "$2" = get-property ]; then
	if [ -n "$f" ] && [ -f "$f" ]; then
		cat "$f"
		exit 0
	fi
	echo 'b true'
	exit 0
fi
if [ "$2" = set-property ]; then
	echo "busctl set-property $*" >>"${FP5_BT_STATEDIR}/busctl-set.log"
	exit 1
fi
exit 1
EOF
chmod +x "$TMP/bin/"*

# --- usage ---
set +e
out=$("$SCRIPT" --no-such-flag 2>&1)
rc=$?
set -e
[ "$rc" = 2 ] || fail "bad flag exit $rc"
echo "$out" | grep -q Usage: || fail "usage missing"

# --- healthy path is a no-op ---
rm -f "$FP5_BT_STATEDIR/busctl-set.log" "$FP5_BT_STATEDIR/rfkill.log"
out=$("$SCRIPT" --check --delay=0 --dry-run 2>&1) || fail "healthy check exit $?"
echo "$out" | grep -q 'hci0 is Powered; no-op' || fail "healthy: $out"
[ ! -f "$FP5_BT_STATEDIR/busctl-set.log" ] || fail "healthy path set Powered"
[ ! -f "$FP5_BT_STATEDIR/rfkill.log" ] || fail "healthy path used rfkill"
grep -q 'RESULT=noop-powered' "$FP5_BT_STATEDIR/last-cycle" || fail "healthy last-cycle: $(cat "$FP5_BT_STATEDIR/last-cycle")"
say "healthy path is a no-op"

# --- rate limit: second check with same resume-id is skipped ---
out=$("$SCRIPT" --check --delay=0 --dry-run 2>&1) || fail "second check exit $?"
echo "$out" | grep -q 'already ran one attempt cycle' || fail "rate limit: $out"
say "one cycle per resume is enforced"

# --- simulated DOWN without pre-suspend / kernel sig: no-op (do not power on) ---
rm -f "$FP5_BT_RUNDIR/resume-id" "$FP5_BT_STATEDIR/last-cycle"
# make same_cycle see a different boot interval by clearing last-cycle
out=$("$SCRIPT" --check --delay=0 --dry-run --simulate-down 2>&1) || fail "sim-down no-pre exit $?"
echo "$out" | grep -q 'hci0 is DOWN' || fail "sim-down did not see DOWN: $out"
echo "$out" | grep -q 'no pre-suspend record and no kernel retry' || fail "sim-down should not recover blindly: $out"
[ ! -f "$FP5_BT_STATEDIR/busctl-set.log" ] || fail "blind recover set Powered"
[ ! -f "$FP5_BT_STATEDIR/rfkill.log" ] || fail "blind recover used rfkill"
say "DOWN without pre-suspend / kernel sig is a no-op"

# --- simulated DOWN after Powered=yes pre-suspend: walk 1 then 2 then notify (dry) ---
rm -f "$FP5_BT_RUNDIR/resume-id" "$FP5_BT_STATEDIR/last-cycle" "$FP5_BT_STATEDIR/busctl-set.log" "$FP5_BT_STATEDIR/rfkill.log"
mkdir -p "$FP5_BT_RUNDIR"
printf 'POWERED=yes\nHCI_PRESENT=yes\nTIME=1\nBOOT_ID=test\n' >"$FP5_BT_RUNDIR/pre-suspend"
out=$("$SCRIPT" --check --delay=0 --dry-run --simulate-down 2>&1) || fail "sim-down recover exit $?"
echo "$out" | grep -q 'attempt 1: Adapter1 Powered=true' || fail "missing attempt 1: $out"
echo "$out" | grep -q 'attempt 2: rfkill block/unblock' || fail "missing attempt 2: $out"
echo "$out" | grep -q 'would notify' || fail "missing dry notify: $out"
echo "$out" | grep -q 'Bluetooth needs a reboot' || fail "missing notify title: $out"
echo "$out" | grep -q 'did not come back after sleep' || fail "missing notify body: $out"
echo "$out" | grep -q 'recovery failed' || fail "missing failed log: $out"
echo "$out" | grep -q 'Not unbinding hci_uart_qca' || fail "missing hard-ban log: $out"
[ ! -f "$FP5_BT_STATEDIR/busctl-set.log" ] || fail "dry-run set Powered"
[ ! -f "$FP5_BT_STATEDIR/rfkill.log" ] || fail "dry-run used rfkill"
grep -q 'RESULT=failed' "$FP5_BT_STATEDIR/last-cycle" || fail "failed last-cycle"
say "simulated DOWN walks power on, rfkill, then dry-run notify"

# --- kernel signature (Retry BT power ON) also authorises recovery ---
rm -f "$FP5_BT_RUNDIR/resume-id" "$FP5_BT_STATEDIR/last-cycle" "$FP5_BT_RUNDIR/pre-suspend"
cat >"$TMP/bin/journalctl" <<'EOF'
#!/bin/sh
echo "Bluetooth: hci0: Retry BT power ON (2)"
exit 0
EOF
chmod +x "$TMP/bin/journalctl"
out=$("$SCRIPT" --check --delay=0 --dry-run --simulate-down 2>&1) || fail "kernel-sig exit $?"
echo "$out" | grep -q 'kernel signature:.*Retry BT power ON' || fail "missing kernel sig: $out"
echo "$out" | grep -q 'attempt 1:' || fail "kernel sig did not recover: $out"
say "Retry BT power ON authorises the DOWN path"

# --- --schedule is dry and starts the unit when not dry ---
rm -f "$FP5_BT_STATEDIR/systemctl.log"
out=$("$SCRIPT" --schedule --dry-run 2>&1) || fail "schedule dry exit $?"
echo "$out" | grep -q 'would start fp5-bt-resume-recovery.service' || fail "schedule dry: $out"
[ ! -f "$FP5_BT_STATEDIR/systemctl.log" ] || fail "dry schedule called systemctl"
out=$("$SCRIPT" --schedule 2>&1) || fail "schedule exit $?"
echo "$out" | grep -q 'scheduled fp5-bt-resume-recovery.service' || fail "schedule: $out"
grep -q 'start fp5-bt-resume-recovery.service' "$FP5_BT_STATEDIR/systemctl.log" || fail "systemctl log: $(cat "$FP5_BT_STATEDIR/systemctl.log")"
say "schedule starts the oneshot (and dry-run does not)"

# --- --pre-suspend records Powered=yes from mock busctl ---
rm -f "$FP5_BT_RUNDIR/pre-suspend"
"$SCRIPT" --pre-suspend >/dev/null 2>&1 || fail "pre-suspend exit $?"
grep -q 'POWERED=yes' "$FP5_BT_RUNDIR/pre-suspend" || fail "pre-suspend: $(cat "$FP5_BT_RUNDIR/pre-suspend")"
say "pre-suspend records Powered=yes"

# --- install.sh --dry-run does not need root and does not write /etc ---
out=$(sh "$HERE/install.sh" --dry-run 2>&1) || fail "install dry-run exit $?"
echo "$out" | grep -q 'would install' || fail "install dry-run: $out"
echo "$out" | grep -q 'would not start fp5-bt-resume-recovery.service' || fail "install dry started oneshot: $out"
say "install.sh --dry-run"

# --- hook syntax ---
sh -n "$HERE/fp5-bt-resume-recovery-sleep" || fail "hook sh -n"
sh -n "$HERE/install.sh" || fail "install.sh sh -n"
sh -n "$HERE/rollback.sh" || fail "rollback.sh sh -n"
sh -n "$SCRIPT" || fail "script sh -n"
# hook with unknown verb is a no-op
sh "$HERE/fp5-bt-resume-recovery-sleep" other >/dev/null 2>&1 || fail "hook other"
say "shell syntax and hook no-op"

echo "ALL TESTS PASSED"
