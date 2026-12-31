//
//  atria.h
//  Cyanide
//
//  Atria: the home screen's layout, page by page. Rows, columns, spacing,
//  margins, icon and widget size, a greeting with the weather or a title above
//  the icons, a blurred background, the dock and the page dots. Applied once; SpringBoard
//  then keeps it by itself until it is turned off or SpringBoard restarts.
//

#ifndef atria_h
#define atria_h

#import <Foundation/Foundation.h>
#import <stdbool.h>

// Atria's options in the order they are shown, one dictionary each:
//   key, group, title, kind ("number", "switch", "text", "color" or "font"),
//   default, page (@YES: every page can have its own value),
//   and for numbers min, max and step.
NSArray<NSDictionary *> *atria_options(void);

// The settings are one dictionary with only what differs from the defaults.
// A page's own values are under "Page<index>_<key>", as in Atria itself.
enum { ATAllPages = -1 };
NSString *atria_key(NSString *key, NSInteger page);
id atria_value(NSDictionary *settings, NSString *key, NSInteger page);
// Drops what isn't an option and puts numbers in range. Never nil.
NSDictionary *atria_clean(id settings);

// The settings as text to share, and back (nil if it isn't that).
NSString *atria_export(NSDictionary *settings);
NSDictionary *atria_import(NSString *text);

// What a label says at `hour` (0 to 23).
NSString *atria_label_text(NSString *text, NSInteger hour);

// Whether a label shows the weather or the place.
BOOL atria_wants_weather(NSDictionary *settings);

// Both need an open SpringBoard session. `weather` has latitude, longitude,
// place (may be missing), temperature (Celsius), code (Open-Meteo's) and date.
// Without it the weather words show "--".
bool atria_apply_in_session(NSDictionary *settings, NSDictionary *weather);
bool atria_stop_in_session(void);

#endif /* atria_h */
