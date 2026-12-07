# WDS Event Report wakes the FP5 from suspend

Date: 7 December 2026. Status: proposal only. Nothing in this note is installed, flashed, published, or wired into the feed.

The candidate patch already sits on `fix/mm-no-bearer-event-report` as commit `01793ac` (`feed/sysext/carry/mm-fp5-no-bearer-event-report.patch`). This note is the source check against ModemManager 1.25.95, libqmi 1.38.0, and the 7 December lab QRTR census. `feed/sysext/build-sysexts.sh` and `feed/carried-fixes/manifest.yaml` are unchanged. The patch is not opt-in in the build script, and there is no TODO in that script. The deployment steps below live only in this document.

## Kort

Telefonen våkner fra dvale omtrent hvert 7. til 30. sekund fordi modemet sender WDS Event Report til ModemManager for databærere som blir stående oppe. ModemManager ber om disse meldingene ved tilkobling, men bruker dem bare til en feilsøkingslinje i loggen. Forslaget er å slutte å be om dem. Ingenting er installert eller publisert.

## Root cause

On connect, each bearer WDS client that reaches the indications step is subscribed to twelve WDS Set Event Report types. The only consumer, `event_report_indication_cb()` in `src/mm-bearer-qmi.c`, logs `got QMI WDS event report` at debug level and returns. Quick-suspend terse mode (`ModemManager --test-quick-suspend-resume`) turns off 3GPP/NAS unsolicited registration events and the single modem-level WDS "data systems" report. It never touches per-bearer clients. `mm-base-modem.h` already says terse covers the 3GPP interface only.

NetworkManager `Simple.Disconnect("/")` tears down the data bearer. That cleanup sends Set Event Report with every TLV false, so those two clients go quiet. The keep-IMS patch leaves the IMS bearer connected and logs `sparing IMS bearer`. Its surviving WDS client stays subscribed. After suspend the modem emits Event Report indications to that client every few seconds. Each one is a QRTR/GLINK interrupt and wakes the AP. Flight mode slept 137 s with zero modem GLINK IRQs, so the wakes are modem-originated. The IMS mux interface received 0 packets during the unwanted wakes, so this is not SIP traffic.

The first QMI message after `syscore_resume` in the 7 December trace was a WDS (service 1) indication, msgid `0x0001`, to the local QRTR port of that spared client.

## What the census msgids are

IDs are from libqmi 1.38.0 `data/qmi-service-wds.json` (tag 1.38.0). The same number is the request and, where one exists, the indication. `q2` is a response, `q4` is an indication.

| Decimal | Hex | Name |
| ---: | :--- | :--- |
| 1 | `0x0001` | Set Event Report (request/response) and Event Report (indication) |
| 3 | `0x0003` | Indication Register |
| 32 | `0x0020` | Start Network |
| 33 | `0x0021` | Stop Network |
| 34 | `0x0022` | Get Packet Service Status (request/response) and Packet Service Status (indication) |
| 36 | `0x0024` | Get Packet Statistics |
| 45 | `0x002D` | Get Current Settings |
| 77 | `0x004D` | Set IP Family |
| 133 | `0x0085` | Get LTE Attach Parameters |
| 140 | `0x008C` | Extended IP Config. Indication only. There is no request with this id. |
| 162 | `0x00A2` | Bind Mux Data Port |

Get Packet Statistics (36) is the 30 s bearer stats timer. It runs while the bearer is connected and the host is awake, and it is frozen in suspend. It is not the wake. Get Packet Service Status responses on the spared client match quick-resume `mm_base_bearer_sync()`, which reloads connection status. The 5 s connection-status poll is off unless udev sets `ID_MM_QMI_CONNECTION_STATUS_POLLING_ENABLE`.

## Indication TLVs seen on the wire

Set Event Report *request* TLV ids are not the same numbers as Event Report *indication* TLV ids.

