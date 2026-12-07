# bt-capture: diagnostic capture for the WCN6750 BT silence after resume

Temporary diagnostic, not a fix. Armed 2026-12-07 to catch the next hci0 death (first HCI command after
resume gets no answer; see the analysis in the 7 Dec investigation). Files:

- `/etc/fp5/bt-capture/fp5-btmon-rotate`: btsnoop writer, 8 MiB per file, `/var/log/fp5-bt` (0700 root). Retention is `FP5_BT_KEEP` (script default 3; ~8 min of A2DP). A systemd drop-in sets `FP5_BT_KEEP=45` (~2 h of A2DP, ~400 MB).
- `/etc/fp5/bt-capture/fp5-bt-trace`: arms a 1024 KB/cpu ftrace buffer (irq of 99c000.serial, device PM callbacks of
  99c000.serial and serial0-0, suspend_resume, function trace of qcom_geni_serial_suspend/resume/mask_irq_for_suspend and
  qca_suspend/qca_resume) and hci_qca dynamic debug (queries in `dyndbg.queries`). `stop` restores the previous state.
- `/etc/fp5/bt-capture/fp5-bt-snapshot`: on a kernel `command 0x... tx timeout`, `Disabling IRQ #n` or `nobody cared`
  copies the trace buffer, IBS debugfs counters (`tx_ibs_state`, `ibs_sent_wakes` vs `ibs_recv_wake_acks`) and a dmesg tail
  to `/var/log/fp5-bt/snap-*` (newest 5, 90 s cool-down so the first snapshot of a death is not rotated out).
- `/etc/systemd/system/fp5-btmon.service`, `fp5-btmon.service.d/retention.conf`, `fp5-bt-trace.service`, `fp5-bt-snapshot.service`
- `/etc/modprobe.d/fp5-bt-qca-dyndbg.conf`, `/etc/fp5/bt-capture/dyndbg.queries`

Note: the IBS bytes (WAKE_IND 0xFD / WAKE_ACK 0xFC / SLEEP_IND 0xFE) are written by hci_qca straight to the serdev and are
not in the btsnoop. The IBS evidence is the dyndbg lines plus the debugfs counters.

Install: `run0 sh install.sh` (does not restart bluetooth, obexd, pipewire; does not reload hci_uart; no reboot).
Remove: `run0 sh uninstall.sh`. Privacy: btsnoop holds MACs and ACL payloads (may include PBAP); delete after analysis.
