#!/usr/bin/env python3
"""After a SpringBoard crash or respring the queue opens once, with every tweak that was on."""
import pathlib, subprocess, tempfile
C = pathlib.Path(__file__).resolve().parents[2] / "Cyanide"
V, Q, M, P = ((C / f).read_text() for f in ("SettingsViewController.m", "installer/PackageQueue.m", "installer/MainTabBarController.m", "installer/InstallProgressViewController.m"))
def method(src, sig):
    i = src.index(sig + "\n{"); return src[i:src.index("\n}\n", i) + 3]
KEY = next(l for l in V.splitlines() if l.startswith("static NSString * const kSettingsTweakedSpringBoard"))
C_CODE = KEY + "\n" + "".join(method(V, s) for s in ("static void settings_note_tweaked_springboard(int pid)", "BOOL settings_springboard_lost_tweaks(void)", "void settings_forget_lost_tweaks(void)"))
restart = method(V, "static void settings_handle_springboard_restart(void)")
assert restart.index("settings_note_tweaked_springboard(-1)") < restart.index("dispatch_async")
# QuickLoader's and the sources' scripts are gone with their SpringBoard, too.
assert "settings_key_is_springboard_oneshot(key) || [key isEqualToString:kSettingsQuickLoaderEnabled]" in method(V, "static BOOL settings_persisted_applied(NSString *key)")
done = method(P, "- (void)didTapDone"); assert done.index("settings_springboard_lost_tweaks()) self.keepsQueueOpen = YES") < done.index("popViewControllerAnimated")
STUB = r'''
#import <Foundation/Foundation.h>
#include <assert.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#define printf(...)
#define log_user(...)
typedef enum { PackageInstallKindToggle, PackageInstallKindDirectTool, PackageInstallKindRepoTweak } PackageInstallKind;
static NSString *boot = @"A"; static NSString *settings_boot_session_uuid(void) { return boot; }
static BOOL running; BOOL settings_run_in_flight(void) { return running; }
static BOOL PackageEnabledKeyIsRepoDriven(NSString *k) { return NO; }
@interface Package : NSObject @property PackageInstallKind kind; @property (copy) NSString *enabledKey, *identifier; @property BOOL isQueuedForApply; @property int installed; @end
@implementation Package - (BOOL)applyCommittedState:(BOOL)s { self.installed++; return YES; } @end
@interface PackageQueue : NSObject
@property (strong) NSMutableArray *installs, *uninstalls; @property (copy) NSArray *catalog; @property BOOL isCommitting, awaitingRunCompletion; @property int runs;
@end
'''
AUTO = method(Q, "static BOOL PackageShouldAutoQueueForApply(Package *package)")
QUEUE = r'''
static PackageQueue *shared;
@implementation PackageQueue
+ (instancetype)sharedQueue { return shared; }
- (NSArray *)queuedInstalls { NSMutableArray *a = [self.installs mutableCopy]; for (Package *p in self.catalog) if (PackageShouldAutoQueueForApply(p) && ![a containsObject:p]) [a addObject:p]; return a; }
- (NSArray *)queuedUninstalls { return self.uninstalls; }
- (NSInteger)pendingCount { return self.queuedInstalls.count; }
- (void)notifyChange {}
- (void)finishCommitRunningActions:(BOOL)r allApplied:(BOOL)a { assert(r && a); self.runs++; }
''' + method(Q, "- (Package *)packageInArray:(NSArray<Package *> *)array matching:(Package *)package") + method(Q, "- (BOOL)commitExplicitOnly:(BOOL)explicitOnly") + "@end\n"
TABS = r'''
enum { UIApplicationStateActive, UIApplicationStateBackground };
@interface UIApplication : NSObject @property int applicationState; + (instancetype)sharedApplication; @end
@implementation UIApplication + (instancetype)sharedApplication { static UIApplication *a; if (!a) a = [self new]; return a; } @end
@interface View : NSObject @property (strong) id window; @end @implementation View @end
@interface Tabs : NSObject @property (strong) View *viewIfLoaded; @property (strong) id presentedViewController; @property int opened; @end
@implementation Tabs - (void)showQueueReview { self.opened++; self.presentedViewController = @1; }
''' + method(M, "- (void)showQueueIfTweaksWereLost") + "@end\n"
MAIN = r'''
int main(void) { @autoreleasepool {
    settings_forget_lost_tweaks();
    shared = [PackageQueue new]; shared.installs = [NSMutableArray new]; shared.uninstalls = [NSMutableArray new];
    Package *toggle = [Package new], *repo = [Package new], *update = [Package new]; toggle.identifier = @"t"; repo.identifier = @"r"; update.identifier = @"u"; repo.kind = update.kind = PackageInstallKindRepoTweak; shared.catalog = @[ toggle, repo, update ];
    Tabs *tabs = [Tabs new]; tabs.viewIfLoaded = [View new]; tabs.viewIfLoaded.window = @1;
    [tabs showQueueIfTweaksWereLost]; assert(!tabs.opened && !settings_springboard_lost_tweaks());        // nothing was ever applied

    pid_t board; char *args[] = { "/bin/sleep", "60", NULL }; assert(!posix_spawn(&board, args[0], NULL, NULL, args, NULL));
    settings_note_tweaked_springboard(board);
    [tabs showQueueIfTweaksWereLost]; assert(!tabs.opened && !settings_springboard_lost_tweaks());        // it still runs
    kill(board, SIGKILL); waitpid(board, NULL, 0); assert(settings_springboard_lost_tweaks());            // a crash, with Cyanide closed
    toggle.isQueuedForApply = repo.isQueuedForApply = update.isQueuedForApply = YES;
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground; [tabs showQueueIfTweaksWereLost]; UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
    running = YES; [tabs showQueueIfTweaksWereLost]; running = NO; tabs.presentedViewController = @1; [tabs showQueueIfTweaksWereLost]; assert(!tabs.opened);
    tabs.presentedViewController = nil; [tabs showQueueIfTweaksWereLost]; assert(tabs.opened == 1 && shared.pendingCount == 3);      // at the next chance, with all of them
    tabs.presentedViewController = nil; [tabs showQueueIfTweaksWereLost]; assert(tabs.opened == 1);       // closed, it stays closed

    // Applying them again takes no update, except the one the user asked for.
    [shared.installs addObject:update]; assert([shared commitExplicitOnly:NO]);
    for (int i = 0; i < 100 && !shared.runs; i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    assert(shared.runs == 1 && toggle.installed == 1 && repo.installed == 0 && update.installed == 1);

    settings_note_tweaked_springboard(getpid()); assert(!settings_springboard_lost_tweaks()); boot = @"B"; assert(settings_springboard_lost_tweaks());   // a reboot
    settings_note_tweaked_springboard(-1); assert(settings_springboard_lost_tweaks());                    // Cyanide saw the restart
    toggle.isQueuedForApply = repo.isQueuedForApply = update.isQueuedForApply = NO; [shared.installs removeAllObjects]; shared.isCommitting = NO;
    [tabs showQueueIfTweaksWereLost]; assert(tabs.opened == 1 && !settings_springboard_lost_tweaks());    // nothing to apply
} }
'''
with tempfile.TemporaryDirectory() as t:
    t = pathlib.Path(t); name = t / "cyanide-queue-respring"; (t / "m.m").write_text(STUB + C_CODE + AUTO + QUEUE + TABS + MAIN)
    subprocess.run(["xcrun", "clang", "-fobjc-arc", "-Wno-everything", "-framework", "Foundation", t / "m.m", "-o", name], check=True)
    try: subprocess.run([name], check=True)
    finally:
        subprocess.run(["defaults", "delete", name.name], capture_output=True)
        (pathlib.Path.home() / "Library/Preferences" / (name.name + ".plist")).unlink(missing_ok=True)
print("queue after respring ok")
