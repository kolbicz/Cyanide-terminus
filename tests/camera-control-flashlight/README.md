# Camera Control flashlight host probe

Run `./tests/camera-control-flashlight/run-host-probe.sh` on an arm64 Mac.
It compiles Cyanide's `camera_control_flashlight.m` against owned Foundation
objects and local implementations of the RemoteCall helpers. The test does
not use an iPhone or SpringBoard.

The probe checks immediate Single Click, a delayed first click, a cancelled
double click, a press owned by an open camera app, Stop, an existing foreign
association, and a foreign owner replacing the shared key after installation.
It injects a failure before each RemoteCall-like operation and a lost reply
after each late registration/readback operation. For every failed install it
checks the three associations, observer, timer and absence of a toggle.

The current result is `120/120` pre-dispatch failure points and `8/8` late
post-dispatch lost replies clean. Eight consecutive normal runs and one ASan
run passed after the scratch slot was retained by SpringBoard-owned data.

This verifies the Foundation graph and cleanup model, not Cyanide's live
RemoteCall transport, arm64e PAC, physical Camera Control input or iOS's app
launch on double click. The held-Silent-Mode experiment is deliberately not
part of this module: its CameraTorch rollback gate still fails.
