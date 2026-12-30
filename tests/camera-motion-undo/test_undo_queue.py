#!/usr/bin/env python3
"""Exercise the real queue/cleanup methods after a failed one-shot undo."""

from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2] / "Cyanide"
queue = (ROOT / "installer/PackageQueue.m").read_text()
settings = (ROOT / "SettingsViewController.m").read_text()


def block(source: str, signature: str) -> str:
    start = source.index(signature + "\n{")
    return source[start : source.index("\n}\n", start) + 3]


helper = block(queue, "static BOOL PackageNeedsCameraMotionUndo(Package *package)")
cleanup = block(
    settings,
    "static void settings_stop_disabled_applied_springboard_tweaks_locked(NSUserDefaults *d)",
)
methods = "\n".join(
    block(queue, signature)
    for signature in (
        "- (NSArray<Package *> *)queuedUninstalls",
        "- (PackageQueueIntent)intentForPackage:(Package *)package",
        "- (Package *)packageInArray:(NSArray<Package *> *)array matching:(Package *)package",
        "- (void)queueIntent:(PackageQueueIntent)intent forPackage:(Package *)package",
        "- (void)removePackage:(Package *)package",
        "- (BOOL)commitOnlyPackage:(Package *)package",
    )
)

stub = r'''
#import <Foundation/Foundation.h>
#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
typedef enum { PackageInstallKindToggle, PackageInstallKindDirectTool } PackageInstallKind;
typedef enum { PackageQueueIntentNone, PackageQueueIntentInstall, PackageQueueIntentUninstall } PackageQueueIntent;
static NSString * const kSettingsCameraControlFlashlightEnabled = @"CameraControlFlashlightEnabled";
static NSString * const kSettingsElixssForce120HzEnabled = @"ElixssForce120Hz24B156Enabled";
static NSMutableSet<NSString *> *gApplied;
static NSString *gCleanupKey;
static bool gStopOK;
static bool gSpringBoardReady = true;
#define g_springboard_rc_ready gSpringBoardReady
bool settings_run_in_flight(void) { return false; }
BOOL settings_tweak_is_applied(NSString *key) { return [gApplied containsObject:key]; }
static void settings_mark_tweak_applied(NSString *key, BOOL yes) {
    if (yes) [gApplied addObject:key]; else [gApplied removeObject:key];
}
void log_user(const char *format, ...) { (void)format; }

typedef struct {
    NSString *key;
    const char *name;
    void (*requestStop)(void);
    bool (*stop)(BOOL);
    void (*forget)(void);
} SettingsSpringBoardTweakCleanupEntry;
static bool mockStop(BOOL springboardWillDie) { (void)springboardWillDie; return gStopOK; }
static void settings_each_springboard_cleanup_entry(
    void (^visit)(const SettingsSpringBoardTweakCleanupEntry *)) {
    SettingsSpringBoardTweakCleanupEntry entry = {
        .key = gCleanupKey, .name = "camera-motion", .stop = mockStop,
    };
    visit(&entry);
}

@interface Package : NSObject
@property(nonatomic) PackageInstallKind kind;
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *enabledKey;
@property(nonatomic) BOOL isInstallDisabled;
@property(nonatomic, readonly) BOOL isInstalled;
- (BOOL)applyCommittedState:(BOOL)installed;
@end
@implementation Package
- (BOOL)isInstalled { return [NSUserDefaults.standardUserDefaults boolForKey:self.enabledKey]; }
- (BOOL)applyCommittedState:(BOOL)installed {
    [NSUserDefaults.standardUserDefaults setBool:installed forKey:self.enabledKey];
    return YES;
}
@end
static BOOL PackageCanQueueInstall(Package *package) { return !package.isInstallDisabled; }
static BOOL PackageShouldAutoQueueForApply(Package *package) { (void)package; return NO; }
static NSArray<Package *> *gPackages;
@interface PackageCatalog : NSObject
+ (NSArray<Package *> *)allPackages;
@end
@implementation PackageCatalog
+ (NSArray<Package *> *)allPackages { return gPackages; }
@end

@interface PackageQueue : NSObject
@property(nonatomic, strong) NSMutableArray<Package *> *installs;
@property(nonatomic, strong) NSMutableArray<Package *> *uninstalls;
@property(nonatomic) BOOL isCommitting;
@property(nonatomic) BOOL awaitingRunCompletion;
@property(nonatomic, copy) NSSet<NSString *> *runOnlyKeys;
- (NSArray<Package *> *)queuedUninstalls;
- (PackageQueueIntent)intentForPackage:(Package *)package;
- (Package *)packageInArray:(NSArray<Package *> *)array matching:(Package *)package;
- (void)queueIntent:(PackageQueueIntent)intent forPackage:(Package *)package;
- (void)removePackage:(Package *)package;
- (BOOL)commitOnlyPackage:(Package *)package;
@end
@implementation PackageQueue
- (instancetype)init {
    if ((self = [super init])) {
        _installs = [NSMutableArray array];
        _uninstalls = [NSMutableArray array];
    }
    return self;
}
- (BOOL)canQueueIntent:(PackageQueueIntent)intent forPackage:(Package *)package
                reason:(NSString **)reason {
    (void)intent; (void)package; (void)reason; return YES;
}
- (void)notifyChange {}
- (void)notifyEnqueue {}
- (void)finishCommitRunningActions:(BOOL)run allApplied:(BOOL)applied {
    assert(run && applied); self.isCommitting = NO;
}
'''