| Indication TLV | Meaning | Request TLV that enables it |
| :--- | :--- | :--- |
| `0x1D` | Current data bearer technology | `0x15` |
| `0x20` | Preferred data system | `0x18` |
| `0x24` | Data systems | `0x1A` |
| `0x2A` | Extended data bearer technology | `0x1E` |

`0x20` is preferred data system. Dormancy status is indication TLV `0x18` (request `0x13`) and was not in this census. The four TLVs above are RAT and data-system reports, which matches the RAT bits toggling between reports.

The bearer helper `event_report_input_new()` enables twelve request TLVs: channel rate, data bearer technology, dormancy status, MIP status, current data bearer technology, data call status, preferred data system, EV-DO page-monitor change, data systems, uplink flow control, limited data system status, and extended data bearer technology. Transfer statistics (`0x11`) is not one of them. The handler never reads the TLVs.

## Which clients enable Set Event Report

**Per bearer, per IP family** (`mm-bearer-qmi.c`, connect). Order for one family: allocate a WDS client, Bind Mux Data Port (`0x00A2`) or bind data port, Set IP Family (`0x004D`), connect the local Packet Service Status signal and send Set Event Report (the step waits for the response; a refusal aborts the whole connect), Start Network (`0x0020`). Only if Start Network returns a packet data handle does the code send Indication Register (`0x0003`) with "report extended IP configuration change", then Get Current Settings (`0x002D`). IPv4 runs this sequence, then IPv6. On a partial success only the family with a packet data handle is stored on the bearer.

Packet Service Status is a separate GLib signal (`packet-service-status`), not Set Event Report. It is what tells the bearer the call died. Extended IP config is Indication Register, msgid 3, signal `extended-ip-config`, and it fetches PCO when the operator-reserved bit is set. Both stay in the candidate patch.

Disconnect and `reset_bearer_connection` send Set Event Report with all twelve TLVs false for each family that still has an indication id, then drop the local handler.

**Modem-level client** (`mm-broadband-modem-qmi.c`, `MM_PORT_QMI_FLAG_DEFAULT`). `common_enable_disable_unsolicited_events()` sends Set Event Report with only `data_systems` (request TLV `0x1A`, indication TLV `0x24`). The handler `wds_event_report_indication_cb` does real work: when the preferred network is 3GPP it reloads the initial EPS bearer, which issues Get LTE Attach Parameters (msgid 133). Terse mode disables this report and quick resume turns it back on. Voice Indication Register and WMS Set Event Report are not on the terse path.

## Port owners (7 December census)

One shared modem-level WDS client is allocated at modem init, so it is the lowest port. Bearer clients come later, IPv4 then IPv6. Other services (NAS, DMS, WMS, UIM, Voice) account for the gap between 16404 and 16428. Two connect-and-disconnect cycles of the data bearer explain Set Event Report responses ×4 (enable and disable, twice) together with Start, Stop, Bind Mux, Set IP Family, Indication Register, and Get Current Settings each ×2.

| Port | Owner | Confidence | Why |
| :--- | :--- | :--- | :--- |
| 16404 | Modem-level shared WDS client (`MM_PORT_QMI_FLAG_DEFAULT`), not a bearer | High | Only Set Event Report (m1) and Get LTE Attach Parameters (m133) responses, plus Event Report indications whose only TLV is `0x24`. That is `data_systems` plus the EPS reload the handler triggers. No Bind Mux, Start, Stop, or Set IP Family. Lowest port, allocated at modem init. |
| 16428 | Data bearer (qmapmux0.0) IPv4 WDS client | High that it is one family of the data bearer. Medium-high that it is IPv4. | Full connect/disconnect mix: Set Event Report ×4, Indication Register ×2, Start ×2, Stop ×2, Get Packet Statistics ×23, Get Current Settings ×2, Set IP Family ×2, Bind Mux ×2. Indications: Event Report ×52, Packet Service Status ×4, Extended IP Config ×2. IPv4 is allocated before IPv6 and the two ports are consecutive. Both families use the same message set, so v4 versus v6 is from order. |
| 16429 | Data bearer IPv6 WDS client | Same as 16428 | Same pattern. Event Report indications ×48. |
| 16431 | IMS bearer (profile 2, qmapmux0.1) surviving WDS client, the IPv6 one | High that it is the spared IMS client that stayed up. Medium-high that it is IPv6. | No in-window setup (no m1, m3, m32, m33, m45, m77, m162). Only Get Packet Service Status responses ×2 (resume sync), Get Packet Statistics ×20 (30 s poll), and Event Report indications ×68. keep-IMS never disconnects it, so Set Event Report is never cleared. The failed IPv4 start does not leave that family as the connected client. |
| likely 16430, silent, absent from the census | IMS IPv4 WDS client cached on the QMI port after the failed start | Medium | See the next section. Registration does not stay enabled. |

