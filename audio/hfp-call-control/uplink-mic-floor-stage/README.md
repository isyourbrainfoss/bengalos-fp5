# HFP uplink mic floor (fix/hfp-uplink-mic-floor)

Keeps yesterday's HFP transport retry, but:

1. Treats existing SCO/loopback nodes that are only *suspended* as usable, and bounces the profile only on a hard node error or a real `Failure in Bluetooth audio transport` after the nodes were running.
2. Re-applies the mic and speaker volume floors after every retry or CVSD fallback.
3. Starts the stream/volume watch whenever the car is already the default sink+source, even if `ready` never flipped.

Written against the 30 Nov transport-retry module
`3ffab64daba38c6f58add2bddc734df0eb455ac11ddaeea4a6cdabef9a7ce18a`.
The installer refuses to overwrite any other sha.

Install (as fp5, no call active). Restarts only `fp5-hfp-modem-bridge`:

    sh install.sh

Rollback:

    sh rollback.sh
