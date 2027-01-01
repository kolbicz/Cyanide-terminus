#!/usr/bin/env python3
"""Changes can still be undone after Cyanide was deleted and installed again (#437).

Runs the real mg_load and mg_tweak_set against a temporary cache. The keychain
and the app's folder are replaced, so "deleting the app" empties one of them.
"""
import pathlib
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = (ROOT / "Cyanide/tweaks/mobilegestalt.m").read_text(encoding="utf-8")
UI = (ROOT / "Cyanide/MobileGestaltViewController.m").read_text(encoding="utf-8")


def between(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i)]


def body(text, signature):
    i = text.index(signature)
    return text[i:text.index("\n}\n", i) + 3]


CODE = between(SRC, "static NSString * const kMGCacheExtra", "static const char *kMGIPadUIKeys[]")
CODE += between(SRC, "static const char *kMGIPadUIKeys[]", "static const char *kMGIPadUIClassKey")
CODE += body(SRC, "static NSDictionary *mg_parse(")
CODE += between(SRC, "#pragma mark - Original outside the app's folder", "#pragma mark - Reading")
CODE += body(SRC, "NSMutableDictionary *mg_load(")
CODE += body(SRC, "static void mg_restore_key_from(")
CODE += body(SRC, "static void mg_turn_off_key(")

