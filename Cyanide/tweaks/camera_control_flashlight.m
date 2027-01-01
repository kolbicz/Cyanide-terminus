// SPDX-License-Identifier: GPL-3.0-only
// Port of CameraTorch's camera_flashlight.inc at commit 0392a9f.
// Original project: https://github.com/elixss/CameraTorch (local
// research version supplied by the device owner). Cyanide keeps the original
// GPL-3.0-only license for this module.
//
// A Foundation-only graph observes SpringBoard's Camera Control press. iOS
// owns the double-click app launch; the first click moves one NSTimer to
// now+0.45s and the second click moves it far away. Single Click fires now.
// No executable page, system file, or persistent SpringBoard setting changes.
// Apply after a fresh restart. An old Samae direct manager observer is not
// discoverable through the public NSNotificationCenter API; unlike the source
// tweak, this port never removes another app's observer to hide that conflict.

#import "camera_control_flashlight.h"
#import "remote_objc.h"
#import "../TaskRop/RemoteCall.h"

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <stddef.h>
#import <stdio.h>
#import <string.h>
#import <sys/sysctl.h>

enum { CT_SCRATCH_SIZE = 0x100, CT_DATE_SLOT = 0x80,
       CT_ARRAY_SLOT = 0xa0, CT_OBJECT_CAP = 24 };

typedef struct {
    double never;
    uint64_t manager, toggle, button, slot, invoke, one, two, zero;
} CTWords;
_Static_assert(sizeof(CTWords) < CT_DATE_SLOT, "scratch words overlap date");

typedef struct {
    uint64_t scratch, scratchData, manager, toggle, timerKey, pressKey;
    uint64_t scratchKey, press, timer;
    uint64_t center, name;
    uint64_t retained[CT_OBJECT_CAP];
    size_t retainedCount;
    bool registrationStarted;
} CTBuild;

static char gCTError[256];

static bool ct_fail(const char *reason) {
    snprintf(gCTError, sizeof gCTError, "%s", reason ?: "Camera Control link failed");
    printf("[CC_TORCH] %s\n", gCTError);
    return false;
}

const char *camera_control_flashlight_last_error(void) { return gCTError; }
void camera_control_flashlight_forget_remote_state(void) { gCTError[0] = 0; }

static bool ct_exact_target(void) {
#if defined(CAMERA_CONTROL_FLASHLIGHT_HOST_TEST)
    return true;
#else
    char machine[64] = {0}, build[64] = {0};
    size_t machineSize = sizeof machine, buildSize = sizeof build;
    return sysctlbyname("hw.machine", machine, &machineSize, NULL, 0) == 0 &&
        sysctlbyname("kern.osversion", build, &buildSize, NULL, 0) == 0 &&
        strcmp(machine, "iPhone18,2") == 0 && strcmp(build, "24B156") == 0;
#endif
}

bool camera_control_flashlight_supported_device(void) { return ct_exact_target(); }

static uint64_t ct_retain(CTBuild *b, uint64_t object) {
    if (!object || b->retainedCount >= CT_OBJECT_CAP) return 0;
    uint64_t retained = r_msg2(object, "retain", 0, 0, 0, 0);
    if (!r_last_call_ok() || retained != object) return 0;
    b->retained[b->retainedCount++] = object;
    return object;
}

static uint64_t ct_owned(CTBuild *b, uint64_t object) {
    if (!object || b->retainedCount >= CT_OBJECT_CAP) return 0;
    b->retained[b->retainedCount++] = object;
    return object;
}

static void ct_release_local_owners(CTBuild *b) {
    while (b->retainedCount) r_release(b->retained[--b->retainedCount]);
    b->scratch = 0;
}

static uint64_t ct_object(CTBuild *b, uint64_t target, const char *selector,
                          uint64_t a0, uint64_t a1, uint64_t a2,
                          uint64_t a3) {
    uint64_t object = r_msg2(target, selector, a0, a1, a2, a3);
    return r_last_call_ok() && r_is_objc_ptr(object) ? ct_retain(b, object) : 0;
}

