// SPDX-License-Identifier: GPL-3.0-only
// Runs Cyanide's actual Camera Control graph against owned Foundation mocks.
// Every injected call fails before dispatch; late calls are also retried with
// a post-dispatch lost reply. No iPhone, kernel access or SpringBoard process.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <string.h>
#import <unistd.h>

#import "../../Cyanide/tweaks/camera_control_flashlight.h"

@interface SBFlashlightActivityManager : NSObject {
@public NSMutableArray<NSNumber *> *_times;
}
@end
@implementation SBFlashlightActivityManager
- (instancetype)init { if ((self = [super init])) _times = [NSMutableArray new]; return self; }
- (void)flashlightActivityElementRequestsTogglingFlashlight:(id)sender {
    (void)sender;
    [_times addObject:@(CFAbsoluteTimeGetCurrent())];
}
@end

@interface SBCaptureHardwareButton : NSObject {
@public NSInteger _clickCountToActivateApp;
@public NSInteger _remainingClicksDownToActivateApp;
}
@end
@implementation SBCaptureHardwareButton @end

@interface ProbeCoordinator : NSObject {
@public SBFlashlightActivityManager *_flashlightActivityManager;
}
@end
@implementation ProbeCoordinator @end

@interface ProbeApplication : NSObject {
@public ProbeCoordinator *_coordinator;
@public SBCaptureHardwareButton *_captureHardwareButton;
}
+ (id)sharedApplication;
- (id)appIntentsCoordinator;
@end
static ProbeApplication *gApp;
@implementation ProbeApplication
+ (id)sharedApplication { return gApp; }
- (id)appIntentsCoordinator { return _coordinator; }
@end

static NSUInteger gCalls, gFailAt, gLostReplyAt;
static BOOL gLastCall = YES, gLastMain = YES;
static __strong NSTimer *gLastTimer;
static NSMutableSet<NSValue *> *gObservers;

static BOOL ShouldFail(BOOL *lost) {
    ++gCalls;
    *lost = gCalls == gLostReplyAt;
    return gCalls == gFailAt;
}

static uint64_t LocalMessage(uint64_t obj, const char *name,
                             uint64_t a0, uint64_t a1, uint64_t a2,
                             uint64_t a3, BOOL main) {
    BOOL lost = NO;
    if (ShouldFail(&lost)) {
        gLastCall = gLastMain = NO;
        return 0;
    }
    SEL selector = sel_registerName(name);
    uint64_t result = ((uint64_t (*)(id, SEL, uint64_t, uint64_t, uint64_t,
                                    uint64_t))objc_msgSend)(
        (__bridge id)(void *)(uintptr_t)obj, selector, a0, a1, a2, a3);
    if (main && strcmp(name, "addTimer:forMode:") == 0)
        gLastTimer = (__bridge NSTimer *)(void *)(uintptr_t)a0;
    if (main && strcmp(name, "addObserver:selector:name:object:") == 0)
        [gObservers addObject:[NSValue valueWithPointer:(void *)(uintptr_t)a0]];
    if (main && strcmp(name, "removeObserver:name:object:") == 0)
        [gObservers removeObject:[NSValue valueWithPointer:(void *)(uintptr_t)a0]];
    gLastCall = gLastMain = !lost;
    return result;
}

uint64_t r_msg2(uint64_t obj, const char *selName,
                uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    return LocalMessage(obj, selName, a0, a1, a2, a3, NO);
}
uint64_t r_msg2_main(uint64_t obj, const char *selName,
                     uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    return LocalMessage(obj, selName, a0, a1, a2, a3, YES);
}
bool r_last_call_ok(void) { return gLastCall; }
bool r_last_main_ok(void) { return gLastMain; }
bool r_is_objc_ptr(uint64_t value) { return value >= 0x100000000ULL; }
int remote_call_current_pid(void) { return (int)getpid(); }

