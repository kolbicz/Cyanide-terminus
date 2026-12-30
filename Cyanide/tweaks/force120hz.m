// SPDX-License-Identifier: GPL-3.0-only
// Adapted from SmoothEnabler/Sources/terminus/remote/motion_120hz.inc
// (published base 605f3a2, GPL-3.0-only). No file or persistent iOS setting
// is changed. The SpringBoard RemoteCall session is supplied by Cyanide.

#import "force120hz.h"
#import "force120hz_slide.h"
#import "remote_objc.h"
#import "../LogTextView.h"
#import "../TaskRop/RemoteCall.h"

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <uuid/uuid.h>
#import <stdio.h>
#import <string.h>
#import <sys/sysctl.h>

static const char kEnvironmentSelector[] = "_internalDebugEnvironmentVariables";
static const char kAppsOriginalKey[] = "CyanideForce120HzOriginalEnvironmentIMP";
static const char kAppsDictionaryKey[] = "CyanideForce120HzOwnedEnvironment";
static const char kHomeOriginalKey[] = "CyanideForce120HzOriginalQuartzOption";
static const char kOptionName[] = "CA_FORCE_120HZ";
static const uint8_t kCacheUUID[16] = {
    0x78, 0xb5, 0x5c, 0xff, 0x20, 0xf4, 0x3a, 0x39,
    0x81, 0xaf, 0xb6, 0x53, 0x0b, 0x7e, 0x97, 0x89,
};
static const uint64_t kCacheBase = UINT64_C(0x180000000);
static const uint64_t kStockLaunchEnvironmentIMP = UINT64_C(0x1c5917a1c);
static int gTargetPID;
static uint64_t gTargetGeneration;
static __thread const char *gLastError = "no error";

const char *force120hz_last_error(void) { return gLastError; }

static bool f120_sysctl_equals(const char *key, const char *expected)
{
    char value[64] = {0};
    size_t size = sizeof(value);
    return sysctlbyname(key, value, &size, NULL, 0) == 0 &&
           size > 1 && size <= sizeof(value) &&
           value[sizeof(value) - 1] == 0 && strcmp(value, expected) == 0;
}

bool force120hz_supported(void)
{
    // The QuartzCore and FrontBoard receiver chain has been checked and
    // measured on this exact device/build. Unknown builds must fail closed.
    return f120_sysctl_equals("hw.machine", "iPhone18,2") &&
           f120_sysctl_equals("kern.osversion", "24B156");
}

static bool f120_session_ready(void)
{
    int pid = remote_call_current_pid();
    uint64_t generation = remote_call_current_process_generation();
    if (pid <= 1 || generation == 0) return false;
    if (gTargetPID != pid || gTargetGeneration != generation) {
        gTargetPID = pid;
        gTargetGeneration = generation;
    }
    return true;
}

static uint64_t f120_strip_code(uint64_t address)
{
#if defined(__arm64__) || defined(__arm64e__)
    __asm__ volatile("xpaci %0" : "+r"(address));
#endif
    return address;
}

static bool f120_remote_symbol(const char *name, uint64_t *symbol)
{
    uint64_t text = r_alloc_str(name);
    if (!text) return false;
    uint64_t value = r_dlsym_call(R_TIMEOUT, "dlsym",
                                  (uint64_t)(uintptr_t)RTLD_DEFAULT,
                                  text, 0, 0, 0, 0, 0, 0);
    bool ok = r_last_call_ok() && value != 0;
    r_free(text);
    if (ok) *symbol = value;
    return ok;
}

static uint64_t f120_assoc_get(uint64_t owner, uint64_t key, bool *ok)
{
    uint64_t value = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject",
                                  owner, key, 0, 0, 0, 0, 0, 0);
    *ok = r_last_call_ok();
    return value;
}

static bool f120_assoc_set(uint64_t owner, uint64_t key, uint64_t value)
{
    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", owner, key, value,
                 value ? OBJC_ASSOCIATION_RETAIN : OBJC_ASSOCIATION_ASSIGN,
                 0, 0, 0, 0);
    return r_last_call_ok();
}