static bool ct_send(uint64_t target, const char *selector,
                    uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    r_msg2(target, selector, a0, a1, a2, a3);
    return r_last_call_ok();
}

static bool ct_send_main(uint64_t target, const char *selector,
                         uint64_t a0, uint64_t a1, uint64_t a2, uint64_t a3) {
    r_msg2_main(target, selector, a0, a1, a2, a3);
    return r_last_main_ok();
}

static bool ct_ivar_exists(uint64_t cls, const char *name) {
    uint64_t text = r_alloc_str(name);
    if (!text) return false;
    uint64_t ivar = r_dlsym_call(R_TIMEOUT, "class_getInstanceVariable",
                                cls, text, 0, 0, 0, 0, 0, 0);
    bool ok = r_last_call_ok() && ivar != 0;
    r_free(text);
    return ok;
}

// NSInvocation copies each argument's bytes from remote scratch immediately.
// `retainArguments` is required for objects used after the app exits.
static uint64_t ct_invocation(CTBuild *b, uint64_t target,
                              const char *selectorName,
                              const uint64_t *argumentAddresses,
                              size_t count, bool retainArguments) {
    uint64_t selector = r_sel(selectorName);
    uint64_t invClass = r_class("NSInvocation");
    if (!selector || !r_is_objc_ptr(invClass) || count > 6) return 0;
    uint64_t signature = r_msg2(target, "methodSignatureForSelector:",
                                selector, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(signature)) return 0;
    uint64_t inv = ct_object(b, invClass, "invocationWithMethodSignature:",
                             signature, 0, 0, 0);
    if (!inv || !ct_send(inv, "setTarget:", target, 0, 0, 0) ||
        !ct_send(inv, "setSelector:", selector, 0, 0, 0)) return 0;
    for (size_t index = 0; index < count; ++index) {
        if (!argumentAddresses[index]) continue;
        if (!ct_send(inv, "setArgument:atIndex:", argumentAddresses[index],
                     2 + index, 0, 0)) return 0;
    }
    if (retainArguments && !ct_send(inv, "retainArguments", 0, 0, 0, 0))
        return 0;
    return inv;
}

static uint64_t ct_array(CTBuild *b, uint64_t arrayClass,
                         const uint64_t *objects, size_t count) {
    if (count > 8 || !remote_write(b->scratch + CT_ARRAY_SLOT,
                                  objects, count * sizeof(*objects))) return 0;
    return ct_object(b, arrayClass, "arrayWithObjects:count:",
                     b->scratch + CT_ARRAY_SLOT, count, 0, 0);
}

static bool ct_assoc_set(uint64_t manager, uint64_t key, uint64_t value) {
    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", manager, key, value,
                 OBJC_ASSOCIATION_RETAIN_NONATOMIC, 0, 0, 0, 0);
    return r_last_call_ok();
}

static uint64_t ct_assoc_get(uint64_t manager, uint64_t key, bool *ok) {
    uint64_t result = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                   manager, key, 0, 0, 0, 0, 0, 0);
    *ok = r_last_call_ok();
    return result;
}

