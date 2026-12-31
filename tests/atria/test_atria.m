// Runs Cyanide/tweaks/atria.m on the Mac against stand-ins for SpringBoard's
// home screen classes.  Run ./run.sh
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import "../../Cyanide/tweaks/atria.h"

static int gFailures;
#define CHECK(ok, ...) do { if (!(ok)) { gFailures++; printf("FAIL: "); } else printf("ok:   "); printf(__VA_ARGS__); puts(""); } while (0)

#pragma mark - In-process RemoteCall

bool r_is_objc_ptr(uint64_t p) { return p >= 0x100000000ULL; }
bool r_last_call_ok(void) { return true; }
bool r_last_main_ok(void) { return true; }
uint64_t r_sel(const char *n) { return (uint64_t)(void *)sel_registerName(n); }
uint64_t r_class(const char *n) { return (uint64_t)(__bridge void *)objc_getClass(n); }
uint64_t r_alloc_str(const char *s) { return (uint64_t)strdup(s); }
void r_free(uint64_t p) { free((void *)p); }
bool remote_write(uint64_t d, const void *s, uint64_t n) { memcpy((void *)d, s, n); return true; }
uint64_t r_dlsym_call(int t, const char *f, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t g, uint64_t h, uint64_t i)
{ return ((uint64_t (*)(uint64_t, uint64_t, uint64_t, uint64_t))dlsym(RTLD_DEFAULT, f))(a, b, c, d); }
uint64_t r_msg2(uint64_t o, const char *s, uint64_t a, uint64_t b, uint64_t c, uint64_t d)
{ return o ? ((uint64_t (*)(uint64_t, SEL, uint64_t, uint64_t, uint64_t, uint64_t))objc_msgSend)(o, sel_registerName(s), a, b, c, d) : 0; }
uint64_t r_msg2_main(uint64_t o, const char *s, uint64_t a, uint64_t b, uint64_t c, uint64_t d) { return r_msg2(o, s, a, b, c, d); }
static void invoke(uint64_t o, const char *s, const void *const args[4], const size_t sizes[4], void *out, size_t outSize)
{
    id obj = (__bridge id)(void *)o; SEL sel = sel_registerName(s);
    NSMethodSignature *sig = [obj methodSignatureForSelector:sel];
    NSInvocation *i = [NSInvocation invocationWithMethodSignature:sig];
    for (NSUInteger n = 2; n < sig.numberOfArguments && n < 6; n++) {
        if (!args[n - 2]) continue;
        NSUInteger size; NSGetSizeAndAlignment([sig getArgumentTypeAtIndex:n], &size, NULL);
        if (size > sizes[n - 2]) { CHECK(0, "%s: argument %lu is too short", s, (unsigned long)n); abort(); }
        [i setArgument:(void *)args[n - 2] atIndex:n];
    }
    i.target = obj; i.selector = sel; [i invoke];
    if (sig.methodReturnLength > outSize) { CHECK(0, "%s: the result does not fit", s); abort(); }
    if (sig.methodReturnLength) [i getReturnValue:out];
}
bool r_msg2_main_struct_ret(uint64_t o, const char *s, void *out, size_t n, const void *a, size_t an, const void *b, size_t bn, const void *c, size_t cn, const void *d, size_t dn)
{ invoke(o, s, (const void *const[]){ a, b, c, d }, (const size_t[]){ an, bn, cn, dn }, out, n); return true; }
uint64_t r_msg2_main_raw(uint64_t o, const char *s, const void *a, size_t an, const void *b, size_t bn, const void *c, size_t cn, const void *d, size_t dn)
{ uint64_t out[8] = {0}; invoke(o, s, (const void *const[]){ a, b, c, d }, (const size_t[]){ an, bn, cn, dn }, out, sizeof(out)); return out[0]; }
uint64_t r_msg2_main_retained(uint64_t o, const char *s) { uint64_t v = r_msg2(o, s, 0, 0, 0, 0); if (v) r_msg2(v, "retain", 0, 0, 0, 0); return v; }
bool r_responds(uint64_t o, const char *s) { return o && r_msg2(o, "respondsToSelector:", r_sel(s), 0, 0, 0) & 0xff; }
void r_release(uint64_t o) { r_msg2(o, "release", 0, 0, 0, 0); }
uint64_t r_nsstr_retained(const char *s) { return (uint64_t)CFBridgingRetain([[NSString alloc] initWithUTF8String:s]); }
uint64_t r_ivar_value(uint64_t o, const char *n)
{ Ivar i = class_getInstanceVariable(object_getClass((__bridge id)(void *)o), n); return i ? *(uint64_t *)(o + ivar_getOffset(i)) : 0; }
int r_array_items_of_class(uint64_t array, uint64_t cls, uint64_t *out, int cap)
{ int n = 0; for (id o in (__bridge NSArray *)(void *)array) if (n < cap && (!cls || [o isKindOfClass:(__bridge Class)(void *)cls])) out[n++] = (uint64_t)(__bridge void *)o; return n; }
void log_user(const char *fmt, ...) { va_list ap; va_start(ap, fmt); vprintf(fmt, ap); va_end(ap); }
NSString *CyanideLocalized(NSString *s) { return s; }
NSString *CyanideLanguageCurrentCode(void) { return @"en"; }
NSString * const CyanideLanguageSimplifiedChinese = @"zh-Hans";