16404 does not need a code change. Terse already disables its report. The residual `q4 m1 ×4` with only TLV `0x24` is after resume, when terse turns data systems back on. The first post-resume packet went to 16431, not 16404.

## Failed IMS IPv4 start does not keep the registration

IPv4 start fails with `pdn-ipv4-call-disallowed`. Set Event Report is enabled *before* Start Network. The packet data handle stays 0, so the indication ids are not moved onto the bearer. `connect_context_free()` then sends Set Event Report with all twelve TLVs false and disconnects the local handler. `mm-bearer-qmi.c` never calls `mm_port_qmi_release_client()`. The QMI port caches the client, so the QRTR socket can remain with no further messages and would be missing from a message census. The port gap before 16431 matches that. The registration itself is cleared. Medium confidence on the silent client; the clear is what the source does.

## imsd does not hold these clients

Catcraft imsd 0.3.12 and its oFono bridge do not open a standing QMI WDS client. Bearer creation is `mmcli --create-bearer` in `packaging/ims-pdn-up.sh` (profile id 2, IPv6). The daemon's `qmicli` use is UIM AKA, not WDS. `ofonod.cpp` has no QMI client.

`imsd-pcscf` does open one short-lived raw `AF_QIPCRTR` WDS socket. The messages in `interfaces/Imsd-Qmi.cppm` are Get Packet Service Status (`0x0022`), Get Profile Settings (`0x002B`), Get Current Settings (`0x002D`), Set IP Family (`0x004D`), and Bind Mux Data Port (`0x00A2`). It never sends Set Event Report or Start/Stop Network. `ims-pdn-up.sh` runs it once after the PDN is up and the socket closes. It is not one of the four persistent ports. The installed artifact set under `artifacts/imsd-0.3.12` is imsd, imsd-dialerd, imsd-media, and imsd-ofonod. The live tree also has `/opt/fp5-imsd/bin/imsd-pcscf`, and that binary is still a one-shot.

## Upstream

`src/mm-bearer-qmi.c` on ModemManager main (GitHub mirror `linux-mobile-broadband/ModemManager`, file fetched 7 December 2026) is byte-identical to 1.25.95 (3019 lines). The last commit that touched the file is `f7897daeb5` (2025-07-07), a bearer-counting move. Mirror head at fetch was `2c0ecd73fc` (2026-11-17). A GitHub issue search for this wake returned nothing. Older context, not this bug: libqmi issue 67 (a modem crash if an event report arrives during suspend) and ModemManager issue 321 (quick suspend/resume). The log-only handler was added in 2017 with the comment that nothing is done with the events yet. gitlab.freedesktop.org was behind a bot wall and was not fetched. The GitHub raw file was.

## Chosen patch

File: `feed/sysext/carry/mm-fp5-no-bearer-event-report.patch` (already committed as `01793ac`). Subject: `bearer-qmi: don't enable WDS event report indications`.

```
src/mm-bearer-qmi.c | 194 +--------------------------------------------------
1 file changed, 4 insertions(+), 190 deletions(-)
```

`git apply --stat` agrees: 4 insertions, 190 deletions. The patch was not rewritten after the compile check.

