#!/bin/sh
# Roll back the VoiceMMode1 earpiece-ramp to the previous backup
# (30 Nov volume-zeroing script + default-routes from just before the
# 5 Dec 2026 install). Stops WirePlumber briefly so it reloads routes.
set -eu
B="${FP5_RAMP_BACKUP:-$HOME/.local/state/fp5-earpiece-ramp/last-backup}"
if [ -x "$B/RESTORE.sh" ]; then
	exec "$B/RESTORE.sh"
fi
echo "fp5-earpiece-ramp rollback: no RESTORE.sh at $B" >&2
exit 1
