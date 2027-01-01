#!/usr/bin/env python3
"""Face ID Auto-Home: one native SpringBoard method swap and its lifecycle."""
import pathlib
import re
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
CY = ROOT / "Cyanide"
S = (CY / "SettingsViewController.m").read_text()
H = (CY / "SettingsViewController.h").read_text()
FAH = (CY / "tweaks/faceid_autohome.m").read_text()
CATALOG = (CY / "installer/PackageCatalog.m").read_text()
README = (ROOT / "README.md").read_text()

key = "kSettingsFaceIDAutoHomeEnabled"
for line in (
    f"extern NSString * const {key};",
    "SectionFaceIDAutoHome,",
    f'{key} = @"FaceIDAutoHomeEnabled"',
    f"{key}: @NO,",
    f'{{ {key}, "Face ID Auto-Home", NULL, settings_stop_faceid_autohome_registered, faceidautohome_forget_remote_state, NULL, NO, NO }}',
    f"BOOL runFaceIDAutoHome = settings_enabled_tweak_should_run(d, {key}, springBoardPendingOnly);",
    "if (runFaceIDAutoHome) total++;",
    "|| runFaceIDAutoHome ||",
    'if (runFaceIDAutoHome) [enabledTweaks addObject:@"faceid-autohome"];',
    "bool ok = settings_apply_faceid_autohome(d);",
    "if (runFaceIDAutoHome) {",
    "case SectionFaceIDAutoHome: return self.faceIDAutoHomeRows;",
    "if (section == SectionFaceIDAutoHome) {",
    '@"action": @"faceidautohome-restore"',
    f"faceidautohome_stop_in_session()",
):
    assert line in S or line in H, line

for line in [
    f"{{ {key}, \"Face ID Auto-Home\", NULL, settings_stop_faceid_autohome_registered, faceidautohome_forget_remote_state, NULL, NO, NO }}",
    'if (section == SectionFaceIDAutoHome) {',
    'case SectionFaceIDAutoHome: return self.faceIDAutoHomeRows;',
    'if (indexPath.section == SectionFaceIDAutoHome) {',
    '@"action": @"faceidautohome-restore"',
]:
    assert S.count(line) == 1, line

oneshot = S.split("static NSSet<NSString *> *settings_springboard_oneshot_keys(void)", 1)[1]
oneshot = oneshot.split("static dispatch_once_t once;", 1)[1]
assert key in oneshot
assert f"if (runFaceIDAutoHome) total++;" in S

assert CATALOG.count('initWithIdentifier:@"com.darksword.faceid-autohome"') == 1
assert CATALOG.count("enabledKey:" + key) == 1
assert "            faceIDAutoHome,\n" in CATALOG
assert "faceIDAutoHome.settingsSection = kSecFaceIDAutoHome;" in CATALOG
assert "Face ID Auto-Home" in README

# The stock IMP must live with SpringBoard, not in Cyanide's preferences: a
# respring discards both the method patch and its saved pointer together.
assert "objc_getAssociatedObject" in FAH and "objc_setAssociatedObject" in FAH
assert "NSUserDefaults" not in FAH and "kern.boottime" not in FAH
assert '#define FAH_TARGET_CLASS "SBPearlUnlockTrigger"' in FAH
assert 'r_class(FAH_TARGET_CLASS)' in FAH and 'r_sel("bioUnlock")' in FAH
assert 'r_class("NSProxy")' in FAH and 'r_sel("isProxy")' in FAH
assert '"method_setImplementation"' in FAH and '"method_getImplementation"' in FAH
assert "NSTimer" not in FAH and "dispatch_after" not in FAH and "usleep" not in FAH
for api in ("faceidautohome_apply_in_session", "faceidautohome_stop_in_session",
            "faceidautohome_forget_remote_state"):
    assert f"{api}(" in FAH
    assert api in (CY / "tweaks/faceid_autohome.h").read_text()

