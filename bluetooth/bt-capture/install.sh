#!/bin/sh
# Installer for the FP5 WCN6750 BT-death capture. Run as root (run0). Idempotent.
# Does NOT restart bluetooth/bluetoothd/obexd/pipewire, does not reload hci_uart, does not reboot.
set -eu
[ "$(id -u)" = 0 ] || { echo "must run as root" >&2; exit 1; }
TS=$(date +%Y%m%d-%H%M%S)
BK=/var/lib/fp5-backup/$TS-bt-capture
put() { # dst mode (content on stdin); backs up an existing different file first
    dst=$1; mode=$2; tmp=$(mktemp)
    cat > "$tmp"
    if [ -e "$dst" ] && ! cmp -s "$tmp" "$dst"; then
        mkdir -p "$BK"; cp -a --parents "$dst" "$BK"; echo "backed up $dst -> $BK"
    fi
    install -m "$mode" -o root -g root "$tmp" "$dst"; rm -f "$tmp"; echo "installed $dst"
}
install -d -m 0755 -o root -g root /etc/fp5/bt-capture
install -d -m 0700 -o root -g root /var/log/fp5-bt
chmod 0700 /var/log/fp5-bt; chown root:root /var/log/fp5-bt
put /etc/fp5/bt-capture/fp5-btmon-rotate 0755 <<'EOF_FP5'
#!/bin/sh
# Size-capped btsnoop writer for hci0 (FP5 BT death capture). Keeps the newest N files.
set -u
umask 077
dir=${FP5_BT_DIR:-/var/log/fp5-bt}
max=${FP5_BT_MAX_BYTES:-8388608}
keep=${FP5_BT_KEEP:-3}
poll=${FP5_BT_POLL:-15}
btmon=${FP5_BTMON:-btmon}
mkdir -p "$dir"
chmod 0700 "$dir"
pid=
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; exit 0' TERM INT
while :; do
    # Prune first so that at most $keep files exist once the new one is created.
    ls -1t "$dir"/hci-*.btsnoop 2>/dev/null | tail -n +"$keep" | xargs -r rm -f
    name="hci-$(date +%Y%m%dT%H%M%S).btsnoop"
    # btmon also prints decoded packets on stdout with -w: discard that, keep stderr.
    "$btmon" -i hci0 -w "$dir/$name" >/dev/null &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        sleep "$poll" &
        wait $!
        sz=$(stat -c %s "$dir/$name" 2>/dev/null || echo 0)
        if [ "$sz" -ge "$max" ]; then
            kill "$pid" 2>/dev/null
            break
        fi
    done
    wait "$pid" 2>/dev/null
    pid=
    sleep 1
done
EOF_FP5
put /etc/fp5/bt-capture/fp5-bt-snapshot 0755 <<'EOF_FP5'
#!/bin/sh
# Watch the kernel log; on a BT command timeout or IRQ disable, save the ftrace buffer,
# hci_qca IBS debugfs counters and a dmesg tail. Keeps the newest 5 snapshots.
#   fp5-bt-snapshot            run the watcher (service)
#   fp5-bt-snapshot --now [x]  take one test snapshot named test-<stamp> (not pruned) and exit
set -u
umask 077
dir=${FP5_BT_DIR:-/var/log/fp5-bt}
T=${FP5_TRACE_DIR:-/sys/kernel/tracing}
IBS=${FP5_IBS_DIR:-/sys/kernel/debug/bluetooth/hci0/ibs}
keep=${FP5_SNAP_KEEP:-5}
cool=${FP5_SNAP_COOL:-90}
jc=${FP5_JOURNALCTL:-journalctl}
PAT='command 0x[0-9a-f]+ tx timeout|Disabling IRQ #[0-9]+|nobody cared'
mkdir -p "$dir"
chmod 0700 "$dir"

ibs_dump() {
    for f in "$IBS"/*; do
        [ -f "$f" ] && printf '%s=%s\n' "${f##*/}" "$(cat "$f" 2>/dev/null)"
    done
}

