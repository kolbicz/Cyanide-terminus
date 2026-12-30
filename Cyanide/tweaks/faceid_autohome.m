//
//  faceid_autohome.m
//  Cyanide
//
//  One-time native SpringBoard patch, no timers and no polling.
//
//  -[SBPearlUnlockTrigger bioUnlock] overrides the Mesa trigger's answer and
//  always returns NO. That answer tells SpringBoard's biometric unlock path
//  whether a matching Face ID should complete the unlock. Returning YES here
//  for a face that has already been matched lets SpringBoard's existing
//  unlock flow run unchanged, instead of Cyanide trying to drive unlock
//  itself with timers or synthetic UI calls.
//
//  The replacement is -[NSProxy isProxy], which returns YES and ignores its
//  arguments. The original IMP is persisted with the boot time so a later
//  Cyanide launch in the same boot can restore stock.
//

#import "faceid_autohome.h"
#import "remote_objc.h"
#import "../LogTextView.h"
#import "../TaskRop/RemoteCall.h"

#import <Foundation/Foundation.h>
#import <stdio.h>
#import <sys/sysctl.h>
#import <sys/time.h>

static uint64_t gFAHMethod = 0;
static uint64_t gFAHOriginalImp = 0;
static bool gFAHApplied = false;

static NSString *const kFAHOriginalImpKey = @"CyanideFaceIDAutoHomeOriginalImp";
static NSString *const kFAHOriginalImpBootKey = @"CyanideFaceIDAutoHomeOriginalImpBootTime";

static uint64_t fah_boot_time(void)
{
    struct timeval bootTime = {0};
    size_t size = sizeof(bootTime);
    if (sysctlbyname("kern.boottime", &bootTime, &size, NULL, 0) != 0) return 0;
    return (uint64_t)bootTime.tv_sec;
}

static void fah_save_original_imp(uint64_t imp)
{
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:@(imp) forKey:kFAHOriginalImpKey];
    [d setObject:@(fah_boot_time()) forKey:kFAHOriginalImpBootKey];
}

static uint64_t fah_saved_original_imp(void)
{
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if ([[d objectForKey:kFAHOriginalImpBootKey] unsignedLongLongValue] != fah_boot_time()) return 0;
    return [[d objectForKey:kFAHOriginalImpKey] unsignedLongLongValue];
}

static void fah_clear_saved_original_imp(void)
{
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d removeObjectForKey:kFAHOriginalImpKey];
    [d removeObjectForKey:kFAHOriginalImpBootKey];
}

static uint64_t fah_bio_unlock_method(void)
{
    uint64_t cls = r_class("SBPearlUnlockTrigger");
    uint64_t sel = r_sel("bioUnlock");
    if (!r_is_objc_ptr(cls) || sel == 0) return 0;
    return r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod",
                        cls, sel, 0, 0, 0, 0, 0, 0);
}

// -[NSProxy isProxy] returns YES and ignores extra arguments.
static uint64_t fah_true_imp(void)
{
    uint64_t cls = r_class("NSProxy");
    uint64_t sel = r_sel("isProxy");
    if (!r_is_objc_ptr(cls) || sel == 0) return 0;
    uint64_t method = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod",
                                   cls, sel, 0, 0, 0, 0, 0, 0);
    if (!method) return 0;
    return r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                        method, 0, 0, 0, 0, 0, 0, 0);
}

bool faceidautohome_apply_in_session(void)
{
    uint64_t method = fah_bio_unlock_method();
    uint64_t trueImp = fah_true_imp();
    if (!method || !trueImp) {
        printf("[AUTOHOME] unavailable method=0x%llx trueIMP=0x%llx\n", method, trueImp);
        log_user("[AUTOHOME] This SpringBoard build does not expose the Face ID unlock trigger. Nothing changed.\n");
        return false;
    }

    uint64_t current = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                    method, 0, 0, 0, 0, 0, 0, 0);
    if (current != trueImp) {
        uint64_t old = r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                                    method, trueImp, 0, 0, 0, 0, 0, 0);
        if (!old) {
            printf("[AUTOHOME] method_setImplementation failed\n");
            log_user("[AUTOHOME] Could not enable Face ID auto-unlock.\n");
            return false;
        }
        gFAHOriginalImp = old;
        fah_save_original_imp(old);
    } else {
        // Already armed in this SpringBoard session, perhaps by an earlier
        // Cyanide launch. Keep the original IMP for the restore path.
        gFAHOriginalImp = fah_saved_original_imp();
    }

    gFAHMethod = method;
    gFAHApplied = true;
    printf("[AUTOHOME] bioUnlock method=0x%llx original=0x%llx replacement=0x%llx\n",
           method, gFAHOriginalImp, trueImp);
    log_user("[AUTOHOME] Face ID auto-unlock armed. A matching face now completes the unlock; no timers are used.\n");
    return true;
}

bool faceidautohome_stop_in_session(void)
{
    uint64_t method = gFAHMethod ?: fah_bio_unlock_method();
    uint64_t trueImp = fah_true_imp();
    if (!method || !trueImp) return false;

    uint64_t current = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                    method, 0, 0, 0, 0, 0, 0, 0);
    if (current == trueImp) {
        uint64_t original = gFAHOriginalImp ?: fah_saved_original_imp();
        if (!original) {
            log_user("[AUTOHOME] The original trigger isn't known any more; respring restores stock unlock.\n");
            return false;
        }
        r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                     method, original, 0, 0, 0, 0, 0, 0);
    }

    fah_clear_saved_original_imp();
    gFAHApplied = false;
    log_user("[AUTOHOME] Stock Face ID unlock behavior restored for this SpringBoard session.\n");
    return true;
}

void faceidautohome_forget_remote_state(void)
{
    gFAHMethod = 0;
    gFAHOriginalImp = 0;
    gFAHApplied = false;
}