IMPL = re.sub(r"^#import .*$", "", FAH, flags=re.M)
CODE = r'''
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <assert.h>
#define R_TIMEOUT 5
typedef uint64_t u;
bool r_last_call_ok(void) { return true; }
bool r_is_objc_ptr(u p) { return p > 0x10000; }
u r_class(const char *n) { return (u)objc_getClass(n); }
u r_sel(const char *n) { return (u)sel_registerName(n); }
u r_msg2(u obj, const char *name, u a, u b, u c, u d) {
    return (u)((u (*)(id, SEL, u, u, u, u))objc_msgSend)(
        (__bridge id)(void *)obj, sel_registerName(name), a, b, c, d);
}
u r_dlsym_call(int timeout, const char *fn,
               u a, u b, u c, u d, u e, u f, u g, u h) {
    (void)timeout; (void)e; (void)f; (void)g; (void)h;
    if (!strcmp(fn, "class_getInstanceMethod"))
        return (u)class_getInstanceMethod((__bridge Class)(void *)a, (SEL)b);
    if (!strcmp(fn, "method_getImplementation"))
        return (u)method_getImplementation((Method)(void *)a);
    if (!strcmp(fn, "method_setImplementation"))
        return (u)method_setImplementation((Method)(void *)a, (IMP)(void *)b);
    if (!strcmp(fn, "objc_getAssociatedObject"))
        return (u)(__bridge void *)objc_getAssociatedObject(
            (__bridge id)(void *)a, (const void *)b);
    if (!strcmp(fn, "objc_setAssociatedObject")) {
        objc_setAssociatedObject((__bridge id)(void *)a, (const void *)b,
            (__bridge id)(void *)c, (objc_AssociationPolicy)d);
        return 0;
    }
    abort();
}
void log_user(const char *format, ...) { (void)format; }

@interface SBPearlUnlockTrigger : NSObject
- (BOOL)bioUnlock;
@end
@implementation SBPearlUnlockTrigger
- (BOOL)bioUnlock { return NO; }
@end

@interface FAControl : NSObject
- (BOOL)bioUnlockElse;
@end
@implementation FAControl
- (BOOL)bioUnlockElse { return NO; }
@end
''' + IMPL + r'''
int main(void) { @autoreleasepool {
    Method m = class_getInstanceMethod(SBPearlUnlockTrigger.class, @selector(bioUnlock));
    IMP stock = method_getImplementation(m);
    SBPearlUnlockTrigger *trigger = [SBPearlUnlockTrigger new];
    assert(![trigger bioUnlock]);

    assert(faceidautohome_apply_in_session());
    assert([trigger bioUnlock]);
    assert(faceidautohome_apply_in_session());
    assert(faceidautohome_stop_in_session());
    assert(method_getImplementation(m) == stock);
    assert(![trigger bioUnlock]);

    // Mimic closing and reopening Cyanide in the same SpringBoard process.
    assert(faceidautohome_apply_in_session());
    faceidautohome_forget_remote_state();
    assert(faceidautohome_stop_in_session());
    assert(method_getImplementation(m) == stock);
    assert(![trigger bioUnlock]);

    // A foreign replacement must not be overwritten or silently re-exposed.
    assert(faceidautohome_apply_in_session());
    IMP other = method_getImplementation(class_getInstanceMethod(
        FAControl.class, @selector(bioUnlockElse)));
    method_setImplementation(m, other);
    assert(!faceidautohome_apply_in_session());
    assert(!faceidautohome_stop_in_session());
    method_setImplementation(m, stock);
    assert(faceidautohome_apply_in_session());
    assert([trigger bioUnlock]);
    assert(faceidautohome_stop_in_session());
    assert(method_getImplementation(m) == stock);
    assert(![trigger bioUnlock]);
    puts("faceidautohome ok");
} return 0; }
'''

with tempfile.TemporaryDirectory() as tmp:
    source = pathlib.Path(tmp, "faceid.m")
    executable = pathlib.Path(tmp, "faceid")
    source.write_text(CODE)
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-Wno-everything", "-framework",
                    "Foundation", str(source), "-o", str(executable)], check=True)
    result = subprocess.run([str(executable)], check=True, capture_output=True, text=True)
    assert "faceidautohome ok" in result.stdout

print("faceid autohome ok")
