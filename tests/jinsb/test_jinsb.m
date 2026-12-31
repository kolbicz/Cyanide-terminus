// Runs Cyanide/tweaks/jinsb.m on the Mac against stand-ins for SpringBoard's
// status bar.  Run ./run.sh
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <sys/resource.h>
#import "../../Cyanide/tweaks/jinsb.h"

static int gFailures;
#define CHECK(ok, ...) do { if (!(ok)) { gFailures++; printf("FAIL: "); } else printf("ok:   "); printf(__VA_ARGS__); puts(""); } while (0)

#pragma mark - In-process RemoteCall

static uint64_t gTrips;   // to SpringBoard and back; on iOS 27 a write has 80 bytes (3 trips), a read 16, a call on the main thread about 23 trips
bool r_last_call_ok(void) { return true; }
bool r_last_main_ok(void) { return true; }
uint64_t r_sel(const char *n) { char *c = strdup(n); uint64_t s = (uint64_t)(void *)sel_registerName(c); free(c); return s; }   // a new name is on the heap, as in SpringBoard
uint64_t r_class(const char *n) { return (uint64_t)(__bridge void *)objc_getClass(n); }
uint64_t r_alloc_str(const char *s) { gTrips += 3 * (strlen(s) / 80 + 1) + 1; return (uint64_t)strdup(s); }
void r_free(uint64_t p) { free((void *)p); }
bool remote_write(uint64_t d, const void *s, uint64_t n) { gTrips += 3 * (n / 80 + 1); memcpy((void *)d, s, n); return true; }
bool remote_read(uint64_t s, void *d, uint64_t n) { gTrips += n / 16 + 1; memcpy(d, (void *)s, n); return true; }
uint64_t r_dlsym_call(int t, const char *f, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t g, uint64_t h, uint64_t i)
{ gTrips++; return ((uint64_t (*)(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t))dlsym(RTLD_DEFAULT, f))(a, b, c, d, e); }
uint64_t r_msg2_main(uint64_t o, const char *s, uint64_t a, uint64_t b, uint64_t c, uint64_t d)
{ gTrips += 23; return o ? ((uint64_t (*)(uint64_t, SEL, uint64_t, uint64_t, uint64_t, uint64_t))objc_msgSend)(o, sel_registerName(s), a, b, c, d) : 0; }
uint64_t r_msg2(uint64_t o, const char *s, uint64_t a, uint64_t b, uint64_t c, uint64_t d) { uint64_t v = r_msg2_main(o, s, a, b, c, d); gTrips -= 22; return v; }
bool r_is_objc_ptr(uint64_t p) { return p > 0x10000; }
uint64_t r_msg2_main_retained(uint64_t o, const char *s) { uint64_t v = r_msg2_main(o, s, 0, 0, 0, 0); if (v) CFRetain((void *)v); return v; }
void r_release(uint64_t o) { CFRelease((void *)o); }
uint64_t r_nsstr_retained(const char *s) { gTrips += 3 * (strlen(s) / 80 + 1) + 3; return (uint64_t)CFBridgingRetain([[NSString alloc] initWithUTF8String:s]); }
bool remote_read_string(uint64_t s, char *out, size_t n) { gTrips += strlen((char *)s) / 16 + 2; return strlcpy(out, (char *)s, n) < n; }
static NSMutableString *gLog;
void log_user(const char *fmt, ...) { va_list ap; va_start(ap, fmt); char *s = NULL; vasprintf(&s, fmt, ap); va_end(ap); [gLog appendString:@(s)]; free(s); }

#pragma mark - SpringBoard stand-ins

