//
//  livewp.m
//  LiveWP (Live Wallpaper) implementation
//  Adapted from https://github.com/d1y/cyanide-ios (AGPL-3.0).
//
//  策略：每个屏幕一个独立的 AVPlayer（主屏幕 / 锁屏），各自驱动一个
//  AVPlayerLayer，分别插到 SBHomeScreenWindow 和 SBCoverSheetWindow 的
//  layer index 0。只有配置了视频的屏幕才会创建 player，所以同时运行的
//  解码器数量为 0、1 或 2，不会有空转的 player。
//

#import "livewp.h"
#import "remote_objc.h"
#import "../TaskRop/RemoteCall.h"
#import "../LogTextView.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <stdio.h>
#import <time.h>
#import <unistd.h>

// ============================================================================
// MARK: - Keys
// ============================================================================

NSString * const kLiveWPEnabled = @"LiveWPEnabled";
NSString * const kLiveWPVideoPath = @"LiveWPVideoPath";          // Home Screen
NSString * const kLiveWPLockVideoPath = @"LiveWPLockVideoPath";  // Lock Screen

// When YES, both screens show the same video from a single shared player
// (one decode). The shared video lives in the Home Screen slot
// (kLiveWPVideoPath); the Lock slot is ignored. When NO, each screen has its
// own video and its own player. Mirror of kSettingsLiveWPSharedVideo.
static NSString *const kLiveWPSharedVideoKey = @"LiveWPSharedVideo";

// ============================================================================
// MARK: - Global State
// ============================================================================

// One independent player per screen. A screen without a selected video is
// never created, so nothing decodes for it.
typedef struct {
    const char *name;   // "home" / "lock"
    bool isLock;        // true -> SBCoverSheetWindow, false -> SBHomeScreenView window
    NSString *pathKey;  // which NSUserDefaults key holds this screen's video
    uint64_t player;
    uint64_t item;
    uint64_t looper;
    uint64_t layer;
    uint64_t window;    // cached destination window (fast re-attach)
    bool configured;
} LiveWPScreen;

static LiveWPScreen g_home = { "home", false, nil, 0, 0, 0, 0, 0, false };
static LiveWPScreen g_lock = { "lock", true,  nil, 0, 0, 0, 0, 0, false };
static LiveWPScreen *const g_screens[2] = { &g_home, &g_lock };

static bool g_livewp_paused = false;

// Manually flip to true when collecting detailed LiveWP timing logs.
static const bool kLiveWPDebugLogging = false;

typedef struct { double x, y, w, h; } LiveWPRect;

#define LIVEWP_DEBUG_LOG(fmt, ...) do { \
    if (kLiveWPDebugLogging) log_user(fmt, ##__VA_ARGS__); \
} while (0)

static uint64_t livewp_now_us(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return ((uint64_t)ts.tv_sec * 1000000ULL) + ((uint64_t)ts.tv_nsec / 1000ULL);
}

static unsigned long long livewp_elapsed_ms_since(uint64_t startUs)
{
    if (startUs == 0) return 0;
    uint64_t nowUs = livewp_now_us();
    if (nowUs <= startUs) return 0;
    return (unsigned long long)((nowUs - startUs + 500ULL) / 1000ULL);
}

static bool livewp_is_kind_of_class_fast(uint64_t obj, uint64_t cls)
{
    if (!r_is_objc_ptr(obj) || !r_is_objc_ptr(cls)) return false;

    uint64_t cur = r_dlsym_call(R_TIMEOUT, "object_getClass", obj, 0, 0, 0, 0, 0, 0, 0);
    for (int depth = 0; r_is_objc_ptr(cur) && depth < 16; depth++) {
        if (cur == cls) return true;
        cur = r_dlsym_call(R_TIMEOUT, "class_getSuperclass", cur, 0, 0, 0, 0, 0, 0, 0);
    }
    return false;
}

// ============================================================================
// MARK: - Forward Declarations
// ============================================================================

static bool livewp_create_player(LiveWPScreen *s, NSString *videoPath);
static uint64_t livewp_make_layer(uint64_t player);
static bool livewp_attach_and_play(void);
static void livewp_cleanup(void);
static void livewp_reset_screen(LiveWPScreen *s);

// ============================================================================
// MARK: - Path Helpers
// ============================================================================