#pragma mark - SpringBoard stand-ins

typedef struct { double width, height, scale, radius; } SBIconImageInfo;
typedef struct { uint16_t columns, rows; } SBHIconGridSize;

@interface Look : NSObject @property (nonatomic) double dockViewHeight; @end
@implementation Look @end

@interface Config : NSObject <NSCopying>
@property (nonatomic) NSUInteger numberOfPortraitColumns, numberOfPortraitRows, numberOfLandscapeColumns, numberOfLandscapeRows;
@property (nonatomic) UIEdgeInsets portraitLayoutInsets, landscapeLayoutInsets;
@property (nonatomic) BOOL showsLabels;
@property (nonatomic) SBIconImageInfo iconImageInfo;
@property (nonatomic) NSMutableDictionary *widgets;
@property (nonatomic) Look *rootFolderVisualConfiguration;
@end
@implementation Config
- (id)copyWithZone:(NSZone *)zone {
    Config *c = [Config new];
    for (NSString *key in @[ @"numberOfPortraitColumns", @"numberOfPortraitRows", @"numberOfLandscapeColumns", @"numberOfLandscapeRows",
                             @"portraitLayoutInsets", @"landscapeLayoutInsets", @"showsLabels", @"iconImageInfo" ]) [c setValue:[self valueForKey:key] forKey:key];
    c.widgets = [self.widgets mutableCopy];
    c.rootFolderVisualConfiguration = [Look new];
    c.rootFolderVisualConfiguration.dockViewHeight = self.rootFolderVisualConfiguration.dockViewHeight;
    return c;
}
- (SBIconImageInfo)iconImageInfoForGridSizeClass:(NSString *)name { SBIconImageInfo i = {0}; [self.widgets[name] getValue:&i]; return i; }
- (void)setIconImageInfo:(SBIconImageInfo)i forGridSizeClass:(NSString *)name { self.widgets[name] = [NSValue valueWithBytes:&i objCType:@encode(SBIconImageInfo)]; }
@end

@interface Layout : NSObject @property (nonatomic, readonly) Config *layoutConfiguration; @end
@implementation Layout
- (instancetype)initWithLayoutConfiguration:(Config *)c { if ((self = [super init])) _layoutConfiguration = c; return self; }
@end

@interface StockProvider : NSObject @property (nonatomic) NSDictionary *layouts; @end
@implementation StockProvider
- (Layout *)layoutForIconLocation:(NSString *)l { return self.layouts[l]; }
@end
@interface SBHCustomIconListLayoutProvider : NSObject { @public NSDictionary *_layouts; Layout *_other; } @end
@implementation SBHCustomIconListLayoutProvider
- (instancetype)initWithListLayouts:(NSDictionary *)l defaultLayout:(Layout *)d { if ((self = [super init])) { _layouts = [l copy]; _other = d; } return self; }
- (Layout *)layoutForIconLocation:(NSString *)l { return _layouts[l] ?: _other; }
@end