// Only our observer and our timer are touched. We deliberately do not
// unregister SBFlashlightActivityManager (or any other app's observer).
// A failed RemoteCall reply is ambiguous, so an unsuccessful cleanup requires
// a reboot and keeps local retains rather than risking a dangling observer.
static bool ct_remove_owned(const CTBuild *b) {
    bool clean = true, lookup = false;
    // `press` must come from our private association (or the local builder),
    // never from the shared CameraTorch key: another app may replace it.
    if (b->manager && b->pressKey && b->press) {
        uint64_t owned = ct_assoc_get(b->manager, b->pressKey, &lookup);
        clean &= lookup && (owned == 0 || owned == b->press);
        if (!lookup || (owned && owned != b->press)) return false;
    }
    if (b->center && b->press && b->name)
        clean &= ct_send_main(b->center, "removeObserver:name:object:",
                              b->press, b->name, 0, 0);
    if (b->timer)
        clean &= ct_send_main(b->timer, "invalidate", 0, 0, 0, 0);
    // Keep the scratch association alive if the observer/timer may still use
    // the NSInvocation return-value slot. A reboot is the recovery route.
    if (!clean) return false;
    if (b->manager && b->toggle && b->press) {
        uint64_t linked = ct_assoc_get(b->manager, b->toggle, &lookup);
        clean &= lookup;
        if (lookup && linked == b->press)
            clean &= ct_assoc_set(b->manager, b->toggle, 0);
    }
    if (b->manager && b->pressKey && b->press) {
        uint64_t linked = ct_assoc_get(b->manager, b->pressKey, &lookup);
        clean &= lookup && (linked == 0 || linked == b->press);
        if (lookup && linked == b->press)
            clean &= ct_assoc_set(b->manager, b->pressKey, 0);
    }
    if (b->manager && b->timerKey && b->timer) {
        uint64_t linked = ct_assoc_get(b->manager, b->timerKey, &lookup);
        clean &= lookup && (linked == 0 || linked == b->timer);
        if (lookup && linked == b->timer)
            clean &= ct_assoc_set(b->manager, b->timerKey, 0);
    }
    if (b->manager && b->toggle) {
        uint64_t linked = ct_assoc_get(b->manager, b->toggle, &lookup);
        clean &= lookup && (linked == 0 || linked != b->press);
    }
    if (b->manager && b->pressKey) {
        uint64_t linked = ct_assoc_get(b->manager, b->pressKey, &lookup);
        clean &= lookup && linked == 0;
    }
    if (b->manager && b->timerKey) {
        uint64_t linked = ct_assoc_get(b->manager, b->timerKey, &lookup);
        clean &= lookup && linked == 0;
    }
    if (!clean) return false;
    if (b->manager && b->scratchKey && b->scratchData) {
        uint64_t linked = ct_assoc_get(b->manager, b->scratchKey, &lookup);
        if (!lookup || (linked && linked != b->scratchData)) return false;
        if (linked == b->scratchData &&
            !ct_assoc_set(b->manager, b->scratchKey, 0)) return false;
        linked = ct_assoc_get(b->manager, b->scratchKey, &lookup);
        clean &= lookup && linked == 0;
    }
    return clean;
}

