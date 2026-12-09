# gvc NULL active_profile (fix/gvc-null-active-profile)

Phosh and gsd-media-keys crashed with SIGSEGV on resume from suspend
(7 Dec 2026, 21:32:45 and 21:46:11). The crash is in the bundled
libgnome-volume-control (gvc), `update_card()` in gvc-mixer-control.c:
`info->active_profile->name` is dereferenced without a NULL check
(phosh+0x130ef0: `ldr x0,[x28,#0x30]; ldr x1,[x0]`, offset 0x30 =
offsetof(pa_card_info, active_profile)).

## Trigger

Both crashes came right after an mpris-proxy "Bluetooth Transport ...
removed" (A2DP) and pipewire-pulse
`card N port 0/1/2 profiles inconsistent (0 < 2)`. libpulse only sets
`pa_card_info.active_profile` when the active profile name matches one of
the card's profiles (src/pulse/introspect.c). With 0 profiles it stays
NULL. Kristian saw the Bluetooth earbuds trying to connect during the wake.

## Patch

`../fp5-phosh/patches/0002-gvc-avoid-null-active-profile.patch` (same file in
`../fp5-gsd-media-keys/patches/`), the same change as GNOME
libgnome-volume-control MR !38:

```c
- is_default = (g_strcmp0 (pi.name, info->active_profile->name) == 0);
+ is_default = (info->active_profile != NULL &&
+               g_strcmp0 (pi.name, info->active_profile->name) == 0);
...
- gvc_mixer_card_set_profile (card, info->active_profile->name);
+ if (info->active_profile != NULL)
+         gvc_mixer_card_set_profile (card, info->active_profile->name);
```

These are the only two `info->active_profile->` dereferences in either gvc
copy (phosh subproject d2442f4, gsd 51.0-2 subproject).

## Sysexts

- `../fp5-phosh/`: repacks the installed fp5-phosh_0.26.1205.1 (Phosh
  726bf753 + 0001 invalid-scale patch + resume helpers) with only
  /usr/libexec/phosh rebuilt.
- `../fp5-gsd-media-keys/`: new sysext with a rebuilt
  /usr/libexec/gsd-media-keys (Debian gnome-settings-daemon 51.0-2 + the
  same gvc patch). gsd-media-keys links gvc statically and crashed in the
  same two events.

Install and rollback: `install.sh`, `rollback.sh`. They do not run
`systemd-sysext refresh`; reboot to activate. Not installed; needs
Kristian's yes.