main = r'''
@end
static Package *make(NSString *key) {
    Package *package = [Package new];
    package.kind = PackageInstallKindToggle;
    package.identifier = key;
    package.enabledKey = key;
    return package;
}
int main(void) { @autoreleasepool {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    gApplied = [NSMutableSet set];
    Package *camera = make(kSettingsCameraControlFlashlightEnabled);
    Package *motion = make(kSettingsElixssForce120HzEnabled);
    Package *other = make(@"UnrelatedTweakEnabled");
    gPackages = @[camera, motion, other];

    for (Package *package in @[camera, motion]) {
        [d setBool:YES forKey:package.enabledKey];
        settings_mark_tweak_applied(package.enabledKey, YES);
        PackageQueue *first = [PackageQueue new];
        [first queueIntent:PackageQueueIntentUninstall forPackage:package];
        assert([first commitOnlyPackage:package]);
        assert(![d boolForKey:package.enabledKey]);

        gCleanupKey = package.enabledKey;
        gStopOK = false;
        settings_stop_disabled_applied_springboard_tweaks_locked(d);
        assert(settings_tweak_is_applied(package.enabledKey));
        gSpringBoardReady = false;
        settings_stop_disabled_applied_springboard_tweaks_locked(d);
        assert(settings_tweak_is_applied(package.enabledKey));
        gSpringBoardReady = true;

        // A new PackageQueue models app relaunch after the failed stop.
        PackageQueue *relaunched = [PackageQueue new];
        assert(relaunched.queuedUninstalls.count == 1);
        assert([relaunched.queuedUninstalls containsObject:package]);
        assert([relaunched intentForPackage:package] == PackageQueueIntentUninstall);
        package.isInstallDisabled = YES;
        assert([relaunched intentForPackage:package] == PackageQueueIntentUninstall);
        [relaunched queueIntent:PackageQueueIntentUninstall forPackage:package];
        assert(![d boolForKey:package.enabledKey]);
        assert(relaunched.uninstalls.count == 1);

        // Cancelling the automatic removal re-enables the still-active hook.
        [relaunched removePackage:package];
        assert([d boolForKey:package.enabledKey]);
        assert(relaunched.queuedUninstalls.count == 0);
        package.isInstallDisabled = NO;

        [d setBool:NO forKey:package.enabledKey];
        PackageQueue *retry = [PackageQueue new];
        assert([retry intentForPackage:package] == PackageQueueIntentUninstall);
        assert([retry commitOnlyPackage:package]);
        assert(![d boolForKey:package.enabledKey]);
        gStopOK = true;
        settings_stop_disabled_applied_springboard_tweaks_locked(d);
        assert(!settings_tweak_is_applied(package.enabledKey));
        PackageQueue *clean = [PackageQueue new];
        assert(clean.queuedUninstalls.count == 0);
        assert([clean intentForPackage:package] == PackageQueueIntentNone);
        [d removeObjectForKey:package.enabledKey];
    }

    [d setBool:NO forKey:other.enabledKey];
    settings_mark_tweak_applied(other.enabledKey, YES);
    PackageQueue *unrelated = [PackageQueue new];
    assert(unrelated.queuedUninstalls.count == 0);
    assert([unrelated intentForPackage:other] == PackageQueueIntentNone);
    [d removeObjectForKey:other.enabledKey];
    puts("camera/motion failed-undo queue PASS");
} }
'''

with tempfile.TemporaryDirectory() as directory:
    path = Path(directory)
    source = path / "undo.m"
    executable = path / "undo"
    source.write_text(stub + helper + cleanup + methods + main)
    subprocess.run(
        ["xcrun", "clang", "-fobjc-arc", "-Wno-everything", "-framework", "Foundation", str(source), "-o", str(executable)],
        check=True,
    )
    subprocess.run([str(executable)], check=True)

source = settings
for key, stop in (
    ("kSettingsCameraControlFlashlightEnabled", "camera_control_flashlight_stop_in_session"),
    ("kSettingsElixssForce120HzEnabled", "force120hz_stop_in_session"),
):
    assert f"!{stop}()" not in source[source.index("if (runCameraControlFlashlight) {") : source.index("if (runFloatingDock) {")]
    assert f"if ({stop}()) {{\n                            settings_mark_tweak_applied({key}, NO);" in source

print("camera/motion stop marker wiring PASS")
