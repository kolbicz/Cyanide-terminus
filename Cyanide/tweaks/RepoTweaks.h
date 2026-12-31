//
//  RepoTweaks.h
//

#ifndef RepoTweaks_h
#define RepoTweaks_h

#import <stdbool.h>
#import <UIKit/UIKit.h>

// User switch for the whole repo feature (Settings > Launch Options): the
// Sources tab, repo packages, background source refresh, and running repo
// tweaks in Apply. Default On. Local QuickLoader .js files are unaffected.
extern NSString * const kRepoSourcesEnabledKey;
extern NSString * const RepoSourcesEnabledDidChangeNotification;
bool repotweaks_sources_enabled(void);

// Runs all enabled tweaks during the RUN 4/4 sequence
bool repotweaks_apply_in_session(void);

// Fetches the JSON from the given URL and caches it. Refresh only updates an
// existing source: if the URL is not (or no longer) in the saved source list
// the result is dropped and completion reports failure. Use
// repotweaks_add_repo for a user-initiated Add Source. Completion runs on main.
void repotweaks_refresh_repo(NSString *repoURL, void (^completion)(BOOL success, NSString *message));
// `confirmJinsb` runs on main before a new jinsb source is saved, with the
// source's name. The source is added once it calls `add`; if it never does,
// nothing is saved and completion isn't called.
// An address that doesn't end in a .json file gets /repo.json.
void repotweaks_add_repo(NSString *repoURL, void (^confirmJinsb)(NSString *repoName, dispatch_block_t add),
                         void (^completion)(BOOL success, NSString *message));
void repotweaks_seed_default_repos(void);

NSString *repotweaks_storage_key(NSString *repoURL, NSString *tweakId);
NSString *repotweaks_enabled_defaults_key(NSString *repoURL, NSString *tweakId);
NSString *repotweaks_script_defaults_key(NSString *repoURL, NSString *tweakId);
NSString *repotweaks_values_defaults_key(NSString *repoURL, NSString *tweakId);
// NO when the cached script came from a different scriptURL than the feed now
// lists (its replacement failed to download): don't run it.
BOOL repotweaks_cached_script_is_current(NSString *repoURL, NSString *tweakId);

// Downloads the raw .js code for a specific repository tweak
void repotweaks_download_script(NSString *repoURL, NSString *tweakId, NSString *scriptURL, void (^completion)(BOOL success));
BOOL repotweaks_download_script_sync(NSString *repoURL,
                                     NSString *tweakId,
                                     NSString *scriptURL,
                                     NSTimeInterval timeout,
                                     NSString **message);
void repotweaks_cancel_tweak(NSString *repoURL, NSString *tweakId);
// Stops a tweak and removes everything stored for it (script, values,
// installed version, QuickLoader copy, and a built-in tweak it switched on).
// Used when its source drops it or is deleted. Call on main; caller syncs.
void repotweaks_forget_tweak(NSString *repoURL, NSString *tweakId);
// Tweaks that are scripts, any number of them. An installed one runs the copy
// it was installed or last updated with, not what the source has by now.
void repotweaks_install_tweak(NSString *repoURL, NSString *tweakId, NSString *script);
void repotweaks_uninstall_tweak(NSString *repoURL, NSString *tweakId);
BOOL repotweaks_tweak_is_installed(NSString *repoURL, NSString *tweakId);
// The source has other code than the installed copy, whatever its version says.
BOOL repotweaks_tweak_has_changed_script(NSString *repoURL, NSString *tweakId);
// Once: QuickLoader had the one installed tweak before.
void repotweaks_adopt_quickloader_tweak(void);
// Tweaks for apps, installed with a version that didn't refuse them: they would
// run in SpringBoard.
void repotweaks_remove_app_tweaks(void);
// The built-in tweak's enabled key for a repo package backed by one, or nil.
// Non-nil only for a reserved built-in id listed by the built-in source.
NSString *repotweaks_native_enabled_key(NSString *repoURL, NSString *tweakId);
// Call when the user deletes a source, so a deleted default is not seeded back.
void repotweaks_note_source_removed_by_user(NSString *repoURL);

bool repotweaks_stop_in_session(void);
bool repotweaks_has_active_timers(void);
void repotweaks_request_stop(void);

typedef NS_ENUM(NSInteger, RepoTweaksRefreshStatus) {
    RepoTweaksRefreshStatusFailure = 0,
    RepoTweaksRefreshStatusSuccess = 1,
    RepoTweaksRefreshStatusPartial = 2,
};

void repotweaks_refresh_all_sources(void (^completion)(RepoTweaksRefreshStatus status,
                                                       NSArray<NSString *> *messages));
// Whether a refresh of all sources is running, and whether the last refresh of
// one source failed since the app was opened. Main thread only.
BOOL repotweaks_refreshing_all_sources(void);
BOOL repotweaks_last_refresh_failed(NSString *repoURL);
NSUInteger repotweaks_available_update_count(void);
NSString *repotweaks_installed_version_key(NSString *repoURL, NSString *tweakId);
NSTimeInterval repotweaks_seen_timestamp(NSString *repoURL, NSString *tweakId);
NSComparisonResult repotweaks_compare_versions(NSString *a, NSString *b);
NSString *repotweaks_compatibility_note(NSDictionary *tweak);
NSString *repotweaks_unsupported_reason(NSDictionary *tweak);
// The file with a source's or tweak's icon ("icon" in the cached entry), or nil
// without one. They are loaded with their source.
NSString *repotweaks_icon_path(NSDictionary *entry);
// A source of jinsb packages; all of its tweaks are jinsb ones.
BOOL repotweaks_repo_is_jinsb(NSString *repoURL);

// What both option screens share for "@param:" lines (parts: the line split at "|").
// Adds min, max and step to a slider or number, and options to a choice.
void repotweaks_param_add_details(NSMutableDictionary *param, NSArray<NSString *> *parts);
NSString *repotweaks_param_slider_text(NSDictionary *param, float value);
UIButton *repotweaks_param_choice_button(NSDictionary *param, NSString *value, void (^pick)(NSString *option));

extern NSString * const RepoTweaksDidRefreshNotification;

#endif /* RepoTweaks_h */