static bool f120_assoc_clear_if(uint64_t owner, uint64_t key,
                                  uint64_t expected)
{
    bool readOK = false;
    uint64_t current = f120_assoc_get(owner, key, &readOK);
    if (!readOK) return false;
    if (!current) return true; // previous cleanup step already completed
    if (!expected || current != expected) return false;
    (void)f120_assoc_set(owner, key, 0);
    // A lost setter reply is allowed only if readback proves it cleared.
    uint64_t after = f120_assoc_get(owner, key, &readOK);
    return readOK && after == 0;
}

// The exact 24B156 cache contains FrontBoard's stock class method at the
// pinned unslid address above. Verify the local cache UUID/base and derive
// the target cache slide from two independent libobjc function pointers.
// An inconsistent slide or prior hook (including SmoothEnabler) refuses.
static bool f120_matches_stock_imp(uint64_t remoteIMP, uint64_t remoteGetter)
{
    bool (*cacheUUID)(uuid_t) = dlsym(RTLD_DEFAULT,
                                      "_dyld_get_shared_cache_uuid");
    const void *(*cacheRange)(size_t *) = dlsym(RTLD_DEFAULT,
                                                "_dyld_get_shared_cache_range");
    void *localGetter = dlsym(RTLD_DEFAULT, "objc_getAssociatedObject");
    void *localSetter = dlsym(RTLD_DEFAULT, "objc_setAssociatedObject");
    uint64_t remoteSetter = 0;
    uuid_t observedUUID = {0};
    size_t mappedLength = 0;
    uint64_t mappedBase = cacheRange ?
        (uint64_t)(uintptr_t)cacheRange(&mappedLength) : 0;
    if (!cacheUUID || !cacheUUID(observedUUID) ||
        memcmp(observedUUID, kCacheUUID, sizeof kCacheUUID) != 0 ||
        mappedBase < kCacheBase || mappedBase - kCacheBase > UINT64_C(0x20000000) ||
        mappedLength == 0 || !localGetter || !localSetter || !remoteGetter ||
        !f120_remote_symbol("objc_setAssociatedObject", &remoteSetter))
        return false;
    uint64_t localStock = kStockLaunchEnvironmentIMP + mappedBase - kCacheBase;
    return force120hz_match_remote_stock(
        f120_strip_code((uint64_t)(uintptr_t)localGetter),
        f120_strip_code(remoteGetter),
        f120_strip_code((uint64_t)(uintptr_t)localSetter),
        f120_strip_code(remoteSetter),
        localStock, f120_strip_code(remoteIMP));
}

static bool f120_quartz_option(unsigned *out)
{
    void *quartz = dlopen(
        "/System/Library/Frameworks/QuartzCore.framework/QuartzCore",
        RTLD_NOW | RTLD_LOCAL);
    const char *(*name)(unsigned) = quartz ? dlsym(
        quartz, "CAGetDebugOptionEnvVariableName") : NULL;
    if (!name) {
        if (quartz) dlclose(quartz);
        return false;
    }
    for (unsigned index = 0; index < 256; ++index) {
        const char *candidate = name(index);
        if (!candidate) break;
        if (strcmp(candidate, kOptionName) == 0) {
            dlclose(quartz);
            uint64_t remoteName = r_dlsym_call(R_TIMEOUT,
                "CAGetDebugOptionEnvVariableName", index, 0, 0, 0, 0, 0, 0, 0);
            if (!r_last_call_ok() || !remoteName) return false;
            char text[32] = {0};
            if (!remote_read_string(remoteName, text, sizeof(text)) ||
                strcmp(text, kOptionName) != 0) return false;
            *out = index;
            return true;
        }
    }
    dlclose(quartz);
    return false;
}

static bool f120_option_read(unsigned option, uint32_t *value)
{
    uint64_t result = r_dlsym_call(R_TIMEOUT, "CAGetDebugOption", option,
                                    0, 0, 0, 0, 0, 0, 0);
    if (!r_last_call_ok()) return false;
    *value = (uint32_t)result;
    return true;
}

static bool f120_option_write(unsigned option, uint32_t value)
{
    r_dlsym_call(R_TIMEOUT, "CASetDebugOption", option, value,
                 0, 0, 0, 0, 0, 0);
    if (!r_last_call_ok()) return false;
    uint32_t observed = UINT32_MAX;
    return f120_option_read(option, &observed) && observed == value;
}

