//
//  faceid_autohome.h
//  Cyanide
//
//  Native, timer-free Face ID auto-unlock.
//

#ifndef faceid_autohome_h
#define faceid_autohome_h

#import <stdbool.h>

bool faceidautohome_apply_in_session(void);
bool faceidautohome_stop_in_session(void);
void faceidautohome_forget_remote_state(void);

#endif /* faceid_autohome_h */
