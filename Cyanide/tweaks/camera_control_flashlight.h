// SPDX-License-Identifier: GPL-3.0-only
// Camera Control -> native flashlight, ported from CameraTorch.
#ifndef CYANIDE_CAMERA_CONTROL_FLASHLIGHT_H
#define CYANIDE_CAMERA_CONTROL_FLASHLIGHT_H

#include <stdbool.h>

// Only iPhone18,2 / 24B156 is admitted until another exact SpringBoard build
// passes the click-chain and rollback probes.
bool camera_control_flashlight_supported_device(void);

// Requires Cyanide's open SpringBoard RemoteCall session. iOS Settings owns
// the Single/Double Click choice and the app launched by a double click.
bool camera_control_flashlight_apply_in_session(void);

// Removes this module's observer/timer when its SpringBoard association is
// still present. A restart is the guaranteed way to restore all pre-existing
// Camera Control owners and Visual Intelligence state.
bool camera_control_flashlight_stop_in_session(void);

// Cyanide calls this when its RemoteCall target changes. This module keeps
// no process-local pointer to a previous SpringBoard incarnation.
void camera_control_flashlight_forget_remote_state(void);

const char *camera_control_flashlight_last_error(void);

#endif