bool camera_control_flashlight_apply_in_session(void) {
    gCTError[0] = 0;
    if (!ct_exact_target()) return ct_fail("requires iPhone18,2 / 24B156");
    if (remote_call_current_pid() <= 1)
        return ct_fail("no live SpringBoard RemoteCall session");

    CTBuild b = {0};
    bool applied = false, lookup = false;
    const uint64_t timerClass = r_class("NSTimer");
    const uint64_t arrayClass = r_class("NSArray");
    const uint64_t expressionClass = r_class("NSExpression");
    const uint64_t dataClass = r_class("NSMutableData");
    const uint64_t appClass = r_class("UIApplication");
    const uint64_t dateClass = r_class("NSDate");
    const uint64_t centerClass = r_class("NSNotificationCenter");
    const uint64_t runLoopClass = r_class("NSRunLoop");
    const uint64_t buttonClass = r_class("SBCaptureHardwareButton");
    if (!r_is_objc_ptr(timerClass) || !r_is_objc_ptr(arrayClass) ||
        !r_is_objc_ptr(expressionClass) || !r_is_objc_ptr(dataClass) ||
        !r_is_objc_ptr(appClass) ||
        !r_is_objc_ptr(dateClass) || !r_is_objc_ptr(centerClass) ||
        !r_is_objc_ptr(runLoopClass) || !r_is_objc_ptr(buttonClass)) {
        return ct_fail("required SpringBoard/Foundation class is absent");
    }
    uint64_t app = r_msg2_main(appClass, "sharedApplication", 0, 0, 0, 0);
    if (!r_last_main_ok() || !r_is_objc_ptr(app))
        return ct_fail("SpringBoard application is unavailable");
    uint64_t coordinator = r_msg2_main(app, "appIntentsCoordinator", 0, 0, 0, 0);
    if (!r_last_main_ok() || !r_is_objc_ptr(coordinator))
        return ct_fail("SpringBoard app-intents coordinator is unavailable");
    b.manager = r_is_objc_ptr(coordinator) ?
        r_ivar_value(coordinator, "_flashlightActivityManager") : 0;
    uint64_t button = r_ivar_value(app, "_captureHardwareButton");
    b.toggle = r_sel("flashlightActivityElementRequestsTogglingFlashlight:");
    b.timerKey = r_sel("cyanideCameraControlFlashlightTimer");
    b.pressKey = r_sel("cyanideCameraControlFlashlightPress");
    b.scratchKey = r_sel("cyanideCameraControlFlashlightScratch");
    uint64_t invoke = r_sel("invoke");
    uint64_t isButton = r_is_objc_ptr(button) ?
        r_msg2(button, "isKindOfClass:", buttonClass, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(b.manager) || !r_is_objc_ptr(button) ||
        !r_last_call_ok() || !(isButton & 1u) ||
        !b.toggle || !b.timerKey || !b.pressKey || !b.scratchKey || !invoke ||
        !r_responds(b.manager,
            "flashlightActivityElementRequestsTogglingFlashlight:") ||
        !ct_ivar_exists(buttonClass, "_clickCountToActivateApp") ||
        !ct_ivar_exists(buttonClass,
            "_remainingClicksDownToActivateApp")) {
        return ct_fail("Camera Control layout or flashlight receiver differs");
    }
    uint64_t already = ct_assoc_get(b.manager, b.toggle, &lookup);
    if (!lookup) return ct_fail("could not read existing Camera Control owner");
    if (already) return ct_fail("Camera Control is already linked; restart first");
    already = ct_assoc_get(b.manager, b.timerKey, &lookup);
    if (!lookup || already) return ct_fail("stale Cyanide Camera Control timer; restart first");
    already = ct_assoc_get(b.manager, b.pressKey, &lookup);
    if (!lookup || already) return ct_fail("stale Cyanide Camera Control observer; restart first");
    already = ct_assoc_get(b.manager, b.scratchKey, &lookup);
    if (!lookup || already) return ct_fail("stale Cyanide Camera Control scratch; restart first");

    b.scratchData = ct_object(&b, dataClass, "dataWithLength:",
                              CT_SCRATCH_SIZE, 0, 0, 0);
    b.scratch = b.scratchData ? r_msg2(b.scratchData,
                                       "mutableBytes", 0, 0, 0, 0) : 0;
    if (!b.scratchData || !r_last_call_ok() || !b.scratch) {
        ct_fail("persistent remote scratch unavailable"); goto finish;
    }
    const uint64_t slot = b.scratch + CT_DATE_SLOT;
    CTWords words = {.never = 1e9, .manager = b.manager, .toggle = b.toggle,
        .button = button, .slot = slot, .invoke = invoke,
        .one = 1, .two = 2, .zero = 0};
    if (!remote_write(b.scratch, &words, sizeof words)) {
        ct_fail("remote scratch write failed"); goto finish;
    }
#define CT_ADDR(field) (b.scratch + offsetof(CTWords, field))

    b.name = ct_owned(&b, r_nsstr_retained(
        "SBCaptureHardwareButtonPressNotification"));
    uint64_t format = ct_owned(&b, r_nsstr_retained(
        "CAST(CAST(now(),'NSNumber')+TERNARY(clickCountToActivateApp==1,0,"
        "TERNARY(remainingClicksDownToActivateApp==1,0.45,1000000000)),"
        "'NSDate')"));
    uint64_t mode = ct_owned(&b, r_nsstr_retained([NSRunLoopCommonModes UTF8String]));
    if (!b.name || !format || !mode) {
        ct_fail("SpringBoard string allocation failed"); goto finish;
    }
    uint64_t expression = ct_object(&b, expressionClass,
        "expressionWithFormat:argumentArray:", format, 0, 0, 0);
    if (!expression) { ct_fail("click expression could not be built"); goto finish; }
    uint64_t date = r_msg2(expression,
        "expressionValueWithObject:context:", button, 0, 0, 0);
    if (!r_last_call_ok() || !r_is_objc_ptr(date) ||
        !ct_retain(&b, date)) {
        ct_fail("click timing rehearsal failed"); goto finish;
    }
    uint64_t isDate = r_msg2(date, "isKindOfClass:", dateClass, 0, 0, 0);
    if (!r_last_call_ok() || !(isDate & 1u)) {
        ct_fail("click expression did not return NSDate"); goto finish;
    }

    uint64_t timerArgs[5] = {CT_ADDR(never), CT_ADDR(manager),
        CT_ADDR(toggle), CT_ADDR(zero), CT_ADDR(one)};
    uint64_t make = ct_invocation(&b, timerClass,
        "timerWithTimeInterval:target:selector:userInfo:repeats:",
        timerArgs, 5, true);
    if (!make || !ct_send(make, "invoke", 0, 0, 0, 0) ||
        !ct_send(make, "getReturnValue:", slot, 0, 0, 0)) {
        ct_fail("flashlight timer factory failed"); goto finish;
    }
    // The holder retains the autoreleased timer before a later remote call.
    uint64_t holder = ct_object(&b, arrayClass, "arrayWithObjects:count:",
                                slot, 1, 0, 0);
    b.timer = holder ? r_msg2(holder, "firstObject", 0, 0, 0, 0) : 0;
    if (!r_last_call_ok() || !r_is_objc_ptr(b.timer) ||
        !ct_retain(&b, b.timer)) {
        ct_fail("flashlight timer was not retained"); goto finish;
    }

    uint64_t readArgs[2] = {CT_ADDR(button), CT_ADDR(zero)};
    uint64_t fetchArgs[1] = {CT_ADDR(slot)};
    uint64_t storeArgs[2] = {CT_ADDR(slot), CT_ADDR(two)};
    uint64_t read = ct_invocation(&b, expression,
        "expressionValueWithObject:context:", readArgs, 2, true);
    uint64_t fetch = read ? ct_invocation(&b, read, "getReturnValue:",
                                          fetchArgs, 1, false) : 0;
    uint64_t set = ct_invocation(&b, b.timer, "setFireDate:", NULL, 0, true);
    uint64_t store = set ? ct_invocation(&b, set,
        "setArgument:atIndex:", storeArgs, 2, false) : 0;
    if (!read || !fetch || !set || !store) {
        ct_fail("flashlight press chain failed"); goto finish;
    }
    uint64_t order[4] = {read, fetch, store, set};
    uint64_t steps = ct_array(&b, arrayClass, order, 4);
    uint64_t pressArgs[1] = {CT_ADDR(invoke)};
    b.press = steps ? ct_invocation(&b, steps,
        "makeObjectsPerformSelector:", pressArgs, 1, true) : 0;
    b.center = ct_object(&b, centerClass, "defaultCenter", 0, 0, 0, 0);
    uint64_t runLoop = ct_object(&b, runLoopClass, "mainRunLoop", 0, 0, 0, 0);
    if (!steps || !b.press || !b.center || !runLoop) {
        ct_fail("flashlight notification chain failed"); goto finish;
    }

    b.registrationStarted = true;
    if (!ct_assoc_set(b.manager, b.scratchKey, b.scratchData) ||
        !ct_assoc_set(b.manager, b.pressKey, b.press) ||
        !ct_assoc_set(b.manager, b.timerKey, b.timer) ||
        !ct_assoc_set(b.manager, b.toggle, b.press) ||
        !ct_send_main(runLoop, "addTimer:forMode:", b.timer, mode, 0, 0) ||
        !ct_send_main(b.center, "addObserver:selector:name:object:",
                      b.press, invoke, b.name, 0)) {
        ct_fail("flashlight registration failed; restart if cleanup is uncertain");
        goto finish;
    }
    if (ct_assoc_get(b.manager, b.toggle, &lookup) != b.press || !lookup ||
        ct_assoc_get(b.manager, b.pressKey, &lookup) != b.press || !lookup ||
        ct_assoc_get(b.manager, b.scratchKey, &lookup) != b.scratchData || !lookup ||
        ct_assoc_get(b.manager, b.timerKey, &lookup) != b.timer || !lookup) {
        ct_fail("flashlight ownership readback failed"); goto finish;
    }
    printf("[CC_TORCH] PASS press=0x%llx timer=0x%llx, double-click app preserved\n",
           b.press, b.timer);
    applied = true;

finish:
    if (!applied && b.registrationStarted && !ct_remove_owned(&b)) {
        // A notification observer never retains its object. Retain the graph
        // in SpringBoard if cleanup was ambiguous; a reboot clears it.
        ct_fail("Camera Control cleanup uncertain; reboot before retrying");
        return false;
    }
    ct_release_local_owners(&b);
    return applied;
#undef CT_ADDR
}