@interface Entry : NSObject @property (getter=isEnabled) BOOL enabled; @property NSInteger displayValue, capacity, state; @end
@implementation Entry @end
@interface BarData : NSObject @property Entry *wifiEntry, *cellularEntry, *airplaneModeEntry, *mainBatteryEntry; @end
@implementation BarData @end
@interface STUIStatusBar : UIView @property UIView *foregroundView; @property BarData *currentData; @end
@interface Window : UIView @end
@implementation Window - (UIScreen *)screen { return UIScreen.mainScreen; } - (id)windowScene { return nil; } @end
static UIView *gBarWindow;
@implementation STUIStatusBar - (UIWindow *)window { return (UIWindow *)gBarWindow; } @end
@interface STUIStatusBarStringView : UILabel @end
@implementation STUIStatusBarStringView @end
@interface STUIStatusBarSignalView : UIView @property UIColor *activeColor; @end
@implementation STUIStatusBarSignalView @end
@interface STUIStatusBarCellularSignalView : STUIStatusBarSignalView @end
@implementation STUIStatusBarCellularSignalView @end
@interface STUIStatusBarWifiSignalView : STUIStatusBarSignalView @end
@implementation STUIStatusBarWifiSignalView @end
@interface _STUIStatusBarBatteryView : UIView @end
@implementation _STUIStatusBarBatteryView @end
@interface STUIStatusBarStaticBatteryView : UIView @end
@implementation STUIStatusBarStaticBatteryView @end
@interface STUIStatusBarIndicatorAirplaneModeItem : NSObject @end
@implementation STUIStatusBarIndicatorAirplaneModeItem - (id)imageForUpdate:(id)u { return nil; } @end

typedef struct { float a, b; } Floats;
typedef struct { int8_t small; double big; } Mixed;
static int gAlive;
@interface Probe : UIView
@property float opacity2; @property int8_t tiny; @property uint8_t flag; @property NSString *words; @property id thing; @property CGAffineTransform turn;
@property Floats floats; @property NSRange range; @property Mixed mixed;
@end
@implementation Probe
- (instancetype)init { if ((self = [super init])) gAlive++; return self; }
- (void)dealloc { gAlive--; }
- (NSString *)a:(NSInteger)a b:(double)b c:(id)c d:(BOOL)d e:(SEL)e f:(Class)f { return [NSString stringWithFormat:@"%ld %g %@ %d %@ %@", (long)a, b, c, d, NSStringFromSelector(e), f]; }
- (double)sum:(double)a :(double)b :(double)c :(double)d :(double)e :(double)f :(double)g :(double)h :(double)i { return a + b + c + d + e + f + g + h + i; }
- (id)sbh_make_it:(id)x with:(id)y { return [NSString stringWithFormat:@"%@+%@", x, y]; }
- (Probe *)copyOfMine { return self; }
- (const char *)cWord:(const char *)c { return strcmp(c, "h\xc3\xa9") ? "no" : "yes"; }
- (NSUInteger)far { return NSUIntegerMax; }
- (int)minus { return -5; }
@end

static NSArray *gWindows;
static NSArray *windows(id self, SEL _cmd, BOOL a, BOOL b) { return gWindows; }
static void spin(double seconds) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }
static bool run(NSString *script, NSDictionary *values) { gLog = [NSMutableString string]; bool ok; @autoreleasepool { ok = jinsb_apply_in_session(script, values); } return ok; }

static STUIStatusBar *makeBar(void)
{
    STUIStatusBar *bar = [[STUIStatusBar alloc] initWithFrame:CGRectMake(0, 0, 400, 54)];
    bar.foregroundView = [[UIView alloc] initWithFrame:bar.bounds];
    [bar addSubview:bar.foregroundView];
    STUIStatusBarStringView *time = [[STUIStatusBarStringView alloc] initWithFrame:CGRectMake(40, 20, 50, 18)]; time.textColor = UIColor.redColor;
    STUIStatusBarCellularSignalView *cell = [[STUIStatusBarCellularSignalView alloc] initWithFrame:CGRectMake(300, 22, 18, 12)]; cell.activeColor = UIColor.greenColor;
    STUIStatusBarWifiSignalView *wifi = [[STUIStatusBarWifiSignalView alloc] initWithFrame:CGRectMake(322, 22, 17, 12)]; wifi.activeColor = UIColor.greenColor;
    STUIStatusBarStaticBatteryView *battery = [[STUIStatusBarStaticBatteryView alloc] initWithFrame:CGRectMake(345, 22, 27, 13)];
    for (UIView *v in @[ time, cell, wifi, battery ]) [bar.foregroundView addSubview:v];
    BarData *d = [BarData new]; d.wifiEntry = [Entry new]; d.cellularEntry = [Entry new]; d.airplaneModeEntry = [Entry new]; d.mainBatteryEntry = [Entry new];
    d.wifiEntry.enabled = d.cellularEntry.enabled = YES; d.wifiEntry.displayValue = 3; d.cellularEntry.displayValue = 2; d.mainBatteryEntry.capacity = 87;
    bar.currentData = d;
    return bar;
}

