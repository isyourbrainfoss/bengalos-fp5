# fp5-gsd-power 0.26.1205.1

Sysext that replaces `/usr/libexec/gsd-power` so an unattended resume does
not leave the idle mode stuck, and does not turn the screen on.

The phone runs Debian `gnome-settings-daemon` `51.0-2`. Stock
`handle_resume_actions()` only calls `enable_monitors()` and
`inhibit_suspend()`. `current_idle_mode` stays at sleep, blank, or dim, and
`idle_set_mode()` then drops later watches (`Not going to 'less idle'
mode`). The same function is on the 51.1 tag. Git master still does this,
with the unblank helper renamed to `backlight_enable()`.

## Patch

`patches/0001-power-re-arm-idle-mode-on-resume-without-unblanking.patch`

On resume, if `current_idle_mode` is not normal, set it back to normal
without calling `idle_set_mode(NORMAL)` (that turns the panel on) and call
`idle_configure()` while the session is active so the dim, blank, and sleep
watches are added again.

`enable_monitors()` runs only when no user-active watch is armed. Leaving
normal installs that watch. The power key is input, so
`idle_became_active_cb()` still calls `idle_set_mode(NORMAL)` and the screen
comes on. A modem or RTC wake has no input, so the screen stays off.
`GetIdletime` is not used: Phosh returns `NotSupported` and the
gnome-desktop wrapper reports 0. `LidClosed` is not used as a "has a lid"
test: systemd always exports it.

Opening the lid calls `enable_monitors()`. A phone has no lid transition.

Applies to Debian 51.0-2 and to the identical upstream 51.0 and 51.1
`gsd-power-manager.c`. On current master the second hunk does not apply
until `enable_monitors` is read as `backlight_enable`.

## This replaces the kill-and-respawn unit

`/etc/systemd/system/fp5-gsd-power-idle-rearm.service` runs
`pkill -KILL -u fp5 -x gsd-power` one second after resume. That is not in
this sysext and it is not deleted from the phone by installing the image.
Once this binary is the one that is running, disable that unit. A respawned
`gsd-power` starts in normal mode and its startup calls `enable_monitors()`,
which is the screen turning on about 23 seconds after a silent wake.

The carried-fixes item `gsd-power-idle-rearm` is `required: true` and checks
that this unit is enabled. That check is on-device, so
`check-carried-fixes-sysexts` does not fail when this raw is added. After
the unit is disabled on the phone, that manifest item has to stop requiring
`state: enabled`. One way is to drop the item, or set `required: false` and
point `where` at this sysext. Do that in the same change that disables the
unit, not before this binary is installed.

## Binary build

Inside a `debian:forky` `--platform linux/arm64` container, Debian 51.0-2
source, patch applied:

```sh
export DEB_BUILD_MAINT_OPTIONS=hardening=+all
export DEB_LDFLAGS_MAINT_APPEND='-Wl,-z,defs -Wl,-O1 -Wl,--warn-unresolved-symbols'
export DEB_LDFLAGS_MAINT_STRIP='-Wl,-Bsymbolic-functions'
eval "$(dpkg-buildflags --export=sh)"
meson setup build --prefix=/usr --libdir=/usr/lib --buildtype=plain
ninja -C build plugins/power/gsd-power
strip --strip-unneeded --remove-section=.comment plugins/power/gsd-power
```

`--libdir=/usr/lib` matches `debian/rules`. The ninja binary still has
RUNPATH `$ORIGIN/../../gnome-settings-daemon`. `meson install`, or
`patchelf --set-rpath /usr/lib/gnome-settings-daemon-51` before strip,
is what matches the Debian package. `--as-needed` is the Debian gcc
default, which is why `libgudev` and `libm` are not NEEDED. Keep
`.note.gnu.build-id`. Do not ship a binary whose mtime was preserved
across `cp -a`: ninja will skip the rebuild and the "patched" file is
still the stock objects.

## Image

```sh
sysext/fp5-gsd-power/build-sysext.sh /path/to/gsd-power \
  fp5-gsd-power_0.26.1205.1.raw
```

EROFS, compat SB_CHKSUM MTIME, blocksize 12, LZ4 HC, uuid all zeros.
`extension-release.fp5-gsd-power_0.26.1205.1` is the four lines the other
fp5 sysexts use (`ID`, `VERSION_ID`, `ARCHITECTURE`, `SYSEXT_SCOPE`).

The only executable path is `usr/libexec/gsd-power` (mode 0755).
Stock `gsd-power` lives in the base OS `/usr`. It is not in any other
0.26.1205.1 sysext. `BengalOS-waydroid-sysext` is a GPT image; its EROFS
at offset 1 MiB does not contain `usr/libexec/gsd-power`. systemd 262
stacks extensions in reverse version-sort order. `fp5-waydroid-fix`
sorts above this name and does not ship this path, so it does not hide
the file.