static uint64_t f120_marker_pointer(uint64_t marker)
{
    if (!marker || !r_responds(marker, "pointerValue")) return 0;
    uint64_t value = r_msg2(marker, "pointerValue", 0, 0, 0, 0);
    return r_last_call_ok() ? value : 0;
}

static bool f120_apps_restore(void)
{
    uint64_t cls = r_class("FBApplicationProcess");
    uint64_t hook = r_sel(kEnvironmentSelector);
    uint64_t key = r_sel(kAppsOriginalKey);
    uint64_t ownedKey = r_sel(kAppsDictionaryKey);
    if (!cls || !hook || !key || !ownedKey) return false;
    bool readOK = false;
    uint64_t marker = f120_assoc_get(cls, key, &readOK);
    if (!readOK) return false;
    if (!marker) return true; // no change owned by Cyanide

    uint64_t ownedDictionary = f120_assoc_get(cls, ownedKey, &readOK);
    if (!readOK) return false;
    uint64_t hookDictionary = f120_assoc_get(cls, hook, &readOK);
    if (!readOK) return false;

    uint64_t original = f120_marker_pointer(marker);
    uint64_t method = r_dlsym_call(R_TIMEOUT, "class_getClassMethod",
                                    cls, hook, 0, 0, 0, 0, 0, 0);
    uint64_t getter = 0;
    if (!original || !method || !f120_remote_symbol(
            "objc_getAssociatedObject", &getter) ||
        !f120_matches_stock_imp(original, getter)) {
        log_user("[MOTION120] Original app-launch method could not be verified; respring to restore.\n");
        return false;
    }
    uint64_t current = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                     method, 0, 0, 0, 0, 0, 0, 0);
    if (!r_last_call_ok()) return false;
    if (f120_strip_code(current) != f120_strip_code(getter) &&
        f120_strip_code(current) != f120_strip_code(original)) {
        log_user("[MOTION120] Another app changed the launch hook; leaving it untouched.\n");
        return false;
    }
    if (f120_strip_code(current) == f120_strip_code(getter)) {
        if (!force120hz_can_resume_cleanup(true, hookDictionary,
                                           ownedDictionary)) {
            log_user("[MOTION120] Another tweak changed the app environment; leaving it untouched.\n");
            return false;
        }
        r_dlsym_call(R_TIMEOUT, "method_setImplementation", method, original,
                     0, 0, 0, 0, 0, 0);
        uint64_t observed = r_dlsym_call(R_TIMEOUT,
            "method_getImplementation", method, 0, 0, 0, 0, 0, 0, 0);
        if (!r_last_call_ok() ||
            f120_strip_code(observed) != f120_strip_code(original)) return false;
    } else if (!force120hz_can_resume_cleanup(true, hookDictionary,
                                               ownedDictionary)) {
        log_user("[MOTION120] Another tweak owns the app environment; leaving it untouched.\n");
        return false;
    }
    // The setter and association updates are separate remote calls. Refuse
    // to clear a dictionary that another tweak changed after our first read.
    hookDictionary = f120_assoc_get(cls, hook, &readOK);
    if (!force120hz_can_resume_cleanup(readOK, hookDictionary,
                                       ownedDictionary)) return false;
    // Clear only our objects, with original-IMP marker last. A failed cleanup
    // can be resumed on the next call after the method is already stock.
    bool ok = f120_assoc_clear_if(cls, hook, ownedDictionary) &&
              f120_assoc_clear_if(cls, ownedKey, ownedDictionary) &&
              f120_assoc_clear_if(cls, key, marker);
    if (ok) log_user("[MOTION120] App-launch environment restored.\n");
    return ok;
}