@interface Model : NSObject @property (nonatomic) SBHIconGridSize gridSize; @property (nonatomic) NSUInteger numberOfIcons, numberOfUsedGridCells; @end
@implementation Model @end

@interface SBFolderIconImageView : UIView @property (nonatomic) BOOL glass; @end
@implementation SBFolderIconImageView
- (BOOL)shouldHaveGlass { return YES; }
- (void)applyOrRemoveGlassIfNecessary { self.glass = self.shouldHaveGlass; }
@end
@interface SBIconView : UIView @property (nonatomic) SBFolderIconImageView *_iconImageView; @end
@implementation SBIconView
- (BOOL)shouldShowAccessoryView { return YES; }
@end
@interface SBIconListViewLayoutMetrics : NSObject @end
@implementation SBIconListViewLayoutMetrics
- (BOOL)adjustedIconContentScaleToFit { return NO; }
@end

@interface SBIconListView : UIView { @public NSMapTable *_iconViews; }
@property (nonatomic) id layoutProvider;
@property (nonatomic) Model *model;
@property (nonatomic) double iconContentScale;
@property (nonatomic) BOOL automaticallyAdjustsLayoutMetricsToFit;
@property (nonatomic) NSInteger layoutOrientation;
@end
@implementation SBIconListView
- (instancetype)initWithFrame:(CGRect)f {
    if ((self = [super initWithFrame:f])) {
        _iconContentScale = 1; _automaticallyAdjustsLayoutMetricsToFit = YES; _layoutOrientation = 1; _model = [Model new]; _model.gridSize = (SBHIconGridSize){ 4, 6 };
        _iconViews = [NSMapTable strongToStrongObjectsMapTable];
    }
    return self;
}
- (void)layoutIconsNow {}
@end

@interface SBDockView : UIView @property (nonatomic) UIView *backgroundView; @property (nonatomic) SBIconListView *dockListView; @end
@implementation SBDockView
- (void)setBackgroundAlpha:(double)a { self.backgroundView.alpha = a; }
@end
@interface SBFTouchPassThroughView : UIView @end
@implementation SBFTouchPassThroughView @end
@interface Dots : UIView @property (nonatomic) UIView *_pageIndicatorsView; @end
@implementation Dots @end

@interface Folder : UIView
@property (nonatomic) NSArray *iconListViews;
@property (nonatomic) SBDockView *dockView;
@property (nonatomic) SBIconListView *dockListView;
@property (nonatomic) Dots *scrollAccessoryView;
@property (nonatomic) id listLayoutProvider;
@property (nonatomic, getter=isLeadingCustomViewPageHidden) BOOL leadingCustomViewPageHidden;
@property (nonatomic, getter=isTrailingCustomViewPageHidden) BOOL trailingCustomViewPageHidden;
@end
@implementation Folder
- (void)setListLayoutProvider:(id)p animated:(BOOL)a {
    self.listLayoutProvider = p;
    for (SBIconListView *l in [self.iconListViews arrayByAddingObjectsFromArray:self.dockListView ? @[ self.dockListView ] : @[]]) l.layoutProvider = p;
}
@end
static Folder *gFolder;
static StockProvider *gStock;
@interface SBIconController : NSObject @end
@implementation SBIconController
+ (id)sharedInstance { static id s; return s ?: (s = [self new]); }
- (id)iconManager { return self; }
- (id)rootFolderController { return self; }
- (id)folderView { return gFolder; }
- (id)listLayoutProvider { return gStock; }
@end

static NSInteger gHour;
static NSDate *fake_date(id self, SEL _cmd)
{ return [NSCalendar.currentCalendar dateBySettingHour:gHour minute:30 second:0 ofDate:[NSDate dateWithTimeIntervalSinceReferenceDate:8e8] options:0]; }
static void spin(double s) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, s, false); }
static NSArray *kind(UIView *v, Class c)
{ return [v.subviews filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id o, id b) { return [o isMemberOfClass:c]; }]]; }
static UILabel *label(SBIconListView *v) { return kind(v, UILabel.class).firstObject; }
static Config *config(SBIconListView *v, NSString *place) { return [[v.layoutProvider layoutForIconLocation:[@"SBIconLocation" stringByAppendingString:place]] layoutConfiguration]; }
static bool insets(UIEdgeInsets a, double t, double l, double b, double r) { return UIEdgeInsetsEqualToEdgeInsets(a, UIEdgeInsetsMake(t, l, b, r)); }

