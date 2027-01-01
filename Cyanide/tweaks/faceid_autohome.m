//
//  faceid_autohome.m
//  Cyanide
//
//  One native SpringBoard method patch, with no timers and no polling.
//
//  -[SBPearlUnlockTrigger bioUnlock] tells SpringBoard's biometric unlock path
//  that the matched face should complete the unlock. It is replaced with
//  -[NSProxy isProxy], which returns YES without using its arguments. The
//  normal Face ID flow then opens the Home Screen.
//
//  The stock IMP is kept as an associated object on SBPearlUnlockTrigger.
//  That keeps it tied to the exact SpringBoard process: Cyanide can restart
//  and still restore stock, while a respring discards both the patch and its
//  saved pointer together. No system file or persistent preference changes.
//

#import "faceid_autohome.h"
#import "remote_objc.h"
#import "../LogTextView.h"
#import "../TaskRop/RemoteCall.h"

#import <Foundation/Foundation.h>
#import <stdio.h>

// On the class: the code bioUnlock had before Cyanide replaced it.
#define FAH_STOCK_KEY "cyanideFaceIDAutoHomeStock"
#define FAH_TARGET_CLASS "SBPearlUnlockTrigger"

static uint64_t fah_bio_unlock_method(void)
{
    uint64_t cls = r_class(FAH_TARGET_CLASS);
    uint64_t sel = r_sel("bioUnlock");
    if (!r_is_objc_ptr(cls) || !sel) return 0;
    return r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod",
                        cls, sel, 0, 0, 0, 0, 0, 0);
}

// -[NSProxy isProxy] returns YES and ignores extra arguments.
static uint64_t fah_true_imp(void)
{
    uint64_t cls = r_class("NSProxy");
    uint64_t sel = r_sel("isProxy");
    if (!r_is_objc_ptr(cls) || !sel) return 0;
    uint64_t method = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod",
                                   cls, sel, 0, 0, 0, 0, 0, 0);
    if (!method) return 0;
    return r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                        method, 0, 0, 0, 0, 0, 0, 0);
}

static uint64_t fah_stock_number(void)
{
    uint64_t cls = r_class(FAH_TARGET_CLASS);
    uint64_t key = r_sel(FAH_STOCK_KEY);
    if (!r_is_objc_ptr(cls) || !key) return 0;
    uint64_t number = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                   cls, key, 0, 0, 0, 0, 0, 0);
    return r_last_call_ok() && r_is_objc_ptr(number) ? number : 0;
}

static uint64_t fah_saved_original_imp(void)
{
    uint64_t number = fah_stock_number();
    if (!number) return 0;
    uint64_t imp = r_msg2(number, "unsignedLongLongValue", 0, 0, 0, 0);
    return r_last_call_ok() ? imp : 0;
}

static bool fah_save_original_imp(uint64_t imp)
{
    uint64_t cls = r_class(FAH_TARGET_CLASS);
    uint64_t key = r_sel(FAH_STOCK_KEY);
    uint64_t number = r_msg2(r_class("NSNumber"), "numberWithUnsignedLongLong:",
                             imp, 0, 0, 0);
    if (!r_is_objc_ptr(cls) || !key || !r_is_objc_ptr(number) ||
        !r_last_call_ok()) return false;

    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                 cls, key, number, 0x301 /* retain */, 0, 0, 0, 0);
    return r_last_call_ok() && fah_stock_number() == number && r_last_call_ok();
}

static bool fah_clear_saved_original_imp(void)
{
    uint64_t cls = r_class(FAH_TARGET_CLASS);
    uint64_t key = r_sel(FAH_STOCK_KEY);
    if (!r_is_objc_ptr(cls) || !key) return false;
    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject",
                 cls, key, 0, 0x301 /* retain */, 0, 0, 0, 0);
    return r_last_call_ok() && fah_stock_number() == 0 && r_last_call_ok();
}

