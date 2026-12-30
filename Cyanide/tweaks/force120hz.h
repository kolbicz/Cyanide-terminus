// SPDX-License-Identifier: GPL-3.0-only
// Camera/SmoothEnabler research port: boot-scoped 120 Hz motion.
#ifndef CYANIDE_FORCE120HZ_H
#define CYANIDE_FORCE120HZ_H

#include <stdbool.h>
#include <stdint.h>

enum {
    Force120HzApps = 1u << 0,        // apps launched after this session
    Force120HzSpringBoard = 1u << 1, // Home Screen motion (opt in)
};

// Exact tested 17 Pro Max build only. A SpringBoard RemoteCall session must
// already be open for apply/stop; these functions do not initialize KRW.
bool force120hz_supported(void);
bool force120hz_apply_in_session(uint32_t flags);
bool force120hz_stop_in_session(void);
void force120hz_forget_remote_state(void);
const char *force120hz_last_error(void);

#endif
