//
//  faceid_autohome.h
//  Cyanide
//
//  Native, timer-free Face ID auto-unlock.
//

#ifndef faceid_autohome_h
#define faceid_autohome_h

#include <stdbool.h>

// Requires Cyanide's open SpringBoard RemoteCall session.
bool faceidautohome_apply_in_session(void);
bool faceidautohome_stop_in_session(void);

// Cyanide's RemoteCall target changed. The patch and its saved original live
// in SpringBoard, so only process-local state is forgotten here.
void faceidautohome_forget_remote_state(void);

#endif /* faceid_autohome_h */
