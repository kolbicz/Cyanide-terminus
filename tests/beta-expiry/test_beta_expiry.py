#!/usr/bin/env python3
"""No Beta Expiry Alert takes the date from SpringBoard's own trigger, only on betas, and the undo journal knows it."""
import pathlib, re, subprocess, tempfile
CY = pathlib.Path(__file__).resolve().parents[2] / "Cyanide"
S, M, H, P = ((CY / f).read_text() for f in ("SettingsViewController.m", "tweaks/springboard_tweaks.m", "tweaks/springboard_tweaks.h", "installer/PackageCatalog.m"))
assert S.count("kSettingsDSNoBetaExpiry") == S.count("kSettingsDSNoSpotlightReturn") and len(re.findall(r"\bnoBetaExpiry\b", S)) == len(re.findall(r"\bnoSpotlightReturn\b", S))
assert "@(DSTweakBetaExpiry)" in S and "result.noBetaExpiry = springboard_tweak_no_beta_expiry_in_session();" in S
assert P.count("enabledKey:kSettingsDSNoBetaExpiry") == 1 and "if (!terminus_backend_is_ios_beta_build())\n                    expiry.installDisabledReason" in P
ids = [x.strip() for x in re.search(r"typedef enum \{([^}]*)DSTweakCount", H).group(1).split(",")]
names = re.findall(r'@"(\w+)"', re.search(r"kDSTweakNames\[DSTweakCount\] = \{(.*?)\};", M, re.S).group(1))
assert ids.index("DSTweakBetaExpiry") == names.index("betaexpiry")
def fn(sig):
    i = M.index("\n" + sig); return M[i:M.index("\n}\n", i) + 3]
assert "springboard_journal_write(target," in fn("static bool ds_poke_pointer_ivar(")
CODE = r"""
#import <Foundation/Foundation.h>
#include <assert.h>
enum { DSTweakBetaExpiry = 11 };
enum { CLS = 1, APP, TRIGGER, DATE };
static uint64_t date = DATE; static int said, journal; static bool pending, noTrigger, noField, lost, stuck;
void log_user(const char *f, ...) { said++; }
void springboard_journal_begin(int t) { journal = t; }
bool springboard_tweak_undo_pending(int t) { return pending; }
uint64_t r_class(const char *n) { return CLS; }
bool r_is_objc_ptr(uint64_t p) { return p != 0; }
bool r_last_main_ok(void) { return !lost; }
uint64_t r_msg2_main(uint64_t o, const char *s, uint64_t a, uint64_t b, uint64_t c, uint64_t d) { assert(!strcmp(s, "sharedApplication")); return lost ? 0 : APP; }
uint64_t r_ivar_value(uint64_t o, const char *n) {
    if (o == APP) { assert(!strcmp(n, "_developerBuildExpirationTrigger")); return noTrigger ? 0 : TRIGGER; }
    assert(o == TRIGGER && !strcmp(n, "_expirationDate")); return noField ? 0 : date; }
void ds_read_class_name(uint64_t o, char *b, size_t n) { strlcpy(b, "SBDeveloperBuildExpirationTrigger", n); }
uint64_t ds_object_class(uint64_t o) { return CLS; }
uint64_t ds_resolve_ivar_target(uint64_t o, uint64_t c, const char *n) { return noField ? 0 : o + 24; }
bool ds_poke_pointer_ivar(uint64_t o, uint64_t c, const char *n, uint64_t v) {
    assert(journal == DSTweakBetaExpiry && o == TRIGGER && !strcmp(n, "_expirationDate") && !v);
    if (stuck) return false; date = v; return pending = true; }
""" + fn("bool springboard_tweak_no_beta_expiry_in_session(void)") + r"""
#define on springboard_tweak_no_beta_expiry_in_session
int main(void) {
    assert(on() && !date && !said);
    assert(on() && !said);                                   // again
    pending = false; assert(on() && said == 1);              // never had a date
    noField = true; assert(!on()); noField = false; date = DATE;
    stuck = true; assert(!on()); stuck = false; said = 0;
    noTrigger = true; assert(!on() && said == 1); said = 0;
    lost = true; assert(!on() && !said);                     // a lost connection isn't "not on this iOS"
    puts("beta expiry ok"); }
"""
with tempfile.TemporaryDirectory() as tmp:
    pathlib.Path(tmp, "t.m").write_text(CODE)
    subprocess.run(["clang", "-w", "-fobjc-arc", "-framework", "Foundation", f"{tmp}/t.m", "-o", f"{tmp}/t"], check=True)
    raise SystemExit(subprocess.run([f"{tmp}/t"]).returncode)