uint64_t r_class(const char *name) {
    BOOL lost = NO;
    if (ShouldFail(&lost)) return 0;
    Class cls = strcmp(name, "UIApplication") == 0 ? ProbeApplication.class :
        objc_getClass(name);
    return (uint64_t)(__bridge void *)cls;
}
uint64_t r_sel(const char *name) {
    BOOL lost = NO;
    if (ShouldFail(&lost)) return 0;
    SEL selector = sel_registerName(name);
    uint64_t bits = 0;
    memcpy(&bits, &selector, sizeof selector);
    return bits;
}
uint64_t r_alloc_str(const char *s) {
    BOOL lost = NO;
    return ShouldFail(&lost) ? 0 : (uint64_t)(uintptr_t)strdup(s);
}
void r_free(uint64_t ptr) { free((void *)(uintptr_t)ptr); }
uint64_t r_nsstr_retained(const char *s) {
    BOOL lost = NO;
    if (ShouldFail(&lost)) return 0;
    return (uint64_t)(uintptr_t)CFBridgingRetain([NSString stringWithUTF8String:s]);
}
void r_release(uint64_t obj) {
    if (obj) (void)CFBridgingRelease((void *)(uintptr_t)obj);
}
bool r_responds(uint64_t obj, const char *selName) {
    BOOL lost = NO;
    if (ShouldFail(&lost)) return false;
    return [(__bridge id)(void *)(uintptr_t)obj
        respondsToSelector:sel_registerName(selName)];
}
uint64_t r_ivar_value(uint64_t obj, const char *name) {
    BOOL lost = NO;
    if (ShouldFail(&lost)) return 0;
    id object = (__bridge id)(void *)(uintptr_t)obj;
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    return ivar ? (uint64_t)(__bridge void *)object_getIvar(object, ivar) : 0;
}
bool remote_write(uint64_t address, const void *bytes, uint64_t length) {
    BOOL lost = NO;
    if (ShouldFail(&lost)) return false;
    memcpy((void *)(uintptr_t)address, bytes, (size_t)length);
    return true;
}
uint64_t remote_read64(uint64_t address) {
    BOOL lost = NO;
    return ShouldFail(&lost) ? 0 : *(uint64_t *)(uintptr_t)address;
}

uint64_t r_dlsym_call(int timeout, const char *fn,
                      uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3,
                      uint64_t a4, uint64_t a5, uint64_t a6, uint64_t a7) {
    (void)timeout; (void)a4; (void)a5; (void)a6; (void)a7;
    BOOL lost = NO;
    if (ShouldFail(&lost)) { gLastCall = NO; return 0; }
    uint64_t result = 0;
    if (strcmp(fn, "calloc") == 0)
        result = (uint64_t)(uintptr_t)calloc((size_t)a0, (size_t)a1);
    else if (strcmp(fn, "class_getInstanceVariable") == 0)
        result = (uint64_t)(uintptr_t)class_getInstanceVariable(
            (__bridge Class)(void *)(uintptr_t)a0, (const char *)(uintptr_t)a1);
    else if (strcmp(fn, "objc_getAssociatedObject") == 0)
        result = (uint64_t)(__bridge void *)objc_getAssociatedObject(
            (__bridge id)(void *)(uintptr_t)a0, (const void *)(uintptr_t)a1);
    else if (strcmp(fn, "objc_setAssociatedObject") == 0)
        objc_setAssociatedObject((__bridge id)(void *)(uintptr_t)a0,
            (const void *)(uintptr_t)a1, (__bridge id)(void *)(uintptr_t)a2,
            (objc_AssociationPolicy)a3);
    else abort();
    gLastCall = !lost;
    return result;
}