static NSString *package(NSString *script, NSArray *prefs)
{
    NSData *d = [NSJSONSerialization dataWithJSONObject:@{ @"id": @"test.it", @"name": @"Test", @"script": script, @"prefs": prefs } options:0 error:nil];
    return jinsb_script_from_package(d, nil, NULL);
}
// Runs one expression and says what log() made of it.
static NSString *eval(NSString *code)
{
    jinsb_stop_in_session();
    bool ok = run([@"// @jinsb\nconst p = views('Probe')[0]; log(" stringByAppendingFormat:@"%@);", code], nil);
    NSString *line = [gLog componentsSeparatedByString:@"\n"].firstObject;
    return ok || [line hasPrefix:@"[JS ERROR]"] ? [line hasPrefix:@"[JS] "] ? [line substringFromIndex:5] : line : @"(did not run)";
}
#define SAYS(code, want) do { NSString *got = eval(code); CHECK([got isEqualToString:want], "%s -> %s", [code UTF8String], got.UTF8String); } while (0)

static void testValues(void)
{
    Probe *p = [[Probe alloc] initWithFrame:CGRectMake(1, 2, 3, 4)]; p.tag = 77; p.words = @"hé"; p.alpha = 0.25; p.flag = 200; p.tiny = -3; p.opacity2 = 0.5;
    UIView *root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 100, 100)]; [root addSubview:p]; [p addSubview:[UILabel new]];
    p.turn = CGAffineTransformMake(1, 2, 3, 4, 5, 6); p.floats = (Floats){ 1.5, 2.5 }; p.range = NSMakeRange(7, 8); p.mixed = (Mixed){ -1, 2.25 };
    gWindows = @[ root ];
    SAYS(@"p.tag()", @"77"); SAYS(@"p.frame()", @"[1,2,3,4]"); SAYS(@"p.words()", @"hé"); SAYS(@"p.alpha()", @"0.25"); SAYS(@"p.center()", @"[2.5,4]");
    SAYS(@"[p.tiny(), p.flag(), p.opacity2(), p.minus(), p.isHidden()]", @"[-3,200,0.5,-5,false]"); SAYS(@"p.far() > 1e19", @"true");
    SAYS(@"(p.setFrame_([5, 6, 7, 8]), p.frame())", @"[5,6,7,8]"); SAYS(@"(p.setOpacity2_(0.75), p.opacity2())", @"0.75"); SAYS(@"(p.setHidden_(true), p.isHidden())", @"true");
    SAYS(@"p.convertRect_toView_([1, 1, 2, 2], p.superview())", @"[6,7,2,2]");
    SAYS(@"p.subviews()[0] === p.subviews()[0] && p.subviews()[0].superview() === p", @"true"); SAYS(@"p.subviews().length + ' ' + p.subviews()[0].class().description()", @"1 UILabel");
    SAYS(@"p.turn()", @"[1,2,3,4,5,6]"); SAYS(@"(p.setTurn_([6, 5, 4, 3, 2, 1]), p.turn())", @"[6,5,4,3,2,1]"); SAYS(@"[p.floats(), p.range(), p.mixed()]", @"[[1.5,2.5],[7,8],[-1,2.25]]");
    SAYS(@"(p.setFloats_([3.5, 4.5]), p.setRange_([1, 2]), p.setMixed_([-2, 9]), [p.floats(), p.range(), p.mixed()])", @"[[3.5,4.5],[1,2],[-2,9]]");
    SAYS(@"p.a_b_c_d_e_f_(-4, 1.5, 'x', true, 'setAlpha:', 'UIView')", @"-4 1.5 x 1 setAlpha: UIView"); SAYS(@"p.sum_________(1, 2, 3, 4, 5, 6, 7, 8, 9)", @"45");
    SAYS(@"p.call('sum:::::::::', 1, 2, 3, 4, 5, 6, 7, 8, 9)", @"45");
    SAYS(@"p.sbh_make_it_with_('a', 'b')", @"a+b"); SAYS(@"p.cWord_('hé')", @"yes"); SAYS(@"p.copyOfMine() === p", @"true");
    SAYS(@"(p.setThing_([1, 'z', p, null, { k: p }]), [p.thing()[2] === p, p.thing()[3], p.thing()[4].k === p, p.thing()[0]])", @"[true,null,true,1]");
    SAYS(@"(p.setThing_('87'), p.thing())", @"87"); SAYS(@"(p.setThing_(true), p.thing())", @"true"); SAYS(@"(p.setThing_(null), p.thing())", @"null"); SAYS(@"(p.setThing_(cls('UIView')), p.thing() === cls('UIView'))", @"true");
    SAYS(@"(p.setValue_forKey_(5, 'tag'), p.valueForKey_('tag'))", @"5"); SAYS(@"(p.layer().setValue_forKeyPath_(9, 'transform.translation.x'), p.layer().valueForKeyPath_('transform.translation.x'))", @"9");
    SAYS(@"p.valueForKeyPath_('superview.tag')", @"0");
    SAYS(@"cls('Nope')", @"null"); SAYS(@"cls('UIColor').whiteColor().isEqual_(cls('UIColor').colorWithWhite_alpha_(1, 1))", @"true"); SAYS(@"String(p.superview().class())", @"UIView");
    SAYS(@"cls('NSString').alloc().initWithString_('abc')", @"abc"); SAYS(@"cls('NSNumber').numberWithInt_(3)", @"3"); SAYS(@"cls('NSMutableArray').alloc().init()", @"[]"); SAYS(@"cls('UIFont').systemFontOfSize_weight_(12, 0.4).pointSize()", @"12");
    SAYS(@"[String(cls('_UILabelLayer')), cls('_UILabelLayer') === cls('_UILabelLayer'), cls('UILabel').layerClass() === cls('_UILabelLayer')]", @"[\"_UILabelLayer\",true,true]");
    SAYS(@"[cls('UILabel').new().layer().isKindOfClass_('_UILabelLayer'), p.layer().isKindOfClass_(cls('_UILabelLayer'))]", @"[true,false]");
    SAYS(@"/^Path 0x.*moveto/s.test(cls('UIBezierPath').bezierPathWithRect_([0, 0, 1, 1]).CGPath()) && /^<CGColor/.test(cls('UIColor').redColor().CGColor())", @"true");
    // What would end SpringBoard has to end in a JavaScript error.
    SAYS(@"p.nothing()", @"[JS ERROR] TypeError: no method nothing (line 2)"); SAYS(@"p.setAlpha_()", @"[JS ERROR] TypeError: no method setAlpha_ (line 2)");
    SAYS(@"p.valueForKey_('nothing')", @"[JS ERROR] TypeError: no value for key \"nothing\" (line 2)"); SAYS(@"p.setFrame_([0, 0, NaN, 1])", @"[JS ERROR] TypeError: not a number: NaN (line 2)");
    SAYS(@"p.setAlpha_('x')", @"[JS ERROR] TypeError: not a number: x (line 2)"); SAYS(@"p.setThing_(() => 1)", @"[JS ERROR] TypeError: a function cannot be given to a method (line 2)");
    SAYS(@"[device.model.length > 0, device.duo, device.scale > 0, device.width > 0]", @"[true,false,true,true]");
    CHECK(!run(@"// @jinsb\nlet a = ;", nil) && [gLog containsString:@"SyntaxError"] && [gLog containsString:@"(line 2)"] && !jinsb_is_running(), "a script with a mistake doesn't stay: %s", gLog.UTF8String);
    gWindows = @[];
}