It removes the per-bearer event-report indication ids, the handler, `event_report_input_new()`, the setup, and the cleanup. `CONNECT_STEP_ENABLE_INDICATIONS_IPV4` and `_IPV6` still connect the Packet Service Status signal, then increment the step and fall through into Start Network. That fall-through is correct: the signal connect is synchronous, and the old code returned only to wait for Set Event Report. Indication Register for extended IP config still runs after a successful Start Network (`register_for_wds_indication()`, msgid `0x0003`). Disconnect and `reset_bearer_connection` no longer send the event-report cleanup, because there is nothing left to clear. Connect no longer fails if the modem would have refused Set Event Report. The modem-level client is untouched.

Checked on a copy of the Debian 1.25.95 tree, in the same order `build-mm.sh` uses:

1. `mm-9317cbc4.patch`
2. `mm-fp5-keep-ims-bearer.patch` (does not touch `mm-bearer-qmi.c`)
3. `mm-fp5-no-bearer-event-report.patch`

All three applied cleanly. After the third patch, `mm-bearer-qmi.c` has no `event_report_` symbols. `packet-service-status` and `extended-ip-config` are still there.

A running daemon must be restarted. Bearers reconnect under the new process, which never subscribes. The patch does not send a disable to a client the old binary already subscribed. The old QRTR sockets close when that process exits.

### Alternative, not implemented

Extend terse so that, before the sleep inhibitor drops, every connected bearer WDS client gets Set Event Report with the twelve TLVs false, and quick resume turns them back on. That keeps the awake debug log and is easier to argue upstream, because `mm-base-modem.h` already invites extending terse past the 3GPP interface. It needs a new bearer hook and more code than the wake requires. Setting the twelve TLVs to false while leaving the call in place is the same as not subscribing: the handler only logs. The drop-the-registration patch is the smaller root-cause change, so it stays the candidate.

## Build check

Native x86_64 compile only. Not an arm64 phone binary, not a sysext, not packaged, not installed. `build-sysexts.sh` installs the prebuilt `carry/ModemManager`. It does not compile. The arm64 path is `build-mm.sh` inside `debian:sid` and was not run. Desk libqmi is 1.38.0, the same as the phone. Desk glib is 2.90.2. The phone package is 2.90.1-2. Compiler: gcc 16.2.1. This proves the stack compiles. It does not prove the phone binary.

Source: Debian `modemmanager` 1.25.95-1 orig already on disk (`modemmanager_1.25.95.orig.tar.xz`, sha256 `4d93ffd677b4c9f7f773197a77bfe2cc40f3a6fea94409f91ffd51dd7c20c64d`). This host has no `dpkg`. The tree was copied to `/tmp/mm-wds-build/modemmanager-1.25.95`, the two existing patches were reversed and reapplied in production order, then the candidate was applied. meson 1.12.1 and ninja 1.13.2 came from a venv at `/tmp/mm-wds-venv` (system pip is externally managed).

```
python3 -m venv /tmp/mm-wds-venv
/tmp/mm-wds-venv/bin/pip install meson ninja
export PATH="/tmp/mm-wds-venv/bin:$PATH"
cd /tmp/mm-wds-build/modemmanager-1.25.95
rm -rf /tmp/mm-wds-build/build
meson setup /tmp/mm-wds-build/build . \
  --buildtype=debugoptimized \
  -Dgtk_doc=false -Dintrospection=false -Dvapi=false -Dman=false \
  -Dtests=false -Dbash_completion=false -Dpolkit=permissive \
  -Dsystemd_suspend_resume=true -Dqmi=true -Dqrtr=true -Dmbim=true
ninja -C /tmp/mm-wds-build/build src/ModemManager
```

Do not pass `-Ddist_version=1.25.95-1`. meson writes the value straight into `config.h` as `#define MM_DIST_VERSION 1.25.95-1`, which is not valid C. An empty `dist_version` leaves `MM_DIST_VERSION` undefined and `mm-context.h` falls back to `VERSION`. A first setup with that flag failed in `mm-base-manager.c` and `main.c`. `meson configure … -Ddist_version=` and a second ninja succeeded. That is a desk flag mistake, not a patch bug.

