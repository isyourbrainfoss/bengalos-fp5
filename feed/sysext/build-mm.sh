#!/bin/bash
# Cross-build the carried ModemManager (Debian 1.25.95-1 + 9317cbc4 + keep-ims + no-bearer-event-report) for arm64.
# usage: build-mm.sh new|ref   (inside debian:sid amd64; /w = a dir holding src/modemmanager_1.25.95* (dsc, orig, debian tarballs),
#   mm-9317cbc4.patch, mm-fp5-keep-ims-bearer.patch and mm-bearer-qmi-no-event-report.patch (= carry/mm-fp5-no-bearer-event-report.patch), out/)
#   docker run --rm -v "$W":/w debian:sid bash /w/build-mm.sh new      -> /w/out/ModemManager.new (stripped, 0755)
# ref = same without the no-bearer-event-report patch (the 21 Nov carried set), for A/B diffs.
set -euxo pipefail
V=$1
export DEBIAN_FRONTEND=noninteractive
if [ ! -f /tmp/.deps ]; then
dpkg --add-architecture arm64
cat > /etc/apt/sources.list.d/debian.sources <<S
Types: deb deb-src
URIs: http://deb.debian.org/debian
Suites: sid experimental
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
S
apt-get update
apt-get install -y --no-install-recommends crossbuild-essential-arm64 dpkg-dev meson ninja-build pkgconf python3 \
  libglib2.0-dev-bin gettext ca-certificates patch xsltproc binutils-aarch64-linux-gnu \
  libglib2.0-dev:arm64 libgudev-1.0-dev:arm64 libpolkit-gobject-1-dev:arm64 libsystemd-dev:arm64 libudev-dev:arm64 \
  libdbus-1-dev:arm64 systemd-dev
apt-get install -y --no-install-recommends -t experimental libqmi-glib-dev:arm64 libmbim-glib-dev:arm64 libqrtr-glib-dev:arm64 || \
apt-get install -y --no-install-recommends libqmi-glib-dev:arm64 libmbim-glib-dev:arm64 libqrtr-glib-dev:arm64
dpkg-query -W libglib2.0-dev:arm64 libqmi-glib-dev:arm64 libmbim-glib-dev:arm64 libqrtr-glib-dev:arm64 libgudev-1.0-dev:arm64 libsystemd-dev:arm64 libc6-dev:arm64 | tee /w/out/$V.deps.txt
touch /tmp/.deps
fi
[ -d /w/src/modemmanager-1.25.95 ] || (cd /w/src && dpkg-source -x modemmanager_1.25.95-1.dsc)
rm -rf /w/work-$V; cp -a /w/src/modemmanager-1.25.95 /w/work-$V; cd /w/work-$V
patch -p1 --forward < /w/mm-9317cbc4.patch
patch -p1 --forward < /w/mm-fp5-keep-ims-bearer.patch
if [ $V = new ]; then patch -p1 --forward < /w/mm-bearer-qmi-no-event-report.patch; fi
export DEB_BUILD_MAINT_OPTIONS=hardening=+all
eval "$(dpkg-architecture -aarm64 -s 2>/dev/null)"
export CFLAGS="$(dpkg-buildflags --get CFLAGS)" CPPFLAGS="$(dpkg-buildflags --get CPPFLAGS)" LDFLAGS="$(dpkg-buildflags --get LDFLAGS)"
cat > /tmp/cross.ini <<C
[binaries]
c = 'aarch64-linux-gnu-gcc'
cpp = 'aarch64-linux-gnu-g++'
ar = 'aarch64-linux-gnu-ar'
strip = 'aarch64-linux-gnu-strip'
pkg-config = 'aarch64-linux-gnu-pkg-config'
[host_machine]
system = 'linux'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
C
rm -rf /w/out/bld-$V /w/out/stage-$V
meson setup /w/out/bld-$V --cross-file /tmp/cross.ini --prefix=/usr --sysconfdir=/etc --localstatedir=/var \
  --libdir=lib/aarch64-linux-gnu --libexecdir=lib/aarch64-linux-gnu --buildtype=plain --wrap-mode=nodownload \
  -Dgtk_doc=false -Ddbus_policy_dir=/usr/share/dbus-1/system.d -Dpolkit=permissive -Dvapi=false -Dintrospection=false -Dbash_completion=false
ninja -C /w/out/bld-$V
DESTDIR=/w/out/stage-$V ninja -C /w/out/bld-$V install
aarch64-linux-gnu-strip --strip-unneeded --remove-section=.comment --remove-section=.note -o /w/out/ModemManager.$V /w/out/stage-$V/usr/sbin/ModemManager
chmod 0755 /w/out/ModemManager.$V
sha256sum /w/out/ModemManager.$V