static void testLife(void)
{
    STUIStatusBar *bar = makeBar(); gWindows = @[ bar ];
    NSString *script = package(@"let n = 0; const b = views('STUIStatusBar')[0]; const show = () => b.setAccessibilityLabel_([n, pref('size'), pref('on'), pref('mode'), pref('none')].join(' '));\n"
        "show(); const stop = every(0.05, () => { n++; if (n === 3) stop(); show(); }); onPrefs(show); onSwitch(on => { b.setAccessibilityHint_(on ? 'on' : 'off'); });\n"
        "after(0.1, () => { throw new Error('oops'); }); whenGone(b, 'setTag:', 9);\n"
        "log(hook('STUIStatusBar', 'layoutSubviews', (self, orig) => { orig(); self.setTag_(self.tag() + 1); }), hook('STUIStatusBarIndicatorAirplaneModeItem', 'imageForUpdate:', () => null), hook('Nope', 'x', () => 0));",
        @[ @{ @"key": @"size", @"title": @"Size | big", @"kind": @"slider", @"default": @5, @"min": @-40, @"max": @40, @"step": @1 }, @{ @"key": @"on", @"title": @"On", @"kind": @"switch", @"default": @YES },
           @{ @"key": @"mode", @"title": @"Mode", @"kind": @"choice", @"default": @"A/B", @"options": @[ @"A/B", @"C" ] }, @{ @"title": @"Hello", @"kind": @"note" } ]);
    CHECK([script containsString:@"// @param: slider | size | Size   big | 5 | -40-40 | 1\n"] && [script containsString:@"// @param: choice | mode | Mode | A/B | [\"A\\/B\",\"C\"]\n"] &&
          [script containsString:@"// @param: switch | on | On | true\n"] && [script containsString:@"// @param: note | note3 | Hello | \n"], "settings become @param lines");
    CHECK(jinsb_is_script(script) && !jinsb_is_script(@"log(1)") && !jinsb_is_script(nil), "a stored script is recognized");
    CHECK(run(script, nil) && jinsb_is_running(), "it starts");
    CHECK([gLog containsString:@"[JS] true false false\n"] && [gLog containsString:@"imageForUpdate:: skipped"] && [gLog containsString:@"no such class"], "hooks say what they can do: %s", gLog.UTF8String);
    CHECK([bar.accessibilityLabel isEqualToString:@"0 5 true A/B "], "defaults: %s", bar.accessibilityLabel.UTF8String);
    spin(1.3);
    CHECK([bar.accessibilityLabel hasPrefix:@"3 "], "every() runs until it is stopped: %s", bar.accessibilityLabel.UTF8String);
    CHECK(bar.tag >= 2 && bar.tag <= 4, "a followed method ran %ld times in 1.3 s", (long)bar.tag);
    CHECK(run(script, @{ @"size": @"7.00", @"on": @"false", @"mode": @"C" }) && [bar.accessibilityLabel isEqualToString:@"3 7 false C "], "new settings reach the running script: %s", bar.accessibilityLabel.UTF8String);
    CHECK([gLog containsString:@"after: Error: oops (line 8)"] && !bar.accessibilityHint, "a script's error is logged with its line: %s", gLog.UTF8String);
    CHECK(run(package(@"log('two')", @[]), nil) && [bar.accessibilityHint isEqualToString:@"off"] && bar.tag == 9, "another script takes over; the first one cleans up");
    spin(0.7);
    CHECK(bar.tag == 9, "nothing of the first one is left running");
    CHECK(jinsb_stop_in_session() && !jinsb_is_running() && jinsb_stop_in_session(), "it stops");
    gWindows = @[];
}