prune() {
    ls -1dt "$dir"/snap-* 2>/dev/null | tail -n +$((keep + 1)) | xargs -r rm -rf
}

take() {
    out="$dir/$1-$(date +%Y%m%dT%H%M%S)"
    mkdir -p "$out"
    { printf 'trigger: %s\n' "$2"; date -Is; cat /proc/uptime; uname -r; } > "$out/trigger.txt"
    cat "$T/trace" > "$out/trace.txt" 2>/dev/null
    ibs_dump > "$out/ibs-at-trigger.txt" 2>&1
    grep -E 'geni|serial' /proc/interrupts > "$out/interrupts.txt" 2>/dev/null
    dmesg 2>/dev/null | tail -n 400 > "$out/dmesg-tail.txt"
    ( sleep "${FP5_SNAP_LATE:-10}"; ibs_dump > "$out/ibs-after-late.txt" 2>&1 ) &
    prune
}

if [ "${1:-}" = "--now" ]; then
    take test "manual ${2:-}"
    wait
    exit 0
fi

last=0
"$jc" -k -f -o cat -n 0 | grep --line-buffered -E "$PAT" | while IFS= read -r line; do
    now=$(date +%s)
    # One death logs many timeouts; keep the first snapshot instead of rotating it out.
    [ $((now - last)) -lt "$cool" ] && continue
    last=$now
    take snap "$line"
done
EOF_FP5
put /etc/fp5/bt-capture/fp5-bt-trace 0755 <<'EOF_FP5'
#!/bin/sh
# Arm / disarm the small ftrace buffer and hci_qca dynamic debug for the WCN6750 capture.
#   fp5-bt-trace start | stop
set -u
umask 077
T=${FP5_TRACE_DIR:-/sys/kernel/tracing}
DYN=${FP5_DYNDBG:-/proc/dynamic_debug/control}
STATE=${FP5_BT_DIR:-/var/log/fp5-bt}/trace-prestate.txt
QUERIES=/etc/fp5/bt-capture/dyndbg.queries
EVENTS="irq/irq_handler_entry irq/irq_handler_exit power/device_pm_callback_start power/device_pm_callback_end power/suspend_resume"

warn() { echo "fp5-bt-trace: WARN $*" >&2; }
w() { printf '%s\n' "$1" > "$2" 2>/dev/null || warn "could not write '$1' to $2"; }
wa() { printf '%s\n' "$1" >> "$2" 2>/dev/null || warn "could not append '$1' to $2"; }

dyndbg() { # $1 = +p or -p
    [ -w "$DYN" ] || { warn "no $DYN"; return; }
    while IFS= read -r q; do
        [ -n "$q" ] || continue
        printf '%s\n' "$q $1" > "$DYN" 2>/dev/null || warn "dyndbg '$q $1' failed"
    done < "$QUERIES"
}

case "${1:-}" in
start)
    [ -d "$T" ] || { echo "fp5-bt-trace: no tracefs at $T" >&2; exit 1; }
    mkdir -p "$(dirname "$STATE")"
    if ! grep -q '^ARMED=1' "$STATE" 2>/dev/null; then
        cur=$(cat "$T/current_tracer"); on=$(cat "$T/tracing_on")
        if [ "$cur" != nop ] || [ "$on" != 0 ]; then
            echo "fp5-bt-trace: tracing already in use (tracer=$cur on=$on), not touching it" >&2
            exit 1
        fi
        size=$(cut -d' ' -f1 "$T/buffer_size_kb" | head -1)
        printf 'ARMED=1\nPRE_BUFFER_KB=%s\n' "$size" > "$STATE"
    fi
    irq=$(awk '/qcom_geni_serial_uart1/ { sub(":", "", $1); print $1; exit }' /proc/interrupts)
    [ -n "$irq" ] || { irq=153; warn "irq lookup failed, using 153"; }
    w 0 "$T/tracing_on"
    w nop "$T/current_tracer"
    w 1024 "$T/buffer_size_kb"
    w "" "$T/trace"
    w "irq == $irq" "$T/events/irq/irq_handler_entry/filter"
    w "irq == $irq" "$T/events/irq/irq_handler_exit/filter"
    w 'device == "99c000.serial" || device == "serial0-0"' "$T/events/power/device_pm_callback_start/filter"
    w 'device == "99c000.serial" || device == "serial0-0"' "$T/events/power/device_pm_callback_end/filter"
    for e in $EVENTS; do w 1 "$T/events/$e/enable"; done
    w "" "$T/set_ftrace_filter"
    for f in qcom_geni_serial_suspend qcom_geni_serial_resume qcom_geni_serial_mask_irq_for_suspend; do
        wa "$f" "$T/set_ftrace_filter"
    done
    for f in qca_suspend qca_resume; do wa "$f:mod:hci_uart" "$T/set_ftrace_filter"; done
    w function "$T/current_tracer"
    w 1 "$T/tracing_on"
    dyndbg +p
    echo "fp5-bt-trace: armed (irq $irq)"
    ;;