static ProbeApplication *NewApplication(void) {
    ProbeApplication *app = [ProbeApplication new];
    app->_coordinator = [ProbeCoordinator new];
    app->_coordinator->_flashlightActivityManager = [SBFlashlightActivityManager new];
    app->_captureHardwareButton = [SBCaptureHardwareButton new];
    return app;
}
static void Wait(double seconds) {
    [NSRunLoop.mainRunLoop runUntilDate:
        [NSDate dateWithTimeIntervalSinceNow:seconds]];
}
static void Press(ProbeApplication *app, NSInteger required, NSInteger left) {
    app->_captureHardwareButton->_clickCountToActivateApp = required;
    app->_captureHardwareButton->_remainingClicksDownToActivateApp = left;
    [NSNotificationCenter.defaultCenter postNotificationName:
        @"SBCaptureHardwareButtonPressNotification" object:nil];
}
static uint64_t Associated(SBFlashlightActivityManager *manager,
                           const char *key) {
    return (uint64_t)(__bridge void *)objc_getAssociatedObject(
        manager, sel_registerName(key));
}
static void ResetTrace(void) {
    gCalls = gFailAt = gLostReplyAt = 0;
    gLastCall = gLastMain = YES;
    gLastTimer = nil;
    [gObservers removeAllObjects];
}
static void Cleanup(ProbeApplication *app) {
    id manager = app->_coordinator->_flashlightActivityManager;
    id press = objc_getAssociatedObject(manager,
        sel_registerName("cyanideCameraControlFlashlightPress"));
    if (!press) press = objc_getAssociatedObject(manager,
        sel_registerName("flashlightActivityElementRequestsTogglingFlashlight:"));
    if (press) [NSNotificationCenter.defaultCenter removeObserver:press];
    id timer = objc_getAssociatedObject(manager,
        sel_registerName("cyanideCameraControlFlashlightTimer"));
    if (timer) [timer invalidate];
    objc_setAssociatedObject(manager,
        sel_registerName("flashlightActivityElementRequestsTogglingFlashlight:"),
        nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(manager,
        sel_registerName("cyanideCameraControlFlashlightTimer"),
        nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(manager,
        sel_registerName("cyanideCameraControlFlashlightPress"),
        nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(manager,
        sel_registerName("cyanideCameraControlFlashlightScratch"),
        nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [gObservers removeAllObjects];
}

int main(void) {
    @autoreleasepool {
        gObservers = [NSMutableSet new];
        gApp = NewApplication();
        ResetTrace();
        BOOL built = camera_control_flashlight_apply_in_session();
        NSUInteger total = gCalls;
        if (!built) {
            NSLog(@"CAMERA_TORCH_HOST FAIL build error=%s", camera_control_flashlight_last_error());
            return 1;
        }
        SBFlashlightActivityManager *manager = gApp->_coordinator->_flashlightActivityManager;
        if (gObservers.count != 1 || !Associated(manager,
            "cyanideCameraControlFlashlightTimer") || !Associated(manager,
            "cyanideCameraControlFlashlightPress") || !Associated(manager,
            "cyanideCameraControlFlashlightScratch")) return 2;
        if (camera_control_flashlight_apply_in_session() ||
            gObservers.count != 1) return 2;
        [manager->_times removeAllObjects];
        Press(gApp, 1, 0); Wait(0.1);
        if (manager->_times.count != 1) return 3;
        [manager->_times removeAllObjects];
        Press(gApp, 2, 1); Wait(0.10); Press(gApp, 2, 0); Wait(0.55);
        if (manager->_times.count != 0) return 4;
        Press(gApp, 2, 1); Wait(0.60);
        if (manager->_times.count != 1) return 5;
        [manager->_times removeAllObjects];
        Press(gApp, 2, 2); Wait(0.55); // iOS's camera app owns this press.
        if (manager->_times.count != 0) return 5;
        if (!camera_control_flashlight_stop_in_session() ||
            gObservers.count || (gLastTimer && gLastTimer.isValid)) return 6;
        [manager->_times removeAllObjects];
        Press(gApp, 1, 0); Wait(0.05);
        if (manager->_times.count) return 7;
        NSLog(@"CAMERA_TORCH_HOST timing_and_stop=PASS calls=%lu",
              (unsigned long)total);

        ResetTrace();
        id foreign = [NSObject new];
        objc_setAssociatedObject(manager,
            sel_registerName("flashlightActivityElementRequestsTogglingFlashlight:"),
            foreign, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (camera_control_flashlight_apply_in_session() ||
            Associated(manager, "cyanideCameraControlFlashlightTimer")) return 8;
        if (!camera_control_flashlight_stop_in_session() ||
            Associated(manager,
                "flashlightActivityElementRequestsTogglingFlashlight:") !=
                (uint64_t)(__bridge void *)foreign) return 8;
        objc_setAssociatedObject(manager,
            sel_registerName("flashlightActivityElementRequestsTogglingFlashlight:"),
            nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSLog(@"CAMERA_TORCH_HOST foreign_owner=PASS");

        gApp = NewApplication();
        ResetTrace();
        if (!camera_control_flashlight_apply_in_session()) return 8;
        manager = gApp->_coordinator->_flashlightActivityManager;
        foreign = [NSObject new];
        objc_setAssociatedObject(manager,
            sel_registerName("flashlightActivityElementRequestsTogglingFlashlight:"),
            foreign, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!camera_control_flashlight_stop_in_session() ||
            Associated(manager,
                "flashlightActivityElementRequestsTogglingFlashlight:") !=
                (uint64_t)(__bridge void *)foreign ||
            gObservers.count || (gLastTimer && gLastTimer.isValid)) return 8;
        objc_setAssociatedObject(manager,
            sel_registerName("flashlightActivityElementRequestsTogglingFlashlight:"),
            nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSLog(@"CAMERA_TORCH_HOST foreign_takeover_stop=PASS");

        NSUInteger clean = 0;
        for (NSUInteger fail = 1; fail <= total; ++fail) @autoreleasepool {
            gApp = NewApplication();
            ResetTrace();
            gFailAt = fail;
            BOOL result = camera_control_flashlight_apply_in_session();
            gFailAt = 0;
            manager = gApp->_coordinator->_flashlightActivityManager;
            BOOL noAssociation = !Associated(manager,
                "flashlightActivityElementRequestsTogglingFlashlight:") &&
                !Associated(manager, "cyanideCameraControlFlashlightTimer") &&
                !Associated(manager, "cyanideCameraControlFlashlightPress") &&
                !Associated(manager, "cyanideCameraControlFlashlightScratch");
            BOOL noObserver = gObservers.count == 0;
            BOOL noTimer = !gLastTimer || !gLastTimer.isValid;
            [manager->_times removeAllObjects];
            Press(gApp, 1, 0); Wait(0.01);
            BOOL noAction = manager->_times.count == 0;
            if (!result && noAssociation && noObserver && noTimer && noAction)
                clean++;
            else NSLog(@"CAMERA_TORCH_HOST failure_at=%lu result=%d assoc=%d obs=%d timer=%d action=%d last=%s",
                (unsigned long)fail, result, noAssociation, noObserver,
                noTimer, noAction, camera_control_flashlight_last_error());
            Cleanup(gApp);
        }
        NSLog(@"CAMERA_TORCH_HOST failure_points=%lu/%lu",
            (unsigned long)clean, (unsigned long)total);
        if (clean != total) return 9;

        // The last calls publish the association, timer and observer, then
        // read back ownership. Model a reply lost *after* each mutation: the
        // failure path must still remove its own observer and timer.
        NSUInteger lostClean = 0, lostCount = MIN(total, (NSUInteger)8);
        for (NSUInteger index = total - lostCount + 1; index <= total;
             ++index) @autoreleasepool {
            gApp = NewApplication();
            ResetTrace();
            gLostReplyAt = index;
            BOOL result = camera_control_flashlight_apply_in_session();
            gLostReplyAt = 0;
            manager = gApp->_coordinator->_flashlightActivityManager;
            BOOL noAssociation = !Associated(manager,
                "flashlightActivityElementRequestsTogglingFlashlight:") &&
                !Associated(manager, "cyanideCameraControlFlashlightTimer") &&
                !Associated(manager, "cyanideCameraControlFlashlightPress") &&
                !Associated(manager, "cyanideCameraControlFlashlightScratch");
            BOOL noObserver = gObservers.count == 0;
            BOOL noTimer = !gLastTimer || !gLastTimer.isValid;
            [manager->_times removeAllObjects];
            Press(gApp, 1, 0); Wait(0.01);
            BOOL noAction = manager->_times.count == 0;
            if (!result && noAssociation && noObserver && noTimer && noAction)
                lostClean++;
            else NSLog(@"CAMERA_TORCH_HOST lost_reply_at=%lu result=%d assoc=%d obs=%d timer=%d action=%d last=%s",
                (unsigned long)index, result, noAssociation, noObserver,
                noTimer, noAction, camera_control_flashlight_last_error());
            Cleanup(gApp);
        }
        NSLog(@"CAMERA_TORCH_HOST lost_reply_points=%lu/%lu",
            (unsigned long)lostClean, (unsigned long)lostCount);
        return lostClean == lostCount ? 0 : 10;
    }
}