Result, 7 December 2026: exit 0. `mm-bearer-qmi.c` rebuilt with no warnings. Tests were off, so the keep-IMS unit test was not built. The keep-IMS sources are in the daemon.

| | |
| :--- | :--- |
| Path | `/tmp/mm-wds-build/build/src/ModemManager` |
| Type | ELF 64-bit LSB pie, x86-64, dynamically linked, with debug info, not stripped |
| Size | 8654656 bytes |
| BuildID | `13dfb6c7f9ca7198d7fe758c4fc84bc61f3182e8` |
| sha256 | `d907d6356bd2af0532819de5fd0499d9ad841dd7ecb30e07b5c3e896ba368f81` |

Strings: `got QMI WDS event report` is absent. `sparing IMS bearer %s` is present. `data systems update, preferred network: %s` is present. Undefined WDS event-report symbols left in the binary are the modem-level set: `qmi_message_wds_set_event_report_input_set_data_systems` and `wds_event_report_indication_cb`. The twelve bearer TLV setters are gone.

## Deployment (not done)

Ship it later as the next `fp5-modemmanager` sysext, on top of the current daemon. Do not drop the sysext. The official image package stays `modemmanager` 1.25.95-1. The sysext overlays `/usr/sbin/ModemManager`.

When that build actually happens:

1. Rebuild with the aarch64 path in `/home/kb/volte-suspend-20261121/mm-build/build-mm.sh`: Debian 1.25.95-1, then `mm-9317cbc4.patch`, then `mm-fp5-keep-ims-bearer.patch`, then `mm-fp5-no-bearer-event-report.patch`.
2. Replace `feed/sysext/carry/ModemManager`. Update `carry/SHA256SUMS`, `carry/PROVENANCE.md`, and `carry/README.fp5-modemmanager`. Record the arm64 sha256 there. The desk sha256 above is not that binary.
3. In `build-sysexts.sh`, install the new patch next to the other two under `usr/share/doc/fp5-modemmanager/`. Today that script copies only `mm-9317cbc4.patch` and `mm-fp5-keep-ims-bearer.patch`.
4. Add a carried-fixes item after the binary and the doc patch are in the sysext. Adding the item earlier makes `scripts/check-carried-fixes --profile daily` fail.
5. Restart ModemManager so bearers come back on the new process.

`feed/sc7280/stage-release.sh` runs `scripts/check-carried-fixes --profile daily --sysext-dir --uki` before upload. The ModemManager checks look at the sysext payload. The UKI is on that command line because other items read UKI sections (cmdline, dtb, initrd, `.linux`). The UKI does not contain this daemon.

`check_bytes()` accepts `contains` and `warn_contains` only. It has no `absent` key (`absent` exists for `uki-cmdline` and `uki-linux`). The patch removes `got QMI WDS event report` and adds no new log string, so a binary contains-check cannot prove the new behavior. Suggested item, once the files are really in the sysext:

- `kind: text` on `usr/share/doc/fp5-modemmanager/mm-fp5-no-bearer-event-report.patch`, containing `don't enable WDS event report indications`.
- Keep the existing `sparing IMS bearer` byte check on `usr/sbin/ModemManager`, so keep-IMS is still required.

An `absent` key on the byte check would be a later checker change. It is not part of this branch.

Current carry binary, the rollback target, sha256 `fc7239de5ebe5b96b2f132de8ad40607cd175fc20b2283f096f6654d7efbf95f` (Debian 1.25.95-1 + 9317cbc4 + keep-IMS, built 21 November 2026). `carry/SHA256SUMS` does not list the event-report patch. Extra files in `carry/` do not fail `sha256sum -c`. That check still passes.

## On-phone verification (later, read-only)

Do this only after a future sysext install and an MM restart. Not part of this branch.