PROGRAM = r'''
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <sys/sysctl.h>

static NSString *gDir; static NSMutableDictionary *gKeychain;
#define MG_CACHE_PATH [gDir stringByAppendingPathComponent:@"cache.plist"]
static BOOL prepare_var_rw(void) { return YES; }
static NSString *mg_machine_name(void) { return @"iPhone12,1"; }
static NSString *mg_backup_dir(void) { return [gDir stringByAppendingPathComponent:@"Documents"]; }
static NSString *mg_original_backup_path(void) { return [mg_backup_dir() stringByAppendingPathComponent:@"Original.plist"]; }
static BOOL mg_has_original_backup(void) { return [NSFileManager.defaultManager fileExistsAtPath:mg_original_backup_path()]; }

// A keychain with one item.
static OSStatus fake_copy(CFDictionaryRef q, CFTypeRef *out) {
    NSData *d = gKeychain[(__bridge id)kSecValueData]; if (!d) return errSecItemNotFound;
    *out = CFBridgingRetain(d); return errSecSuccess; }
static OSStatus fake_update(CFDictionaryRef q, CFDictionaryRef v) {
    if (!gKeychain.count) return errSecItemNotFound;
    [gKeychain addEntriesFromDictionary:(__bridge NSDictionary *)v]; return errSecSuccess; }
static OSStatus fake_add(CFDictionaryRef v, CFTypeRef *out) {
    if (gKeychain.count) return errSecDuplicateItem;
    [gKeychain addEntriesFromDictionary:(__bridge NSDictionary *)v]; return errSecSuccess; }
#define SecItemCopyMatching fake_copy
#define SecItemUpdate fake_update
#define SecItemAdd fake_add

''' + CODE + r'''

#define CHECK(c, m) do { if (!(c)) { fprintf(stderr, "FAIL: %s\n", m); return 1; } } while (0)
static NSString *const AOD = @"j8/Omm6s1lsmTDFsXjsBfA";

static NSData *cache(NSDictionary *extra, NSUInteger size) {
    return [NSPropertyListSerialization dataWithPropertyList:@{ kMGCacheExtra: extra, kMGCacheData: [NSMutableData dataWithLength:size] }
                                                      format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil]; }
static NSDictionary *original(void) { return mg_parse([NSData dataWithContentsOfFile:mg_original_backup_path()], 0)[kMGCacheExtra]; }
static void delete_app(void) { [NSFileManager.defaultManager removeItemAtPath:mg_backup_dir() error:nil]; }

int main(int argc, char **argv) { @autoreleasepool {
    gDir = @(argv[1]); gKeychain = [NSMutableDictionary dictionary];
    NSData *clean = cache(@{ @"a": @1 }, 64), *changed = cache(@{ @"a": @1, AOD: @1 }, 64);

    // First install: the untouched cache is kept in both places.
    [clean writeToFile:MG_CACHE_PATH atomically:YES];
    CHECK(mg_load(NULL) != nil, "the cache loads");
    CHECK(original()[AOD] == nil && gKeychain.count, "the original is kept twice");

    // A change, then the app is deleted and installed again.
    [changed writeToFile:MG_CACHE_PATH atomically:YES];
    delete_app();
    NSMutableDictionary *mg = mg_load(NULL);
    CHECK([mg[kMGCacheExtra][AOD] isEqual:@1], "the working copy is the cache in use");
    CHECK(original() != nil && original()[AOD] == nil, "the real original is back after a reinstall");

    // The copy of another iOS build or cache layout is never used, and is replaced.
    NSMutableDictionary *record = [[NSPropertyListSerialization propertyListWithData:gKeychain[(__bridge id)kSecValueData] options:0 format:NULL error:nil] mutableCopy];
    CHECK(mg_kept_cache_if_fitting(record, mg_build(), @"iPhone12,1", changed) != nil, "the copy fits this device");
    CHECK(mg_kept_cache_if_fitting(record, mg_build(), @"iPhone12,3", changed) == nil, "not on another model");
    CHECK(mg_kept_cache_if_fitting(record, @"", @"iPhone12,1", changed) == nil, "not without a build");
    CHECK(mg_kept_cache_if_fitting(record, mg_build(), @"iPhone12,1", cache(@{ @"a": @1 }, 72)) == nil, "not for another layout");
    CHECK(mg_kept_cache_if_fitting(@{ kMGKeptBuild: @1 }, mg_build(), @"iPhone12,1", changed) == nil, "not when damaged");
    record[kMGKeptBuild] = @"OLD";
    gKeychain[(__bridge id)kSecValueData] = [NSPropertyListSerialization dataWithPropertyList:record format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    delete_app(); mg_load(NULL);
    CHECK([original()[AOD] isEqual:@1], "another build's copy is not put back");
    CHECK([mg_kept_original(changed) isEqual:changed], "the copy now belongs to this build");

    // An update from a version without the keychain copy: the existing backup is used.
    [gKeychain removeAllObjects]; [clean writeToFile:mg_original_backup_path() atomically:YES];
    mg_load(NULL);
    CHECK([mg_kept_original(changed) isEqual:clean], "the backup of an older version is kept too");
    // ... but not one from before an iOS update.
    [gKeychain removeAllObjects]; [cache(@{ @"a": @1 }, 32) writeToFile:mg_original_backup_path() atomically:YES];
    mg_load(NULL);
    CHECK(!gKeychain.count, "a backup with another layout is not kept");

    // Turning off: the original value, or no key if the original had it on.
    NSMutableDictionary *extra = [@{ AOD: @1 } mutableCopy];
    mg_turn_off_key(extra, AOD, @1, @{ AOD: @1 });
    CHECK(extra[AOD] == nil, "a change in the saved original can be turned off");
    extra[AOD] = @1; mg_turn_off_key(extra, AOD, @1, @{ AOD: @0 });
    CHECK([extra[AOD] isEqual:@0], "another original value comes back");
    extra[AOD] = @1; mg_turn_off_key(extra, AOD, @1, @{});
    CHECK(extra[AOD] == nil, "a key the original didn't have is removed");
    extra[AOD] = @[@1, @2]; mg_turn_off_key(extra, AOD, @[@1, @2], @{ AOD: @[@1] });
    CHECK([extra[AOD] isEqual:@[@1]], "a list is compared as a whole");
    puts("original after reinstall checks ok");
    return 0;
} }
'''


def main():
    setter = body(SRC, "BOOL mg_tweak_set(")
    assert "mg_turn_off_key(extra, @(t->keys[i]), mg_enable_value(t), mg_original_extra());" in setter
    assert "originalHadIt" in setter
    # Turning off something the original had on asks first.
    switched = between(UI, "- (void)switched:", "\n}\n")
    assert switched.index("if (!on && mg_tweak_builtin(t))") < switched.index("if (on && (t->flags")
    assert "ThisDeviceOnly" in SRC
    with tempfile.TemporaryDirectory() as t:
        t = pathlib.Path(t)
        (t / "t.m").write_text(PROGRAM, encoding="utf-8")
        (t / "data").mkdir()
        subprocess.run(["xcrun", "clang", "-Wno-everything", "-fobjc-arc", "-framework", "Foundation",
                        "-framework", "Security", t / "t.m", "-o", t / "t"], check=True)
        subprocess.run([str(t / "t"), str(t / "data")], check=True)


if __name__ == "__main__":
    main()