// 从相对路径拼接为绝对路径（兼容旧版绝对路径）
static NSString *livewp_resolve_key(NSString *key) {
    NSString *rel = [[NSUserDefaults standardUserDefaults] stringForKey:key];
    if (!rel || rel.length == 0) return nil;
    if ([rel hasPrefix:@"/"]) return rel;
    NSString *docs = [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject];
    return [docs stringByAppendingPathComponent:rel];
}

// Home Screen video (kept as the historical public accessor).
NSString *livewp_absolute_path(void) {
    return livewp_resolve_key(kLiveWPVideoPath);
}

// Lock Screen video.
NSString *livewp_lock_absolute_path(void) {
    return livewp_resolve_key(kLiveWPLockVideoPath);
}

static NSString *livewp_screen_path(LiveWPScreen *s) {
    return livewp_resolve_key(s->isLock ? kLiveWPLockVideoPath : kLiveWPVideoPath);
}

// A usable (set and present on disk) video path for the screen, or nil.
static NSString *livewp_screen_usable_path(LiveWPScreen *s) {
    NSString *path = livewp_screen_path(s);
    if (!path || path.length == 0) return nil;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        log_user("[LIVEWP] %s video file not found: %s\n", s->name, path.UTF8String);
        return nil;
    }
    return path;
}

static bool livewp_any_configured(void) {
    return g_home.configured || g_lock.configured;
}

// YES = one shared video/player on both screens; NO = separate per screen.
static bool livewp_shared_mode(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kLiveWPSharedVideoKey];
}

// ============================================================================
// MARK: - Public Interface
// ============================================================================

bool livewp_apply_in_session(void)
{
    uint32_t oldSettleUS = r_settle_us(0);
    uint64_t startUs = livewp_now_us();
    LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][apply] start configured=%d paused=%d\n",
                     livewp_any_configured() ? 1 : 0, g_livewp_paused ? 1 : 0);
    bool ok = false;

    bool shared = livewp_shared_mode();
    NSString *homePath = livewp_screen_usable_path(&g_home);
    NSString *lockPath = shared ? nil : livewp_screen_usable_path(&g_lock);
    if (shared ? (homePath == nil) : (!homePath && !lockPath)) {
        log_user("[LIVEWP] No video selected%s.\n", shared ? "" : " for either screen");
        LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][apply] end ok=0 reason=no-path total=%llums\n",
                         livewp_elapsed_ms_since(startUs));
        goto out;
    }

    // Rebuild from scratch so a changed selection or mode is picked up.
    if (livewp_any_configured()) {
        livewp_stop_in_session();
        usleep(100000);
    }

    // AVFoundation must be loaded in SpringBoard once before building players.
    uint64_t avf = r_alloc_str("/System/Library/Frameworks/AVFoundation.framework/AVFoundation");
    if (avf) { r_dlsym_call(R_TIMEOUT, "dlopen", avf, 2, 0, 0, 0, 0, 0, 0); r_free(avf); }

    bool anyCreated = false;
    if (shared) {
        // "Both screens" mode: one player, two layers (one per screen) — a
        // single decode drives both the Home and Lock wallpapers.
        if (homePath && livewp_create_player(&g_home, homePath)) {
            anyCreated = true;
            uint64_t lockLayer = livewp_make_layer(g_home.player);
            if (r_is_objc_ptr(lockLayer)) {
                g_lock.player = g_home.player;   // shared, not separately owned
                g_lock.item = 0;
                g_lock.looper = 0;
                g_lock.layer = lockLayer;
                g_lock.window = 0;
                g_lock.configured = true;
            }
        }
    } else {
        // Separate mode: an independent player only for a screen that has a video.
        if (homePath && livewp_create_player(&g_home, homePath)) anyCreated = true;
        if (lockPath && livewp_create_player(&g_lock, lockPath)) anyCreated = true;
    }
    if (!anyCreated) {
        LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][apply] end ok=0 reason=create-player total=%llums\n",
                         livewp_elapsed_ms_since(startUs));
        goto out;
    }

    // Keep the device silent regardless of the clip's own audio track.
    uint64_t session = r_msg2_main(r_class("AVAudioSession"), "sharedInstance", 0, 0, 0, 0);
    if (r_is_objc_ptr(session)) {
        uint64_t cat = r_nsstr_retained("AVAudioSessionCategoryAmbient");
        if (r_is_objc_ptr(cat)) {
            r_dlsym_call(R_TIMEOUT, "objc_msgSend", session, r_sel("setCategory:withOptions:error:"),
                         cat, (uint64_t)1, (uint64_t)0, 0, 0, 0);
            r_msg2(cat, "release", 0, 0, 0, 0);
        }
    }

    g_livewp_paused = false;
    if (!livewp_attach_and_play()) {
        livewp_cleanup();
        LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][apply] end ok=0 reason=attach total=%llums\n",
                         livewp_elapsed_ms_since(startUs));
        goto out;
    }

    log_user("[LIVEWP] OK: playing (home=%d lock=%d).\n",
             g_home.configured ? 1 : 0, g_lock.configured ? 1 : 0);
    LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][apply] end ok=1 total=%llums homePlayer=0x%llx lockPlayer=0x%llx\n",
                     livewp_elapsed_ms_since(startUs), g_home.player, g_lock.player);
    ok = true;

