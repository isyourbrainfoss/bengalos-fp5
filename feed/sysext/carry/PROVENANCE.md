# Carry inputs (local FP5 add-ons that used to be re-pinned by hand for every BengalOS version)

| File | sha256 (prefix) | Source |
|---|---|---|
| ModemManager | 8d30e751… | Debian modemmanager 1.25.95-1 + upstream 9317cbc4 (MM#1110) + local mm-fp5-keep-ims-bearer + local mm-fp5-no-bearer-event-report, built 7 Dec 2026 by feed/sysext/build-mm.sh (debian:sid arm64 cross, libqmi 1.38.0-1, glibc 2.43-8; build-id c28e89a0). Previous: fc7239de… (21 Nov 2026, same without the no-bearer-event-report patch). The same recipe today gives 2bce47d4… for the previous patch set, so the toolchain drifted; only mm-bearer-qmi.c.o's .text differs between the two builds today. The 15 Nov binary (e43649ed…, fp5-modemmanager_0.26.1115.1–0.26.1118.1) did not spare the IMS bearer. |
| mm-9317cbc4.patch | | the upstream fix applied |
| mm-fp5-keep-ims-bearer.patch | | Simple.Disconnect("/") skips an IMS bearer (apn-type IMS, APN "ims", or profile-id 2). Explicit disconnect, DeleteBearer and modem disable still drop it. |
| mm-fp5-no-bearer-event-report.patch | | `src/mm-bearer-qmi.c` only: the QMI bearer no longer enables WDS Set Event Report indications (twelve TLVs) and the event_report_indication_cb handler is gone. Packet Service Status stays. Stops the ~23 s modem wake in suspend (DES-60). Applies after the two patches above. |
| README.fp5-modemmanager | | template, @V@ = BengalOS VERSION_ID |
| libphosh-plugin-frunk-quick-setting.so | ce44d0dc… | isyourbrainfoss/waydroid-host-stack fbd3236 `packaging/phosh-frunk-qs` (zig cc, aarch64-linux-gnu.2.36, phosh e4949f0 headers); same file as packaging/fp5-frunk-link/files/ |
| frunk-quick-setting.plugin, tesla-frunk-symbolic.svg | 3bb16fbe…, 9a688371… | waydroid-host-stack packaging/phosh-frunk-qs |

Pinned by SHA256SUMS (fp5-feed-auto preflight). Gates per version (fail closed = version not published):
official `modemmanager` package must be 1.25.95-1 and `phosh` upstream 0.59.0 (the plugin embeds PhoshQuickSetting's
instance struct; a new phosh needs a plugin rebuild), and every undefined symbol must resolve against the new /usr
(ModemManager: its DT_NEEDED closure; plugin: /usr/libexec/phosh + closure).

The first publish of this daemon fails `container-checks.sh`: the carry payload is compared to the previous
published fp5-modemmanager and there is no reviewed-manifest escape (official sysexts have one). The next version
with the same binary passes. `35-fp5-modemmanager.transfer` is unchanged. `fp5-feed-auto.sh` still tells the
operator to drop fp5-modemmanager if official modemmanager leaves 1.25.95-1 because 9317cbc4 landed; that advice
is stale for this patch. Keep the sysext and rebase the IMS spare onto the newer daemon instead.
