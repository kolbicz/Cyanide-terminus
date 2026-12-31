//
//  jinsb.h
//  Runs tweak scripts written for jinsb (github.com/34306/jinsb), and reads its
//  packages. An own implementation of jinsb's documented script interface.
//

#ifndef jinsb_h
#define jinsb_h

#import <Foundation/Foundation.h>
#import <stdbool.h>

// A stored script for this runtime starts with "// @jinsb" and its package's
// details as JSON. One written by hand needs only the first word.
BOOL jinsb_is_script(NSString *script);

// A repo.json with a "packages" list, as RepoTweaks' own list of tweaks.
NSArray<NSDictionary *> *jinsb_tweaks_from_packages(NSArray *packages, NSString *repoURL);

// A package as its own file's bytes, for one that is listed with its script.
NSData *jinsb_package_data(NSDictionary *package);

// A package file as a stored script, with "@param" lines for its settings.
// `tweak` is its entry from the list above; nil for a file the user picked.
NSString *jinsb_script_from_package(NSData *package, NSDictionary *tweak, NSString **error);

// Why a package made for one kind of device doesn't fit this one, or nil.
NSString *jinsb_wrong_device_reason(NSString *only);

// Scripts run inside SpringBoard, on its main thread, until they are stopped or
// SpringBoard restarts: Cyanide need not stay open. Any number can run, each
// under an identifier. With the same script already running under it, only its
// settings change; another one is replaced. `name` is for the log.
bool jinsb_apply_in_session(NSString *identifier, NSString *name, NSString *script, NSDictionary<NSString *, NSString *> *values);
// Scripts often begin after a second or two. What they say then gets into the
// log with this, once after all of them were applied.
void jinsb_log_in_session(void);
// nil stops all of them.
bool jinsb_stop_in_session(NSString *identifier);
// Started, and not stopped since (SpringBoard may have restarted meanwhile).
NSArray<NSString *> *jinsb_running(void);

#endif /* jinsb_h */