static void testMemory(void)
{
    __weak UIView *seen;
    @autoreleasepool { gWindows = @[ makeBar() ]; seen = gWindows[0]; }
    const int before = gAlive;
    @autoreleasepool {
        CHECK(run(@"// @jinsb\nconst P = cls('Probe'); for (let i = 0; i < 500; i++) { const p = P.alloc().init(); p.setTag_(i); P.new().setThing_('x'); }", nil), "a thousand views are made");
        jinsb_stop_in_session();
    }
    for (int i = 0; i < 20 && gAlive > before; i++) spin(0.05);
    CHECK(gAlive == before, "and none is left (%d)", gAlive - before);
    UIView *box = [UIView new]; gWindows = @[ box ]; box.tag = 5;
    CHECK(run(@"// @jinsb\nconst b = views('UIView').find(v => v.tag() === 5); every(0.02, () => { for (const l of b.layer().sublayers() || []) l.removeFromSuperlayer(); for (const v of b.subviews()) v.removeFromSuperview();"
              " b.addSubview_(cls('UILabel').alloc().initWithFrame_([0, 0, 9, 9])); b.setHidden_(!b.isHidden()); });", nil), "a script takes out its views' layers");
    spin(1); [CATransaction flush]; spin(0.2);
    CHECK(box.subviews.count == 1, "and the views went with them (%lu left)", (unsigned long)box.subviews.count);
    jinsb_stop_in_session();
    @autoreleasepool { gWindows = @[]; }
    CHECK(!seen, "the status bar went as well");
}

