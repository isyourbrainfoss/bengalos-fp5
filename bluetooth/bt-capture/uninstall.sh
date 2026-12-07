#!/bin/sh
# Remove the WCN6750 BT-death capture. Does not restart bluetooth, does not reload hci_uart.
set -u
[ "$(id -u)" = 0 ] || { echo "must run as root" >&2; exit 1; }
systemctl disable --now fp5-btmon.service fp5-bt-trace.service fp5-bt-snapshot.service
rm -f /etc/systemd/system/fp5-btmon.service /etc/systemd/system/fp5-bt-trace.service \
      /etc/systemd/system/fp5-bt-snapshot.service /etc/modprobe.d/fp5-bt-qca-dyndbg.conf
rm -rf /etc/systemd/system/fp5-btmon.service.d
rm -rf /etc/fp5/bt-capture
# Keep /var/log/fp5-bt for evidence unless KEEP_LOGS=0
[ "${KEEP_LOGS:-1}" = 0 ] && rm -rf /var/log/fp5-bt
systemctl daemon-reload
echo removed
