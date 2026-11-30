# FP5 Bluetooth resume recovery

Userspace auto-recovery for `hci0` (WCN6750 over `hci_uart_qca`) on the
Fairphone 5 after s2idle resume. This does not fix the controller hanging
on the first HCI command after a short `qca_suspend`; it notices when
`hci0` stays DOWN and tries a safe, limited recovery.

On 29 Nov 2026 at 20:36 (Europe/Oslo) the adapter died after resume:
`0x0c01` timed out, SSR/memdump failed, `Retry BT power ON` 0–2 failed,
and `hci0` stayed DOWN until the next reboot (~08:28 on 30 Nov). Tesla
phone-key failure that night was a consequence of that, not of the app
update.

## What it does

About 20 seconds after resume (systemd-sleep `post` hook starts a oneshot
service), and also when the kernel logs `Retry BT power ON` or an `hci0`
`0x0c01 tx timeout`, the script checks BlueZ `Adapter1.Powered`.

- If the adapter is UP/Powered: no-op.
- If it is DOWN, and it was Powered before this suspend (or the kernel
  retry/timeout signature is present):
  1. `busctl` `Powered=true` (fallback: `bluetoothctl power on`)
  2. if that fails, `rfkill block bluetooth` then `rfkill unblock bluetooth`
     once, and try Powered again
  3. if it is still dead: a clear syslog line, and one short English Phosh
     notification: “Bluetooth needs a reboot” / “The Bluetooth adapter did
     not come back after sleep.”

It will not turn Bluetooth on if it was already off before suspend and the
kernel did not try to power it on.

## What it never does

- unbind or rebind `hci_uart_qca` (that can oops)
- reboot the phone
- restart `bluetooth.service` or any waydroid unit
- talk to Tesla / phone-key / `PhoneKeyCommandReceiver`
- `systemd-sysext refresh`

Rate limits: at most one attempt cycle per resume, a 60 s debounce so the
hook and the journal watch cannot double-fire, and at most one notification
every 6 hours.

## Layout

All files live under `/etc` or `/var` so an A/B `/usr` update keeps them.

| Path | Role |
|---|---|
| `/etc/fp5/bt-resume-recovery/fp5-bt-resume-recovery` | script |
| `/etc/systemd/system-sleep/fp5-bt-resume-recovery` | record pre-suspend state; start the oneshot after resume |
| `/etc/systemd/system/fp5-bt-resume-recovery.service` | oneshot, 20 s delay then check |
| `/etc/systemd/system/fp5-bt-resume-recovery-watch.service` | follow the kernel journal |
| `/run/fp5-bt-resume-recovery/` | pre-suspend record, resume-id, lock |
| `/var/lib/fp5-bt-resume-recovery/` | last-cycle, last-notify, last-backup |

## Install

On the phone, as root, from a checkout of this directory. Needs `run0`
and Kristian’s «nå» on the phone for that prompt. Do not live-refresh a
sysext (that logs him out).

```sh
# as user fp5, from the staged tree:
sh install.sh --dry-run
run0 sh install.sh
```

`install.sh` backs up any file it would overwrite under
`/var/lib/fp5-backup/TIMESTAMP-bt-resume-recovery/`, then
`daemon-reload` and `enable --now` the watch. It does **not** start the
oneshot (no recovery cycle at install time).

## Tests

From this directory, no root and no Bluetooth hardware required:

```sh
sh run-self-test.sh
```

On the phone, before or after install, non-destructive:

```sh
# healthy path (must print no-op if hci0 is already Powered)
fp5-bt-resume-recovery --check --delay=0 --dry-run

# simulated DOWN path (no Powered/rfkill/notify changes)
fp5-bt-resume-recovery --check --delay=0 --dry-run --simulate-down
```

A real short suspend after install should leave the journal with
`hci0 is Powered; no-op` and must not cycle rfkill.

`--simulate-down` never changes Powered or rfkill. Add `--notify-test`
only if you want the real notification once.

## Rollback

```sh
run0 sh /etc/fp5/bt-resume-recovery/rollback.sh
```

Stops and disables the watch, removes or restores the installed files,
`daemon-reload`. Does not restart Bluetooth or waydroid.