static void testRepo(void)
{
    NSString *hash = [@"" stringByPaddingToLength:64 withString:@"ab" startingAtIndex:0];
    NSArray *tweaks = jinsb_tweaks_from_packages(@[ @{ @"id": @"a.b", @"name": @"A", @"version": @"1.0", @"only": @"bar", @"file": @"packages/a b.json", @"sha256": hash.uppercaseString },
        @{ @"id": @"c", @"name": @"C", @"file": @"c.json" }, @"junk", @{ @"id": @"d", @"name": @"D", @"file": @7, @"sha256": hash } ], @"https://example.com/x/repo.json");
    CHECK(tweaks.count == 2 && [tweaks[0][@"scriptURL"] isEqualToString:@"https://example.com/x/packages/a%20b.json"] && [tweaks[0][@"sha256"] isEqualToString:hash], "packages: %s", [tweaks.firstObject[@"scriptURL"] UTF8String]);
    NSString *error = nil;
    CHECK(!jinsb_script_from_package([NSData dataWithBytes:"{}" length:2], tweaks[0], &error) && [error containsString:@"checksum"], "a changed package is refused: %s", error.UTF8String);
    CHECK(!jinsb_script_from_package([NSData dataWithBytes:"{}" length:2], nil, &error) && [error containsString:@"isn't a jinsb package"], "other JSON is refused");
    CHECK(!jinsb_wrong_device_reason(@"bar") && jinsb_wrong_device_reason(@"duo") && !jinsb_wrong_device_reason(@""), "device kinds");
}