bool camera_control_flashlight_stop_in_session(void) {
    gCTError[0] = 0;
    if (!ct_exact_target()) return ct_fail("requires iPhone18,2 / 24B156");
    if (remote_call_current_pid() <= 1)
        return ct_fail("no live SpringBoard RemoteCall session");
    CTBuild b = {0};
    uint64_t appClass = r_class("UIApplication");
    uint64_t centerClass = r_class("NSNotificationCenter");
    if (!r_is_objc_ptr(appClass) || !r_is_objc_ptr(centerClass))
        return ct_fail("SpringBoard classes unavailable");
    uint64_t app = r_msg2_main(appClass, "sharedApplication", 0, 0, 0, 0);
    uint64_t coordinator = r_is_objc_ptr(app) ?
        r_msg2_main(app, "appIntentsCoordinator", 0, 0, 0, 0) : 0;
    b.manager = r_is_objc_ptr(coordinator) ?
        r_ivar_value(coordinator, "_flashlightActivityManager") : 0;
    b.toggle = r_sel("flashlightActivityElementRequestsTogglingFlashlight:");
    b.timerKey = r_sel("cyanideCameraControlFlashlightTimer");
    b.pressKey = r_sel("cyanideCameraControlFlashlightPress");
    b.scratchKey = r_sel("cyanideCameraControlFlashlightScratch");
    bool lookup = false;
    if (!r_is_objc_ptr(b.manager) || !b.toggle || !b.timerKey ||
        !b.pressKey || !b.scratchKey)
        return ct_fail("Camera Control manager unavailable");
    b.timer = ct_assoc_get(b.manager, b.timerKey, &lookup);
    if (!lookup) return ct_fail("could not read Cyanide timer ownership");
    b.press = ct_assoc_get(b.manager, b.pressKey, &lookup);
    if (!lookup) return ct_fail("could not read Cyanide observer ownership");
    b.scratchData = ct_assoc_get(b.manager, b.scratchKey, &lookup);
    if (!lookup) return ct_fail("could not read Cyanide scratch ownership");
    // The timer key is specific to Cyanide. A different owner may have the
    // public flashlight selector association; disabling our package must
    // never remove that owner's observer.
    if (!b.timer && !b.press && !b.scratchData) return true;
    if (!r_is_objc_ptr(b.timer) || !r_is_objc_ptr(b.press) ||
        !r_is_objc_ptr(b.scratchData))
        return ct_fail("Cyanide Camera Control ownership is incomplete; restart first");
    b.center = r_msg2(centerClass, "defaultCenter", 0, 0, 0, 0);
    b.name = r_nsstr_retained("SBCaptureHardwareButtonPressNotification");
    if (!r_is_objc_ptr(b.center) || !b.name) {
        if (b.name) r_release(b.name);
        return ct_fail("notification center unavailable");
    }
    bool stopped = ct_remove_owned(&b);
    r_release(b.name);
    if (!stopped) return ct_fail("Camera Control stop uncertain; reboot before retrying");
    printf("[CC_TORCH] STOP observer and timer removed\n");
    return true;
}