static Layout *layout(NSUInteger columns, NSUInteger rows)
{
    Config *c = [Config new];
    c.numberOfPortraitColumns = c.numberOfLandscapeRows = columns; c.numberOfPortraitRows = c.numberOfLandscapeColumns = rows;
    c.portraitLayoutInsets = UIEdgeInsetsMake(70, 27, 30, 27); c.landscapeLayoutInsets = UIEdgeInsetsMake(20, 60, 20, 60);
    c.showsLabels = YES; c.iconImageInfo = (SBIconImageInfo){ 60, 60, 3, 13 };
    c.widgets = [NSMutableDictionary dictionary];
    [c setIconImageInfo:(SBIconImageInfo){ 170, 170, 3, 22 } forGridSizeClass:@"SBHIconGridSizeClassSmall"];
    c.rootFolderVisualConfiguration = [Look new]; c.rootFolderVisualConfiguration.dockViewHeight = 96;
    return [[Layout alloc] initWithLayoutConfiguration:c];
}

static void make_home(void)
{
    gStock = [StockProvider new];
    gStock.layouts = @{ @"SBIconLocationRoot": layout(4, 6), @"SBIconLocationRootWithWidgets": layout(4, 6), @"SBIconLocationDock": layout(4, 1),
                        @"SBIconLocationFolder": layout(3, 3), @"SBIconLocationAppLibrary": layout(2, 4) };
    gFolder = [[Folder alloc] initWithFrame:CGRectMake(0, 0, 393, 852)];
    NSMutableArray *pages = [NSMutableArray array];
    for (int i = 0; i < 3; i++) [pages addObject:[[SBIconListView alloc] initWithFrame:CGRectMake(393 * i, 0, 393, 700)]];
    gFolder.iconListViews = pages;
    SBDockView *dock = gFolder.dockView = [[SBDockView alloc] initWithFrame:CGRectMake(0, 756, 393, 96)];
    dock.backgroundView = [[UIView alloc] initWithFrame:CGRectMake(12, 0, 369, 84)];
    dock.dockListView = gFolder.dockListView = [[SBIconListView alloc] initWithFrame:dock.backgroundView.bounds];
    dock.dockListView.model.gridSize = (SBHIconGridSize){ 4, 1 };
    dock.dockListView.automaticallyAdjustsLayoutMetricsToFit = NO;
    [dock addSubview:dock.backgroundView]; [dock.backgroundView addSubview:dock.dockListView];
    gFolder.scrollAccessoryView = [Dots new]; gFolder.scrollAccessoryView._pageIndicatorsView = [UIView new];
    [gFolder addSubview:gFolder.scrollAccessoryView]; [gFolder addSubview:dock];
    [gFolder setListLayoutProvider:gStock animated:NO];
    SBIconView *folderIcon = [SBIconView new]; folderIcon._iconImageView = [SBFolderIconImageView new]; folderIcon._iconImageView.glass = YES;
    [((SBIconListView *)pages[1])->_iconViews setObject:folderIcon forKey:@"icon"];
}