stop)
    w 0 "$T/tracing_on"
    w nop "$T/current_tracer"
    for e in $EVENTS; do w 0 "$T/events/$e/enable"; done
    for e in irq/irq_handler_entry irq/irq_handler_exit power/device_pm_callback_start power/device_pm_callback_end; do
        w 0 "$T/events/$e/filter"
    done
    w "" "$T/set_ftrace_filter"
    w "" "$T/trace"
    pre=$(sed -n 's/^PRE_BUFFER_KB=//p' "$STATE" 2>/dev/null)
    [ -n "$pre" ] && w "$pre" "$T/buffer_size_kb"
    dyndbg -p
    rm -f "$STATE"
    echo "fp5-bt-trace: disarmed"
    ;;
*)
    echo "usage: $0 start|stop" >&2; exit 2 ;;
esac
EOF_FP5
put /etc/fp5/bt-capture/dyndbg.queries 0644 <<'EOF_FP5'
file hci_qca.c func send_hci_ibs_cmd
file hci_qca.c func qca_ibs_sleep_ind
file hci_qca.c func qca_ibs_wake_ind
file hci_qca.c func qca_ibs_wake_ack
file hci_qca.c func device_want_to_sleep
file hci_qca.c func device_want_to_wakeup
file hci_qca.c func device_woke_up
file hci_qca.c func hci_ibs_wake_retrans_timeout
file hci_qca.c func hci_ibs_tx_idle_timeout
file hci_qca.c func qca_wq_awake_device
file hci_qca.c func qca_wq_awake_rx
file hci_qca.c func qca_power_off
file hci_qca.c func qca_wakeup
EOF_FP5
put /etc/systemd/system/fp5-btmon.service 0644 <<'EOF_FP5'
[Unit]
Description=Bounded btsnoop of hci0 (WCN6750 resume-death capture)
After=sysinit.target
Before=bluetooth.service

[Service]
Type=simple
ExecStart=/etc/fp5/bt-capture/fp5-btmon-rotate
Restart=always
RestartSec=2
Nice=10
IOSchedulingClass=idle

[Install]
WantedBy=multi-user.target
EOF_FP5
install -d -m 0755 -o root -g root /etc/systemd/system/fp5-btmon.service.d
put /etc/systemd/system/fp5-btmon.service.d/retention.conf 0644 <<'EOF_FP5'
# Keep ~2 h of A2DP btsnoop (~45 x 8 MiB segments, ~400 MB).
# Added 2026-12-07. fp5-btmon-rotate already honors FP5_BT_KEEP (default 3).
[Service]
Environment=FP5_BT_KEEP=45
EOF_FP5
put /etc/systemd/system/fp5-bt-trace.service 0644 <<'EOF_FP5'
[Unit]
Description=Small ftrace buffer and hci_qca dyndbg for the WCN6750 capture
After=sysinit.target
Before=bluetooth.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/etc/fp5/bt-capture/fp5-bt-trace start
ExecStop=/etc/fp5/bt-capture/fp5-bt-trace stop