static bool f120_apps_apply(void)
{
    uint64_t cls = r_class("FBApplicationProcess");
    uint64_t hook = r_sel(kEnvironmentSelector);
    uint64_t key = r_sel(kAppsOriginalKey);
    uint64_t ownedKey = r_sel(kAppsDictionaryKey);
    uint64_t dictionaryClass = r_class("NSDictionary");
    if (!cls || !hook || !key || !ownedKey || !dictionaryClass) return false;
    uint64_t method = r_dlsym_call(R_TIMEOUT, "class_getClassMethod",
                                    cls, hook, 0, 0, 0, 0, 0, 0);
    uint64_t getter = 0;
    if (!method || !f120_remote_symbol("objc_getAssociatedObject", &getter))
        return false;
    uint64_t current = r_dlsym_call(R_TIMEOUT, "method_getImplementation",
                                     method, 0, 0, 0, 0, 0, 0, 0);
    if (!r_last_call_ok() || !current) return false;
    bool readOK = false;
    uint64_t marker = f120_assoc_get(cls, key, &readOK);
    if (!readOK) return false;
    if (marker) {
        uint64_t original = f120_marker_pointer(marker);
        bool owned = original && f120_matches_stock_imp(original, getter) &&
            f120_strip_code(current) == f120_strip_code(getter);
        uint64_t existing = f120_assoc_get(cls, hook, &readOK);
        uint64_t ownDictionary = readOK ? f120_assoc_get(cls, ownedKey, &readOK) : 0;
        if (!owned || !force120hz_owned_environment(readOK, existing,
                                                    ownDictionary)) {
            log_user("[MOTION120] Existing app-launch hook is ambiguous; no change.\n");
            return false;
        }
        uint64_t envKey = r_nsstr_retained(kOptionName);
        uint64_t entry = envKey ? r_msg2(existing, "objectForKey:", envKey, 0, 0, 0) : 0;
        if (envKey) r_release(envKey);
        char value[8] = {0};
        bool match = entry && r_read_nsstring(entry, value, sizeof(value)) &&
            strcmp(value, "1") == 0;
        if (match) log_user("[MOTION120] App-launch environment already active.\n");
        return match;
    }
    if (!f120_matches_stock_imp(current, getter)) {
        log_user("[MOTION120] Foreign/unknown app-launch hook; no change.\n");
        return false;
    }
    // Another owner may associate data under this selector while leaving the
    // method's stock IMP intact. Never overwrite or later clear that value.
    uint64_t existingAssociation = f120_assoc_get(cls, hook, &readOK);
    uint64_t existingOwned = readOK ? f120_assoc_get(cls, ownedKey, &readOK) : 0;
    if (!force120hz_selector_available(readOK, existingAssociation,
                                       existingOwned)) {
        log_user("[MOTION120] App-launch selector already has associated state; no change.\n");
        return false;
    }
    uint64_t stockEnv = r_msg2(cls, kEnvironmentSelector, 0, 0, 0, 0);
    if (!r_last_call_ok() ||
        (stockEnv && r_msg2(stockEnv, "count", 0, 0, 0, 0) != 0)) {
        log_user("[MOTION120] Stock launch environment is nonempty/unknown; no change.\n");
        return false;
    }
    if (stockEnv && !r_last_call_ok()) return false;

    uint64_t nsValue = r_nsstr_retained("1");
    uint64_t nsKey = r_nsstr_retained(kOptionName);
    uint64_t dict = (nsValue && nsKey) ? r_msg2(dictionaryClass,
        "dictionaryWithObject:forKey:", nsValue, nsKey, 0, 0) : 0;
    bool dictRetained = false;
    if (dict) {
        dict = r_msg2(dict, "retain", 0, 0, 0, 0);
        dictRetained = dict && r_last_call_ok();
    }
    if (nsValue) r_release(nsValue);
    if (nsKey) r_release(nsKey);
    if (!dictRetained) return false;

    uint64_t markerObject = r_msg2(r_class("NSValue"), "valueWithPointer:",
                                   current, 0, 0, 0);
    if (markerObject) markerObject = r_msg2(markerObject, "retain", 0, 0, 0, 0);
    if (!markerObject || !r_last_call_ok()) {
        r_release(dict);
        return false;
    }
    bool associated = f120_assoc_set(cls, ownedKey, dict) &&
                      f120_assoc_set(cls, key, markerObject) &&
                      f120_assoc_set(cls, hook, dict);
    r_release(markerObject);
    r_release(dict);
    if (!associated) {
        // No method was patched. A lost association reply may still have
        // installed our value; only clear objects whose identity matches.
        bool cleaned = f120_assoc_clear_if(cls, hook, dict) &&
                       f120_assoc_clear_if(cls, ownedKey, dict) &&
                       f120_assoc_clear_if(cls, key, markerObject);
        if (!cleaned) log_user("[MOTION120] Partial launch association retained; respring before retry.\n");
        return false;
    }

    uint64_t old = r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                                 method, getter, 0, 0, 0, 0, 0, 0);
    bool sent = r_last_call_ok();
    uint64_t observedIMP = r_dlsym_call(R_TIMEOUT,
        "method_getImplementation", method, 0, 0, 0, 0, 0, 0, 0);
    bool observed = r_last_call_ok();
    bool correct = sent && observed &&
        f120_strip_code(old) == f120_strip_code(current) &&
        f120_strip_code(observedIMP) == f120_strip_code(getter);
    if (correct) {
        uint64_t environment = r_msg2(cls, kEnvironmentSelector, 0, 0, 0, 0);
        correct = r_last_call_ok() && environment != 0;
        if (correct) {
            bool assocOK = false;
            uint64_t expected = f120_assoc_get(cls, hook, &assocOK);
            correct = assocOK && environment == expected;
        }
    }
    if (!correct) {
        // A lost reply can mean the setter ran. Preserve the association and
        // original IMP marker if readback is unavailable: the hook then still
        // has a valid target and a later same-boot restore remains possible.
        if (!observed) {
            log_user("[MOTION120] Launch-hook status unknown; associations retained. Respring if needed.\n");
            return false;
        }
        if (f120_strip_code(observedIMP) == f120_strip_code(getter)) {
            uint64_t restore = sent && old ? old : current;
            (void)r_dlsym_call(R_TIMEOUT, "method_setImplementation",
                               method, restore, 0, 0, 0, 0, 0, 0);
            uint64_t after = r_dlsym_call(R_TIMEOUT,
                "method_getImplementation", method, 0, 0, 0, 0, 0, 0, 0);
            if (!r_last_call_ok() ||
                f120_strip_code(after) != f120_strip_code(restore)) {
                log_user("[MOTION120] Launch-hook rollback uncertain; marker retained. Respring to restore.\n");
                return false;
            }
        } else if (f120_strip_code(observedIMP) != f120_strip_code(current)) {
            log_user("[MOTION120] Another launch hook appeared; leaving markers for review.\n");
            return false;
        }
        bool associationOK = false;
        uint64_t hookValue = f120_assoc_get(cls, hook, &associationOK);
        uint64_t ownedValue = associationOK ?
            f120_assoc_get(cls, ownedKey, &associationOK) : 0;
        if (!force120hz_owned_environment(associationOK, hookValue,
                                          ownedValue)) {
            log_user("[MOTION120] Launch association changed; markers retained for review.\n");
            return false;
        }
        bool cleaned = f120_assoc_clear_if(cls, hook, ownedValue) &&
                       f120_assoc_clear_if(cls, ownedKey, ownedValue) &&
                       f120_assoc_clear_if(cls, key, markerObject);
        if (!cleaned) {
            log_user("[MOTION120] Launch association cleanup uncertain; respring before retry.\n");
            return false;
        }
        log_user("[MOTION120] Launch hook did not verify and was rolled back.\n");
        return false;
    }
    log_user("[MOTION120] 120 Hz enabled for apps launched after this run.\n");
    return true;
}

