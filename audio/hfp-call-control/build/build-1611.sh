#!/bin/bash
# debian:forky amd64 -> arm64: pipewire 1.6.11-2 libspa-bluez5.so + fp5 patches 0001+0002
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive
if [ -f /etc/apt/sources.list.d/debian.sources ]; then
  sed -i "s/^Types: deb$/Types: deb deb-src/" /etc/apt/sources.list.d/debian.sources
fi
dpkg --add-architecture arm64
apt-get update -qq
apt-get install -y -qq build-essential crossbuild-essential-arm64 devscripts dpkg-dev quilt ca-certificates >/dev/null
cd /w
apt-get download libspa-0.2-bluetooth:arm64=1.6.11-2
dpkg-deb -x libspa-0.2-bluetooth_1.6.11-2_arm64.deb official
sha256sum official/usr/lib/aarch64-linux-gnu/spa-0.2/bluez5/libspa-bluez5.so | tee official.sha256
# must match the lab FP5 stock plugin
grep -q '^fb77317b6a8e4d54185ee597c3e7c823fb48d8bddba3d3c1d413f017c3a62690 ' official.sha256 \
  || { echo "official 1.6.11-2 hash does not match phone stock fb77317b…"; cat official.sha256; exit 1; }
rm -rf src && mkdir src && cd src
apt-get source -qq pipewire=1.6.11-2
apt-get build-dep -y -qq -a arm64 --arch-only pipewire=1.6.11-2 >/dev/null
cd pipewire-1.6.11
# Prefer the 1.6.11-adjusted patches (clean apply). Fall back to /w copies.
P1=/w/1.6.11/0001-bluez5-native-backend-make-the-ModemManager-service-.patch
P2=/w/1.6.11/0002-bluez5-fp5-car-call-control-diagnostics-and-hangup-fallback.patch
[ -f "$P1" ] || P1=/w/0001-bluez5-native-backend-make-the-ModemManager-service-.patch
[ -f "$P2" ] || P2=/w/0002-bluez5-fp5-car-call-control-diagnostics-and-hangup-fallback.patch
patch -p1 --fuzz=0 < "$P1"
patch -p1 --fuzz=0 < "$P2"
DEB_BUILD_OPTIONS="nocheck nodoc parallel=$(nproc)" dpkg-buildpackage -a arm64 -B -us -uc -Pnocheck,nodoc > /w/patched-build.log 2>&1 \
  || { tail -80 /w/patched-build.log; exit 1; }
find obj-aarch64-linux-gnu -name libspa-bluez5.so -exec cp -v {} /w/libspa-bluez5.so.patched.unstripped \;
aarch64-linux-gnu-strip --strip-unneeded -o /w/libspa-bluez5.so.patched /w/libspa-bluez5.so.patched.unstripped
cd /w
sha256sum official/usr/lib/aarch64-linux-gnu/spa-0.2/bluez5/libspa-bluez5.so \
          libspa-bluez5.so.patched libspa-bluez5.so.patched.unstripped | tee build.sha256
# light ABI check vs official plugin
apt-get install -y -qq binutils-aarch64-linux-gnu >/dev/null
O=official/usr/lib/aarch64-linux-gnu/spa-0.2/bluez5/libspa-bluez5.so
P=libspa-bluez5.so.patched
echo "== exported symbols official vs patched"
diff <(aarch64-linux-gnu-nm -D --defined-only "$O" | awk '{print $3}' | sort) \
     <(aarch64-linux-gnu-nm -D --defined-only "$P" | awk '{print $3}' | sort) && echo SAME_EXPORTS
echo "== undefined symbols official vs patched"
diff <(aarch64-linux-gnu-nm -D --undefined-only "$O" | awk '{print $2}' | sort) \
     <(aarch64-linux-gnu-nm -D --undefined-only "$P" | awk '{print $2}' | sort) && echo SAME_IMPORTS
echo "== NEEDED"
diff <(aarch64-linux-gnu-readelf -d "$O" | grep NEEDED) \
     <(aarch64-linux-gnu-readelf -d "$P" | grep NEEDED) && echo SAME_NEEDED
echo "== strings only in patched (expect fp5/service-key/AT log text)"
comm -13 <(strings -n8 "$O" | sort -u) <(strings -n8 "$P" | sort -u) | tee patched-only-strings.txt
chown -R "${HOSTUID:-0}:${HOSTGID:-0}" /w