// Everything a run may change, to compare before and after.
static NSString *snapshot(void)
{
    NSMutableString *s = [NSMutableString string];
    for (SBIconListView *v in [gFolder.iconListViews arrayByAddingObject:gFolder.dockListView])
        [s appendFormat:@"%p %d %g %d %dx%d %g %lu|", v.superview, v.layoutProvider == gStock, v.iconContentScale, v.automaticallyAdjustsLayoutMetricsToFit,
            v.model.gridSize.columns, v.model.gridSize.rows, v.layer.shadowOpacity, (unsigned long)v.subviews.count];
    for (NSString *l in [gStock.layouts.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        Config *c = [gStock.layouts[l] layoutConfiguration];
        [s appendFormat:@"%@ %d %g %@ %lu|", l, c.showsLabels, c.iconImageInfo.width, NSStringFromUIEdgeInsets(c.portraitLayoutInsets), (unsigned long)c.numberOfPortraitColumns];
    }
    [s appendFormat:@"%d %g %p %p %d %d %@ %@ %lu %d%d%d", gFolder.listLayoutProvider == gStock, gFolder.dockView.backgroundView.alpha, gFolder.dockView.backgroundView.superview,
        gFolder.scrollAccessoryView.superview, gFolder.leadingCustomViewPageHidden, gFolder.trailingCustomViewPageHidden, gFolder.dockView.layer.mask,
        gFolder.scrollAccessoryView._pageIndicatorsView.layer.mask, (unsigned long)[gFolder.subviews indexOfObject:gFolder.scrollAccessoryView],
        [SBIconView new].shouldShowAccessoryView, [SBIconListViewLayoutMetrics new].adjustedIconContentScaleToFit, [SBFolderIconImageView new].shouldHaveGlass];
    [s appendFormat:@" %lu %lu", (unsigned long)gFolder.subviews.count, (unsigned long)gFolder.dockView.subviews.count];
    return s;
}

static void test_settings(void)
{
    CHECK([atria_label_text(@"%GREETING%", 3) isEqual:@"Good evening"] && [atria_label_text(@"%GREETING%", 4) isEqual:@"Good morning"] &&
          [atria_label_text(@"%GREETING%", 11) isEqual:@"Good morning"] && [atria_label_text(@"%GREETING%", 12) isEqual:@"Good afternoon"] &&
          [atria_label_text(@"%GREETING%", 17) isEqual:@"Good afternoon"] && [atria_label_text(@"%GREETING%, Ann", 18) isEqual:@"Good evening, Ann"], "hours");
    NSDictionary *clean = atria_clean(@{ @"hs_rows": @99, @"hs_columns": @1, @"hs_iconScale": @1, @"Page2_hs_iconScale": @1, @"Page2_dock_bg": @0.5, @"Page99_hs_rows": @5,
                                         @"Page-1_hs_rows": @5, @"nonsense": @1, @"labelText": @7, @"labelTextColor": @"red", @"blurTintColor": @"#a0B1c2", @"dock_bg": @(NAN), @5: @5 });
    CHECK(([clean isEqual:@{ @"hs_rows": @20, @"hs_columns": @2, @"Page2_hs_iconScale": @1, @"blurTintColor": @"#a0B1c2" }]), "bad values go: %s", clean.description.UTF8String);
    CHECK(atria_clean(nil).count == 0 && atria_clean(@"x").count == 0, "no settings");
    NSDictionary *s = @{ @"hs_rows": @7, @"Page1_hs_rows": @5 };
    CHECK([atria_value(s, @"hs_rows", 1) isEqual:@5] && [atria_value(s, @"hs_rows", 0) isEqual:@7] && [atria_value(s, @"hs_columns", 1) isEqual:@0], "a page's own value wins");
    CHECK([atria_import(atria_export(clean)) isEqual:clean] && !atria_import(@"{}") && !atria_import(@"hello") && !atria_import(@"[1]"), "export and import");
}

static void test_home(void)
{
    make_home();
    SBIconListView *first = gFolder.iconListViews[0], *second = gFolder.iconListViews[1], *third = gFolder.iconListViews[2];
    NSString *before = snapshot();
    __weak UILabel *old;
    @autoreleasepool {
        gHour = 9;
        CHECK(atria_apply_in_session(@{ @"labelText": @"%GREETING%, Zoë" }, nil), "applied");
        old = label(first);
        CHECK([label(first).text isEqual:@"Good morning, Zoë"], "text at 9: %s", label(first).text.UTF8String);
        CHECK(CGRectEqualToRect(label(first).frame, CGRectMake(27 - 40, 70 - 50, 379, 50)), "label at the top margin (Catalyst is an iPad): %s", NSStringFromCGRect(label(first).frame).UTF8String);
        CHECK(insets(config(first, @"Root").portraitLayoutInsets, 130, 27, 30, 27) && insets(config(first, @"RootWithWidgets").portraitLayoutInsets, 130, 27, 30, 27), "its icons moved down");
        CHECK(!label(second) && insets(config(second, @"Root").portraitLayoutInsets, 70, 27, 30, 27), "only on the first page");
        CHECK(!config(second, @"Root").showsLabels && !config(second, @"Folder").showsLabels && !config(second, @"AppLibrary").showsLabels && config(second, @"Dock").showsLabels, "names hidden");
        CHECK(config(second, @"Root").numberOfPortraitColumns == 4 && second.model.gridSize.rows == 6, "grid untouched");
        CHECK([gStock.layouts[@"SBIconLocationRoot"] layoutConfiguration].showsLabels, "SpringBoard's own page layout untouched");
        gHour = 20; spin(.35);
        CHECK([label(first).text isEqual:@"Good evening, Zoë"], "changes by itself: %s", label(first).text.UTF8String);
        CHECK(atria_apply_in_session(@{ @"showPageLabels": @YES, @"Page2_pageLabelText": @"Games", @"labelTextColor": @"#FF0000", @"pageLabelShadow": @YES }, nil), "applied again");
    }
    CHECK(kind(first, UILabel.class).count == 1 && [label(second).text isEqual:@"Page 2"] && [label(third).text isEqual:@"Games"], "titles on the other pages");
    CHECK([label(first).textColor isEqual:[UIColor colorWithRed:1 green:0 blue:0 alpha:1]] && label(first).layer.shadowOpacity == .5f, "color and shadow");
    spin(.3);
    CHECK(!old, "the replaced label is gone");
    CHECK(atria_stop_in_session() && [snapshot() isEqual:before], "stopped, all as before\n  %s\n  %s", before.UTF8String, snapshot().UTF8String);

    NSDictionary *all = @{ @"hs_columns": @5, @"hs_rows": @7, @"Page1_hs_columns": @6, @"hs_iconScale": @0.8, @"Page1_hs_iconScale": @0.5, @"hs_widgetIconScale": @0.9,
        @"hs_spacing_x": @10, @"hs_spacing_y": @20, @"hs_inset_left": @4, @"hs_offset_top": @8, @"hs_offset_left": @3, @"showWelcome": @NO,
        @"Page1_showBackground": @YES, @"blur_alpha": @0.7, @"blurTintEnabled": @YES, @"blur_corner_radius": @20, @"blur_inset_top": @5,
        @"dock_columns": @6, @"dock_bg": @0.3, @"dock_iconScale": @0.9, @"dock_inset_left": @2, @"dock_spacing_x": @6,
        @"hideBadges": @YES, @"hideFolderIconBG": @YES, @"dropShadow": @YES, @"hidePageDots": @YES, @"pagedot_offsetX": @11, @"pagedot_offsetY": @-7,
        @"disableTodayGesture": @YES, @"disableAppLibraryGesture": @YES };
    for (int run = 0; run < 2; run++) CHECK(atria_apply_in_session(all, nil), "everything at once, run %d", run + 1);
    CHECK(first.model.gridSize.columns == 5 && first.model.gridSize.rows == 7 && second.model.gridSize.columns == 6 && second.model.gridSize.rows == 7, "grids");
    CHECK(config(second, @"Root").numberOfPortraitColumns == 6 && config(second, @"Root").numberOfLandscapeRows == 6 && config(second, @"Root").numberOfLandscapeColumns == 7, "turned with the device");
    CHECK(insets(config(first, @"Root").portraitLayoutInsets, 68, 29, 12, 19), "margins, position and spacing: %s", NSStringFromUIEdgeInsets(config(first, @"Root").portraitLayoutInsets).UTF8String);
    CHECK(first.iconContentScale == .8 && second.iconContentScale == .5 && [SBIconListViewLayoutMetrics new].adjustedIconContentScaleToFit, "icon sizes");
    CHECK([config(second, @"Root") iconImageInfoForGridSizeClass:@"SBHIconGridSizeClassSmall"].width == 306, "a widget's size doesn't follow the icons'");
    CHECK(config(second, @"Folder").iconImageInfo.width == 48, "icons in folders");
    UIView *back = second.subviews.firstObject;
    CHECK(kind(second, UIView.class).count == 1 && !kind(first, UIView.class).count && CGRectEqualToRect(back.frame, CGRectMake(24, 73, 355, 615)), "background: %s", NSStringFromCGRect(back.frame).UTF8String);
    CHECK([back.subviews[0] isKindOfClass:UIVisualEffectView.class] && fabs(back.subviews[0].alpha - .7) < .001 && back.layer.cornerRadius == 20 && back.backgroundColor, "blur and tint");
    CHECK(gFolder.dockListView.model.gridSize.columns == 6 && config(gFolder.dockListView, @"Dock").numberOfPortraitColumns == 6 &&
          insets(config(gFolder.dockListView, @"Dock").portraitLayoutInsets, 70, 26, 30, 24) && gFolder.dockListView.iconContentScale == .9, "dock");
    [gFolder.dockView setBackgroundAlpha:1];
    CHECK(fabs(gFolder.dockView.backgroundView.alpha - .3) < .001 && gFolder.dockListView.superview != gFolder.dockView.backgroundView && [gFolder.dockListView isDescendantOfView:gFolder.dockView], "only the dock's background fades, and stays that way");
    CHECK(![SBIconView new].shouldShowAccessoryView && ![SBFolderIconImageView new].shouldHaveGlass && ![[second->_iconViews objectForKey:@"icon"] _iconImageView].glass, "no badges, no folder backgrounds");
    CHECK(first.layer.shadowOpacity == .4f && gFolder.leadingCustomViewPageHidden && gFolder.trailingCustomViewPageHidden, "shadow and side pages");
    CHECK(gFolder.scrollAccessoryView._pageIndicatorsView.layer.mask && CGPointEqualToPoint([gFolder.scrollAccessoryView convertPoint:CGPointZero toView:gFolder], CGPointMake(11, -7)), "page dots");

    // A page keeps its grid when its icons would not fit, and gets back the first one.
    second.model.numberOfIcons = second.model.numberOfUsedGridCells = 30;
    CHECK(atria_apply_in_session(@{ @"hs_columns": @3, @"hs_rows": @3 }, nil) && first.model.gridSize.columns == 3 && second.model.gridSize.columns == 6 && config(second, @"Root").numberOfPortraitColumns == 4, "a full page is left alone");
    second.model.numberOfIcons = 5; second.model.numberOfUsedGridCells = 8;
    CHECK(atria_apply_in_session(@{ @"hs_columns": @3 }, nil) && second.model.gridSize.columns == 6, "wide widgets keep their columns");
    CHECK(atria_apply_in_session(@{ @"disableDock": @YES }, nil) && config(gFolder.dockListView, @"Dock").rootFolderVisualConfiguration.dockViewHeight == 0 && gFolder.dockView.layer.mask, "no dock");
    [[second->_iconViews objectForKey:@"icon"] _iconImageView].glass = YES;
    CHECK(atria_stop_in_session() && [snapshot() isEqual:before], "all as before\n  %s\n  %s", before.UTF8String, snapshot().UTF8String);
    spin(.3);
    CHECK(!NSThread.mainThread.threadDictionary[@"cyanideAtria"] && atria_stop_in_session(), "nothing left; stopping twice is fine");

    // Another tweak's grid, set between two runs, is what a page goes back to.
    atria_apply_in_session(@{ @"hs_columns": @5 }, nil);
    first.model.gridSize = (SBHIconGridSize){ 6, 8 };
    CHECK(atria_apply_in_session(@{ @"hs_columns": @7 }, nil) && first.model.gridSize.columns == 7 && first.model.gridSize.rows == 8 &&
          atria_stop_in_session() && first.model.gridSize.columns == 6 && second.model.gridSize.columns == 4, "another tweak's grid survives");

    // No dock of this kind, as with the iPad Dock.
    gFolder.dockListView = nil; gFolder.dockView = nil;
    CHECK(atria_apply_in_session(@{ @"dock_bg": @0.5 }, nil) && label(first) && atria_stop_in_session(), "without a dock");
}

static NSString *gFile;
static void answer(NSString *json)
{ [NSFileManager.defaultManager removeItemAtPath:gFile error:nil]; if (json) [json writeToFile:gFile atomically:YES encoding:NSUTF8StringEncoding error:nil]; }

static void test_weather(void)
{
    CHECK(!atria_wants_weather(nil) && !atria_wants_weather(@{ @"labelText": @"Hi", @"Page1_pageLabelText": @"%TEMPERATURE%" }) &&
          !atria_wants_weather(@{ @"showWeatherIcon": @YES, @"showWelcome": @NO }), "no weather, no request");
    CHECK(atria_wants_weather(@{ @"showWeatherIcon": @YES }) && atria_wants_weather(@{ @"labelText": @"%LOCATION%" }) &&
          atria_wants_weather(@{ @"showPageLabels": @YES, @"Page1_pageLabelText": @"%TEMPERATURE%" }), "weather wanted");
    make_home();
    SBIconListView *first = gFolder.iconListViews[0], *second = gFolder.iconListViews[1];
    NSString *before = snapshot();
    NSDictionary *s = @{ @"showWeatherIcon": @YES, @"labelText": @"%GREETING%, %TEMPERATURE% %CONDITION% in %LOCATION%", @"weatherCelsius": @NO,
                         @"showPageLabels": @YES, @"Page1_pageLabelText": @"%TEMPERATURE%", @"labelCentered": @YES, @"label_inset_left": @5 };
    gHour = 9;
    CHECK(atria_apply_in_session(s, nil) && [label(first).text isEqual:@"Good morning, -- -- in Unknown"], "without weather: %s", label(first).text.UTF8String);
    CHECK(CGRectEqualToRect(label(first).frame, CGRectMake(21, 20, 361, 50)) && label(first).textAlignment == NSTextAlignmentCenter, "centered: %s", NSStringFromCGRect(label(first).frame).UTF8String);

    NSDictionary *weather = @{ @"latitude": @48.85, @"longitude": @-2.35, @"place": @"Paris", @"temperature": @-17.9, @"code": @0, @"date": [NSDate date] };
    answer(@"{\"current\":{\"temperature_2m\":-0.4,\"weather_code\":2,\"is_day\":0}}");
    // NSDate.date is ours here, and the age of the weather is counted from the real one.
    CHECK(atria_apply_in_session(s, weather) && [label(first).text isEqual:@"Good morning, -- -- in Paris"], "too old to show: %s", label(first).text.UTF8String);
    spin(.35);
    CHECK([label(first).text isEqual:@"Good morning, -- -- in Paris"], "no second request in the same ten minutes");
    gHour = 20; spin(.5);
    CHECK([label(first).text isEqual:@"☁️ Good evening, 0° Partly cloudy in Paris"] && [label(second).text isEqual:@"0°"], "new weather by itself: %s", label(first).text.UTF8String);
    for (NSString *bad in @[ @"", @"<html>", @"{\"error\":true}", @"{\"current\":{\"temperature_2m\":null,\"weather_code\":null,\"is_day\":null}}", @"none" ]) {
        answer([bad isEqual:@"none"] ? nil : bad);
        gHour = gHour == 20 ? 21 : 20; spin(.5);
        CHECK([label(first).text isEqual:@"☁️ Good evening, 0° Partly cloudy in Paris"], "kept after a bad answer: %s", bad.UTF8String);
    }
    answer(@"{\"current\":{\"temperature_2m\":71.6,\"weather_code\":95,\"is_day\":1}}");
    gHour = 10; spin(.5);
    CHECK([label(first).text isEqual:@"⛈️ Good morning, 72° Thunderstorm in Paris"], "and new weather again: %s", label(first).text.UTF8String);

    // Weather Cyanide just got shows at once.
    NSMutableDictionary *now = [weather mutableCopy];
    now[@"date"] = [NSDate dateWithTimeIntervalSinceNow:0];
    CHECK(atria_apply_in_session(s, now) && [label(first).text hasSuffix:@"0° Clear in Paris"], "Cyanide's own, in Fahrenheit: %s", label(first).text.UTF8String);
    // Requests on their way when it is removed.
    for (int i = 0; i < 40; i++) @autoreleasepool { gHour = i % 24; atria_apply_in_session(s, weather); gHour = (i + 1) % 24; spin(.11); }
    CHECK(atria_stop_in_session() && [snapshot() isEqual:before], "all as before");
    spin(.6);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        test_settings();
        method_setImplementation(class_getClassMethod(NSDate.class, @selector(date)), (IMP)fake_date);
        test_home();
        gFile = @(argv[1]);
        test_weather();
    }
    puts(gFailures ? "FAILED" : "ALL PASSED");
    return gFailures != 0;
}
