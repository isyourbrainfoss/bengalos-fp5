#!/bin/sh
# Install BengalOS 0.26.1127.2 from the FP5 feed onto the running 0.26.1124.3 phone.
# Run as user fp5. This calls run0 exactly once. It does not reboot.
# Desk bundle only. Do not run this on the build machine.
set -eu
DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
if [ "$(id -u)" = 0 ]; then
    echo "run install.sh as user fp5, not as root" >&2
    exit 1
fi
exec run0 /bin/sh "$DIR/apply.sh" "$DIR"