// A home screen's worth of views must not make it slow.
static double seconds(const struct rusage *a, const struct rusage *b)
{
    return (b->ru_utime.tv_sec - a->ru_utime.tv_sec) + (b->ru_utime.tv_usec - a->ru_utime.tv_usec) / 1e6;
}
static void testCost(void)
{
    UIView *root = [UIView new], *at = root;
    @autoreleasepool { for (int i = 0; i < 2000; i++) { UIView *v = i % 3 ? [UIView new] : [Probe new]; [at addSubview:v]; at = i % 25 == 24 ? root : i % 5 == 0 ? v : at; } }
    gWindows = @[ root ];
    struct rusage a, b; getrusage(RUSAGE_SELF, &a);
    run(@"// @jinsb\nlet n = 0, c; hook('Probe', 'layoutSubviews', v => { n++; }); for (let i = 0; i < 10; i++) c = views('UIView').length; log(c, 'views'); onSwitch(() => log(n));", nil);
    getrusage(RUSAGE_SELF, &b);
    // Processor time: other programs don't change it, as they do the time on the clock.
    const double search = seconds(&a, &b) / 10 * 1000;
    CHECK([gLog containsString:@"2001 views"] && search < 60, "searching 2000 views takes %.0f ms: %s", search, gLog.UTF8String);
    getrusage(RUSAGE_SELF, &a); spin(4); getrusage(RUSAGE_SELF, &b);
    const double load = seconds(&a, &b) / 4 * 100;
    CHECK(load < 5, "following 667 views takes %.1f%% of a core", load);
    jinsb_stop_in_session(); gWindows = @[];
}

// Any real package: starts, draws into a status bar, reacts, and puts everything back.
static void testPackage(NSString *path, NSString *picture)
{
    NSString *error = nil, *script = jinsb_script_from_package([NSData dataWithContentsOfFile:path], nil, &error);
    CHECK(script, "%s is a package %s", path.lastPathComponent.UTF8String, error.UTF8String ?: "");
    STUIStatusBar *bar = makeBar(); gWindows = @[ bar ]; gBarWindow = [Window new]; NSArray *glyphs = [bar.foregroundView.subviews subarrayWithRange:NSMakeRange(1, 3)];
    gTrips = 0;
    CHECK(run(script, nil), "it starts: %s", gLog.UTF8String);
    CHECK(gTrips < 2000, "with %llu trips to SpringBoard", gTrips);
    spin(2.5); 
    UIView *duo = bar.foregroundView.subviews.lastObject; UILabel *percent = nil;
    for (UIView *v in duo.subviews) if ([v isKindOfClass:UILabel.class]) percent = (UILabel *)v;
    CHECK(duo.tag == 0x44554F && !duo.hidden && duo.layer.sublayers.count > 5, "DuoBar draws: %s", duo.description.UTF8String);
    int drawn = 0; for (CAShapeLayer *l in duo.layer.sublayers) if ([l isKindOfClass:CAShapeLayer.class] && l.path && (l.fillColor || l.strokeColor) && CGRectIntersectsRect(CGPathGetBoundingBox(l.path), duo.bounds)) drawn++;
    CHECK(drawn >= 10, "%d shapes have a path inside it and a color", drawn);
    if (getenv("SHOW")) for (CAShapeLayer *l in duo.layer.sublayers) if ([l isKindOfClass:CAShapeLayer.class]) printf("%s fill %s stroke %s w %g\n", NSStringFromCGRect(CGPathGetBoundingBox(l.path)).UTF8String, [CFBridgingRelease(CFCopyDescription(l.fillColor)) UTF8String], [CFBridgingRelease(CFCopyDescription(l.strokeColor)) UTF8String], l.lineWidth);
    CHECK([percent.text isEqualToString:@"87"] && [percent.textColor isEqual:UIColor.greenColor], "it shows %s", percent.text.UTF8String);
    CHECK(([[glyphs valueForKey:@"hidden"] isEqual:@[ @YES, @YES, @YES ]]) && !bar.foregroundView.subviews[0].hidden, "it replaces the three symbols, not the time");
    bar.currentData.mainBatteryEntry.capacity = 42; spin(0.8);
    percent = nil; for (UIView *v in duo.subviews) if ([v isKindOfClass:UILabel.class]) percent = (UILabel *)v;
    CHECK([percent.text isEqualToString:@"42"], "it follows the battery: %s", percent.text.UTF8String);
    const CGFloat x = duo.center.x, w = duo.frame.size.width;
    run(script, @{ @"offsetX": @"-20.00", @"scale": @"150.00", @"showPercent": @"false", @"colorMode": @"White" });
    percent = nil; for (UIView *v in duo.subviews) if ([v isKindOfClass:UILabel.class]) percent = (UILabel *)v;
    CHECK(duo.center.x < x - 15 && duo.frame.size.width > w + 5 && !percent, "it takes new settings (%g -> %g, %g -> %g)", x, duo.center.x, w, duo.frame.size.width);
    if (picture) { UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(duo.bounds.size.width * 8, duo.bounds.size.height * 8)];
    [[r PNGDataWithActions:^(UIGraphicsImageRendererContext *c) { [UIColor.darkGrayColor setFill]; [c fillRect:CGRectMake(0, 0, 999, 999)]; CGContextScaleCTM(c.CGContext, 8, 8); [duo.layer renderInContext:c.CGContext]; }] writeToFile:picture atomically:YES]; }
    struct rusage a, b; getrusage(RUSAGE_SELF, &a); spin(3); getrusage(RUSAGE_SELF, &b);
    printf("      CPU while it runs: %.1f%%\n", ((b.ru_utime.tv_sec - a.ru_utime.tv_sec) + (b.ru_utime.tv_usec - a.ru_utime.tv_usec) / 1e6) / 3 * 100);
    CHECK(jinsb_stop_in_session() && ([[glyphs valueForKey:@"hidden"] isEqual:@[ @NO, @NO, @NO ]]) && duo.hidden, "stopping brings the symbols back");
}

