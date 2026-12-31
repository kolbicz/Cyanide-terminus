//
//  atria.m
//  Cyanide
//
//  See atria.h.
//
//  After Atria by ren7995, Copyright (c) 2021-2023 ren7995 (GPL-3.0), from the
//  iOS 27 port in 34306/jinsb: the options, their ranges and the layout maths
//  come from there. So does the way to lay out pages without hooks: a page gets
//  a layout provider of SpringBoard's own kind that hands out Atria's layout for
//  the home screen and the stock ones for everywhere else.
//
//  No code of ours stays in SpringBoard. The label's time of day is a list of
//  NSInvocations that runs once a minute, and the way back is another list: each
//  change first adds the NSInvocation that undoes it. Both are in the main
//  thread's dictionary, so they are found again after Cyanide restarts.
//

#import "atria.h"
#import "remote_objc.h"
#import "../LogTextView.h"
#import "../TaskRop/RemoteCall.h"
#import "../Localization/CyanideLanguage.h"
#import "../NiceBarSettingsSupport.h"

#import <UIKit/UIKit.h>
#import <math.h>
#import <string.h>

#define AT_STATE  "cyanideAtria"
#define AT_ROOM   60.0      // how far a page's icons move down for its label
#define AT_HEIGHT 50.0
#define AT_EVERY  60.0
#define AT_PAGES  32
#define AT_HOLD   120.0     // longer than a weather request takes to give up
#define AT_WEATHER @"https://api.open-meteo.com/v1/forecast?latitude=%.2f&longitude=%.2f&current=temperature_2m,weather_code,is_day&temperature_unit=%@"
#define AT_GRID(cols, rows) (((uint32_t)(rows) & 0xffff) << 16 | ((uint32_t)(cols) & 0xffff))

#pragma mark - Options

static NSDictionary *at_number(NSString *group, NSString *key, NSString *title, double min, double max,
                               double step, double value, BOOL page)
{
    return @{ @"group": group, @"key": key, @"title": title, @"kind": @"number", @"min": @(min), @"max": @(max),
              @"step": @(step), @"default": @(value), @"page": @(page) };
}

static NSDictionary *at_other(NSString *group, NSString *key, NSString *title, NSString *kind, id value, BOOL page)
{
    return @{ @"group": group, @"key": key, @"title": title, @"kind": kind, @"default": value, @"page": @(page) };
}

NSArray<NSDictionary *> *atria_options(void)
{
    static NSArray *options;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *grid = @"grid", *space = @"space", *label = @"label", *back = @"background";
        NSString *icons = @"icons", *dock = @"dock", *dots = @"dots", *more = @"more";
        options = @[
            // 0 rows or columns: what the home screen has without Atria.
            at_number(grid, @"hs_columns", @"Columns", 0, 20, 1, 0, YES),
            at_number(grid, @"hs_rows", @"Rows", 0, 20, 1, 0, YES),
            at_number(grid, @"hs_iconScale", @"Icon size", 0.1, 2, 0.01, 1, YES),
            at_number(grid, @"hs_widgetIconScale", @"Widget size", 0.1, 3, 0.01, 1, YES),

            at_number(space, @"hs_spacing_x", @"Horizontal spacing", -100, 100, 1, 0, YES),
            at_number(space, @"hs_spacing_y", @"Vertical spacing", -100, 100, 1, 0, YES),
            at_number(space, @"hs_inset_top", @"Top margin", -200, 200, 1, 0, YES),
            at_number(space, @"hs_inset_bottom", @"Bottom margin", -200, 200, 1, 0, YES),
            at_number(space, @"hs_inset_left", @"Left margin", -200, 200, 1, 0, YES),
            at_number(space, @"hs_inset_right", @"Right margin", -200, 200, 1, 0, YES),
            at_number(space, @"hs_offset_top", @"Move down", -200, 200, 1, 0, YES),
            at_number(space, @"hs_offset_left", @"Move right", -200, 200, 1, 0, YES),

            at_other(label, @"showWelcome", @"Greeting on the first page", @"switch", @YES, NO),
            at_other(label, @"labelText", @"Greeting text", @"text", @"%GREETING%", NO),
            at_other(label, @"showWeatherIcon", @"Weather icon before the greeting", @"switch", @NO, NO),
            at_other(label, @"weatherCelsius", @"Use Celsius", @"switch", @YES, NO),
            at_other(label, @"showPageLabels", @"Titles on the other pages", @"switch", @NO, NO),
            at_other(label, @"pageLabelText", @"Page title", @"text", @"", YES),
            at_other(label, @"labelFont", @"Font", @"font", @"", NO),
            at_other(label, @"labelTextColor", @"Text color", @"color", @"#FFFFFF", NO),
            at_other(label, @"pageLabelShadow", @"Text shadow", @"switch", @NO, NO),
            at_other(label, @"labelCentered", @"Center text", @"switch", @NO, YES),
            at_number(label, @"label_textSize", @"Text size", 1, 60, 1, 27, YES),
            at_number(label, @"label_inset_left", @"Move right", -200, 200, 1, 0, YES),
            at_number(label, @"label_inset_top", @"Move down", -200, 200, 1, 0, YES),

            at_other(back, @"showBackground", @"Blur behind the icons", @"switch", @NO, YES),
            at_number(back, @"blur_alpha", @"Blur strength", 0, 1, 0.01, 1, YES),
            at_number(back, @"blur_corner_radius", @"Corner radius", 0, 100, 1, 14, YES),
            at_other(back, @"blurTintEnabled", @"Tint", @"switch", @NO, NO),
            at_other(back, @"blurTintColor", @"Tint color", @"color", @"#FFFFFF", NO),
            at_number(back, @"blur_intensity", @"Tint strength", 0, 1, 0.01, 0.5, YES),
            at_number(back, @"blur_inset_top", @"Top edge", -200, 200, 1, 0, YES),
            at_number(back, @"blur_inset_bottom", @"Bottom edge", -200, 200, 1, 0, YES),
            at_number(back, @"blur_inset_left", @"Left edge", -200, 200, 1, 0, YES),
            at_number(back, @"blur_inset_right", @"Right edge", -200, 200, 1, 0, YES),

            at_other(icons, @"hideLabels", @"Hide app names", @"switch", @YES, NO),
            at_other(icons, @"hideLabelsFolders", @"Hide app names in folders", @"switch", @YES, NO),
            at_other(icons, @"hideLabelsAppLibrary", @"Hide names in the App Library", @"switch", @YES, NO),
            at_other(icons, @"hideBadges", @"Hide badges", @"switch", @NO, NO),
            at_other(icons, @"hideFolderIconBG", @"Hide folder backgrounds", @"switch", @NO, NO),
            at_other(icons, @"dropShadow", @"Shadow under icons", @"switch", @NO, NO),
            at_other(icons, @"scaleInsideFolders", @"Icon size in folders too", @"switch", @YES, NO),

            at_other(dock, @"disableDock", @"Hide the dock", @"switch", @NO, NO),
            at_number(dock, @"dock_columns", @"Columns", 0, 20, 1, 0, NO),
            at_number(dock, @"dock_rows", @"Rows", 0, 5, 1, 0, NO),
            at_number(dock, @"dock_iconScale", @"Icon size", 0.1, 2, 0.01, 1, NO),
            at_number(dock, @"dock_bg", @"Background opacity", 0, 1, 0.01, 1, NO),
            at_number(dock, @"dock_spacing_x", @"Horizontal spacing", -100, 100, 1, 0, NO),
            at_number(dock, @"dock_spacing_y", @"Vertical spacing", -100, 100, 1, 0, NO),
            at_number(dock, @"dock_inset_top", @"Top margin", -200, 200, 1, 0, NO),
            at_number(dock, @"dock_inset_bottom", @"Bottom margin", -200, 200, 1, 0, NO),
            at_number(dock, @"dock_inset_left", @"Left margin", -200, 200, 1, 0, NO),
            at_number(dock, @"dock_inset_right", @"Right margin", -200, 200, 1, 0, NO),

            at_other(dots, @"hidePageDots", @"Hide the page dots", @"switch", @NO, NO),
            at_number(dots, @"pagedot_offsetX", @"Move right", -150, 150, 1, 0, NO),
            at_number(dots, @"pagedot_offsetY", @"Move down", -200, 200, 1, 0, NO),

            at_other(more, @"disableTodayGesture", @"Turn off the Today page", @"switch", @NO, NO),
            at_other(more, @"disableAppLibraryGesture", @"Turn off the App Library page", @"switch", @NO, NO),
            at_other(more, @"disableFloatingDockGestures", @"No iPad Dock swipe in apps", @"switch", @NO, NO),
        ];
    });
    return options;
}

static NSDictionary *at_option(NSString *key)
{
    static NSDictionary *byKey;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        byKey = [NSDictionary dictionaryWithObjects:atria_options() forKeys:[atria_options() valueForKey:@"key"]];
    });
    return byKey[key];
}

NSString *atria_key(NSString *key, NSInteger page)
{
    return page < 0 ? key : [NSString stringWithFormat:@"Page%ld_%@", (long)page, key];
}

id atria_value(NSDictionary *settings, NSString *key, NSInteger page)
{
    NSDictionary *option = at_option(key);
    id own = page >= 0 && [option[@"page"] boolValue] ? settings[atria_key(key, page)] : nil;
    return own ?: settings[key] ?: option[@"default"];
}