out:
    r_settle_us(oldSettleUS);
    return ok;
}

bool livewp_stop_in_session(void)
{
    uint32_t oldSettleUS = r_settle_us(0);
    uint64_t startUs = livewp_now_us();
    if (!livewp_any_configured()) {
        r_settle_us(oldSettleUS);
        return true;
    }

    for (int i = 0; i < 2; i++) {
        LiveWPScreen *s = g_screens[i];
        if (!s->configured) continue;
        if (r_is_objc_ptr(s->player))
            r_msg2_main(s->player, "pause", 0, 0, 0, 0);
        if (r_is_objc_ptr(s->layer))
            r_msg2_main(s->layer, "removeFromSuperlayer", 0, 0, 0, 0);
    }

    livewp_cleanup();
    log_user("[LIVEWP] stopped.\n");
    LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][stop] end ok=1 total=%llums\n",
                     livewp_elapsed_ms_since(startUs));
    r_settle_us(oldSettleUS);
    return true;
}

bool livewp_repair_in_session(void)
{
    uint32_t oldSettleUS = r_settle_us(0);
    if (!livewp_any_configured()) {
        r_settle_us(oldSettleUS);
        return false;
    }
    if (g_livewp_paused) {
        r_settle_us(oldSettleUS);
        return true;
    }
    bool ok = livewp_attach_and_play();
    r_settle_us(oldSettleUS);
    return ok;
}

bool livewp_pause_in_session(void)
{
    uint32_t oldSettleUS = r_settle_us(0);
    if (!livewp_any_configured()) {
        r_settle_us(oldSettleUS);
        return true;
    }

    for (int i = 0; i < 2; i++) {
        LiveWPScreen *s = g_screens[i];
        if (!s->configured) continue;
        if (r_is_objc_ptr(s->player))
            r_msg2_main(s->player, "pause", 0, 0, 0, 0);
        if (r_is_objc_ptr(s->layer))
            r_msg2_main(s->layer, "setHidden:", 1, 0, 0, 0);
    }

    if (!g_livewp_paused) {
        log_user("[LIVEWP] paused while screen is asleep.\n");
    }
    g_livewp_paused = true;
    r_settle_us(oldSettleUS);
    return true;
}

bool livewp_resume_in_session(void)
{
    uint32_t oldSettleUS = r_settle_us(0);
    if (!livewp_any_configured()) {
        r_settle_us(oldSettleUS);
        return false;
    }

    bool wasPaused = g_livewp_paused;
    g_livewp_paused = false;
    for (int i = 0; i < 2; i++) {
        LiveWPScreen *s = g_screens[i];
        if (!s->configured) continue;
        if (r_is_objc_ptr(s->layer))
            r_msg2_main(s->layer, "setHidden:", 0, 0, 0, 0);
    }

    bool ok = livewp_attach_and_play();
    if (wasPaused) {
        log_user("[LIVEWP] resumed after screen wake result=%d.\n", ok);
    }
    r_settle_us(oldSettleUS);
    return ok;
}

// A video changed in the picker. The engine reads both screen keys itself, so
// the robust way to pick up the new selection — on either screen, added,
// removed or replaced — is a full rebuild. The old argument is unused.
bool livewp_swap_video_in_session(NSString *videoPath)
{
    (void)videoPath;
    return livewp_apply_in_session();
}

void livewp_forget_remote_state(void)
{
    livewp_reset_screen(&g_home);
    livewp_reset_screen(&g_lock);
    g_livewp_paused = false;
}

