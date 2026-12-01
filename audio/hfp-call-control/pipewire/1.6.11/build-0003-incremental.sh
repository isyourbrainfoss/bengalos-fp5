#!/bin/bash
# Incremental rebuild of libspa-bluez5.so with 0001+0002+0003 on the tree
# that build-1611.sh (branch fix/hfp-spa-1.6.11) left in /w/src/pipewire-1.6.11
# (0001+0002 applied, obj-aarch64-linux-gnu configured). Apply 0003 there
# first (patch -p1), then on the desk:
#   docker run --rm -e HOSTUID=$(id -u) -e HOSTGID=$(id -g) \
#     -v ~/fp5-spa-1611:/w debian:forky bash /w/chld-build.sh
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
sed -i "s/^Types: deb$/Types: deb deb-src/" /etc/apt/sources.list.d/debian.sources
dpkg --add-architecture arm64
apt-get update -qq
apt-get install -y -qq build-essential crossbuild-essential-arm64 dpkg-dev meson ninja-build ca-certificates binutils-aarch64-linux-gnu >/dev/null
apt-get build-dep -y -qq -a arm64 --arch-only pipewire=1.6.11-2 >/dev/null
cd /w/src/pipewire-1.6.11
ninja -C obj-aarch64-linux-gnu spa/plugins/bluez5/libspa-bluez5.so > /w/chld-build.log 2>&1 || { tail -60 /w/chld-build.log; exit 1; }
cp obj-aarch64-linux-gnu/spa/plugins/bluez5/libspa-bluez5.so /w/libspa-bluez5.so.chld.unstripped
aarch64-linux-gnu-strip --strip-unneeded -o /w/libspa-bluez5.so.chld /w/libspa-bluez5.so.chld.unstripped
cd /w
O=official/usr/lib/aarch64-linux-gnu/spa-0.2/bluez5/libspa-bluez5.so
P=libspa-bluez5.so.chld
sha256sum "$O" libspa-bluez5.so.patched "$P" libspa-bluez5.so.chld.unstripped | tee chld.sha256
diff <(aarch64-linux-gnu-nm -D --defined-only "$O" | awk '{print $3}' | sort) <(aarch64-linux-gnu-nm -D --defined-only "$P" | awk '{print $3}' | sort) && echo SAME_EXPORTS
diff <(aarch64-linux-gnu-nm -D --undefined-only libspa-bluez5.so.patched | awk '{print $2}' | sort) <(aarch64-linux-gnu-nm -D --undefined-only "$P" | awk '{print $2}' | sort) && echo SAME_IMPORTS_AS_INSTALLED
diff <(aarch64-linux-gnu-readelf -d "$O" | grep NEEDED) <(aarch64-linux-gnu-readelf -d "$P" | grep NEEDED) && echo SAME_NEEDED
comm -13 <(strings -n8 libspa-bluez5.so.patched | sort -u) <(strings -n8 "$P" | sort -u) | tee chld-only-strings.txt
chown -R "${HOSTUID:-0}:${HOSTGID:-0}" /w