1. Suspend. `journalctl` lines `Timekeeping suspended` should show gaps past 30 s, ideally minutes, instead of the 7–30 s cycle.
2. Modem GLINK IRQ count across a suspend should stay near the flight-mode baseline (137 s, zero modem GLINK IRQs).
3. A QRTR trace on `qrtr_endpoint_post` during the suspended window should show no WDS service 1, msgid `0x0001` indications to bearer client ports. The modem-level client may still get TLV `0x24` after resume, when terse re-enables data systems. Those must not appear while the AP is suspended.
4. keep-IMS still logs `sparing IMS bearer`, and the IMS bearer stays connected.
5. Place an incoming VoLTE call and an SMS while the phone is suspended. Both should still wake it. See the next section.
6. Rollback is the previous `fp5-modemmanager` raw whose daemon sha256 starts `fc7239de`. Replacing the whole sysext with nothing also removes keep-IMS and 9317cbc4.

## VoLTE and SMS wake

Risk of losing those wakes is low.

- SMS arrives as WMS Set Event Report (`new_mt_message_indicator` in `mm-broadband-modem-qmi.c`). Terse does not disable it. The candidate does not touch WMS.
- Circuit-switched and QMI voice stay on Voice Indication Register (`call_notification_events`, `supplementary_service_notification_events`) and the all-call-status callback. Terse does not disable Voice.
- An IMS INVITE is an IP packet on the IMS rmnet device. That interrupt is independent of WDS Event Report. imsd does not consume WDS Event Report. The 7 December wakes happened with 0 packets on the IMS mux.
- The bearer still learns that the call died from Packet Service Status indications, which the patch keeps. The removed handler never parsed the event-report TLVs, so no bearer state was coming from them.

Which of Voice all-call-status or the SIP packet actually wakes a real incoming VoLTE call was not measured. Both paths stay. Residual risk: a flood of Packet Service Status (`0x0022`) or Extended IP Config (`0x008C`) could still wake the AP. In this census those were rare (around data-bearer connect and disconnect). The spared IMS client had no `q4 m34` and no `q4 m140`.

## Draft upstream text (do not post)

Title: QMI bearer WDS Set Event Report stays enabled across quick suspend and wakes the AP

ModemManager subscribes each connected QMI WDS bearer client to twelve Set Event Report types in `mm-bearer-qmi.c` (`event_report_input_new()`). `event_report_indication_cb()` only logs. Packet Service Status and the extended-IP-config bit of Indication Register are the signals the bearer actually uses.

Quick suspend (`--test-quick-suspend-resume`) sets terse mode. `mm-base-modem.h` documents that terse disables unsolicited events on the 3GPP interface only. In `mm-broadband-modem-qmi.c` that includes the modem-level WDS Set Event Report (`data_systems` only). Per-bearer subscriptions are left on for any bearer that stays connected. On a Qualcomm QRTR modem those Event Report indications are GLINK wakeups, a few seconds apart, so the AP never stays in suspend. A bearer that is disconnected does get Set Event Report cleared. A bearer that is intentionally left up (for example an IMS PDN) does not.

`src/mm-bearer-qmi.c` on main matches the 1.25.95 file. Two options: stop subscribing in the bearer, since the handler has been log-only since 2017, or extend terse to clear and restore the bearer subscription around suspend. The first is smaller. The second keeps the debug log while the system is awake.

## Open questions

- The silent IMS IPv4 client (inferred port 16430) is medium confidence. The message census cannot see a socket that sends nothing. The source does clear its event-report registration.
- If a future ModemManager starts using these TLVs for bearer-technology updates, this patch has to be rebased. The file is unchanged on main today.
- The on-phone checks above are not done. This branch does not touch the phone.
- No arm64 binary was produced, so there is no phone-daemon sha256 yet.
- Whether the modem would still emit Event Report if only Packet Service Status were subscribed was not tested on hardware. They are different messages, and the IMS client’s Packet Service Status indications were not the flood.
- Desk glib 2.90.2 versus phone glib 2.90.1-2. The compile check is not an ABI match for the phone.
