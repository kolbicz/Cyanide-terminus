//
//  QuickLoader.h
//

#ifndef QuickLoader_h
#define QuickLoader_h

#import <stdbool.h>
#import <Foundation/Foundation.h>

// Runs the one script file the user picked. Tweaks from sources: RepoTweaks.h.
bool quickloader_apply_in_session();

bool quickloader_run_js_string(NSString *jsCode);

bool quickloader_stop_in_session(void);
bool quickloader_has_active_timers(void);
void quickloader_request_stop(void);

#endif /* QuickLoader_h */