void repotweaks_param_add_details(NSMutableDictionary *param, NSArray<NSString *> *parts);
NSString *repotweaks_param_slider_text(NSDictionary *param, float value);
static NSDictionary *details(NSString *type, NSString *rest)
{
    NSMutableDictionary *param = [@{ @"type": type } mutableCopy];
    repotweaks_param_add_details(param, [[@"|||" stringByAppendingString:rest] componentsSeparatedByString:@"|"]);
    [param removeObjectForKey:@"type"];
    return param;
}
static void testSettingLines(void)
{
    CHECK([details(@"slider", @"1| -40-40 | 0.5") isEqual:(@{ @"min": @(-40), @"max": @40, @"step": @0.5 })], "a range can begin below zero");
    CHECK([details(@"slider", @"1| -40--5 ") isEqual:(@{ @"min": @(-40), @"max": @(-5) })], "and end there");
    CHECK([details(@"number", @"1|0.5-20") isEqual:(@{ @"min": @0.5, @"max": @20 })], "a script of the older kind keeps its range");
    CHECK([details(@"slider", @"1|x") isEqual:@{}] && [details(@"slider", @"1") isEqual:@{}] && [details(@"choice", @"A|[") isEqual:@{}], "nonsense is left out");
    CHECK([details(@"choice", @"A| [\"A\",\"B-C\"]") isEqual:(@{ @"options": @[ @"A", @"B-C" ] })], "a choice has its options");
    CHECK([repotweaks_param_slider_text(details(@"slider", @"1|-40-40|0.5"), -3.3) isEqual:@"-3.50"], "a slider keeps to its step");
    CHECK([repotweaks_param_slider_text(details(@"slider", @"1|0-1"), 0.333) isEqual:@"0.33"], "without one it moves freely");
}

int main(int argc, char **argv) { @autoreleasepool {
    setvbuf(stdout, NULL, _IONBF, 0);
    method_setImplementation(class_getClassMethod(UIWindow.class, sel_registerName("allWindowsIncludingInternalWindows:onlyVisibleWindows:")), (IMP)windows);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"JinsbScriptRunning"];
    testRepo(); testSettingLines(); testValues(); testLife(); testMemory(); testCost();
    if (argc > 1) testPackage(@(argv[1]), argc > 2 ? @(argv[2]) : nil);
    puts(gFailures ? "FAILED" : "ALL PASSED");
    return gFailures != 0;
} }