static UIColor *at_color(NSString *hex)
{
    unsigned rgb = 0;
    NSScanner *scanner = [NSScanner scannerWithString:[hex stringByReplacingOccurrencesOfString:@"#" withString:@""]];
    if (scanner.string.length != 6 || ![scanner scanHexInt:&rgb] || !scanner.atEnd) return nil;
    return [UIColor colorWithRed:(rgb >> 16 & 255) / 255.0 green:(rgb >> 8 & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
}

static id at_clean_value(NSDictionary *option, id value)
{
    NSString *kind = option[@"kind"];
    if ([kind isEqualToString:@"switch"])
        return [value isKindOfClass:NSNumber.class] ? @([value boolValue]) : nil;
    if ([kind isEqualToString:@"number"]) {
        if (![value isKindOfClass:NSNumber.class] || !isfinite([value doubleValue])) return nil;
        double number = fmin(fmax([value doubleValue], [option[@"min"] doubleValue]), [option[@"max"] doubleValue]);
        if ([option[@"step"] doubleValue] == 1) number = round(number);
        // Atria's own minimum; a single row or column has no spacing to work out.
        if ([option[@"key"] hasPrefix:@"hs_"] && [option[@"min"] doubleValue] == 0 && number == 1) number = 2;
        return @(number);
    }
    if (![value isKindOfClass:NSString.class]) return nil;
    if ([kind isEqualToString:@"color"]) return at_color(value) ? value : nil;
    return [value length] <= 200 ? value : [value substringToIndex:200];
}

NSDictionary *atria_clean(id settings)
{
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if (![settings isKindOfClass:NSDictionary.class]) return out;
    for (id key in settings) {
        if (![key isKindOfClass:NSString.class]) continue;
        NSString *name = key;
        NSInteger page = ATAllPages;
        if ([name hasPrefix:@"Page"]) {
            NSRange line = [name rangeOfString:@"_"];
            if (line.location == NSNotFound) continue;
            page = [name substringWithRange:NSMakeRange(4, line.location - 4)].integerValue;
            name = [name substringFromIndex:NSMaxRange(line)];
            if (page < 0 || page >= AT_PAGES || ![atria_key(name, page) isEqualToString:key]) continue;
        }
        NSDictionary *option = at_option(name);
        if (!option || (page >= 0 && ![option[@"page"] boolValue])) continue;
        id value = at_clean_value(option, settings[key]);
        // A page keeps a value that equals the default: the other pages may differ.
        if (value && (page >= 0 || ![value isEqual:option[@"default"]])) out[key] = value;
    }
    return out;
}

NSString *atria_export(NSDictionary *settings)
{
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"atria": atria_clean(settings) }
                                                   options:NSJSONWritingSortedKeys | NSJSONWritingPrettyPrinted error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
}

NSDictionary *atria_import(NSString *text)
{
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    id root = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    id settings = [root isKindOfClass:NSDictionary.class] ? root[@"atria"] : nil;
    return [settings isKindOfClass:NSDictionary.class] ? atria_clean(settings) : nil;
}

NSString *atria_label_text(NSString *text, NSInteger hour)
{
    NSString *greeting = hour >= 4 && hour < 12 ? CyanideLocalized(@"Good morning")
        : hour >= 12 && hour < 18 ? CyanideLocalized(@"Good afternoon")
        : CyanideLocalized(@"Good evening");
    return [text stringByReplacingOccurrencesOfString:@"%GREETING%" withString:greeting];
}

#pragma mark - Weather

// What SpringBoard puts in place of these words changes with the weather.
static NSString * const kIcon = @"%ICON%", * const kTemperature = @"%TEMPERATURE%", * const kCondition = @"%CONDITION%";
static NSString * const kPlace = @"%LOCATION%";

static BOOL at_changes(NSString *text)
{
    return [text containsString:kIcon] || [text containsString:kTemperature] || [text containsString:kCondition];
}

static NSString *at_greeting(NSDictionary *s)
{
    NSString *text = atria_value(s, @"labelText", ATAllPages);
    return [atria_value(s, @"showWeatherIcon", ATAllPages) boolValue] ? [kIcon stringByAppendingString:text] : text;
}

BOOL atria_wants_weather(NSDictionary *settings)
{
    NSDictionary *s = atria_clean(settings);
    NSMutableString *all = [NSMutableString string];
    if ([atria_value(s, @"showWelcome", ATAllPages) boolValue]) [all appendString:at_greeting(s)];
    if ([atria_value(s, @"showPageLabels", ATAllPages) boolValue])
        for (NSString *key in s) if ([key hasSuffix:@"pageLabelText"]) [all appendString:s[key]];
    return at_changes(all) || [all containsString:kPlace];
}

// The condition and its icon, which has a space after it: without weather it leaves no gap.
static NSString *at_condition(NSInteger code, NSString **icon, BOOL day)
{
    const BOOL chinese = [CyanideLanguageCurrentCode() isEqualToString:CyanideLanguageSimplifiedChinese];
    NSString *summary = CyanideNiceBarWeatherSummary(code, chinese);
    const NSRange space = [summary rangeOfString:@" "];
    NSString *sign = [summary substringToIndex:space.location];
    // No sun at night.
    if (!day) sign = @{ @"☀️": @"🌙", @"🌤️": @"🌙", @"⛅️": @"☁️", @"🌦️": @"🌧️" }[sign] ?: sign;
    *icon = [sign stringByAppendingString:@" "];
    return [summary substringFromIndex:NSMaxRange(space)];
}

// Conditions and icons by weather code, for SpringBoard to look up. Its number
// format adds a degree sign to everything, so the codes have one too.
static NSString *at_weather_tables(void)
{
    NSMutableDictionary *names = [NSMutableDictionary dictionary], *day = [NSMutableDictionary dictionary], *night = [NSMutableDictionary dictionary];
    for (NSNumber *code in @[ @0, @1, @2, @3, @45, @48, @51, @53, @55, @56, @57, @61, @63, @65, @66, @67, @71, @73, @75, @77,
                              @80, @81, @82, @85, @86, @95, @96, @99 ]) {
        NSString *key = [NSString stringWithFormat:@"%@°", code], *icon;
        names[key] = at_condition(code.integerValue, &icon, YES);
        day[key] = icon;
        at_condition(code.integerValue, &icon, NO);
        night[key] = icon;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"names": names, @"1°": day, @"0°": night } options:0 error:nil];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSDateFormatter *at_minutes(void)
{
    NSDateFormatter *format = [NSDateFormatter new];
    format.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    format.dateFormat = @"yyyyMMddHHmm";
    return format;
}

#pragma mark - Remote basics

static uint64_t at_send(uint64_t obj, const char *sel, uint64_t a0, uint64_t a1)
{
    return r_is_objc_ptr(obj) ? r_msg2(obj, sel, a0, a1, 0, 0) : 0;
}

static uint64_t at_main(uint64_t obj, const char *sel, uint64_t a0, uint64_t a1)
{
    return r_is_objc_ptr(obj) ? r_msg2_main(obj, sel, a0, a1, 0, 0) : 0;
}

// An object the receiver may not have.
static uint64_t at_get(uint64_t obj, const char *sel)
{
    uint64_t value = r_is_objc_ptr(obj) && r_responds(obj, sel) ? at_main(obj, sel, 0, 0) : 0;
    return r_is_objc_ptr(value) ? value : 0;
}

static bool at_read(uint64_t obj, const char *sel, void *out, size_t size)
{
    return r_is_objc_ptr(obj) && r_responds(obj, sel) &&
           r_msg2_main_struct_ret(obj, sel, out, size, NULL, 0, NULL, 0, NULL, 0, NULL, 0);
}

static bool at_write(uint64_t obj, const char *sel, const void *value, size_t size)
{
    if (!r_is_objc_ptr(obj)) return false;
    r_msg2_main_raw(obj, sel, value, size, NULL, 0, NULL, 0, NULL, 0);
    return r_last_main_ok();
}

#pragma mark - State

// The request has cells of its own: it runs next to what runs once a minute.
enum { C_DATE, C_HOUR, C_TEXT, C_VALUE, C_DATA, C_JSON, C_CODE, C_FOUND, C_NONE, C_ARGUMENT, C_COUNT = C_ARGUMENT + 8 };
// Places in the state array; each is an NSMutableArray.
enum {
    S_KEEP,      // owns everything built
    S_RUN,       // what repeats once a minute; then the weather request, if any
    S_UNDO,      // NSInvocations, the last change first
    S_GRIDS,     // icon list model, the grid it had, the one it got, ...
    S_METHODS,   // method, the implementation it had, ...
    S_DOCKS,     // dock view, the view its icons moved to, ...
    S_COUNT
};

typedef struct {
    uint64_t state;
    uint64_t part[S_COUNT];
    uint64_t cells;      // C_COUNT cells of 8 bytes
    uint64_t steps;      // what runs once a minute, 0 until a label needs it
    uint64_t run;
    uint64_t weather;    // word: what is shown for it, 0 if no label needs it
    uint64_t request;    // gets new weather in the background, 0 without a place
    uint64_t requested;  // the ten minutes of the last request
    __unsafe_unretained NSString *place;
    bool failed;
    __unsafe_unretained NSMutableSet<NSString *> *missing;    // what this iOS doesn't offer
} ATBuild;

static uint64_t at_dictionary(void)
{
    return at_main(at_main(r_class("NSThread"), "mainThread", 0, 0), "threadDictionary", 0, 0);
}

static uint64_t at_state(void)
{
    uint64_t key = r_nsstr_retained(AT_STATE);
    uint64_t state = at_main(at_dictionary(), "objectForKey:", key, 0);
    if (r_is_objc_ptr(key)) r_release(key);
    return r_is_objc_ptr(state) ? state : 0;
}

static bool at_set_state(uint64_t state)
{
    uint64_t dictionary = at_dictionary(), key = r_nsstr_retained(AT_STATE);
    if (!r_is_objc_ptr(dictionary) || !r_is_objc_ptr(key)) return false;
    if (state) at_main(dictionary, "setObject:forKey:", state, key);
    else at_main(dictionary, "removeObjectForKey:", key, 0);
    bool ok = r_last_main_ok();
    r_release(key);
    return ok;
}

static void at_add(ATBuild *b, int part, uint64_t obj)
{
    if (b->failed) return;
    if (!r_is_objc_ptr(obj)) { b->failed = true; return; }
    at_send(b->part[part], "addObject:", obj, 0);
    if (!r_last_call_ok()) b->failed = true;
}

static uint64_t at_keep(ATBuild *b, uint64_t obj)
{
    at_add(b, S_KEEP, obj);
    return b->failed ? 0 : obj;
}

// The same for an object we hold a reference to; the state takes it over.
static uint64_t at_keep_owned(ATBuild *b, uint64_t obj)
{
    at_add(b, S_KEEP, obj);
    if (r_is_objc_ptr(obj)) r_release(obj);
    return b->failed ? 0 : obj;
}

static void at_add_value(ATBuild *b, int part, uint64_t value)
{
    at_add(b, part, at_send(r_class("NSNumber"), "numberWithUnsignedLongLong:", value, 0));
}

static uint64_t at_value(uint64_t array, uint64_t index)
{
    return at_send(at_send(array, "objectAtIndex:", index, 0), "unsignedLongLongValue", 0, 0);
}

static uint64_t at_cell(const ATBuild *b, int cell) { return b->cells + 8 * (uint64_t)cell; }

static void at_argument(ATBuild *b, uint64_t inv, int index, const void *value, size_t size)
{
    if (b->failed) return;
    if (size > 8 * (C_COUNT - C_ARGUMENT) || !remote_write(at_cell(b, C_ARGUMENT), value, size)) { b->failed = true; return; }
    at_send(inv, "setArgument:atIndex:", at_cell(b, C_ARGUMENT), (uint64_t)index);
    if (!r_last_call_ok()) b->failed = true;
}

static void at_argument64(ATBuild *b, uint64_t inv, int index, uint64_t value)
{
    at_argument(b, inv, index, &value, sizeof(value));
}

static uint64_t at_inv(ATBuild *b, uint64_t target, const char *sel, const char *types)
{
    if (b->failed) return 0;
    uint64_t ctypes = r_alloc_str(types);
    uint64_t sig = ctypes ? at_send(r_class("NSMethodSignature"), "signatureWithObjCTypes:", ctypes, 0) : 0;
    uint64_t inv = at_keep(b, at_send(r_class("NSInvocation"), "invocationWithMethodSignature:", sig, 0));
    if (ctypes) r_free(ctypes);
    at_argument64(b, inv, 0, target);
    at_argument64(b, inv, 1, r_sel(sel));
    return inv;
}

// Adds [target sel:a0 :a1] to the way back. It runs before everything added so far.
static void at_undo(ATBuild *b, uint64_t target, const char *sel, const char *types,
                    const void *a0, size_t s0, const void *a1, size_t s1)
{
    uint64_t inv = at_inv(b, target, sel, types);
    if (a0) at_argument(b, inv, 2, a0, s0);
    if (a1) at_argument(b, inv, 3, a1, s1);
    if (b->failed) return;
    at_send(inv, "retainArguments", 0, 0);
    if (r_last_call_ok()) at_send(b->part[S_UNDO], "insertObject:atIndex:", inv, 0);
    if (!r_last_call_ok()) b->failed = true;
}

// Sets a value, with the way back to `old`.
static bool at_change(ATBuild *b, uint64_t obj, const char *sel, const char *types,
                      const void *old, const void *new, size_t size)
{
    at_undo(b, obj, sel, types, old, size, NULL, 0);
    return !b->failed && at_write(obj, sel, new, size);
}

static bool at_change_bool(ATBuild *b, uint64_t obj, const char *sel, bool old, bool new)
{
    return old == new || at_change(b, obj, sel, "v@:B", &old, &new, sizeof(old));
}

static void at_missing(ATBuild *b, NSString *what)
{
    [b->missing addObject:what];
}

// Nothing in the view is drawn, but it still gets touches: hiding the dots'
// view also ends the fast swipe along them.
static void at_mask(ATBuild *b, uint64_t view)
{
    uint64_t layer = at_main(view, "layer", 0, 0), none = 0;
    if (!r_is_objc_ptr(layer)) { b->failed = true; return; }
    if (at_main(layer, "mask", 0, 0)) return;    // hidden already, or iOS's own
    uint64_t empty = at_keep_owned(b, at_main(r_class("CALayer"), "new", 0, 0));
    if (empty) at_change(b, layer, "setMask:", "v@:@", &none, &empty, sizeof(empty));
}

#pragma mark - Methods that answer yes or no

static uint64_t at_method(uint64_t cls, const char *sel)
{
    return cls ? r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod", cls, r_sel(sel), 0, 0, 0, 0, 0, 0) : 0;
}

static uint64_t at_implementation(uint64_t method)
{
    return method ? r_dlsym_call(R_TIMEOUT, "method_getImplementation", method, 0, 0, 0, 0, 0, 0, 0) : 0;
}

// NSProxy answers YES to -isProxy and NSObject NO: that is code SpringBoard has
// already. A setter that gets the second one does nothing.
static bool at_answer(ATBuild *b, const char *className, const char *sel, bool yes)
{
    uint64_t cls = r_class(className), method = at_method(cls, sel);
    uint64_t super = r_is_objc_ptr(cls) ? r_dlsym_call(R_TIMEOUT, "class_getSuperclass", cls, 0, 0, 0, 0, 0, 0, 0) : 0;
    // An inherited method would change for other classes too.
    if (!method || method == at_method(super, sel)) return false;
    uint64_t old = at_implementation(method), no = at_implementation(at_method(r_class("NSObject"), "isProxy"));
    uint64_t new = yes ? at_implementation(at_method(r_class("NSProxy"), "isProxy")) : no;
    if (!old || !new || (yes && new == no)) return false;
    if (old == new) return true;                 // another tweak wants the same
    at_add_value(b, S_METHODS, method);
    at_add_value(b, S_METHODS, old);
    if (b->failed) return false;
    return r_dlsym_call(R_TIMEOUT, "method_setImplementation", method, new, 0, 0, 0, 0, 0, 0) == old;
}

#pragma mark - Layouts

typedef struct { double width, height, scale, radius; } ATImageInfo;
#define AT_IMAGE_INFO "{SBIconImageInfo={CGSize=dd}dd}"

typedef struct {
    NSInteger columns, rows;     // 0: as they are
    UIEdgeInsets insets;         // added to the stock ones
    double widgets;              // 1: as they are
    bool hideLabels, noDock;
} ATLayout;

static UIEdgeInsets at_add_insets(UIEdgeInsets a, UIEdgeInsets b)
{
    return UIEdgeInsetsMake(a.top + b.top, a.left + b.left, a.bottom + b.bottom, a.right + b.right);
}

static void at_set_grid(uint64_t config, NSInteger columns, NSInteger rows)
{
    uint64_t portrait[2] = { at_send(config, "numberOfPortraitColumns", 0, 0), at_send(config, "numberOfPortraitRows", 0, 0) };
    uint64_t landscape[2] = { at_send(config, "numberOfLandscapeColumns", 0, 0), at_send(config, "numberOfLandscapeRows", 0, 0) };
    // Turned with the device, unless this display keeps its grid (iPhone Duo inside).
    bool same = portrait[0] == landscape[0] && portrait[1] == landscape[1];
    uint64_t c = columns ? (uint64_t)columns : portrait[0], r = rows ? (uint64_t)rows : portrait[1];
    at_send(config, "setNumberOfPortraitColumns:", c, 0);
    at_send(config, "setNumberOfPortraitRows:", r, 0);
    at_send(config, "setNumberOfLandscapeColumns:", same ? c : r, 0);
    at_send(config, "setNumberOfLandscapeRows:", same ? r : c, 0);
}

static void at_scale_widgets(ATBuild *b, uint64_t config, double factor)
{
    static const char *const sizes[] = {
        "SBHIconGridSizeClassSmall", "SBHIconGridSizeClassMedium", "SBHIconGridSizeClassLarge",
        "SBHIconGridSizeClassExtraLarge", "SBHIconGridSizeClassExtraLargePortrait", "SBHIconGridSizeClassNewsLargeTall",
    };
    if (!r_responds(config, "iconImageInfoForGridSizeClass:") || !r_responds(config, "setIconImageInfo:forGridSizeClass:")) {
        at_missing(b, @"Widget size");
        return;
    }
    for (size_t i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
        uint64_t name = at_keep_owned(b, r_nsstr_retained(sizes[i]));
        ATImageInfo info = {0};
        if (!name || !r_msg2_main_struct_ret(config, "iconImageInfoForGridSizeClass:", &info, sizeof(info),
                                             &name, sizeof(name), NULL, 0, NULL, 0, NULL, 0) || !(info.width > 0)) continue;
        info.width = round(info.width * factor);
        info.height = round(info.height * factor);
        info.radius *= factor;
        r_msg2_main_raw(config, "setIconImageInfo:forGridSizeClass:", &info, sizeof(info), &name, sizeof(name), NULL, 0, NULL, 0);
    }
}

// A layout like `stock` with the changes, made from a copy of its configuration.
static uint64_t at_make_layout(ATBuild *b, uint64_t stock, const ATLayout *change)
{
    uint64_t original = at_get(stock, "layoutConfiguration");
    uint64_t config = at_keep_owned(b, at_send(original, "copy", 0, 0));
    UIEdgeInsets portrait, landscape;
    if (!config || !at_read(config, "portraitLayoutInsets", &portrait, sizeof(portrait)) ||
        !at_read(config, "landscapeLayoutInsets", &landscape, sizeof(landscape))) { b->failed = true; return 0; }

    if (change->columns || change->rows) at_set_grid(config, change->columns, change->rows);
    portrait = at_add_insets(portrait, change->insets);
    landscape = at_add_insets(landscape, change->insets);
    if (!at_write(config, "setPortraitLayoutInsets:", &portrait, sizeof(portrait)) ||
        !at_write(config, "setLandscapeLayoutInsets:", &landscape, sizeof(landscape))) b->failed = true;
    if (change->hideLabels) at_send(config, "setShowsLabels:", 0, 0);
    if (change->widgets != 1) at_scale_widgets(b, config, change->widgets);
    if (change->noDock) {
        const double none = 0;
        uint64_t look = at_get(config, "rootFolderVisualConfiguration");    // copied with its owner
        if (r_responds(look, "setDockViewHeight:")) at_write(look, "setDockViewHeight:", &none, sizeof(none));
    }
    uint64_t made = at_send(at_send(stock, "class", 0, 0), "alloc", 0, 0);
    return at_keep_owned(b, at_send(made, "initWithLayoutConfiguration:", config, 0));
}

#pragma mark - The home screens

typedef struct {
    uint64_t folder;                 // its SBRootFolderView
    uint64_t provider;               // SpringBoard's own layout provider
    uint64_t root, widgets, dock;    // its layouts; `widgets`: 0 if it is the same as `root`
    uint64_t layouts;                // NSDictionary of the provider's layouts by location
} ATHome;

static int at_add_home(uint64_t manager, uint64_t *folders, uint64_t *providers, int count, int cap)
{
    uint64_t folder = at_get(at_get(manager, "rootFolderController"), "folderView");
    uint64_t provider = at_get(manager, "listLayoutProvider") ?: at_get(folder, "listLayoutProvider");
    if (!folder || !provider || count >= cap) return count;
    for (int i = 0; i < count; i++) if (folders[i] == folder) return count;
    folders[count] = folder;
    providers[count] = provider;
    return count + 1;
}

// The iPhone Duo has one home screen per display, each with its window scene.
static int at_find_homes(uint64_t *folders, uint64_t *providers, int cap)
{
    int count = at_add_home(at_get(at_main(r_class("SBIconController"), "sharedInstance", 0, 0), "iconManager"),
                            folders, providers, 0, cap);
    uint64_t app = at_main(r_class("UIApplication"), "sharedApplication", 0, 0);
    uint64_t set = r_responds(app, "connectedScenes") ? r_msg2_main_retained(app, "connectedScenes") : 0;
    uint64_t all = r_is_objc_ptr(set) ? r_msg2_main_retained(set, "allObjects") : 0;
    uint64_t scenes[16];
    int n = r_is_objc_ptr(all) ? r_array_items_of_class(all, 0, scenes, 16) : 0;
    for (int i = 0; i < n; i++)
        count = at_add_home(at_get(at_get(scenes[i], "homeScreenController"), "iconManager"), folders, providers, count, cap);
    if (r_is_objc_ptr(all)) r_release(all);
    if (r_is_objc_ptr(set)) r_release(set);
    return count;
}

static uint64_t at_stock_layout(uint64_t provider, NSString *place)
{
    uint64_t name = r_nsstr_retained([@"SBIconLocation" stringByAppendingString:place].UTF8String);
    uint64_t layout = r_is_objc_ptr(name) ? at_main(provider, "layoutForIconLocation:", name, 0) : 0;
    if (r_is_objc_ptr(name)) r_release(name);
    return r_is_objc_ptr(layout) ? layout : 0;
}

static void at_put_layout(ATBuild *b, uint64_t layouts, NSString *place, uint64_t layout)
{
    uint64_t name = at_keep_owned(b, r_nsstr_retained([@"SBIconLocation" stringByAppendingString:place].UTF8String));
    if (!b->failed && layout) at_send(layouts, "setObject:forKey:", layout, name);
}

static bool at_open_home(ATBuild *b, ATHome *home)
{
    home->root = at_stock_layout(home->provider, @"Root");
    home->widgets = at_stock_layout(home->provider, @"RootWithWidgets");
    home->dock = at_stock_layout(home->provider, @"Dock");
    if (home->widgets == home->root) home->widgets = 0;
    if (!home->root || !r_is_objc_ptr(r_class("SBHCustomIconListLayoutProvider")) ||
        !r_responds(home->root, "layoutConfiguration") || !r_responds(home->root, "initWithLayoutConfiguration:")) return false;

    home->layouts = at_keep_owned(b, at_send(r_class("NSMutableDictionary"), "new", 0, 0));
    for (NSString *place in @[ @"Root", @"RootWithWidgets", @"Dock", @"FloatingDock", @"FloatingDockUtilities",
                               @"FloatingDockSuggestions", @"Folder", @"AppLibrary", @"AppLibraryCategoryPod",
                               @"AppLibraryCategoryPodAdditionalItems", @"AppLibraryCategoryPodExpanded",
                               @"AppLibraryCategoryPodRecents", @"AppLibraryCategoryPodSuggestions", @"AppLibraryOverlay",
                               @"AppLibrarySearch", @"TodayView", @"TodayViewOverlay", @"StackConfiguration",
                               @"WidgetConfiguration", @"AddWidgetSheet" ])
        at_put_layout(b, home->layouts, place, at_stock_layout(home->provider, place));
    return !b->failed;
}

// A provider with Atria's layout for the home screen, and `dock` if there is one.
static uint64_t at_make_provider(ATBuild *b, const ATHome *home, const ATLayout *change, uint64_t dock)
{
    uint64_t layouts = at_keep_owned(b, at_send(home->layouts, "mutableCopy", 0, 0));
    if (!layouts) return 0;
    uint64_t root = at_make_layout(b, home->root, change);
    at_put_layout(b, layouts, @"Root", root);
    at_put_layout(b, layouts, @"RootWithWidgets", home->widgets ? at_make_layout(b, home->widgets, change) : root);
    if (dock) at_put_layout(b, layouts, @"Dock", dock);
    if (b->failed) return 0;
    uint64_t made = at_send(r_class("SBHCustomIconListLayoutProvider"), "alloc", 0, 0);
    return at_keep_owned(b, at_send(made, "initWithListLayouts:defaultLayout:", layouts, home->root));
}

static double at_double(NSDictionary *settings, NSString *key, NSInteger page)
{
    return [atria_value(settings, key, page) doubleValue];
}

static BOOL at_bool(NSDictionary *settings, NSString *key, NSInteger page)
{
    return [atria_value(settings, key, page) boolValue];
}

// Margins and position; the spacing comes on top (see at_page_layout).
static UIEdgeInsets at_page_insets(NSDictionary *s, NSInteger page, BOOL label)
{
    const double down = at_double(s, @"hs_offset_top", page), right = at_double(s, @"hs_offset_left", page);
    return UIEdgeInsetsMake(at_double(s, @"hs_inset_top", page) + down + (label ? AT_ROOM : 0),
                            at_double(s, @"hs_inset_left", page) + right,
                            at_double(s, @"hs_inset_bottom", page) - down,
                            at_double(s, @"hs_inset_right", page) - right);
}

// Icons share the room there is: less margin on every side is more between them.
static UIEdgeInsets at_spacing(double x, double y)
{
    return UIEdgeInsetsMake(-y / 2, -x / 2, -y / 2, -x / 2);
}

static ATLayout at_page_layout(NSDictionary *s, NSInteger page, BOOL label)
{
    return (ATLayout){
        .insets = at_add_insets(at_page_insets(s, page, label),
                                at_spacing(at_double(s, @"hs_spacing_x", page), at_double(s, @"hs_spacing_y", page))),
        .widgets = at_double(s, @"hs_widgetIconScale", page),
        .hideLabels = at_bool(s, @"hideLabels", page),
    };
}

#pragma mark - Icon lists

static uint64_t at_model(uint64_t list)
{
    return at_get(list, "model") ?: at_get(list, "displayedModel");
}

// Gives the page its rows and columns, 0 for the ones it has without Atria.
// False when its icons don't fit: SpringBoard would lose sight of the rest.
static bool at_change_grid(ATBuild *b, uint64_t list, NSInteger *columns, NSInteger *rows, bool turned)
{
    uint64_t model = at_model(list);
    if (!model || !r_responds(model, "gridSize") || !r_responds(model, "setGridSize:")) return !*columns && !*rows;
    const uint32_t now = (uint32_t)at_main(model, "gridSize", 0, 0);
    if (!r_last_main_ok() || !now) return false;

    const uint64_t known = at_send(b->part[S_GRIDS], "indexOfObjectIdenticalTo:", model, 0);
    const bool listed = known < 3 * 8 * AT_PAGES;
    // A grid that isn't the one Atria gave is from another tweak: the new normal.
    const uint32_t stock = listed && (uint32_t)at_value(b->part[S_GRIDS], known + 2) == now
        ? (uint32_t)at_value(b->part[S_GRIDS], known + 1) : now;
    const NSInteger c = turned ? *rows : *columns, r = turned ? *columns : *rows;
    const uint32_t wanted = AT_GRID(c ? c : stock & 0xffff, r ? r : stock >> 16);
    if (wanted == now) return true;

    const uint64_t cells = (uint64_t)(wanted & 0xffff) * (wanted >> 16);
    const uint64_t icons = at_main(model, "numberOfIcons", 0, 0);
    const uint64_t used = r_responds(model, "numberOfUsedGridCells") ? at_main(model, "numberOfUsedGridCells", 0, 0) : icons;
    // More cells than icons: there are widgets, and the wide ones need 4 columns.
    if (used > cells || (used > icons && (wanted & 0xffff) < 4)) {
        *columns = *rows = 0;
        return false;
    }
    if (listed)
        for (int i = 0; i < 3; i++) at_send(b->part[S_GRIDS], "removeObjectAtIndex:", known, 0);
    at_add(b, S_GRIDS, model);
    at_add_value(b, S_GRIDS, stock);
    at_add_value(b, S_GRIDS, wanted);
    return !b->failed && at_write(model, "setGridSize:", &wanted, sizeof(wanted));
}

static void at_scale_icons(ATBuild *b, uint64_t list, double scale)
{
    double old = 1;
    if (scale == 1) return;
    if (!r_responds(list, "setIconContentScale:") || !at_read(list, "iconContentScale", &old, sizeof(old))) {
        at_missing(b, @"Icon size");
        return;
    }
    at_change(b, list, "setIconContentScale:", "v@:d", &old, &scale, sizeof(scale));
}

static void at_shadow(ATBuild *b, uint64_t view, float opacity)
{
    uint64_t layer = at_main(view, "layer", 0, 0);
    float old = 0;
    const double radius = 5;
    if (!at_read(layer, "shadowOpacity", &old, sizeof(old))) return;
    at_write(layer, "setShadowRadius:", &radius, sizeof(radius));
    at_change(b, layer, "setShadowOpacity:", "v@:f", &old, &opacity, sizeof(opacity));
}

static void at_give_provider(ATBuild *b, const ATHome *home, uint64_t list, uint64_t provider)
{
    if (b->failed || !provider) return;
    if (r_responds(list, "setAutomaticallyAdjustsLayoutMetricsToFit:") && r_responds(list, "automaticallyAdjustsLayoutMetricsToFit"))
        at_change_bool(b, list, "setAutomaticallyAdjustsLayoutMetricsToFit:",
                       at_main(list, "automaticallyAdjustsLayoutMetricsToFit", 0, 0) & 1, false);
    if (!at_change(b, list, "setLayoutProvider:", "v@:@", &home->provider, &provider, sizeof(provider))) b->failed = true;
}

#pragma mark - Label and background

static uint64_t at_make_color(NSString *hex, double alpha)
{
    CGFloat c[4] = { 1, 1, 1, 1 };
    [at_color(hex) getRed:&c[0] green:&c[1] blue:&c[2] alpha:&c[3]];
    c[3] = alpha;
    return r_msg2_main_raw(r_class("UIColor"), "colorWithRed:green:blue:alpha:", &c[0], 8, &c[1], 8, &c[2], 8, &c[3], 8);
}

// A view of our own in `parent`, gone again with the way back.
static bool at_show(ATBuild *b, uint64_t view, uint64_t parent, bool behind, CGRect frame, uint64_t resizing)
{
    if (b->failed) return false;
    at_write(view, "setFrame:", &frame, sizeof(frame));
    at_main(view, "setAutoresizingMask:", resizing, 0);
    at_undo(b, view, "removeFromSuperview", "v@:", NULL, 0, NULL, 0);
    if (b->failed) return false;
    if (behind) at_main(parent, "insertSubview:atIndex:", view, 0);
    else at_main(parent, "addSubview:", view, 0);
    return r_last_main_ok();
}

static void at_step(ATBuild *b, uint64_t inv)
{
    if (b->failed) return;
    at_send(b->steps, "addObject:", inv, 0);
    if (!r_last_call_ok()) b->failed = true;
}

// Steps that copy the result of `inv` into a cell, and a cell into an argument.
static void at_step_store(ATBuild *b, uint64_t inv, int cell)
{
    uint64_t step = at_inv(b, inv, "getReturnValue:", "v@:^v");
    at_argument64(b, step, 2, at_cell(b, cell));
    at_step(b, step);
}

static void at_step_load(ATBuild *b, uint64_t inv, int index, int cell)
{
    uint64_t step = at_inv(b, inv, "setArgument:atIndex:", "v@:^vq");
    at_argument64(b, step, 2, at_cell(b, cell));
    at_argument64(b, step, 3, (uint64_t)index);
    at_step(b, step);
}

// Once a minute: date = [NSDate date]; hour = [calendar component:Hour fromDate:date];
// and for each label: text = [texts objectAtIndex:hour]; the weather words in it; [label setText:text];
static void at_begin_run(ATBuild *b)
{
    b->steps = at_keep_owned(b, at_send(r_class("NSMutableArray"), "new", 0, 0));
    uint64_t date = at_inv(b, r_class("NSDate"), "date", "@@:");
    at_step(b, date);
    at_step_store(b, date, C_DATE);
    // Follows the time zone when it changes.
    uint64_t calendar = at_keep(b, at_send(r_class("NSCalendar"), "autoupdatingCurrentCalendar", 0, 0));
    uint64_t hour = at_inv(b, calendar, "component:fromDate:", "q@:Q@");
    at_argument64(b, hour, 2, NSCalendarUnitHour);
    at_step_load(b, hour, 3, C_DATE);
    at_step(b, hour);
    at_step_store(b, hour, C_HOUR);
}

static uint64_t at_string(ATBuild *b, NSString *text)
{
    return at_keep_owned(b, r_nsstr_retained(text.UTF8String));
}

static uint64_t at_new(ATBuild *b, const char *cls)
{
    return at_keep_owned(b, at_send(r_class(cls), "new", 0, 0));
}

// Steps that run `inv` and put its result in a cell. Its last result goes first:
// an invocation whose target is nil leaves that in place, long gone by then.
static void at_step_result(ATBuild *b, uint64_t inv, int cell)
{
    uint64_t clear = at_inv(b, inv, "setReturnValue:", "v@:^v");
    at_argument64(b, clear, 2, at_cell(b, C_NONE));
    at_step(b, clear);
    at_step(b, inv);
    at_step_store(b, inv, cell);
}

// Steps for: cell[to] = [target sel:cell[from]]. Without a target it is cell[from] that gets sel: with `argument`.
static void at_step_get(ATBuild *b, uint64_t target, const char *sel, uint64_t argument, int from, int to)
{
    uint64_t inv = at_inv(b, target, sel, "@@:@");
    if (!target) at_argument64(b, inv, 2, argument);
    at_step_load(b, inv, target ? 2 : 0, from);
    at_step_result(b, inv, to);
}

// Step for: [dictionary setValue:cell[from] forKey:key]. No value takes the key out.
static void at_step_put(ATBuild *b, uint64_t dictionary, uint64_t key, int from)
{
    uint64_t inv = at_inv(b, dictionary, "setValue:forKey:", "v@:@@");
    at_argument64(b, inv, 3, key);
    at_step_load(b, inv, 2, from);
    at_step(b, inv);
}

// NiceBar Lite's weather, but SpringBoard keeps asking for it when Cyanide is
// closed. There are no conditions in a list of invocations, so each step has to
// do with what a failed request leaves: nil, which keeps the weather shown so far.
static void at_begin_weather(ATBuild *b, NSDictionary *s, NSDictionary *weather)
{
    if (!atria_wants_weather(s)) return;
    const BOOL celsius = at_bool(s, @"weatherCelsius", ATAllPages);
    NSDate *date = weather[@"date"];
    NSString *icon = @"", *temperature = @"--", *condition = @"--";
    if (date && fabs(date.timeIntervalSinceNow) < 3600) {
        const double degrees = [weather[@"temperature"] doubleValue];
        const NSInteger hour = [NSCalendar.currentCalendar component:NSCalendarUnitHour fromDate:date];
        temperature = [NSString stringWithFormat:@"%ld°", lround(celsius ? degrees : degrees * 1.8 + 32)];
        // Only until the first request, which knows about the sun.
        condition = at_condition([weather[@"code"] integerValue], &icon, hour >= 6 && hour < 20);
    }
    b->weather = at_new(b, "NSMutableDictionary");
    const uint64_t kinds[3] = { at_string(b, kIcon), at_string(b, kTemperature), at_string(b, kCondition) };
    NSString *const values[3] = { icon, temperature, condition };
    for (int i = 0; i < 3; i++) at_send(b->weather, "setObject:forKey:", at_string(b, values[i]), kinds[i]);
    if (!weather || b->failed) return;

    NSString *address = [NSString stringWithFormat:AT_WEATHER, [weather[@"latitude"] doubleValue], [weather[@"longitude"] doubleValue],
                                                   celsius ? @"celsius" : @"fahrenheit"];
    uint64_t url = at_keep(b, at_send(r_class("NSURL"), "URLWithString:", at_string(b, address), 0));
    uint64_t none = at_keep(b, at_send(at_string(b, @"{}"), "dataUsingEncoding:", NSUTF8StringEncoding, 0));
    uint64_t json = at_send(at_string(b, at_weather_tables()), "dataUsingEncoding:", NSUTF8StringEncoding, 0);
    uint64_t tables = at_keep(b, at_send(r_class("NSJSONSerialization"), "JSONObjectWithData:options:error:", json, 0));
    uint64_t names = at_keep(b, at_send(tables, "objectForKey:", at_string(b, @"names"), 0));
    uint64_t box = at_new(b, "NSMutableDictionary"), fresh = at_new(b, "NSMutableDictionary");
    uint64_t key = at_string(b, @"data"), keys = at_keep(b, at_send(r_class("NSArray"), "arrayWithObject:", key, 0));
    uint64_t number = at_new(b, "NSNumberFormatter"), degree = at_string(b, @"°");
    uint64_t posix = at_keep(b, at_send(r_class("NSLocale"), "localeWithLocaleIdentifier:", at_string(b, @"en_US_POSIX"), 0));
    at_send(number, "setLocale:", posix, 0);
    at_send(number, "setMaximumFractionDigits:", 0, 0);
    at_send(number, "setPositiveSuffix:", degree, 0);
    at_send(number, "setNegativeSuffix:", degree, 0);
    at_send(number, "setNilSymbol:", 0, 0);

    const uint64_t everyMinute = b->steps;
    b->steps = at_new(b, "NSMutableArray");
    uint64_t load = at_inv(b, r_class("NSData"), "dataWithContentsOfURL:", "@@:@");
    at_argument64(b, load, 2, url);
    at_step_result(b, load, C_DATA);
    // JSONObjectWithData: raises without data, so it gets {} then.
    at_step_put(b, box, key, C_DATA);
    uint64_t found = at_inv(b, box, "objectsForKeys:notFoundMarker:", "@@:@@");
    at_argument64(b, found, 2, keys);
    at_argument64(b, found, 3, none);
    at_step_result(b, found, C_DATA);
    uint64_t only = at_inv(b, 0, "lastObject", "@@:");
    at_step_load(b, only, 0, C_DATA);
    at_step_result(b, only, C_DATA);
    uint64_t parse = at_inv(b, r_class("NSJSONSerialization"), "JSONObjectWithData:options:error:", "@@:@Q^@");
    at_argument64(b, parse, 3, 0);
    at_argument64(b, parse, 4, 0);
    at_step_load(b, parse, 2, C_DATA);
    at_step_result(b, parse, C_JSON);

    at_step_get(b, 0, "valueForKeyPath:", at_string(b, @"current.temperature_2m"), C_JSON, C_FOUND);
    at_step_get(b, number, "stringForObjectValue:", 0, C_FOUND, C_FOUND);
    uint64_t zero = at_inv(b, 0, "stringByReplacingOccurrencesOfString:withString:", "@@:@@");
    at_argument64(b, zero, 2, at_string(b, @"-0°"));
    at_argument64(b, zero, 3, at_string(b, @"0°"));
    at_step_load(b, zero, 0, C_FOUND);
    at_step_result(b, zero, C_FOUND);
    at_step_put(b, fresh, kinds[1], C_FOUND);

    at_step_get(b, 0, "valueForKeyPath:", at_string(b, @"current.weather_code"), C_JSON, C_CODE);
    at_step_get(b, number, "stringForObjectValue:", 0, C_CODE, C_CODE);
    at_step_get(b, names, "objectForKey:", 0, C_CODE, C_FOUND);
    at_step_put(b, fresh, kinds[2], C_FOUND);

    at_step_get(b, 0, "valueForKeyPath:", at_string(b, @"current.is_day"), C_JSON, C_FOUND);
    at_step_get(b, number, "stringForObjectValue:", 0, C_FOUND, C_FOUND);
    at_step_get(b, tables, "objectForKey:", 0, C_FOUND, C_FOUND);
    uint64_t pick = at_inv(b, 0, "objectForKey:", "@@:@");
    at_step_load(b, pick, 0, C_FOUND);
    at_step_load(b, pick, 2, C_CODE);
    at_step_result(b, pick, C_FOUND);
    at_step_put(b, fresh, kinds[0], C_FOUND);

    // The labels read it on the main thread.
    uint64_t give = at_inv(b, b->weather, "performSelectorOnMainThread:withObject:waitUntilDone:", "v@::@B");
    const bool wait = true;
    at_argument64(b, give, 2, r_sel("addEntriesFromDictionary:"));
    at_argument64(b, give, 3, fresh);
    at_argument(b, give, 4, &wait, sizeof(wait));
    at_step(b, give);

    uint64_t all = at_inv(b, b->steps, "makeObjectsPerformSelector:", "v@::");
    at_argument64(b, all, 2, r_sel("invoke"));
    b->steps = everyMinute;
    b->request = at_inv(b, all, "performSelectorInBackground:withObject:", "v@::@");
    at_argument64(b, b->request, 2, r_sel("invoke"));
    at_argument64(b, b->request, 3, 0);

    b->requested = at_new(b, "NSMutableDictionary");
    if (!date) return;
    // Cyanide's own weather counts as a request.
    NSString *last = [[at_minutes() stringFromDate:date] substringToIndex:11];
    at_send(b->requested, "setObject:forKey:", at_inv(b, b->weather, "count", "Q@:"), at_string(b, last));
}

// Once a minute: a request if the ten minutes on the clock are not those of the
// last one. A timer would stand still while the device sleeps.
static void at_step_request(ATBuild *b)
{
    uint64_t format = at_new(b, "NSDateFormatter");
    uint64_t posix = at_keep(b, at_send(r_class("NSLocale"), "localeWithLocaleIdentifier:", at_string(b, @"en_US_POSIX"), 0));
    at_send(format, "setLocale:", posix, 0);
    at_send(format, "setDateFormat:", at_string(b, at_minutes().dateFormat), 0);
    at_step_get(b, format, "stringFromDate:", 0, C_DATE, C_VALUE);
    uint64_t tens = at_inv(b, 0, "substringToIndex:", "@@:Q");
    at_argument64(b, tens, 2, 11);
    at_step_load(b, tens, 0, C_VALUE);
    at_step_result(b, tens, C_VALUE);
    at_step_get(b, r_class("NSArray"), "arrayWithObject:", 0, C_VALUE, C_TEXT);
    // The request itself, or what stands for it once it was sent.
    uint64_t due = at_inv(b, b->requested, "objectsForKeys:notFoundMarker:", "@@:@@");
    at_argument64(b, due, 3, b->request);
    at_step_load(b, due, 2, C_TEXT);
    at_step_result(b, due, C_TEXT);
    at_step(b, at_inv(b, b->requested, "removeAllObjects", "v@:"));
    uint64_t sent = at_inv(b, b->requested, "setObject:forKey:", "v@:@@");
    at_argument64(b, sent, 2, at_inv(b, b->weather, "count", "Q@:"));
    at_step_load(b, sent, 3, C_VALUE);
    at_step(b, sent);
    uint64_t send = at_inv(b, 0, "makeObjectsPerformSelector:", "v@::");
    at_argument64(b, send, 2, r_sel("invoke"));
    at_step_load(b, send, 0, C_TEXT);
    at_step(b, send);
}

static void at_end_run(ATBuild *b)
{
    if (b->failed || !b->steps) return;
    if (b->request) at_step_request(b);
    const double every = AT_EVERY;
    b->run = at_inv(b, b->steps, "makeObjectsPerformSelector:", "v@::");
    at_argument64(b, b->run, 2, r_sel("invoke"));
    uint64_t again = at_inv(b, b->run, "performSelector:withObject:afterDelay:", "v@::@d");
    at_argument64(b, again, 2, r_sel("invoke"));
    at_argument64(b, again, 3, 0);
    at_argument(b, again, 4, &every, sizeof(every));
    at_step(b, again);
    at_add(b, S_RUN, b->run);
    if (b->request) at_add(b, S_RUN, b->request);
    if (b->failed) return;
    at_main(b->run, "invoke", 0, 0);
    if (!r_last_main_ok()) b->failed = true;
}

static void at_set_text(ATBuild *b, uint64_t label, NSString *text)
{
    text = [text stringByReplacingOccurrencesOfString:kPlace withString:b->place ?: CyanideLocalized(@"Unknown")];
    if (![text containsString:@"%GREETING%"] && !at_changes(text)) {
        uint64_t string = at_keep_owned(b, r_nsstr_retained(atria_label_text(text, 0).UTF8String));
        at_main(label, "setText:", string, 0);
        return;
    }
    uint64_t texts = at_keep_owned(b, at_send(r_class("NSMutableArray"), "new", 0, 0));
    for (NSInteger hour = 0; hour < 24 && !b->failed; hour++) {
        uint64_t string = r_nsstr_retained(atria_label_text(text, hour).UTF8String);
        at_send(texts, "addObject:", string, 0);
        if (r_is_objc_ptr(string)) r_release(string);
    }
    // A missing text would make objectAtIndex: raise in SpringBoard.
    if (b->failed || at_send(texts, "count", 0, 0) != 24) { b->failed = true; return; }
    if (!b->steps) at_begin_run(b);
    uint64_t pick = at_inv(b, texts, "objectAtIndex:", "@@:Q");
    at_step_load(b, pick, 2, C_HOUR);
    at_step(b, pick);
    at_step_store(b, pick, C_TEXT);
    for (NSString *kind in @[ kIcon, kTemperature, kCondition ]) {
        if (![text containsString:kind]) continue;
        uint64_t word = at_string(b, kind);
        uint64_t find = at_inv(b, b->weather, "objectForKey:", "@@:@");
        at_argument64(b, find, 2, word);
        at_step(b, find);
        at_step_store(b, find, C_VALUE);
        uint64_t swap = at_inv(b, 0, "stringByReplacingOccurrencesOfString:withString:", "@@:@@");
        at_argument64(b, swap, 2, word);
        at_step_load(b, swap, 0, C_TEXT);
        at_step_load(b, swap, 3, C_VALUE);
        at_step(b, swap);
        at_step_store(b, swap, C_TEXT);
    }
    uint64_t show = at_inv(b, label, "setText:", "v@:@");
    at_step_load(b, show, 2, C_TEXT);
    at_step(b, show);
}

static void at_add_label(ATBuild *b, NSDictionary *s, NSInteger page, uint64_t list, UIEdgeInsets stock, CGRect bounds)
{
    NSString *text = page == 0 ? at_greeting(s) : atria_value(s, @"pageLabelText", page);
    if (page > 0 && !text.length) text = [NSString stringWithFormat:CyanideLocalized(@"Page %ld"), (long)page + 1];

    uint64_t label = at_keep_owned(b, at_main(r_class("UILabel"), "new", 0, 0));
    if (!label) return;
    const double size = at_double(s, @"label_textSize", page), weight = UIFontWeightSemibold;
    NSString *fontName = atria_value(s, @"labelFont", page);
    uint64_t font = 0;
    if (fontName.length) {
        uint64_t name = at_keep_owned(b, r_nsstr_retained(fontName.UTF8String));
        if (name) font = r_msg2_main_raw(r_class("UIFont"), "fontWithName:size:", &name, sizeof(name), &size, sizeof(size), NULL, 0, NULL, 0);
    }
    if (!r_is_objc_ptr(font))
        font = r_msg2_main_raw(r_class("UIFont"), "systemFontOfSize:weight:", &size, sizeof(size), &weight, sizeof(weight), NULL, 0, NULL, 0);
    if (r_is_objc_ptr(font)) at_main(label, "setFont:", font, 0);
    uint64_t color = at_make_color(atria_value(s, @"labelTextColor", page), 1);
    if (r_is_objc_ptr(color)) at_main(label, "setTextColor:", color, 0);
    at_main(label, "setAdjustsFontSizeToFitWidth:", 1, 0);
    if (at_bool(s, @"pageLabelShadow", page)) {
        const CGSize none = CGSizeZero;
        at_write(at_main(label, "layer", 0, 0), "setShadowOffset:", &none, sizeof(none));
        at_shadow(b, label, 0.5f);
    }
    at_set_text(b, label, text);

    const UIEdgeInsets insets = at_add_insets(stock, at_page_insets(s, page, NO));
    const BOOL pad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad;
    // Atria's own correction for the iPad's wide margins.
    const BOOL centered = at_bool(s, @"labelCentered", page);
    const double x = (centered ? 16 : insets.left - (pad ? 40 : 0)) + at_double(s, @"label_inset_left", page);
    const double y = stock.top - (pad ? 50 : 0) + at_double(s, @"label_inset_top", page);
    // Centered on the screen, also when the icons are not.
    const double width = centered ? bounds.size.width - 32 : fmax(bounds.size.width - x - fmax(insets.right, 16), 40);
    if (centered) at_main(label, "setTextAlignment:", NSTextAlignmentCenter, 0);
    if (!at_show(b, label, list, false, CGRectMake(x, y, width, AT_HEIGHT), UIViewAutoresizingFlexibleWidth)) b->failed = true;
}

static void at_add_background(ATBuild *b, NSDictionary *s, NSInteger page, uint64_t list, UIEdgeInsets stock, CGRect bounds, BOOL label)
{
    const UIEdgeInsets insets = at_add_insets(stock, at_page_insets(s, page, label));
    const double top = insets.top - 10 + at_double(s, @"blur_inset_top", page);
    const double left = insets.left - 10 + at_double(s, @"blur_inset_left", page);
    const double bottom = bounds.size.height - insets.bottom + 10 + at_double(s, @"blur_inset_bottom", page);
    const double right = bounds.size.width - insets.right + 10 + at_double(s, @"blur_inset_right", page);
    const CGRect frame = CGRectMake(left, top, fmax(right - left, 1), fmax(bottom - top, 1));

    uint64_t back = at_keep_owned(b, at_main(r_class("UIView"), "new", 0, 0));
    uint64_t effect = at_main(r_class("UIBlurEffect"), "effectWithStyle:", UIBlurEffectStyleSystemUltraThinMaterial, 0);
    uint64_t blur = at_keep_owned(b, at_main(at_send(r_class("UIVisualEffectView"), "alloc", 0, 0), "initWithEffect:", effect, 0));
    if (b->failed) return;
    uint64_t layer = at_main(back, "layer", 0, 0), curve = at_keep_owned(b, r_nsstr_retained(kCACornerCurveContinuous.UTF8String));
    const double radius = at_double(s, @"blur_corner_radius", page), alpha = at_double(s, @"blur_alpha", page);
    at_write(layer, "setCornerRadius:", &radius, sizeof(radius));
    at_main(layer, "setCornerCurve:", curve, 0);
    at_main(layer, "setMasksToBounds:", 1, 0);
    at_main(back, "setUserInteractionEnabled:", 0, 0);
    if (at_bool(s, @"blurTintEnabled", page)) {
        uint64_t color = at_make_color(atria_value(s, @"blurTintColor", page), at_double(s, @"blur_intensity", page));
        if (r_is_objc_ptr(color)) at_main(back, "setBackgroundColor:", color, 0);
    }
    const uint64_t both = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    at_write(blur, "setAlpha:", &alpha, sizeof(alpha));
    if (!at_show(b, back, list, true, frame, both) ||
        !at_show(b, blur, back, false, CGRectMake(0, 0, frame.size.width, frame.size.height), both)) b->failed = true;
}

#pragma mark - Pages

static void at_apply_page(ATBuild *b, NSDictionary *s, const ATHome *home, uint64_t list, NSInteger page)
{
    CGRect bounds;
    if (!at_read(list, "bounds", &bounds, sizeof(bounds))) { b->failed = true; return; }
    const uint64_t orientation = r_responds(list, "layoutOrientation") ? at_main(list, "layoutOrientation", 0, 0)
        : at_main(list, "orientation", 0, 0);
    // shortcut: label and background are placed for the current orientation, run again after turning an iPad.
    const bool landscape = orientation == UIInterfaceOrientationLandscapeLeft || orientation == UIInterfaceOrientationLandscapeRight;
    UIEdgeInsets stock;
    if (!at_read(at_get(home->root, "layoutConfiguration"), landscape ? "landscapeLayoutInsets" : "portraitLayoutInsets",
                 &stock, sizeof(stock))) { b->failed = true; return; }

    const BOOL label = at_bool(s, page == 0 ? @"showWelcome" : @"showPageLabels", page);
    const double icons = at_double(s, @"hs_iconScale", page);
    ATLayout change = at_page_layout(s, page, label);
    change.columns = (NSInteger)at_double(s, @"hs_columns", page);
    change.rows = (NSInteger)at_double(s, @"hs_rows", page);
    change.widgets /= icons;         // the icons' size counts for widgets too
    if (!at_change_grid(b, list, &change.columns, &change.rows, false))
        log_user("[ATRIA] Page %ld keeps its rows and columns: its icons need more room than that.\n", (long)page + 1);

    at_give_provider(b, home, list, at_make_provider(b, home, &change, 0));
    at_scale_icons(b, list, icons);
    if (at_bool(s, @"dropShadow", page)) at_shadow(b, list, 0.4f);
    if (at_bool(s, @"showBackground", page)) at_add_background(b, s, page, list, stock, bounds, label);
    if (label) at_add_label(b, s, page, list, stock, bounds);
    at_main(list, "layoutIconsNow", 0, 0);
}

#pragma mark - Dock

static BOOL at_wants_dock(NSDictionary *s)
{
    for (NSDictionary *option in atria_options())
        if ([option[@"group"] isEqualToString:@"dock"] && ![atria_value(s, option[@"key"], ATAllPages) isEqual:option[@"default"]]) return YES;
    return NO;
}

// iOS 26 and later put the icons in the glass itself: they move to a clear view
// of the same size in front of it, or they would fade with it.
static void at_fade_dock(ATBuild *b, uint64_t dock, double alpha)
{
    uint64_t glass = at_get(dock, "backgroundView"), icons = at_get(dock, "dockListView");
    if (!glass || !icons || !r_responds(dock, "setBackgroundAlpha:")) { at_missing(b, @"Background opacity"); return; }
    if (at_main(icons, "superview", 0, 0) == glass) {
        uint64_t front = at_keep_owned(b, at_main(r_class("UIView"), "new", 0, 0));
        if (!front) return;
        at_add(b, S_DOCKS, dock);
        at_add(b, S_DOCKS, front);
        if (b->failed) return;
        at_main(front, "setTranslatesAutoresizingMaskIntoConstraints:", 0, 0);
        at_main(dock, "insertSubview:aboveSubview:", front, glass);
        static const char *const anchors[] = { "leadingAnchor", "topAnchor", "widthAnchor", "heightAnchor" };
        for (int i = 0; i < 4; i++) {
            uint64_t mine = at_main(front, anchors[i], 0, 0), its = at_main(glass, anchors[i], 0, 0);
            uint64_t same = r_is_objc_ptr(its) ? at_main(mine, "constraintEqualToAnchor:", its, 0) : 0;
            if (!r_is_objc_ptr(same)) { b->failed = true; return; }
            at_main(same, "setActive:", 1, 0);
        }
        at_main(front, "addSubview:", icons, 0);
        if (!r_last_main_ok()) { b->failed = true; return; }
    }
    const double full = 1;
    at_change(b, dock, "setBackgroundAlpha:", "v@:d", &full, &alpha, sizeof(alpha));
    // SpringBoard sets it again when folders open and light or dark changes.
    if (!at_answer(b, "SBDockView", "setBackgroundAlpha:", false)) at_missing(b, @"Background opacity");
}

static uint64_t at_dock_layout(ATBuild *b, NSDictionary *s, const ATHome *home, ATLayout *change)
{
    *change = (ATLayout){
        .columns = (NSInteger)at_double(s, @"dock_columns", ATAllPages),
        .rows = (NSInteger)at_double(s, @"dock_rows", ATAllPages),
        .insets = at_add_insets(UIEdgeInsetsMake(at_double(s, @"dock_inset_top", ATAllPages), at_double(s, @"dock_inset_left", ATAllPages),
                                                 at_double(s, @"dock_inset_bottom", ATAllPages), at_double(s, @"dock_inset_right", ATAllPages)),
                                at_spacing(at_double(s, @"dock_spacing_x", ATAllPages), at_double(s, @"dock_spacing_y", ATAllPages))),
        .widgets = 1,
        .noDock = at_bool(s, @"disableDock", ATAllPages),
    };
    uint64_t list = at_get(home->folder, "dockListView");
    const uint64_t orientation = r_responds(list, "layoutOrientation") ? at_main(list, "layoutOrientation", 0, 0) : 0;
    uint64_t config = at_get(home->dock, "layoutConfiguration");
    // A dock at the side, on a phone that turns its home screen.
    const bool turned = orientation >= 3 && at_send(config, "numberOfPortraitRows", 0, 0) != at_send(config, "numberOfLandscapeRows", 0, 0);
    if (!at_change_grid(b, list, &change->columns, &change->rows, turned))
        log_user("[ATRIA] The dock keeps its rows and columns: its icons need more room than that.\n");
    return at_make_layout(b, home->dock, change);
}

static void at_apply_dock(ATBuild *b, NSDictionary *s, const ATHome *home, uint64_t provider)
{
    uint64_t dock = at_get(home->folder, "dockView"), list = at_get(home->folder, "dockListView");
    at_give_provider(b, home, list, provider);
    at_scale_icons(b, list, at_double(s, @"dock_iconScale", ATAllPages));
    if (at_bool(s, @"dropShadow", ATAllPages)) at_shadow(b, list, 0.4f);
    const double alpha = at_double(s, @"dock_bg", ATAllPages);
    if (at_bool(s, @"disableDock", ATAllPages)) at_mask(b, dock);
    else if (alpha < 1) at_fade_dock(b, dock, alpha);
    if (r_responds(dock, "listLayoutProviderDidChange")) at_main(dock, "listLayoutProviderDidChange", 0, 0);
}

#pragma mark - The rest of the home screen

static void at_apply_dots(ATBuild *b, NSDictionary *s, uint64_t folder)
{
    const double x = at_double(s, @"pagedot_offsetX", ATAllPages), y = at_double(s, @"pagedot_offsetY", ATAllPages);
    const BOOL hide = at_bool(s, @"hidePageDots", ATAllPages);
    if (!x && !y && !hide) return;
    uint64_t control = at_get(folder, "scrollAccessoryView") ?: at_get(folder, "pageControl");
    if (hide) {
        uint64_t dots = at_get(control, "_pageIndicatorsView") ?: at_get(folder, "pageControl");
        if (dots) at_mask(b, dots);
        else at_missing(b, @"Hide the page dots");
    }
    if (!x && !y) return;
    // SpringBoard places the dots again at every layout, so what moves is a view
    // around them, of a class that lets touches through.
    uint64_t parent = at_main(control, "superview", 0, 0), siblings = r_is_objc_ptr(parent) ? r_msg2_main_retained(parent, "subviews") : 0;
    uint64_t index = at_send(siblings, "indexOfObjectIdenticalTo:", control, 0);
    if (r_is_objc_ptr(siblings)) r_release(siblings);
    CGRect frame = CGRectZero;
    uint64_t mover = 0;
    if (index < 1000 && r_is_objc_ptr(r_class("SBFTouchPassThroughView")) && at_read(parent, "bounds", &frame, sizeof(frame)))
        mover = at_keep_owned(b, at_main(r_class("SBFTouchPassThroughView"), "new", 0, 0));
    if (!mover) { at_missing(b, @"Page dots"); return; }
    const CGAffineTransform move = CGAffineTransformMakeTranslation(x, y);
    if (!at_show(b, mover, parent, false, frame, UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight)) return;
    at_write(mover, "setTransform:", &move, sizeof(move));
    at_undo(b, parent, "insertSubview:atIndex:", "v@:@q", &control, sizeof(control), &index, sizeof(index));
    if (!b->failed) at_main(mover, "addSubview:", control, 0);
}

static void at_apply_side_pages(ATBuild *b, NSDictionary *s, uint64_t folder)
{
    static const struct { const char *set, *get; } side[2] = {
        { "setLeadingCustomViewPageHidden:", "isLeadingCustomViewPageHidden" },
        { "setTrailingCustomViewPageHidden:", "isTrailingCustomViewPageHidden" },
    };
    NSArray<NSString *> *keys = @[ @"disableTodayGesture", @"disableAppLibraryGesture" ];
    for (int i = 0; i < 2; i++) {
        if (!at_bool(s, keys[i], ATAllPages)) continue;
        if (!r_responds(folder, side[i].set) || !r_responds(folder, side[i].get)) at_missing(b, at_option(keys[i])[@"title"]);
        else at_change_bool(b, folder, side[i].set, at_main(folder, side[i].get, 0, 0) & 1, true);
    }
}

// Folders and the App Library have no page settings: SpringBoard's own layouts
// for them change in place.
static void at_apply_shared(ATBuild *b, NSDictionary *s, const ATHome *home)
{
    NSMutableArray<NSString *> *places = [NSMutableArray array];
    if (at_bool(s, @"hideLabelsFolders", ATAllPages)) [places addObject:@"Folder"];
    if (at_bool(s, @"hideLabelsAppLibrary", ATAllPages))
        [places addObjectsFromArray:@[ @"AppLibrary", @"AppLibraryCategoryPod", @"AppLibraryCategoryPodAdditionalItems",
                                       @"AppLibraryCategoryPodExpanded", @"AppLibraryCategoryPodRecents", @"AppLibraryCategoryPodSuggestions" ]];
    for (NSString *place in places) {
        uint64_t config = at_get(at_stock_layout(home->provider, place), "layoutConfiguration");
        if (r_responds(config, "showsLabels") && r_responds(config, "setShowsLabels:"))
            at_change_bool(b, config, "setShowsLabels:", at_main(config, "showsLabels", 0, 0) & 1, false);
    }
    const double scale = at_double(s, @"hs_iconScale", ATAllPages);
    if (scale == 1 || !at_bool(s, @"scaleInsideFolders", ATAllPages)) return;
    uint64_t config = at_get(at_stock_layout(home->provider, @"Folder"), "layoutConfiguration");
    ATImageInfo old, new;
    if (!at_read(config, "iconImageInfo", &old, sizeof(old)) || !(old.width > 0)) return;
    new = (ATImageInfo){ round(old.width * scale), round(old.height * scale), old.scale, old.radius * scale };
    at_change(b, config, "setIconImageInfo:", "v@:" AT_IMAGE_INFO, &old, &new, sizeof(new));
}

static void at_apply_answers(ATBuild *b, NSDictionary *s)
{
    bool scaled = false;
    for (NSString *key in s)
        if ([key hasSuffix:@"hs_iconScale"] || [key isEqualToString:@"dock_iconScale"]) scaled = true;
    // Without this, icons only take a size when they don't fit the page.
    if (scaled && !at_answer(b, "SBIconListViewLayoutMetrics", "adjustedIconContentScaleToFit", true)) at_missing(b, @"Icon size");
    if (at_bool(s, @"hideBadges", ATAllPages) && !at_answer(b, "SBIconView", "shouldShowAccessoryView", false))
        at_missing(b, @"Hide badges");
    if (at_bool(s, @"hideFolderIconBG", ATAllPages) && !at_answer(b, "SBFolderIconImageView", "shouldHaveGlass", false))
        at_missing(b, @"Hide folder backgrounds");
    if (at_bool(s, @"disableFloatingDockGestures", ATAllPages) && !at_answer(b, "SBFloatingDockController", "isGesturePossible", false))
        at_missing(b, @"No iPad Dock swipe in apps");
}

// Folder icons on the page keep the glass they have until they are asked again.
static void at_refresh_folder_icons(uint64_t list)
{
    uint64_t table = r_ivar_value(list, "_iconViews");
    uint64_t all = at_get(table, "objectEnumerator"), views = r_is_objc_ptr(all) ? r_msg2_main_retained(all, "allObjects") : 0;
    uint64_t view[256];
    int n = r_is_objc_ptr(views) ? r_array_items_of_class(views, r_class("SBIconView"), view, 256) : 0;
    for (int i = 0; i < n; i++) {
        uint64_t image = at_get(view[i], "_iconImageView");
        if (at_send(image, "isKindOfClass:", r_class("SBFolderIconImageView"), 0) & 1 && r_responds(image, "applyOrRemoveGlassIfNecessary"))
            at_main(image, "applyOrRemoveGlassIfNecessary", 0, 0);
    }
    if (r_is_objc_ptr(views)) r_release(views);
}

static int at_pages(uint64_t folder, uint64_t *pages)
{
    uint64_t lists = r_msg2_main_retained(folder, "iconListViews");
    int count = r_is_objc_ptr(lists) ? r_array_items_of_class(lists, r_class("SBIconListView"), pages, AT_PAGES) : 0;
    if (r_is_objc_ptr(lists)) r_release(lists);
    return count;
}

static bool at_apply_home(ATBuild *b, NSDictionary *s, ATHome *home)
{
    uint64_t pages[AT_PAGES];
    const int count = at_pages(home->folder, pages);
    if (count == 0) return true;                 // a display that hasn't shown its home screen yet
    if (!at_open_home(b, home)) return false;

    // For the dock, and for pages SpringBoard adds later. Those have the stock
    // rows and columns, and icons in their own size, until the next run.
    ATLayout change = at_page_layout(s, ATAllPages, NO), dockChange;
    const bool dock = home->dock && at_get(home->folder, "dockListView");
    uint64_t provider = at_make_provider(b, home, &change, dock ? at_dock_layout(b, s, home, &dockChange) : 0);
    const bool still = false;
    at_undo(b, home->folder, "setListLayoutProvider:animated:", "v@:@B", &home->provider, sizeof(home->provider), &still, sizeof(still));
    if (b->failed) return false;
    at_main(home->folder, "setListLayoutProvider:animated:", provider, 0);
    if (!r_last_main_ok()) return false;

    at_apply_shared(b, s, home);
    if (dock) at_apply_dock(b, s, home, provider);
    else if (at_wants_dock(s)) at_missing(b, @"Dock");
    for (int i = 0; i < count && !b->failed; i++) at_apply_page(b, s, home, pages[i], i);
    if (!b->failed && at_bool(s, @"hideFolderIconBG", ATAllPages))
        for (int i = 0; i < count; i++) at_refresh_folder_icons(pages[i]);
    at_apply_dots(b, s, home->folder);
    at_apply_side_pages(b, s, home->folder);
    at_main(home->folder, "setNeedsLayout", 0, 0);
    return !b->failed;
}

#pragma mark - Install / remove

// Undoes everything. With `grids`, pages keep their rows and columns, and what
// they had comes back there, retained: the next run may want the same again, and
// a page must not be squeezed in between.
static bool at_remove(uint64_t *grids)
{
    uint64_t state = at_state();
    if (grids) *grids = 0;
    if (!state) return true;
    if (at_send(state, "count", 0, 0) != S_COUNT) return false;
    uint64_t part[S_COUNT];
    for (int i = 0; i < S_COUNT; i++) part[i] = at_send(state, "objectAtIndex:", (uint64_t)i, 0);

    if (at_send(part[S_RUN], "count", 0, 0)) {
        at_main(r_class("NSObject"), "cancelPreviousPerformRequestsWithTarget:", at_send(part[S_RUN], "objectAtIndex:", 0, 0), 0);
        if (!r_last_main_ok()) return false;     // it could still run: keep what it uses
        if (at_send(part[S_RUN], "count", 0, 0) > 1) {
            // So can a weather request on its way.
            const uint64_t nothing = r_sel("self"), object = 0;
            const double hold = AT_HOLD;
            r_msg2_main_raw(state, "performSelector:withObject:afterDelay:", &nothing, 8, &object, 8, &hold, 8, NULL, 0);
            if (!r_last_main_ok()) return false;
        }
    }
    uint64_t count = at_send(part[S_METHODS], "count", 0, 0);
    for (uint64_t i = 0; i + 1 < count; i += 2)
        r_dlsym_call(R_TIMEOUT, "method_setImplementation", at_value(part[S_METHODS], i), at_value(part[S_METHODS], i + 1), 0, 0, 0, 0, 0, 0);

    count = at_send(part[S_DOCKS], "count", 0, 0);
    for (uint64_t i = 0; i + 1 < count; i += 2) {
        uint64_t dock = at_send(part[S_DOCKS], "objectAtIndex:", i, 0), front = at_send(part[S_DOCKS], "objectAtIndex:", i + 1, 0);
        uint64_t icons = at_get(dock, "dockListView");
        // Unless Cyanide's dock background tweak has them by now.
        if (icons && at_main(icons, "superview", 0, 0) == front) at_main(at_get(dock, "backgroundView"), "addSubview:", icons, 0);
        if (!r_last_main_ok()) return false;
        at_main(front, "removeFromSuperview", 0, 0);
        at_main(dock, "setNeedsLayout", 0, 0);
    }
    at_main(part[S_UNDO], "makeObjectsPerformSelector:", r_sel("invoke"), 0);
    bool ok = r_last_main_ok();

    if (grids) {
        *grids = at_send(part[S_GRIDS], "mutableCopy", 0, 0);
    } else {
        count = at_send(part[S_GRIDS], "count", 0, 0);
        for (uint64_t i = 0; i + 2 < count; i += 3) {
            uint64_t model = at_send(part[S_GRIDS], "objectAtIndex:", i, 0);
            const uint32_t old = (uint32_t)at_value(part[S_GRIDS], i + 1), ours = (uint32_t)at_value(part[S_GRIDS], i + 2);
            if ((uint32_t)at_main(model, "gridSize", 0, 0) == ours) ok = at_write(model, "setGridSize:", &old, sizeof(old)) && ok;
        }
    }
    return at_set_state(0) && ok;
}

static bool at_begin(ATBuild *b, uint64_t grids)
{
    b->state = at_send(r_class("NSMutableArray"), "new", 0, 0);
    for (int i = 0; i < S_COUNT; i++) {
        b->part[i] = i == S_GRIDS && r_is_objc_ptr(grids) ? grids : at_send(r_class("NSMutableArray"), "new", 0, 0);
        at_send(b->state, "addObject:", b->part[i], 0);
        if (r_is_objc_ptr(b->part[i])) r_release(b->part[i]);
    }
    bool ok = r_is_objc_ptr(b->state) && at_send(b->state, "count", 0, 0) == S_COUNT;
    if (ok) {
        uint64_t cells = at_keep(b, at_send(r_class("NSMutableData"), "dataWithLength:", 8 * C_COUNT, 0));
        b->cells = at_send(cells, "mutableBytes", 0, 0);
        // In place before anything changes, so it can always be undone.
        ok = b->cells && !b->failed && at_set_state(b->state);
    }
    if (r_is_objc_ptr(b->state)) r_release(b->state);
    return ok;
}

bool atria_apply_in_session(NSDictionary *settings, NSDictionary *weather)
{
    NSDictionary *s = atria_clean(settings);
    uint64_t folders[8], providers[8], grids = 0;
    const int count = at_find_homes(folders, providers, 8);
    if (count == 0) {
        log_user("[ATRIA] The home screen could not be found on this iOS version. Nothing changed.\n");
        return false;
    }
    NSMutableSet<NSString *> *missing = [NSMutableSet set];
    ATBuild build = { .missing = missing, .place = weather[@"place"] }, *b = &build;
    if (!at_remove(&grids) || !at_begin(b, grids)) {
        log_user("[ATRIA] SpringBoard did not take the change. Respring, then run again.\n");
        return false;
    }

    at_begin_weather(b, s, weather);
    at_apply_answers(b, s);
    int applied = 0;
    for (int i = 0; i < count && !b->failed; i++) {
        ATHome home = { .folder = folders[i], .provider = providers[i] };
        if (at_apply_home(b, s, &home)) applied++;
    }
    at_end_run(b);
    if (b->failed || applied < count) {
        at_remove(NULL);
        log_user("[ATRIA] The layout could not be applied; the home screen is as it was. Respring, then run again.\n");
        return false;
    }
    for (NSString *what in [missing.allObjects sortedArrayUsingSelector:@selector(compare:)])
        log_user("[ATRIA] Not available on this device: %s\n", what.UTF8String);
    log_user("[ATRIA] The home screen has your layout.\n");
    return true;
}

bool atria_stop_in_session(void)
{
    bool ok = at_remove(NULL);
    if (!ok) log_user("[ATRIA] The layout couldn't be removed cleanly; a respring clears it.\n");
    return ok;
}
