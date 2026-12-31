//
//  cylinder.h
//  Cyanide
//
//  Cylinder: the home screen's pages move in 3D while you swipe. Applied once;
//  it then runs in SpringBoard by itself, with no code of ours there, until it
//  is turned off or SpringBoard restarts.
//

#ifndef cylinder_h
#define cylinder_h

#import <Foundation/Foundation.h>
#import <stdbool.h>

// The setting is one effect's name (see cyl_all_effects), or several, one per
// line, to combine them. This is how to show it.
NSString *cylinder_effect_summary(NSString *setting);

// Both need an open SpringBoard session.
bool cylinder_apply_in_session(NSString *setting);
bool cylinder_stop_in_session(void);
// The inner home screen of an iPhone Duo turns with the phone, and has other places
// for its icons then. After a turn, this makes the effect that is on for the new
// orientation too and leaves the other one's. Does nothing if both have it.
bool cylinder_fit_turned_in_session(void);
bool cylinder_may_turn(void);      // whether there is any need to call that
void cylinder_forget_remote_state(void);

#endif /* cylinder_h */
