#!/bin/sh
# Roll back fix/earpiece-route-ramp on the lab FP5 (user-level only).
set -u
D="$HOME/.config/systemd/user/dummystreamhack@.service.d"
"$HOME/.local/share/fp5-earpiece-ramp/fp5-earpiece-ramp" restore 2>/dev/null || true
rm -f "$D/fp5-earpiece-ramp.conf"
rmdir "$D" 2>/dev/null || true
systemctl --user daemon-reload
echo "earpiece-ramp drop-in removed; script left in ~/.local/share/fp5-earpiece-ramp (inert)"