[Install]
WantedBy=multi-user.target
EOF_FP5
put /etc/systemd/system/fp5-bt-snapshot.service 0644 <<'EOF_FP5'
[Unit]
Description=Save ftrace and hci_qca IBS counters when a BT command times out
After=fp5-bt-trace.service

[Service]
Type=simple
ExecStart=/etc/fp5/bt-capture/fp5-bt-snapshot
Restart=always
RestartSec=2
Nice=10

[Install]
WantedBy=multi-user.target
EOF_FP5
put /etc/modprobe.d/fp5-bt-qca-dyndbg.conf 0644 <<'EOF_FP5'
options hci_uart dyndbg="file hci_qca.c func send_hci_ibs_cmd +p; file hci_qca.c func qca_ibs_sleep_ind +p; file hci_qca.c func qca_ibs_wake_ind +p; file hci_qca.c func qca_ibs_wake_ack +p; file hci_qca.c func device_want_to_sleep +p; file hci_qca.c func device_want_to_wakeup +p; file hci_qca.c func device_woke_up +p; file hci_qca.c func hci_ibs_wake_retrans_timeout +p; file hci_qca.c func hci_ibs_tx_idle_timeout +p; file hci_qca.c func qca_wq_awake_device +p; file hci_qca.c func qca_wq_awake_rx +p; file hci_qca.c func qca_power_off +p; file hci_qca.c func qca_wakeup +p"
EOF_FP5

systemctl daemon-reload
systemctl enable --now fp5-btmon.service fp5-bt-trace.service fp5-bt-snapshot.service

verify() {
    echo "--- verify ($1)"
    systemctl is-active fp5-btmon.service fp5-bt-trace.service fp5-bt-snapshot.service
    ls -ld /var/log/fp5-bt; ls -la /var/log/fp5-bt | tail -n +2
    T=/sys/kernel/tracing
    echo "tracer=$(cat $T/current_tracer) on=$(cat $T/tracing_on) buf_kb=$(cat $T/buffer_size_kb)"
    echo "ftrace filter: $(tr '\n' ' ' < $T/set_ftrace_filter)"
    echo "events: $(for e in irq/irq_handler_entry irq/irq_handler_exit power/device_pm_callback_start power/device_pm_callback_end power/suspend_resume; do printf '%s=%s ' ${e##*/} $(cat $T/events/$e/enable); done)"
    echo "irq filter: $(cat $T/events/irq/irq_handler_entry/filter)"
    echo "pm filter: $(cat $T/events/power/device_pm_callback_start/filter)"
    echo "dyndbg active sites: $(grep 'hci_qca.c' /proc/dynamic_debug/control | grep -c '=p ')"
    grep 'hci_qca.c' /proc/dynamic_debug/control | grep '=p ' | sed -E 's/.*\]([a-z_0-9]+) .*/\1/' | sort -u | tr '\n' ' '; echo
    echo "trace lines so far: $(grep -vc '^#' $T/trace)"
    echo "tx_ibs_state=$(cat /sys/kernel/debug/bluetooth/hci0/ibs/tx_ibs_state 2>&1) rx=$(cat /sys/kernel/debug/bluetooth/hci0/ibs/rx_ibs_state 2>&1)"
    echo "fp5-btmon env: $(systemctl show -p Environment --value fp5-btmon.service)"
    echo "bluetooth.service MainPID=$(systemctl show -p MainPID --value bluetooth.service) (unchanged check)"
}
sleep 5
verify t+5s
echo "--- snapshot self-test"
/etc/fp5/bt-capture/fp5-bt-snapshot --now install-selftest
ls /var/log/fp5-bt/test-*/; head -3 /var/log/fp5-bt/test-*/trace.txt; cat /var/log/fp5-bt/test-*/ibs-at-trigger.txt | head -20
rm -rf /var/log/fp5-bt/test-*
sleep 40
verify t+50s
echo "kernel log lines in last 45s: $(journalctl -k --since '-45s' --no-pager -q | wc -l)"
journalctl -k --since '-45s' --no-pager -q | tail -5 | cut -c1-200
echo "btmon file growth:"; ls -l /var/log/fp5-bt/*.btsnoop