bool faceidautohome_apply_in_session(void)
{
    uint64_t method = fah_bio_unlock_method();
    uint64_t trueImp = fah_true_imp();
    if (!method || !trueImp) {
        printf("[AUTOHOME] unavailable method=0x%llx trueIMP=0x%llx\n",
               method, trueImp);
        log_user("[AUTOHOME] This SpringBoard build does not expose the Face ID unlock trigger. Nothing changed.\n");
        return false;
    }

    uint64_t current = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                    method, 0, 0, 0, 0, 0, 0, 0);
    if (!current) {
        log_user("[AUTOHOME] Could not read the Face ID unlock trigger. Nothing changed.\n");
        return false;
    }
    if (current == trueImp) {
        uint64_t original = fah_saved_original_imp();
        if (!original) {
            // Never pretend this is restorable if the saved stock IMP is
            // missing. A respring still returns to stock.
            printf("[AUTOHOME] already patched without a saved original\n");
            log_user("[AUTOHOME] Face ID auto-unlock is already active, but its stock behavior is unknown; respring before changing it.\n");
            return false;
        }
        printf("[AUTOHOME] already armed method=0x%llx original=0x%llx\n",
               method, original);
        return true;
    }

    // A different implementation owns the method now. Do not overwrite a
    // third-party Face ID tweak or replace the stock method silently.
    uint64_t saved = fah_saved_original_imp();
    if (saved && saved != current) {
        printf("[AUTOHOME] method changed by someone else method=0x%llx current=0x%llx saved=0x%llx\n",
               method, current, saved);
        log_user("[AUTOHOME] Another tweak changed Face ID unlock. Respring, then use only one Face ID unlock tweak.\n");
        return false;
    }

    if (!fah_save_original_imp(current)) {
        printf("[AUTOHOME] could not save original IMP 0x%llx\n", current);
        log_user("[AUTOHOME] Could not save the stock Face ID unlock behavior. Nothing changed.\n");
        return false;
    }
    r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                 method, trueImp, 0, 0, 0, 0, 0, 0);
    uint64_t after = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                  method, 0, 0, 0, 0, 0, 0, 0);
    if (after != trueImp) {
        // A lost reply after method_setImplementation is harmless when the
        // read-back shows the change. Anything else is rolled back before the
        // saved original is removed.
        r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                     method, current, 0, 0, 0, 0, 0, 0);
        fah_clear_saved_original_imp();
        printf("[AUTOHOME] apply failed method=0x%llx current=0x%llx\n",
               method, after);
        log_user("[AUTOHOME] Could not enable Face ID auto-unlock. Nothing changed.\n");
        return false;
    }

    printf("[AUTOHOME] bioUnlock method=0x%llx original=0x%llx replacement=0x%llx\n",
           method, current, trueImp);
    log_user("[AUTOHOME] Face ID auto-unlock armed. A matching face now completes the unlock; no timers are used.\n");
    return true;
}

bool faceidautohome_stop_in_session(void)
{
    uint64_t method = fah_bio_unlock_method();
    uint64_t trueImp = fah_true_imp();
    if (!method || !trueImp) {
        log_user("[AUTOHOME] This SpringBoard build does not expose the Face ID unlock trigger. Nothing changed.\n");
        return false;
    }

    uint64_t current = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                    method, 0, 0, 0, 0, 0, 0, 0);
    if (!current) {
        log_user("[AUTOHOME] Could not read the Face ID unlock trigger; respring restores stock unlock.\n");
        return false;
    }

    uint64_t saved = fah_saved_original_imp();
    if (current == trueImp) {
        uint64_t original = saved;
        if (!original) {
            log_user("[AUTOHOME] The stock trigger is not known any more; respring restores stock unlock.\n");
            return false;
        }
        r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                     method, original, 0, 0, 0, 0, 0, 0);
        uint64_t after = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                      method, 0, 0, 0, 0, 0, 0, 0);
        if (after != original) {
            printf("[AUTOHOME] restore failed method=0x%llx current=0x%llx\n",
                   method, after);
            log_user("[AUTOHOME] Stock Face ID unlock was not restored; respring restores it.\n");
            return false;
        }
    } else if (saved && current != saved) {
        // Another tweak replaced our implementation. Keep the saved stock so
        // that tweak restoring us later cannot silently bring auto-unlock back.
        printf("[AUTOHOME] restore refused: method changed by someone else current=0x%llx saved=0x%llx\n",
               current, saved);
        log_user("[AUTOHOME] Another tweak replaced Face ID auto-unlock. Respring, then use only one Face ID unlock tweak.\n");
        return false;
    }

    fah_clear_saved_original_imp();
    printf("[AUTOHOME] stock Face ID unlock restored\n");
    log_user("[AUTOHOME] Stock Face ID unlock behavior restored for this SpringBoard session.\n");
    return true;
}

void faceidautohome_forget_remote_state(void)
{
    // The saved original IMP is an associated object in SpringBoard, not a
    // process-local pointer. Nothing here can become stale on a target change.
}