static bool f120_home_marker(uint64_t cls, uint64_t key, bool *exists,
                             uint32_t *original)
{
    bool ok = false;
    uint64_t marker = f120_assoc_get(cls, key, &ok);
    if (!ok) return false;
    *exists = marker != 0;
    *original = 0;
    if (!marker) return true;
    if (!r_responds(marker, "unsignedIntValue")) return false;
    uint64_t number = r_msg2(marker, "unsignedIntValue", 0, 0, 0, 0);
    if (!r_last_call_ok()) return false;
    *original = (uint32_t)number;
    return true;
}

static bool f120_home_apply(void)
{
    unsigned option = 0;
    uint64_t owner = r_class("FBApplicationProcess");
    uint64_t key = r_sel(kHomeOriginalKey);
    if (!owner || !key || !f120_quartz_option(&option)) return false;
    bool marker = false;
    uint32_t original = 0, current = 0;
    if (!f120_home_marker(owner, key, &marker, &original) ||
        !f120_option_read(option, &current)) return false;
    if (current > 1 || (marker && original > 1)) return false;
    if (marker) {
        if (current == 1) return true;
        log_user("[MOTION120] Home option changed after Cyanide; no override.\n");
        return false;
    }
    if (current == 1) {
        log_user("[MOTION120] Home 120 Hz is already enabled by another owner.\n");
        return true;
    }
    uint64_t markerValue = r_msg2(r_class("NSNumber"),
                                   "numberWithUnsignedInt:", current, 0, 0, 0);
    if (markerValue) markerValue = r_msg2(markerValue, "retain", 0, 0, 0, 0);
    if (!markerValue || !r_last_call_ok()) return false;
    bool marked = f120_assoc_set(owner, key, markerValue);
    r_release(markerValue);
    if (!marked) return false;
    if (!f120_option_write(option, 1)) {
        // Setter may have run despite a lost reply. Restore the observed
        // original when possible; leave marker on uncertain cleanup.
        bool rolledBack = f120_option_write(option, current);
        if (rolledBack) (void)f120_assoc_set(owner, key, 0);
        log_user("[MOTION120] Home option did not verify; no confirmed change.\n");
        return false;
    }
    log_user("[MOTION120] Home Screen 120 Hz enabled until respring/reboot.\n");
    return true;
}

