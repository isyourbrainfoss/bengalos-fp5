#!/bin/sh
# Apply the Fairphone 5 delta onto a bengalos-recipes checkout that already
# has upstream main, including device-sc7280 (!118, merge c37f8ef or later).
#
# Does not copy device-sc7280. Does not copy !77. Upstream already has
# bengalos-sc7280-immutable and SYSTEMD_REPART_MKFS_OPTIONS_EROFS=-b4096.
# Still applied, because they are not on main:
#   * make target bengalos-fp5-immutable (DEVICE=sc7280-fp5)
#   * FileSystemSectorSize=4096 in image-immutable 12-usr.conf (the open half of !77)
#   * strip SSH host keys from the factory /etc copy
#   * the device-sc7280-fp5 profile in this repo
#
# Usage: image/apply-upstream-main.sh /path/to/bengalos-recipes
set -eu
IMG=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
RECIPES=${1:?path to a bengalos-recipes checkout}
PROFILES="$RECIPES/mkosi.conf.d/mkosi.profiles"
test -f "$RECIPES/Makefile"
test -d "$PROFILES/device-sc7280"
test -f "$PROFILES/device-sc7280/mkosi.conf"
# Refuse a checkout that does not already list the FP5 DTB. That was the
# gap in the October !118 snapshot this desk used to copy by hand.
if ! grep -q 'qcom/qcm6490-fairphone-fp5.dtb' "$PROFILES/device-sc7280/mkosi.conf"; then
  echo "upstream device-sc7280 is missing qcm6490-fairphone-fp5.dtb" >&2
  exit 1
fi
if ! grep -q 'qcom/qcm6490-shift-otter.dtb' "$PROFILES/device-sc7280/mkosi.conf"; then
  echo "upstream device-sc7280 is missing qcm6490-shift-otter.dtb" >&2
  exit 1
fi
if [ -e "$IMG/profiles/device-sc7280" ]; then
  echo "refusing to apply: image/profiles/device-sc7280 is a local !118 copy" >&2
  exit 1
fi

rm -rf "$PROFILES/device-sc7280-fp5"
cp -a "$IMG/profiles/device-sc7280-fp5" "$PROFILES/device-sc7280-fp5"
chmod 0755 "$PROFILES/device-sc7280-fp5/mkosi.postinst.d/"*.chroot
chmod 0755 "$PROFILES/device-sc7280-fp5/mkosi.finalize.d/"*.sh

python3 - "$RECIPES/Makefile" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text()
if "bengalos-sc7280-immutable:" not in text:
    sys.exit("Makefile has no bengalos-sc7280-immutable target; recipes main is too old")
if "bengalos-fp5-immutable:" in text:
    sys.exit(0)
needle = "bengalos-sc7280-immutable:\n\t$(MAKE) DEVICE=sc7280 FLAVOR=immutable bengalos\n"
block = needle + "\nbengalos-fp5-immutable:\n\t$(MAKE) DEVICE=sc7280-fp5 FLAVOR=immutable bengalos\n"
if needle not in text:
    sys.exit("Makefile anchor for bengalos-sc7280-immutable was not found")
p.write_text(text.replace(needle, block, 1))
PY

python3 - "$RECIPES/mkosi.conf.d/mkosi.profiles/image-immutable/mkosi.conf" <<'PY'
import pathlib, sys
text = pathlib.Path(sys.argv[1]).read_text()
if "SYSTEMD_REPART_MKFS_OPTIONS_EROFS=-b4096" not in text:
    sys.exit("erofs -b4096 workaround is missing; that half of !77 is supposed to be on main")
PY

python3 - "$RECIPES/mkosi.conf.d/mkosi.profiles/image-immutable/mkosi.repart/12-usr.conf" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text()
if "FileSystemSectorSize=" in text:
    if "FileSystemSectorSize=4096" not in text:
        sys.exit("12-usr.conf sets FileSystemSectorSize to something other than 4096")
    sys.exit(0)
if not text.endswith("\n"):
    text += "\n"
text += "FileSystemSectorSize=4096\n"
p.write_text(text)
PY

python3 - "$RECIPES/mkosi.conf.d/mkosi.profiles/image-immutable/mkosi.finalize" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
text = p.read_text()
marker = "FP5: strip SSH host keys"
if marker in text:
    sys.exit(0)
text = text.rstrip() + """

# FP5: strip SSH host keys from the factory /etc copy.
# openssh and mkosi first-boot settings generate them during the image
# build, after the FP5 postinst. A previous desk image (0.26.1110.1) failed
# the secret audit on baked host keys. The device creates its own on first boot.
rm -f "$BUILDROOT/etc/ssh"/ssh_host_* \\
      "$BUILDROOT/usr/share/factory/etc/ssh"/ssh_host_*
if find "$BUILDROOT/etc/ssh" "$BUILDROOT/usr/share/factory/etc/ssh" \\
    -name 'ssh_host_*' -print -quit | grep -q .; then
    echo "SSH host keys still present after strip" >&2
    exit 1
fi
"""
if not text.endswith("\n"):
    text += "\n"
p.write_text(text)
PY

echo "applied FP5 overlay onto $RECIPES (upstream device-sc7280 left in place)"
