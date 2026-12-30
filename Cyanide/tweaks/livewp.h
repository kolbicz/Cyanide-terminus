//
//  livewp.h
//  LiveWP (Live Wallpaper): plays user-selected videos as dynamic wallpapers
//  via RemoteCall. The Home Screen and the Lock Screen each have their own
//  video and their own player; a screen with no selected video is never
//  created, so 0, 1 or 2 players run at a time.
//  Adapted from https://github.com/d1y/cyanide-ios (AGPL-3.0).
//

#ifndef livewp_h
#define livewp_h

#import <stdbool.h>
#import <Foundation/Foundation.h>

// 标准 Tweak 入口点
bool livewp_apply_in_session(void);
bool livewp_repair_in_session(void);
bool livewp_pause_in_session(void);
bool livewp_resume_in_session(void);
bool livewp_stop_in_session(void);
void livewp_forget_remote_state(void);
bool livewp_swap_video_in_session(NSString *videoPath);
NSString *livewp_absolute_path(void);       // Home Screen video (or nil)
NSString *livewp_lock_absolute_path(void);   // Lock Screen video (or nil)

#endif
