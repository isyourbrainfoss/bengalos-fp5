# fp5-gtk3 0.26.1205.1

Sysext that replaces `libgdk-3.so.0.2420.32` so a Wayland seat capability
drop cannot free a `GdkDevice` that a `GtkGesture` is still holding.

The phone runs Debian `gtk+3.0` `3.24.52-3` (`libgtk-3-0t64`). That GDK
frees the pointer slave and the touch master in `seat_handle_capabilities()`
when phoc removes `WL_SEAT_CAPABILITY_POINTER` or `WL_SEAT_CAPABILITY_TOUCH`,
without ending the press. Phosh then segfaults in
`gtk_widget_device_is_shadowed()` from `gtk_grab_add()` (HdySwipeTracker on
resume). gtk-3-24 HEAD does not fix this. The only `gdkdevice-wayland.c`
change after 3.24.52 is `a9f4db32` (MR 9956), which ends an implicit grab
on pointer leave and does not run on a capability change.

## Patch

`patches/0001-wayland-Finish-in-flight-presses-before-removing-seat-.patch`

Applies to 3.24.52. On current gtk-3-24 HEAD the same diff applies with a
13-line offset. No `gtkgesture.c` change: the patch emits both the
`GDK_TOUCH_CANCEL` and the emulated `GDK_BUTTON_RELEASE`, which is what
clears the NULL pointer sequence `gtk_widget_real_touch_event()` created.

## Library build

Inside a `debian:forky` arm64 container, with the Debian source unpacked
and the patch applied to `gdk/wayland/gdkdevice-wayland.c`:

```sh
export DEB_BUILD_MAINT_OPTIONS=hardening=+all
export DEB_LDFLAGS_MAINT_APPEND=-Wl,-O1
eval "$(dpkg-buildflags --export=sh)"
meson setup build --prefix=/usr --libdir=lib/aarch64-linux-gnu \
  --buildtype=plain --default-library=shared \
  -Dx11_backend=true -Dwayland_backend=true -Dbroadway_backend=true \
  -Dprofiler=true -Dcolord=yes -Dcloudproviders=true \
  -Dintrospection=false -Dinstalled_tests=false \
  -Dman=false -Dgtk_doc=false -Ddemos=false -Dexamples=false -Dtests=false \
  -Dprint_backends=cups,file -Dbuiltin_immodules=all
ninja -C build gdk/libgdk-3.so.0.2420.32
```

`introspection` is off because it does not change `libgdk` symbols and the
scanner is not needed for this one library. The other flags match
`debian/rules`. Profiler uses static `sysprof-capture`, so it adds no
`NEEDED` entry. Ship the stripped versioned library only. The base image
already provides `libgdk-3.so.0`.

## Image

```sh
sysext/fp5-gtk3/build-sysext.sh /path/to/libgdk-3.so.0.2420.32 \
  fp5-gtk3_0.26.1205.1.raw
```

EROFS, compat SB_CHKSUM MTIME, blocksize 12, LZ4, uuid all zeros.
`extension-release.fp5-gtk3_0.26.1205.1` is the four lines the other fp5
sysexts use (`ID`, `VERSION_ID`, `ARCHITECTURE`, `SYSEXT_SCOPE`).

The image shares no path with the other fp5-* 0.26.1205.1 sysexts.
`BengalOS-waydroid-sysext` is a full `/usr` tree and contains the stock
`libgdk-3.so.0.2420.32` (same bytes as the base image). systemd 262 stacks
extensions in reverse version-sort order, so `fp5-gtk3` sits above that
image and the patched library is the one that is visible. `fp5-waydroid-fix`
sorts above `fp5-gtk3` and does not ship this library.
