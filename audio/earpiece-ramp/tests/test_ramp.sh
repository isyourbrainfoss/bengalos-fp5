#!/bin/sh
# Unit test with a fake amixer (no hardware).
set -eu
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
S=$(cd "$(dirname "$0")/.." && pwd)/fp5-earpiece-ramp
cat > "$D/amixer" <<'F'
#!/bin/sh
# fake: state in $FAKE_DIR/L, $FAKE_DIR/R ; log writes
args="$*"; ch=$(echo "$args" | sed -n "s/.*Amplifier \([LR]\) PCM.*/\1/p")
case "$args" in
*cget*) echo "  ; type=INTEGER"; echo "  : values=$(cat "$FAKE_DIR/$ch")";;
*cset*) v=${args##* }; echo "$v" > "$FAKE_DIR/$ch"; echo "$ch=$v" >> "$FAKE_DIR/log";;
esac
F
chmod +x "$D/amixer"
export FAKE_DIR=$D FP5_RAMP_AMIXER=$D/amixer FP5_RAMP_STATE=$D/state FP5_RAMP_SETTLE_MS=50
fail() { echo "FAIL: $*"; exit 1; }
echo 270 > "$D/L"; echo 250 > "$D/R"

# 1 normal pre/post: lowered then restored
"$S" pre >/dev/null; [ "$(cat "$D/L")" = 0 ] && [ "$(cat "$D/R")" = 0 ] || fail "not lowered"
"$S" post >/dev/null; [ "$(cat "$D/L")" = 270 ] && [ "$(cat "$D/R")" = 250 ] || fail "not restored"
[ ! -f "$D/state" ] || fail "state left"

# 2 two instances (T then R): second pre must not save the low value
"$S" pre >/dev/null; "$S" pre >/dev/null
grep -q 'L 270' "$D/state" || fail "second pre overwrote saved value"
"$S" post >/dev/null; [ "$(cat "$D/L")" = 270 ] || fail "double pre restore"

# 3 error path: pre then stop without post -> restore
"$S" pre >/dev/null; "$S" restore >/dev/null
[ "$(cat "$D/L")" = 270 ] || fail "restore on error"

# 4 someone else set the volume during settle -> left alone
"$S" pre >/dev/null; echo 200 > "$D/L"; "$S" post >/dev/null
[ "$(cat "$D/L")" = 200 ] || fail "overrode external change"
[ "$(cat "$D/R")" = 250 ] || fail "R not restored"

# 5 restore with nothing saved is a no-op
: > "$D/log"; "$S" restore >/dev/null; [ ! -s "$D/log" ] || fail "restore wrote with no state"

# 6 bad arg
if "$S" bogus 2>/dev/null; then fail "bad arg accepted"; fi
echo "PASS (6 cases)"