// ============================================================================
// MARK: - Private Helpers
// ============================================================================

static void livewp_reset_screen(LiveWPScreen *s)
{
    s->player = 0;
    s->item = 0;
    s->looper = 0;
    s->layer = 0;
    s->window = 0;
    s->configured = false;
}

static uint64_t livewp_make_layer(uint64_t player)
{
    uint64_t layer = r_msg2_main(r_class("AVPlayerLayer"), "playerLayerWithPlayer:", player, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return 0;
    uint64_t gravity = r_nsstr_retained("AVLayerVideoGravityResizeAspectFill");
    if (r_is_objc_ptr(gravity)) {
        r_msg2_main(layer, "setVideoGravity:", gravity, 0, 0, 0);
        r_msg2(gravity, "release", 0, 0, 0, 0);
    }
    return layer;
}

// Build a muted, looping player + layer for one screen. Assumes AVFoundation is
// already dlopen'd in SpringBoard (done once in livewp_apply_in_session).
static bool livewp_create_player(LiveWPScreen *s, NSString *videoPath)
{
    uint64_t startUs = livewp_now_us();
    LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][create][%s] start path=%s\n", s->name, videoPath.UTF8String);

    uint64_t pathStr = r_nsstr_retained(videoPath.UTF8String);
    if (!r_is_objc_ptr(pathStr)) return false;
    uint64_t url = r_msg2_main(r_class("NSURL"), "fileURLWithPath:", pathStr, 0, 0, 0);
    r_msg2(pathStr, "release", 0, 0, 0, 0);
    if (!r_is_objc_ptr(url)) return false;

    uint64_t playerItem = r_msg2_main(r_class("AVPlayerItem"), "playerItemWithURL:", url, 0, 0, 0);
    if (!r_is_objc_ptr(playerItem)) {
        LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][create][%s] end ok=0 reason=player-item\n", s->name);
        return false;
    }

    uint64_t playerClass = r_class("AVQueuePlayer");
    if (!r_is_objc_ptr(playerClass)) playerClass = r_class("AVPlayer");
    if (!r_is_objc_ptr(playerClass)) return false;

    uint64_t player = r_msg2_main(playerClass, "playerWithPlayerItem:", playerItem, 0, 0, 0);
    if (!r_is_objc_ptr(player)) {
        LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][create][%s] end ok=0 reason=player\n", s->name);
        return false;
    }

    double zero = 0.0;
    r_msg2_main_raw(player, "setVolume:", &zero, sizeof(zero), NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(player, "setPreventsDisplaySleepDuringVideoPlayback:", 0, 0, 0, 0);

    uint64_t looperCls = r_class("AVPlayerLooper");
    uint64_t looper = r_is_objc_ptr(looperCls)
        ? r_msg2_main(looperCls, "playerLooperWithPlayer:templateItem:", player, playerItem, 0, 0)
        : 0;

    uint64_t layer = livewp_make_layer(player);
    if (!r_is_objc_ptr(layer)) {
        LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][create][%s] end ok=0 reason=layer\n", s->name);
        return false;
    }

    s->player = player;
    s->item = playerItem;
    s->looper = looper;
    s->layer = layer;
    s->window = 0;
    s->configured = true;
    LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][create][%s] end ok=1 player=0x%llx layer=0x%llx total=%llums\n",
                     s->name, player, layer, livewp_elapsed_ms_since(startUs));
    return true;
}

