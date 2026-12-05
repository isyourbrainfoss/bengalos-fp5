# earpiece-route-ramp

User-level wrapper around `dummystreamhack@.service` on the lab FP5.

While the hostless voice FE (`hw:F5,7`) opens, mute
`QUIN_MI2S_RX Voice Mixer VoiceMMode1` for ~400 ms, then restore it.
That path is what Android `mixer_paths` uses to connect `voicemmode1-call`.
PipeWire does not map it as route volume or mute, so the mute is not
persisted in `default-routes`.

Do **not** touch `Amplifier L/R PCM Playback Volume` (UCM `PlaybackVolume`
for `[Out] Earpiece`; WirePlumber persists it — this is how the 5 Dec 2026
call ended at 23 %). Do **not** touch `Amplifier L/R Playback Switch`
(UCM uses the R switch to mute the bottom speaker; `default-routes` also
stores a route mute flag).

Install on the phone (no root):

```sh
install -m 0755 fp5-earpiece-ramp ~/.local/share/fp5-earpiece-ramp/fp5-earpiece-ramp
install -m 0644 fp5-earpiece-ramp.conf ~/.config/systemd/user/dummystreamhack@.service.d/fp5-earpiece-ramp.conf
install -m 0755 rollback.sh ~/.local/share/fp5-earpiece-ramp/rollback.sh
systemctl --user daemon-reload
```

The drop-in paths are `/home/fp5/...` to match the lab user.

Rollback: `sh ~/.local/share/fp5-earpiece-ramp/rollback.sh` runs
`~/.local/state/fp5-earpiece-ramp/last-backup/RESTORE.sh`, which restores
the previous script, drop-in, and `default-routes`, and restarts
WirePlumber briefly.

Self-test (idle-safe; does not change PCM volume or Playback Switch):
`fp5-earpiece-ramp selftest`.
