# imsd-media: bound downlink latency

Patch for imsd 1.2.4 (+ FP5 mic + media-v2, branch `fp5-mic-on-1.2.4` `54f1238`),
branch `fix/downlink-latency-cap` `56443b6` in the local imsd tree
(`~/fp5-work/build/fp5-imsd-1.2.4-20261126/src`; there is no public repo for it).

- Problem: the pw-play stdin pipe (64 KiB = 2 s at 16 kHz) filled while the sink
  was linking at answer and never drained; measured 13 Dec 2026: 920 ms within
  1 s, 1150-1280 ms for the whole call (one-way downlink delay).
- Fix: `F_SETPIPE_SZ` one page on the pw-play pipe (every spawn); play queue over
  10 frames drops oldest audio down to 3 (events kept), next audio packet resyncs
  without CNG fill. Blocking write kept.
- Test: `--selftest` (TrimPlayq) and `tests/Media/run.sh` (fake pw-play stalls
  1.2 s): original 1352 ms standing age, fixed 90 ms.
- Binary: stripped aarch64 sha256 `eb4d60dd0d51500e0ee391bfdbbdc72d3f2acc26f11ae419d491955d88ea7700`
  (BuildID `f104ab41...`); base rebuild reproduces `a1eb00dc...` byte for byte.
- Install: `/opt/fp5-imsd/bin/imsd-media` only; no restart (imsd execs it per call).