// 辅助：把 layer 插到指定 window 的 index 0，返回是否已附着成功。
static bool livewp_ensure_layer_in_window(uint64_t layer, uint64_t window, bool *movedOut)
{
    if (movedOut) *movedOut = false;
    if (!r_is_objc_ptr(layer) || !r_is_objc_ptr(window)) return false;

    uint64_t winLayer = r_msg2_main(window, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(winLayer)) return false;

    LiveWPRect bounds = {0};
    r_msg2_main_struct_ret(window, "bounds", &bounds, sizeof(bounds),
                           NULL, 0, NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main_raw(layer, "setFrame:",
                    &bounds, sizeof(bounds), NULL, 0, NULL, 0, NULL, 0);

    uint64_t curSuper = r_msg2_main(layer, "superlayer", 0, 0, 0, 0);
    if (curSuper != winLayer) {
        if (r_is_objc_ptr(curSuper))
            r_msg2_main(layer, "removeFromSuperlayer", 0, 0, 0, 0);
        r_msg2_main(winLayer, "insertSublayer:atIndex:", layer, 0, 0, 0);
        if (movedOut) *movedOut = true;
    }
    return true;
}

static bool livewp_attach_and_play(void)
{
    uint64_t startUs = livewp_now_us();
    if (g_livewp_paused) {
        for (int i = 0; i < 2; i++) {
            LiveWPScreen *s = g_screens[i];
            if (s->configured && r_is_objc_ptr(s->player))
                r_msg2_main(s->player, "pause", 0, 0, 0, 0);
        }
        return true;
    }

    // Fast path: every configured screen still has a cached destination window.
    bool anyConfigured = false;
    bool allCached = true;
    for (int i = 0; i < 2; i++) {
        LiveWPScreen *s = g_screens[i];
        if (!s->configured) continue;
        anyConfigured = true;
        bool moved = false;
        if (r_is_objc_ptr(s->window) &&
            livewp_ensure_layer_in_window(s->layer, s->window, &moved)) {
            continue;
        }
        allCached = false;
    }
    if (anyConfigured && allCached) {
        for (int i = 0; i < 2; i++) {
            LiveWPScreen *s = g_screens[i];
            if (s->configured && r_is_objc_ptr(s->player))
                r_msg2_main(s->player, "play", 0, 0, 0, 0);
        }
        LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][attach] end ok=1 path=cached total=%llums\n",
                         livewp_elapsed_ms_since(startUs));
        return true;
    }

    // Scan SpringBoard's windows once for the home and lock destinations.
    uint64_t app = r_msg2_main(r_class("UIApplication"), "sharedApplication", 0, 0, 0, 0);
    if (!r_is_objc_ptr(app)) return false;

    uint64_t windows = r_msg2_main(app, "windows", 0, 0, 0, 0);
    uint64_t wCount = r_is_objc_ptr(windows) ? r_msg2_main(windows, "count", 0, 0, 0, 0) : 0;
    uint64_t homeWin = 0;
    uint64_t lockWin = 0;
    uint64_t homeScreenViewCls = r_class("SBHomeScreenView");
    uint64_t coverSheetCls = r_class("SBCoverSheetWindow");

    for (uint64_t i = 0; i < wCount && i < 32; i++) {
        uint64_t w = r_msg2_main(windows, "objectAtIndex:", i, 0, 0, 0);
        if (!r_is_objc_ptr(w)) continue;

        if (livewp_is_kind_of_class_fast(w, coverSheetCls)) {
            lockWin = w;
            if (homeWin) break;
            continue;
        }

        if (!homeWin && r_is_objc_ptr(homeScreenViewCls)) {
            uint64_t subs = r_msg2_main(w, "subviews", 0, 0, 0, 0);
            uint64_t sCount = r_is_objc_ptr(subs) ? r_msg2_main(subs, "count", 0, 0, 0, 0) : 0;
            for (uint64_t j = 0; j < sCount && j < 4; j++) {
                uint64_t sv = r_msg2_main(subs, "objectAtIndex:", j, 0, 0, 0);
                if (livewp_is_kind_of_class_fast(sv, homeScreenViewCls)) {
                    homeWin = w;
                    break;
                }
            }
            if (homeWin && lockWin) break;
        }
    }

    bool any = false;
    for (int i = 0; i < 2; i++) {
        LiveWPScreen *s = g_screens[i];
        if (!s->configured) continue;
        uint64_t win = s->isLock ? lockWin : homeWin;
        if (!r_is_objc_ptr(win)) continue;
        bool moved = false;
        if (livewp_ensure_layer_in_window(s->layer, win, &moved)) {
            s->window = win;
            if (r_is_objc_ptr(s->player))
                r_msg2_main(s->player, "play", 0, 0, 0, 0);
            any = true;
        }
    }

    LIVEWP_DEBUG_LOG("[LIVEWP][DEBUG][attach] end ok=%d home=0x%llx lock=0x%llx wCount=%llu total=%llums\n",
                     any ? 1 : 0, homeWin, lockWin, wCount, livewp_elapsed_ms_since(startUs));
    return any;
}

static void livewp_cleanup(void)
{
    livewp_reset_screen(&g_home);
    livewp_reset_screen(&g_lock);
    g_livewp_paused = false;
}
