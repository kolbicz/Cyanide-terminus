//
//  duobar.h
//  Cyanide
//
//  DuoBar: iPhone Duo-style circular status indicator (battery ring, Wi-Fi
//  fan / airplane silhouette, and cellular signal dots).
//  Geometry and visual design ported from 34306/DuoBar (CATCHINGL/O.status).
//

#ifndef duobar_h
#define duobar_h

#import <stdbool.h>
#import <stdint.h>

typedef enum {
    DuoBarColorAdaptive = 0,
    DuoBarColorWhite    = 1,
    DuoBarColorBlack    = 2,
    DuoBarColorCustom   = 3,
} DuoBarColorMode;

typedef struct {
    bool showPercent;       // draw battery % in the top opening of the ring
    int colorMode;          // DuoBarColorMode (0..3)
    char customHex[16];     // "#RRGGBB" or "#AARRGGBB"
    int scalePct;           // 50..180 (100 = 1.0x)
    bool customPosition;    // apply offsetX/offsetY
    int offsetX;            // -60..60 pt (+ = right)
    int offsetY;            // -30..30 pt (+ = up)
} DuoBarConfig;

DuoBarConfig duobar_default_config(void);

// Applies or updates DuoBar inside the active SpringBoard RemoteCall session.
// One-shot durable overlay: does not require keeping the session open.
bool duobar_apply_in_session(DuoBarConfig cfg);

// Removes DuoBar views/windows and restores hidden stock status-bar glyphs.
bool duobar_stop_in_session(void);

// Drops local cached state when SpringBoard restarts.
void duobar_forget_remote_state(void);

// Persists/checks live DuoBar state for the background helper process.
void duobar_save_live_config(bool enabled, DuoBarConfig cfg);
bool duobar_live_config_enabled(void);

// Event-driven live update executed inside the headless --terminus-helper
// process via Apple's native IOPSNotificationCreateRunLoopSource,
// NSProcessInfoPowerStateDidChangeNotification, and Darwin prefs notify.
void duobar_helper_start_native_monitor(void);
void duobar_helper_live_tick(void);

#endif /* duobar_h */