static bool f120_home_restore(void)
{
    unsigned option = 0;
    uint64_t owner = r_class("FBApplicationProcess");
    uint64_t key = r_sel(kHomeOriginalKey);
    if (!owner || !key || !f120_quartz_option(&option)) return false;
    bool marker = false;
    uint32_t original = 0, current = 0;
    if (!f120_home_marker(owner, key, &marker, &original) ||
        !f120_option_read(option, &current)) return false;
    if (current > 1 || (marker && original > 1)) return false;
    if (!marker) return true;
    if (current != 1 && current != original) {
        log_user("[MOTION120] Home option changed after Cyanide; no override.\n");
        return false;
    }
    if (current != original && !f120_option_write(option, original)) return false;
    bool ok = f120_assoc_set(owner, key, 0);
    if (ok) log_user("[MOTION120] Home Screen option restored.\n");
    return ok;
}

bool force120hz_apply_in_session(uint32_t flags)
{
    if (!force120hz_supported() || !f120_session_ready() ||
        (flags & ~(Force120HzApps | Force120HzSpringBoard))) {
        gLastError = "unsupported device/build or missing SpringBoard session";
        log_user("[MOTION120] Only iPhone18,2 / 24B156 is admitted.\n");
        return false;
    }
    if (flags == 0) return force120hz_stop_in_session();
    // Reconcile a changed choice. Each restore checks the remote marker and
    // current value before touching it, so a foreign tweak is never undone.
    if (!(flags & Force120HzApps) && !f120_apps_restore()) {
        gLastError = "app-launch environment restore could not be verified";
        return false;
    }
    if (!(flags & Force120HzSpringBoard) && !f120_home_restore()) {
        gLastError = "Home Screen option restore could not be verified";
        return false;
    }
    bool appsBefore = false;
    if (flags & Force120HzApps) {
        uint64_t cls = r_class("FBApplicationProcess");
        uint64_t key = r_sel(kAppsOriginalKey);
        bool ok = false;
        if (!cls || !key) {
            gLastError = "FBApplicationProcess marker is unavailable";
            return false;
        }
        appsBefore = f120_assoc_get(cls, key, &ok) != 0;
        if (!ok) {
            gLastError = "could not read existing app-launch marker";
            return false;
        }
        if (!f120_apps_apply()) {
            gLastError = "app-launch hook is unavailable, owned by another tweak, or uncertain";
            return false;
        }
    }
    if ((flags & Force120HzSpringBoard) && !f120_home_apply()) {
        if ((flags & Force120HzApps) && !appsBefore) (void)f120_apps_restore();
        gLastError = "Home Screen QuartzCore option did not verify";
        return false;
    }
    gLastError = "no error";
    return true;
}

bool force120hz_stop_in_session(void)
{
    if (!force120hz_supported() || !f120_session_ready()) {
        gLastError = "unsupported device/build or missing SpringBoard session";
        return false;
    }
    bool apps = f120_apps_restore();
    bool home = f120_home_restore();
    gLastError = apps && home ? "no error" :
        "120 Hz restore could not be verified; respring restores stock";
    return apps && home;
}

void force120hz_forget_remote_state(void)
{
    gTargetPID = 0;
    gTargetGeneration = 0;
}
