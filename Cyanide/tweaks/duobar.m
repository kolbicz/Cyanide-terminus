//
//  duobar.m
//  DuoBar status bar indicator (ported 1:1 from https://github.com/34306/DuoBar).
//
//  Headless CoreGraphics + CoreText + ImageIO renderer + dedicated SpringBoard
//  UIWindow overlay + subclass stock-item suppression + background helper live
//  polling loop (IOKit battery/AC + STUIStatusBar.currentData Wi-Fi/cell/airplane).
//

#import "duobar.h"
#import "remote_objc.h"
#import "../TaskRop/RemoteCall.h"
#import "../kexploit/terminus_backend.h"
#import "../kexploit/terminus_duo_selftest.h"
#import "../terminus/sources/krw/duo_milestone.h"
#import "../LogTextView.h"

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <dlfcn.h>
#import <errno.h>
#import <math.h>
#import <notify.h>
#import <pthread.h>
#import <signal.h>
#import <stdatomic.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/sysctl.h>
#import <sys/time.h>
#import <time.h>

static const uint64_t kDuoBarImageViewTag = 99425;
static const double kDuoBarOverlayWinLevel = 1005.0;

typedef struct {
    double x;
    double y;
    double width;
    double height;
} DuoRect64;

typedef struct {
    double width;
    double height;
} DuoSize64;

typedef struct {
    double r;
    double g;
    double b;
    double a;
} DuoRGBA;

typedef struct {
    CGFloat batteryLevel;
    BOOL charging;
    BOOL lowPowerMode;
    NSInteger wifiState;     // -1 = off, 0..3 = bars
    NSInteger cellularBars;  // -1 = off, 0..4 = bars
    BOOL airplaneMode;
    char cellularBadge[16];  // "5G", "4G", "LTE", "3G", "E", etc. when data is active
} DuoBarLiveStatus;

static void duobar_format_cellular_badge(int64_t typeVal, const char *descStr, char *out, size_t outCap)
{
    if (!out || outCap == 0) return;
    out[0] = '\0';
    // First try parsing Apple's BSDescriptionBuilder "type = 5G" / "type = 4G" / "type = LTE"
    if (descStr && descStr[0]) {
        const char *tp = strstr(descStr, "type = ");
        if (!tp) tp = strstr(descStr, "type=");
        if (tp) {
            tp = strchr(tp, '=');
            if (tp) {
                tp++;
                while (*tp == ' ' || *tp == '\t') tp++;
                char tok[16] = {0};
                size_t k = 0;
                while (tp[k] && k + 1 < sizeof(tok) &&
                       ((tp[k] >= 'A' && tp[k] <= 'Z') || (tp[k] >= 'a' && tp[k] <= 'z') ||
                        (tp[k] >= '0' && tp[k] <= '9') || tp[k] == '+' || tp[k] == '-')) {
                    tok[k] = tp[k];
                    k++;
                }
                tok[k] = '\0';
                bool allDigits = (k > 0);
                for (size_t di = 0; di < k; di++) {
                    if (tok[di] < '0' || tok[di] > '9') { allDigits = false; break; }
                }
                if (k > 0 && !allDigits && strcasecmp(tok, "none") != 0 &&
                    strcasecmp(tok, "unknown") != 0 && strcasecmp(tok, "notSupported") != 0) {
                    if (strcasecmp(tok, "GPRS") == 0) strlcpy(out, "G", outCap);
                    else if (strcasecmp(tok, "EDGE") == 0 || strcasecmp(tok, "Edge") == 0) strlcpy(out, "E", outCap);
                    else if (strncasecmp(tok, "5G", 2) == 0) {
                        if (k == 2) strlcpy(out, "5G", outCap);
                        else if (strcasecmp(tok, "5GE") == 0) strlcpy(out, "5GE", outCap);
                        else strlcpy(out, "5G+", outCap);
                    } else if (strncasecmp(tok, "LTE", 3) == 0) {
                        strlcpy(out, "LTE", outCap);
                    } else if (k <= 5) {
                        strlcpy(out, tok, outCap);
                    }
                    if (out[0]) return;
                }
            }
        }
    }
    const char *mapped = NULL;
    switch (typeVal) {
        case 1:  mapped = "1x";  break;
        case 2:  mapped = "G";   break;
        case 3:  mapped = "E";   break;
        case 4:  mapped = "3G";  break;
        case 5:  mapped = "4G";  break;
        case 6:
        case 7:
        case 8:  mapped = "LTE"; break;
        case 9:  mapped = "5GE"; break;
        case 10: mapped = "5G";  break;
        case 11:
        case 12:
        case 13:
        case 14: mapped = "5G+"; break;
        default: break;
    }
    if (mapped) strlcpy(out, mapped, outCap);
}

#pragma mark - Color Helpers (UIKit-free for Headless Helper Compatibility)

static DuoRGBA duobar_rgba(double r, double g, double b, double a)
{
    DuoRGBA c = { r, g, b, a };
    return c;
}

static DuoRGBA duobar_rgba_from_hex(const char *hexC)
{
    if (!hexC || !hexC[0]) return duobar_rgba(1, 1, 1, 1);
    NSString *s = [[@(hexC) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] uppercaseString];
    if ([s hasPrefix:@"#"]) s = [s substringFromIndex:1];
    if (s.length != 6) return duobar_rgba(1, 1, 1, 1);
    unsigned rgb = 0;
    if (![[NSScanner scannerWithString:s] scanHexInt:&rgb]) return duobar_rgba(1, 1, 1, 1);
    return duobar_rgba(((rgb >> 16) & 0xFF) / 255.0,
                       ((rgb >> 8)  & 0xFF) / 255.0,
                       (rgb         & 0xFF) / 255.0,
                       1.0);
}

static DuoRGBA duobar_sanitize_rgba(DuoRGBA c, bool valid)
{
    if (!valid || !isfinite(c.a) || c.a < 0.25) return duobar_rgba(1, 1, 1, 1);
    return duobar_rgba(fmax(0.0, fmin(1.0, c.r)),
                       fmax(0.0, fmin(1.0, c.g)),
                       fmax(0.0, fmin(1.0, c.b)),
                       1.0);
}

static bool duobar_rgba_is_dark(DuoRGBA c)
{
    double lum = 0.299 * c.r + 0.587 * c.g + 0.114 * c.b;
    return lum < 0.5;
}

static DuoRGBA duobar_battery_rgba(const DuoBarLiveStatus *status, DuoRGBA active)
{
    if (status->charging)     return duobar_rgba(52.0/255.0,  199.0/255.0, 89.0/255.0, 1.0);
    if (status->lowPowerMode) return duobar_rgba(255.0/255.0, 204.0/255.0, 0.0/255.0,  1.0);
    NSInteger pct = (NSInteger)lroundf((float)status->batteryLevel * 100.0f);
    if (pct <= 20)            return duobar_rgba(255.0/255.0, 59.0/255.0,  48.0/255.0, 1.0);
    return active;
}

#pragma mark - IOKit + Local Battery Reader (Safe in Headless Helper & App)

typedef CFTypeRef (*IOPSInfoFn)(void);
typedef CFArrayRef (*IOPSListFn)(CFTypeRef);
typedef CFDictionaryRef (*IOPSDescFn)(CFTypeRef, CFTypeRef);
typedef CFRunLoopSourceRef (*IOPSNotifySourceFn)(void (*)(void *), void *);

static void *duobar_iokit_handle(void)
{
    static void *sIOKit = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sIOKit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_GLOBAL);
    });
    return sIOKit;
}

static bool duobar_read_iokit_battery(CGFloat *outLevel, BOOL *outCharging)
{
    static IOPSInfoFn sCopyInfo = NULL;
    static IOPSListFn sCopyList = NULL;
    static IOPSDescFn sGetDesc  = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = duobar_iokit_handle();
        if (h) {
            sCopyInfo = (IOPSInfoFn)dlsym(h, "IOPSCopyPowerSourcesInfo");
            sCopyList = (IOPSListFn)dlsym(h, "IOPSCopyPowerSourcesList");
            sGetDesc  = (IOPSDescFn)dlsym(h, "IOPSGetPowerSourceDescription");
        }
    });
    if (!sCopyInfo || !sCopyList || !sGetDesc) return false;

    CFTypeRef blob = sCopyInfo();
    if (!blob) return false;
    bool got = false;
    CFArrayRef list = sCopyList(blob);
    if (list) {
        CFIndex count = CFArrayGetCount(list);
        for (int pass = 0; pass < 2 && !got; pass++) {
            for (CFIndex i = 0; i < count; i++) {
                CFDictionaryRef d = sGetDesc(blob, CFArrayGetValueAtIndex(list, i));
                if (!d) continue;
                CFStringRef ptype = (CFStringRef)CFDictionaryGetValue(d, CFSTR("Type"));
                if (pass == 0 && ptype && CFGetTypeID(ptype) == CFStringGetTypeID() &&
                    !CFEqual(ptype, CFSTR("InternalBattery"))) {
                    continue;
                }
                int cur = 100, mx = 100;
                CFNumberRef c = (CFNumberRef)CFDictionaryGetValue(d, CFSTR("Current Capacity"));
                CFNumberRef m = (CFNumberRef)CFDictionaryGetValue(d, CFSTR("Max Capacity"));
                if (c && CFGetTypeID(c) == CFNumberGetTypeID()) CFNumberGetValue(c, kCFNumberIntType, &cur);
                if (m && CFGetTypeID(m) == CFNumberGetTypeID()) CFNumberGetValue(m, kCFNumberIntType, &mx);
                if (mx > 0 && outLevel) *outLevel = (CGFloat)cur / (CGFloat)mx;

                CFBooleanRef chg = (CFBooleanRef)CFDictionaryGetValue(d, CFSTR("Is Charging"));
                CFStringRef pss = (CFStringRef)CFDictionaryGetValue(d, CFSTR("Power Source State"));
                BOOL onAC = (pss && CFGetTypeID(pss) == CFStringGetTypeID() &&
                             CFEqual(pss, CFSTR("AC Power")));
                BOOL isChg = (chg && CFGetTypeID(chg) == CFBooleanGetTypeID() &&
                              CFBooleanGetValue(chg));
                if (outCharging) *outCharging = (onAC || isChg);
                got = true;
                break;
            }
        }
        CFRelease(list);
    }
    CFRelease(blob);
    return got;
}

static bool duobar_read_notify_lpm(BOOL *outLPM)
{
    static int sTok = NOTIFY_TOKEN_INVALID;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        int tok = NOTIFY_TOKEN_INVALID;
        if (notify_register_check("com.apple.system.lowpowermode", &tok) == NOTIFY_STATUS_OK) {
            sTok = tok;
        }
    });
    if (sTok == NOTIFY_TOKEN_INVALID) return false;
    uint64_t val = 0;
    if (notify_get_state(sTok, &val) != NOTIFY_STATUS_OK) return false;
    if (outLPM) *outLPM = (val != 0);
    return true;
}

static DuoBarLiveStatus duobar_local_battery_status(void)
{
    BOOL notifyLPM = NO;
    BOOL haveNotifyLPM = duobar_read_notify_lpm(&notifyLPM);
    BOOL sysLPM = NSProcessInfo.processInfo.lowPowerModeEnabled;
    __block DuoBarLiveStatus st = {
        .batteryLevel = 1.0f,
        .charging = NO,
        .lowPowerMode = haveNotifyLPM ? notifyLPM : sysLPM,
        .wifiState = 3,
        .cellularBars = 4,
        .airplaneMode = NO,
    };
    CGFloat ioLvl = 1.0f;
    BOOL ioChg = NO;
    if (duobar_read_iokit_battery(&ioLvl, &ioChg)) {
        st.batteryLevel = ioLvl;
        st.charging = ioChg;
        return st;
    }
    if (terminus_backend_is_helper_process()) {
        return st;
    }
    void (^readLocal)(void) = ^{
        UIDevice *dev = UIDevice.currentDevice;
        BOOL prev = dev.batteryMonitoringEnabled;
        if (!prev) dev.batteryMonitoringEnabled = YES;
        float lvl = dev.batteryLevel;
        UIDeviceBatteryState bstate = dev.batteryState;
        if (!prev) dev.batteryMonitoringEnabled = NO;
        if (lvl >= 0.0f && lvl <= 1.0f) st.batteryLevel = lvl;
        st.charging = (bstate == UIDeviceBatteryStateCharging || bstate == UIDeviceBatteryStateFull);
    };
    if (NSThread.isMainThread) readLocal();
    else dispatch_sync(dispatch_get_main_queue(), readLocal);
    return st;
}

#pragma mark - Exact 1:1 436-Unit DuoBar Headless CoreGraphics + CoreText Renderer

static inline CGFloat duobar_deg(CGFloat d) { return d * (CGFloat)M_PI / 180.0f; }

static void duobar_cg_stroke_arc(CGContextRef ctx, CGFloat cx, CGFloat cy, CGFloat r,
                                 CGFloat a0Deg, CGFloat a1Deg, CGFloat lineW, DuoRGBA col)
{
    CGContextSaveGState(ctx);
    CGContextSetRGBStrokeColor(ctx, col.r, col.g, col.b, col.a);
    CGContextSetLineWidth(ctx, lineW);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextBeginPath(ctx);
    // In a Y-flipped (top-down) CTM, clockwise=0 sweeps in increasing angle (same as UIBezierPath clockwise:YES).
    CGContextAddArc(ctx, cx, cy, r, duobar_deg(a0Deg), duobar_deg(a1Deg), 0);
    CGContextStrokePath(ctx);
    CGContextRestoreGState(ctx);
}

static NSData *duobar_render_png(const DuoBarLiveStatus *status,
                                 DuoBarConfig cfg,
                                 DuoRGBA tint,
                                 double sizePt,
                                 double scale)
{
    if (sizePt < 12.0) sizePt = 12.0;
    if (sizePt > 80.0) sizePt = 80.0;
    if (scale < 2.0 || scale > 4.0) scale = 3.0;

    int pxW = (int)llround(sizePt * scale);
    int pxH = (int)llround(sizePt * scale);
    if (pxW < 24) pxW = 24;
    if (pxH < 24) pxH = 24;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)pxW, (size_t)pxH, 8, (size_t)pxW * 4,
                                             cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        return nil;
    }

    // Flip CTM to UIKit top-down coordinates in points
    CGContextTranslateCTM(ctx, 0.0, (CGFloat)pxH);
    CGContextScaleCTM(ctx, (CGFloat)scale, -(CGFloat)scale);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    CGFloat w = (CGFloat)sizePt, h = (CGFloat)sizePt;
    CGFloat s = MIN(w, h) / 436.0f;
    #define X(v) (w/2.0f + ((CGFloat)(v) - 237.0f) * s)
    #define Y(v) (h/2.0f + ((CGFloat)(v) - 211.0f) * s)

    DuoRGBA active = duobar_sanitize_rgba(tint, true);
    bool dark = duobar_rgba_is_dark(active);
    DuoRGBA inactive = dark ? duobar_rgba(0, 0, 0, 0x38 / 255.0)
                            : duobar_rgba(1, 1, 1, 0x55 / 255.0);

    CGFloat cx = X(237), cy = Y(211), r = 163.0f * s;
    CGFloat start = 151.5f, sweep = 237.0f;
    CGFloat ringW = 26.0f * s;

    CGFloat lvl = fmaxf(0.0f, fminf(1.0f, (float)status->batteryLevel));
    DuoRGBA bcol = duobar_battery_rgba(status, active);
    NSInteger pct = (NSInteger)lroundf((float)lvl * 100.0f);

    // ---------- 1) Battery C-ring (gap at bottom for the 4 cellular dots) ----------
    if (!cfg.showPercent) {
        duobar_cg_stroke_arc(ctx, cx, cy, r, start, start + sweep, ringW, inactive);
        if (lvl > 0.005f) {
            duobar_cg_stroke_arc(ctx, cx, cy, r, start, start + sweep * lvl, ringW, bcol);
        }
    } else {
        CGFloat oStart = 151.5f, oEnd = 388.5f;
        BOOL full = (pct >= 100);
        CGFloat leftTopEnd    = full ? 231.0f : 236.0f;
        CGFloat rightTopStart = full ? 309.0f : 304.0f;
        duobar_cg_stroke_arc(ctx, cx, cy, r, oStart, leftTopEnd, ringW, inactive);
        duobar_cg_stroke_arc(ctx, cx, cy, r, rightTopStart, oEnd, ringW, inactive);

        CGFloat progressEnd = oStart + sweep * lvl;
        CGFloat leftProgEnd = fminf(progressEnd, leftTopEnd);
        if (leftProgEnd > oStart) {
            duobar_cg_stroke_arc(ctx, cx, cy, r, oStart, leftProgEnd, ringW, bcol);
        }
        if (progressEnd > rightTopStart) {
            CGFloat rp = fminf(progressEnd, oEnd);
            duobar_cg_stroke_arc(ctx, cx, cy, r, rightTopStart, rp, ringW, bcol);
        }

        // Exact 1:1 DuoBar font: [UIFont systemFontOfSize:92.0f * s weight:UIFontWeightBold]
        // (San Francisco Pro Bold) centered in top opening (design Y=60).
        NSString *txt = [NSString stringWithFormat:@"%ld", (long)pct];
        CGFloat fontSize = fmax(5.0, 92.0 * s);
        CTFontRef ctFont = NULL;
        if (!terminus_backend_is_helper_process()) {
            UIFont *uiFont = [UIFont systemFontOfSize:fontSize weight:UIFontWeightBold];
            if (uiFont) ctFont = (CTFontRef)CFRetain((__bridge CTFontRef)uiFont);
        }
        if (!ctFont) {
            CTFontRef sysFont = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, fontSize, NULL);
            if (sysFont) {
                NSDictionary *traits = @{ (__bridge id)kCTFontWeightTrait: @(0.4) };
                NSDictionary *fontAttrs = @{ (__bridge id)kCTFontTraitsAttribute: traits };
                CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)fontAttrs);
                if (desc) {
                    ctFont = CTFontCreateCopyWithAttributes(sysFont, fontSize, NULL, desc);
                    CFRelease(desc);
                }
                if (!ctFont) {
                    ctFont = CTFontCreateCopyWithSymbolicTraits(sysFont, fontSize, NULL,
                                                                kCTFontTraitBold, kCTFontTraitBold);
                }
                if (!ctFont) ctFont = (CTFontRef)CFRetain(sysFont);
                CFRelease(sysFont);
            }
        }
        if (!ctFont) ctFont = CTFontCreateWithName(CFSTR("Helvetica-Bold"), fontSize, NULL);
        if (ctFont) {
            CGFloat comps[4] = { active.r, active.g, active.b, active.a };
            CGColorRef fg = CGColorCreate(cs, comps);
            NSDictionary *attrs = @{
                (__bridge id)kCTFontAttributeName: (__bridge id)ctFont,
                (__bridge id)kCTForegroundColorAttributeName: (__bridge id)fg,
            };
            NSAttributedString *as = [[NSAttributedString alloc] initWithString:txt attributes:attrs];
            CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
            if (line) {
                CGFloat ascent = 0, descent = 0, leading = 0;
                double lineW = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
                CGContextSaveGState(ctx);
                // Undo the Y-flip in the text matrix so glyphs draw right-side up.
                CGContextSetTextMatrix(ctx, CGAffineTransformMakeScale(1.0, -1.0));
                CGFloat tx = X(237) - (CGFloat)lineW * 0.5f;
                CGFloat ty = Y(60) + (ascent - descent) * 0.5f;
                CGContextSetTextPosition(ctx, tx, ty);
                CTLineDraw(line, ctx);
                CGContextRestoreGState(ctx);
                CFRelease(line);
            }
            if (fg) CGColorRelease(fg);
            CFRelease(ctFont);
        }
    }

    // ---------- 2) Cellular dots (curved along bottom opening) ----------
    const CGFloat dotx[4] = {143, 202, 272, 331};
    const CGFloat doty[4] = {342, 372, 372, 342};
    NSInteger shownCell = status->airplaneMode ? 0 : status->cellularBars;
    CGFloat dotR = 18.0f * s;
    for (int i = 0; i < 4; i++) {
        DuoRGBA col = (shownCell > i) ? active : inactive;
        CGContextSetRGBFillColor(ctx, col.r, col.g, col.b, col.a);
        CGContextBeginPath(ctx);
        CGContextAddArc(ctx, X(dotx[i]), Y(doty[i]), dotR, 0, 2.0f * (CGFloat)M_PI, 0);
        CGContextFillPath(ctx);
    }

    // ---------- 3) Centre: Wi-Fi fan (when connected) or Airplane silhouette ----------
    BOOL wifiConnected = (status->wifiState >= 0);
    CGFloat wifiW = 21.0f * s;
    if (wifiConnected) {
        NSInteger lv = status->wifiState;
        CGContextSetLineWidth(ctx, wifiW);
        CGContextSetLineCap(ctx, kCGLineCapRound);

        // Outer arc (>=2)
        DuoRGBA c1 = (lv >= 2) ? active : inactive;
        CGContextSetRGBStrokeColor(ctx, c1.r, c1.g, c1.b, c1.a);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, X(171), Y(194));
        CGContextAddCurveToPoint(ctx, X(205), Y(160), X(269), Y(160), X(304), Y(194));
        CGContextStrokePath(ctx);

        // Middle arc (>=1)
        DuoRGBA c2 = (lv >= 1) ? active : inactive;
        CGContextSetRGBStrokeColor(ctx, c2.r, c2.g, c2.b, c2.a);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, X(199), Y(224));
        CGContextAddCurveToPoint(ctx, X(220), Y(203), X(256), Y(203), X(277), Y(224));
        CGContextStrokePath(ctx);

        // Terminal teardrop (always active)
        CGContextSetRGBFillColor(ctx, active.r, active.g, active.b, active.a);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, X(237), Y(238));
        CGContextAddCurveToPoint(ctx, X(223), Y(238), X(215), Y(247), X(215), Y(255));
        CGContextAddCurveToPoint(ctx, X(215), Y(262), X(226), Y(273), X(233), Y(279));
        CGContextAddCurveToPoint(ctx, X(236), Y(282), X(239), Y(282), X(242), Y(279));
        CGContextAddCurveToPoint(ctx, X(249), Y(273), X(260), Y(262), X(260), Y(255));
        CGContextAddCurveToPoint(ctx, X(260), Y(247), X(251), Y(238), X(237), Y(238));
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
    } else if (status->airplaneMode) {
        #define YA(v) (Y((CGFloat)(v) - 18.0f))
        CGContextSetRGBFillColor(ctx, active.r, active.g, active.b, active.a);
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, X(237), YA(143));
        CGContextAddCurveToPoint(ctx, X(230), YA(143), X(226), YA(151), X(225), YA(163));
        CGContextAddLineToPoint(ctx, X(221), YA(205));
        CGContextAddLineToPoint(ctx, X(165), YA(239));
        CGContextAddCurveToPoint(ctx, X(157), YA(244), X(154), YA(251), X(156), YA(257));
        CGContextAddCurveToPoint(ctx, X(158), YA(263), X(166), YA(264), X(174), YA(261));
        CGContextAddLineToPoint(ctx, X(221), YA(244));
        CGContextAddLineToPoint(ctx, X(220), YA(278));
        CGContextAddLineToPoint(ctx, X(196), YA(297));
        CGContextAddCurveToPoint(ctx, X(191), YA(301), X(190), YA(307), X(193), YA(311));
        CGContextAddCurveToPoint(ctx, X(196), YA(315), X(202), YA(314), X(207), YA(312));
        CGContextAddLineToPoint(ctx, X(237), YA(300));
        CGContextAddLineToPoint(ctx, X(267), YA(312));
        CGContextAddCurveToPoint(ctx, X(272), YA(314), X(278), YA(315), X(281), YA(311));
        CGContextAddCurveToPoint(ctx, X(284), YA(307), X(283), YA(301), X(278), YA(297));
        CGContextAddLineToPoint(ctx, X(254), YA(278));
        CGContextAddLineToPoint(ctx, X(253), YA(244));
        CGContextAddLineToPoint(ctx, X(300), YA(261));
        CGContextAddCurveToPoint(ctx, X(308), YA(264), X(316), YA(263), X(318), YA(257));
        CGContextAddCurveToPoint(ctx, X(320), YA(251), X(317), YA(244), X(309), YA(239));
        CGContextAddLineToPoint(ctx, X(253), YA(205));
        CGContextAddLineToPoint(ctx, X(249), YA(163));
        CGContextAddCurveToPoint(ctx, X(248), YA(151), X(244), YA(143), X(237), YA(143));
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
        #undef YA
    } else if (status->cellularBadge[0]) {
        NSString *badge = [NSString stringWithUTF8String:status->cellularBadge];
        CGFloat badgeSize = fmax(5.0, (badge.length >= 3 ? 86.0 : 108.0) * s);
        CTFontRef ctFont = NULL;
        if (!terminus_backend_is_helper_process()) {
            UIFont *uiFont = [UIFont systemFontOfSize:badgeSize weight:UIFontWeightBold];
            if (uiFont) ctFont = (CTFontRef)CFRetain((__bridge CTFontRef)uiFont);
        }
        if (!ctFont) {
            CTFontRef sysFont = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, badgeSize, NULL);
            if (sysFont) {
                CTFontDescriptorRef desc = CTFontDescriptorCreateWithAttributes(
                    (__bridge CFDictionaryRef)@{ (__bridge id)kCTFontTraitsAttribute: @{ (__bridge id)kCTFontWeightTrait: @(0.4) } });
                if (desc) {
                    ctFont = CTFontCreateCopyWithAttributes(sysFont, badgeSize, NULL, desc);
                    CFRelease(desc);
                }
                if (!ctFont) ctFont = (CTFontRef)CFRetain(sysFont);
                CFRelease(sysFont);
            }
        }
        if (!ctFont) ctFont = CTFontCreateWithName(CFSTR("Helvetica-Bold"), badgeSize, NULL);
        if (ctFont) {
            CGFloat comps[4] = { active.r, active.g, active.b, active.a };
            CGColorRef fg = CGColorCreate(cs, comps);
            NSDictionary *attrs = @{
                (__bridge id)kCTFontAttributeName: (__bridge id)ctFont,
                (__bridge id)kCTForegroundColorAttributeName: (__bridge id)fg,
            };
            NSAttributedString *as = [[NSAttributedString alloc] initWithString:badge attributes:attrs];
            CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)as);
            if (line) {
                CGFloat ascent = 0, descent = 0, leading = 0;
                double lineW = CTLineGetTypographicBounds(line, &ascent, &descent, &leading);
                CGContextSaveGState(ctx);
                CGContextSetTextMatrix(ctx, CGAffineTransformMakeScale(1.0, -1.0));
                CGContextSetTextPosition(ctx, X(237) - (CGFloat)lineW * 0.5f,
                                         Y(222) + (ascent - descent) * 0.5f);
                CTLineDraw(line, ctx);
                CGContextRestoreGState(ctx);
                CFRelease(line);
            }
            if (fg) CGColorRelease(fg);
            CFRelease(ctFont);
        }
    }

    #undef X
    #undef Y

    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    if (!cgImg) return nil;

    NSMutableData *pngData = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)pngData, CFSTR("public.png"), 1, NULL);
    if (dest) {
        CGImageDestinationAddImage(dest, cgImg, NULL);
        CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CGImageRelease(cgImg);
    return pngData.length ? pngData : nil;
}

static NSData *duobar_render_part_png(int part, double sizePt, double scale)
{
    if (sizePt < 12.0) sizePt = 12.0;
    if (sizePt > 80.0) sizePt = 80.0;
    if (scale < 2.0 || scale > 4.0) scale = 3.0;

    int pxW = (int)llround(sizePt * scale);
    int pxH = (int)llround(sizePt * scale);
    if (pxW < 24) pxW = 24;
    if (pxH < 24) pxH = 24;

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, (size_t)pxW, (size_t)pxH, 8, (size_t)pxW * 4,
                                             cs, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) {
        CGColorSpaceRelease(cs);
        return nil;
    }

    CGContextTranslateCTM(ctx, 0.0, (CGFloat)pxH);
    CGContextScaleCTM(ctx, (CGFloat)scale, -(CGFloat)scale);
    CGContextSetAllowsAntialiasing(ctx, true);
    CGContextSetShouldAntialias(ctx, true);

    CGFloat w = (CGFloat)sizePt, h = (CGFloat)sizePt;
    CGFloat s = MIN(w, h) / 436.0f;
    #define PX(v) (w/2.0f + ((CGFloat)(v) - 237.0f) * s)
    #define PY(v) (h/2.0f + ((CGFloat)(v) - 211.0f) * s)

    CGFloat wifiW = 21.0f * s;
    CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextSetLineWidth(ctx, wifiW);
    CGContextSetLineCap(ctx, kCGLineCapRound);

    if (part == 0) {
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, PX(171), PY(194));
        CGContextAddCurveToPoint(ctx, PX(205), PY(160), PX(269), PY(160), PX(304), PY(194));
        CGContextStrokePath(ctx);
    } else if (part == 1) {
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, PX(199), PY(224));
        CGContextAddCurveToPoint(ctx, PX(220), PY(203), PX(256), PY(203), PX(277), PY(224));
        CGContextStrokePath(ctx);
    } else if (part == 2) {
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, PX(237), PY(238));
        CGContextAddCurveToPoint(ctx, PX(223), PY(238), PX(215), PY(247), PX(215), PY(255));
        CGContextAddCurveToPoint(ctx, PX(215), PY(262), PX(226), PY(273), PX(233), PY(279));
        CGContextAddCurveToPoint(ctx, PX(236), PY(282), PX(239), PY(282), PX(242), PY(279));
        CGContextAddCurveToPoint(ctx, PX(249), PY(273), PX(260), PY(262), PX(260), PY(255));
        CGContextAddCurveToPoint(ctx, PX(260), PY(247), PX(251), PY(238), PX(237), PY(238));
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
    } else if (part == 3) {
        #define PYA(v) (PY((CGFloat)(v) - 18.0f))
        CGContextBeginPath(ctx);
        CGContextMoveToPoint(ctx, PX(237), PYA(143));
        CGContextAddCurveToPoint(ctx, PX(230), PYA(143), PX(226), PYA(151), PX(225), PYA(163));
        CGContextAddLineToPoint(ctx, PX(221), PYA(205));
        CGContextAddLineToPoint(ctx, PX(165), PYA(239));
        CGContextAddCurveToPoint(ctx, PX(157), PYA(244), PX(154), PYA(251), PX(156), PYA(257));
        CGContextAddCurveToPoint(ctx, PX(158), PYA(263), PX(166), PYA(264), PX(174), PYA(261));
        CGContextAddLineToPoint(ctx, PX(221), PYA(244));
        CGContextAddLineToPoint(ctx, PX(220), PYA(278));
        CGContextAddLineToPoint(ctx, PX(196), PYA(297));
        CGContextAddCurveToPoint(ctx, PX(191), PYA(301), PX(190), PYA(307), PX(193), PYA(311));
        CGContextAddCurveToPoint(ctx, PX(196), PYA(315), PX(202), PYA(314), PX(207), PYA(312));
        CGContextAddLineToPoint(ctx, PX(237), PYA(300));
        CGContextAddLineToPoint(ctx, PX(267), PYA(312));
        CGContextAddCurveToPoint(ctx, PX(272), PYA(314), PX(278), PYA(315), PX(281), PYA(311));
        CGContextAddCurveToPoint(ctx, PX(284), PYA(307), PX(283), PYA(301), PX(278), PYA(297));
        CGContextAddLineToPoint(ctx, PX(254), PYA(278));
        CGContextAddLineToPoint(ctx, PX(253), PYA(244));
        CGContextAddLineToPoint(ctx, PX(300), PYA(261));
        CGContextAddCurveToPoint(ctx, PX(308), PYA(264), PX(316), PYA(263), PX(318), PYA(257));
        CGContextAddCurveToPoint(ctx, PX(320), PYA(251), PX(317), PYA(244), PX(309), PYA(239));
        CGContextAddLineToPoint(ctx, PX(253), PYA(205));
        CGContextAddLineToPoint(ctx, PX(249), PYA(163));
        CGContextAddCurveToPoint(ctx, PX(248), PYA(151), PX(244), PYA(143), PX(237), PYA(143));
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
        #undef PYA
    }

    #undef PX
    #undef PY

    CGImageRef cgImg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(cs);
    if (!cgImg) return nil;

    NSMutableData *pngData = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)pngData, CFSTR("public.png"), 1, NULL);
    if (dest) {
        CGImageDestinationAddImage(dest, cgImg, NULL);
        CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CGImageRelease(cgImg);
    return pngData.length ? pngData : nil;
}

#pragma mark - Live Config Persistence (Shared Between App & Helper)

static NSString *duobar_live_config_path(void)
{
    const char *cfHome = getenv("CFFIXED_USER_HOME");
    NSString *home = (cfHome && cfHome[0]) ? [NSString stringWithUTF8String:cfHome] : nil;
    if (!home.length) {
        const char *envHome = getenv("HOME");
        if (envHome && envHome[0]) home = [NSString stringWithUTF8String:envHome];
    }
    if (!home.length) home = NSHomeDirectory();
    if (!home.length) return nil;
    return [home stringByAppendingPathComponent:@"Library/Caches/duobar-live.plist"];
}

void duobar_save_live_config(bool enabled, DuoBarConfig cfg)
{
    NSString *path = duobar_live_config_path();
    if (!path.length) return;
    static uint64_t sVersion = 0;
    uint64_t nextVer = ++sVersion;
    NSDictionary *existing = [NSDictionary dictionaryWithContentsOfFile:path];
    if ([existing[@"version"] isKindOfClass:NSNumber.class]) {
        uint64_t diskVer = [existing[@"version"] unsignedLongLongValue];
        if (diskVer >= nextVer) nextVer = diskVer + 1;
        sVersion = nextVer;
    }
    double rScale = 3.0;
    if (!terminus_backend_is_helper_process()) {
        double s = UIScreen.mainScreen.scale;
        if (s >= 2.0 && s <= 3.0) rScale = s;
    } else if ([existing[@"renderScale"] isKindOfClass:NSNumber.class]) {
        rScale = [existing[@"renderScale"] doubleValue];
    }
    NSDictionary *dict = @{
        @"enabled":        @(enabled ? YES : NO),
        @"showPercent":    @(cfg.showPercent ? YES : NO),
        @"colorMode":      @(cfg.colorMode),
        @"customHex":      @(cfg.customHex[0] ? cfg.customHex : "#FFFFFF"),
        @"scalePct":       @(cfg.scalePct),
        @"customPosition": @(cfg.customPosition ? YES : NO),
        @"offsetX":        @(cfg.offsetX),
        @"offsetY":        @(cfg.offsetY),
        @"renderScale":    @(rScale),
        @"version":        @(nextVer),
    };
    [dict writeToFile:path atomically:YES];
    if (!terminus_backend_is_helper_process()) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFSTR("com.darksword.duobar/prefsChanged"),
            NULL, NULL, true);
        notify_post("com.darksword.duobar/prefsChanged");
    }
}

static bool duobar_load_live_config(bool *outEnabled, DuoBarConfig *outCfg,
                                    double *outRenderScale, uint64_t *outVersion)
{
    NSString *path = duobar_live_config_path();
    if (!path.length) return false;
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![d isKindOfClass:NSDictionary.class]) return false;
    if (outEnabled) *outEnabled = [d[@"enabled"] boolValue];
    if (outCfg) {
        DuoBarConfig c = duobar_default_config();
        if (d[@"showPercent"])    c.showPercent    = [d[@"showPercent"] boolValue];
        if (d[@"colorMode"])      c.colorMode      = [d[@"colorMode"] intValue];
        if ([d[@"customHex"] isKindOfClass:NSString.class]) {
            strlcpy(c.customHex, [d[@"customHex"] UTF8String], sizeof(c.customHex));
        }
        if (d[@"scalePct"])       c.scalePct       = [d[@"scalePct"] intValue];
        if (d[@"customPosition"]) c.customPosition = [d[@"customPosition"] boolValue];
        if (d[@"offsetX"])        c.offsetX        = [d[@"offsetX"] intValue];
        if (d[@"offsetY"])        c.offsetY        = [d[@"offsetY"] intValue];
        *outCfg = c;
    }
    if (outRenderScale) {
        double rs = [d[@"renderScale"] doubleValue];
        *outRenderScale = (rs >= 2.0 && rs <= 3.0) ? rs : 3.0;
    }
    if (outVersion) *outVersion = [d[@"version"] unsignedLongLongValue];
    return true;
}

bool duobar_live_config_enabled(void)
{
    bool enabled = false;
    return duobar_load_live_config(&enabled, NULL, NULL, NULL) && enabled;
}

static NSString *duobar_applied_state_path(void)
{
    NSString *live = duobar_live_config_path();
    if (!live.length) return nil;
    return [[live stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"duobar-applied.plist"];
}

static NSString *duobar_boot_session_uuid(void)
{
    struct timeval bt = {0};
    size_t btsz = sizeof(bt);
    if (sysctlbyname("kern.boottime", &bt, &btsz, NULL, 0) == 0 && bt.tv_sec > 0) {
        return [NSString stringWithFormat:@"boot-%lld", (long long)bt.tv_sec];
    }
    char buf[128] = {0};
    size_t sz = sizeof(buf) - 1;
    if (sysctlbyname("kern.bootsessionuuid", buf, &sz, NULL, 0) == 0 && buf[0]) {
        return [NSString stringWithUTF8String:buf];
    }
    uint64_t slide = terminus_backend_kernel_slide();
    if (slide != 0) {
        return [NSString stringWithFormat:@"slide-%llx", (unsigned long long)slide];
    }
    return @"live";
}

static void duobar_save_applied_state(pid_t sbPid, uint64_t version,
                                      uint64_t statusBar, uint64_t imageView,
                                      DuoRect64 frame, DuoRGBA tint,
                                      double renderScale,
                                      DuoBarLiveStatus st,
                                      bool nativeLive)
{
    NSString *path = duobar_applied_state_path();
    if (!path.length) return;
    int battPct = (int)lroundf((float)st.batteryLevel * 100.0f);
    NSString *bootUUID = duobar_boot_session_uuid() ?: @"";
    NSDictionary *d = @{
        @"bootUUID":    bootUUID,
        @"sbPid":       @(sbPid),
        @"version":     @(version),
        @"statusBar":   @(statusBar),
        @"imageView":   @(imageView),
        @"frameWidth":  @(frame.width),
        @"tintR":       @(tint.r),
        @"tintG":       @(tint.g),
        @"tintB":       @(tint.b),
        @"tintA":       @(tint.a),
        @"renderScale": @(renderScale),
        @"battPct":     @(battPct),
        @"charging":    @(st.charging ? YES : NO),
        @"lpm":         @(st.lowPowerMode ? YES : NO),
        @"wifi":        @(st.wifiState),
        @"cell":        @(st.cellularBars),
        @"air":         @(st.airplaneMode ? YES : NO),
        @"nativeLive":  @(nativeLive ? YES : NO),
    };
    [d writeToFile:path atomically:YES];
}

#pragma mark - Remote SpringBoard Helpers

static bool duobar_remote_class_name(uint64_t obj, char *buf, size_t bufLen)
{
    if (!r_is_objc_ptr(obj) || !buf || bufLen < 2) return false;
    buf[0] = '\0';
    uint64_t namePtr = r_dlsym_call(R_TIMEOUT, "object_getClassName", obj, 0, 0, 0, 0, 0, 0, 0);
    if (!namePtr) return false;
    return remote_read_string(namePtr, buf, bufLen) && buf[0] != '\0';
}

static bool duobar_is_known_glyph_class(const char *cn)
{
    if (!cn || strncmp(cn, "STUIStatusBar", 13) != 0) return false;
    return strstr(cn, "Battery") != NULL ||
           strstr(cn, "Wifi") != NULL ||
           strstr(cn, "Cellular") != NULL ||
           strstr(cn, "Signal") != NULL ||
           strstr(cn, "AirplaneMode") != NULL;
}

static bool duobar_has_status_prefix(const char *cn)
{
    if (!cn) return false;
    return strncmp(cn, "STUIStatusBar", 13) == 0 ||
           strncmp(cn, "_STUIStatusBar", 14) == 0 ||
           strncmp(cn, "_UIStatusBar", 12) == 0 ||
           strncmp(cn, "UIStatusBar", 11) == 0;
}

static bool duobar_should_skip_subtree(const char *cn)
{
    if (!cn || !cn[0]) return false;
    return strstr(cn, "SBIconListView") != NULL ||
           strstr(cn, "SBIconScrollView") != NULL ||
           strstr(cn, "SBFolderView") != NULL ||
           strstr(cn, "SBHIconImageView") != NULL ||
           strstr(cn, "SBIconView") != NULL ||
           strstr(cn, "CHSWidget") != NULL ||
           strstr(cn, "WGWidget") != NULL;
}

static bool duobar_rect_valid(const DuoRect64 *r)
{
    return isfinite(r->x) && isfinite(r->y) &&
           isfinite(r->width) && isfinite(r->height) &&
           r->width > 0.0 && r->height > 0.0 &&
           r->width < 4000.0 && r->height < 4000.0;
}

static DuoRect64 duobar_rect_union(DuoRect64 a, DuoRect64 b)
{
    double minX = fmin(a.x, b.x);
    double minY = fmin(a.y, b.y);
    double maxX = fmax(a.x + a.width, b.x + b.width);
    double maxY = fmax(a.y + a.height, b.y + b.height);
    DuoRect64 out = { minX, minY, maxX - minX, maxY - minY };
    return out;
}

static uint64_t duobar_remote_array_for_key(uint64_t app, const char *keyName, bool create)
{
    uint64_t key = r_sel(keyName);
    if (!r_is_objc_ptr(app) || !key) return 0;
    uint64_t arr = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject", app, key, 0, 0, 0, 0, 0, 0);
    if (r_is_objc_ptr(arr) || !create) return arr;
    uint64_t NSMutableArray = r_class("NSMutableArray");
    if (!r_is_objc_ptr(NSMutableArray)) return 0;
    arr = r_msg2(NSMutableArray, "array", 0, 0, 0, 0);
    if (r_is_objc_ptr(arr)) {
        r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, key, arr, 1, 0, 0, 0, 0);
    }
    return arr;
}

static void duobar_record_unique(uint64_t array, uint64_t obj)
{
    if (!r_is_objc_ptr(array) || !r_is_objc_ptr(obj)) return;
    if ((r_msg2(array, "containsObject:", obj, 0, 0, 0) & 0xff) == 0) {
        r_msg2(array, "addObject:", obj, 0, 0, 0);
    }
}

static bool duobar_read_remote_rgba(uint64_t remoteColor, DuoRGBA *out)
{
    if (!r_is_objc_ptr(remoteColor) || !out) return false;
    uint64_t scratch = r_dlsym_call(R_TIMEOUT, "malloc", 32, 0, 0, 0, 0, 0, 0, 0);
    if (!scratch) return false;
    uint64_t pR = scratch, pG = scratch + 8, pB = scratch + 16, pA = scratch + 24;
    double zero[4] = {0, 0, 0, 0};
    remote_write(scratch, zero, sizeof(zero));

    bool okRes = false;
    uint64_t ok = r_msg2_main(remoteColor, "getRed:green:blue:alpha:", pR, pG, pB, pA);
    if ((ok & 0xff) != 0) {
        double rgba[4] = {1, 1, 1, 1};
        if (remote_read(scratch, rgba, sizeof(rgba))) {
            *out = duobar_rgba(rgba[0], rgba[1], rgba[2], rgba[3]);
            okRes = true;
        }
    } else {
        uint64_t wOk = r_msg2_main(remoteColor, "getWhite:alpha:", pR, pG, 0, 0);
        if ((wOk & 0xff) != 0) {
            double wa[2] = {1, 1};
            if (remote_read(scratch, wa, sizeof(wa))) {
                *out = duobar_rgba(wa[0], wa[0], wa[0], wa[1]);
                okRes = true;
            }
        }
    }
    r_free(scratch);
    return okRes;
}

static uint64_t duobar_upload_remote_image(NSData *pngBytes, double scale, bool verbose)
{
    if (!pngBytes.length) return 0;
    uint64_t remoteBuf = r_dlsym_call(R_TIMEOUT, "malloc", pngBytes.length, 0, 0, 0, 0, 0, 0, 0);
    if (!remoteBuf) return 0;
    if (!remote_write(remoteBuf, pngBytes.bytes, pngBytes.length)) {
        r_free(remoteBuf);
        return 0;
    }

    uint64_t NSDataCls  = r_class("NSData");
    uint64_t UIImageCls = r_class("UIImage");
    if (!r_is_objc_ptr(NSDataCls) || !r_is_objc_ptr(UIImageCls)) {
        r_free(remoteBuf);
        return 0;
    }
    uint64_t dataAlloc = r_msg2(NSDataCls, "alloc", 0, 0, 0, 0);
    uint64_t nsdata = r_is_objc_ptr(dataAlloc)
        ? r_msg2(dataAlloc, "initWithBytes:length:", remoteBuf, pngBytes.length, 0, 0) : 0;
    r_free(remoteBuf);
    if (!r_is_objc_ptr(nsdata)) return 0;

    uint64_t imgAlloc = r_msg2_main(UIImageCls, "alloc", 0, 0, 0, 0);
    uint64_t image = r_is_objc_ptr(imgAlloc)
        ? r_msg2_main_raw(imgAlloc, "initWithData:scale:",
                          &nsdata, sizeof(nsdata),
                          &scale, sizeof(scale),
                          NULL, 0, NULL, 0)
        : 0;
    if (!r_is_objc_ptr(image)) {
        uint64_t imgAlloc2 = r_msg2_main(UIImageCls, "alloc", 0, 0, 0, 0);
        image = r_is_objc_ptr(imgAlloc2)
            ? r_msg2_main(imgAlloc2, "initWithData:", nsdata, 0, 0, 0)
            : 0;
    }
    r_msg2(nsdata, "release", 0, 0, 0, 0);

    if (verbose && r_is_objc_ptr(image)) {
        DuoSize64 imgSz = {0, 0};
        r_msg2_main_struct_ret(image, "size", &imgSz, sizeof(imgSz),
                               NULL, 0, NULL, 0, NULL, 0, NULL, 0);
        printf("[DUOBAR] uploaded UIImage=0x%llx png=%luB size={%.1f,%.1f}\n",
               (unsigned long long)image, (unsigned long)pngBytes.length,
               imgSz.width, imgSz.height);
    }
    return image; // +1 retained
}

static void duobar_make_window_click_through(uint64_t win)
{
    if (!r_is_objc_ptr(win)) return;
    r_msg2_main(win, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(win, "setMultipleTouchEnabled:", 0, 0, 0, 0);
    r_msg2_main(win, "setExclusiveTouch:", 0, 0, 0, 0);
    const char *selectors[] = {
        "_setWindowIgnoresHitTest:",
        "setWindowIgnoresHitTest:",
        "_setIgnoresHitTesting:",
        "setIgnoresHitTesting:",
        "setIgnoresHitTest:",
    };
    for (size_t i = 0; i < sizeof(selectors) / sizeof(selectors[0]); i++) {
        if (r_responds_main(win, selectors[i])) {
            r_msg2_main(win, selectors[i], 1, 0, 0, 0);
        }
    }
}

#pragma mark - Stock Status Bar Item Hooks (Permanent Suppression + Clean Restore)

static const char *const kDuoBarSuppressedItemClasses[] = {
    "STUIStatusBarBatteryItem",
    "STUIStatusBarWifiItem",
    "STUIStatusBarCellularItem",
    "STUIStatusBarCellularCondensedItem",
    "STUIStatusBarCellularExpandedItem",
    "STUIStatusBarIndicatorAirplaneModeItem",
};

static bool duobar_patch_subclass_zero(uint64_t app, const char *clsName, const char *selName,
                                       uint64_t isProxyIMP)
{
    uint64_t cls = r_class(clsName);
    uint64_t sel = r_sel(selName);
    if (!r_is_objc_ptr(cls) || !sel || !isProxyIMP) return false;

    uint64_t method = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod", cls, sel, 0, 0, 0, 0, 0, 0);
    if (!method) return false;

    uint64_t curIMP = r_dlsym_call(R_TIMEOUT, "method_getImplementation", method, 0, 0, 0, 0, 0, 0, 0);
    if (!curIMP || curIMP == isProxyIMP) return curIMP == isProxyIMP;

    uint64_t types = r_dlsym_call(R_TIMEOUT, "method_getTypeEncoding", method, 0, 0, 0, 0, 0, 0, 0);
    if (!types) return false;

    uint64_t added = r_dlsym_call(R_TIMEOUT, "class_addMethod", cls, sel, isProxyIMP, types, 0, 0, 0, 0);
    uint64_t restoreIMP = curIMP;
    if (!added) {
        uint64_t oldIMP = r_dlsym_call(R_TIMEOUT, "method_setImplementation", method, isProxyIMP, 0, 0, 0, 0, 0, 0);
        if (!oldIMP) return false;
        restoreIMP = oldIMP;
    }

    uint64_t clsArr = duobar_remote_array_for_key(app, "darkswordDuoBarHookClasses", true);
    uint64_t selArr = duobar_remote_array_for_key(app, "darkswordDuoBarHookSels", true);
    uint64_t impArr = duobar_remote_array_for_key(app, "darkswordDuoBarHookIMPs", true);
    uint64_t NSNumber = r_class("NSNumber");
    if (r_is_objc_ptr(clsArr) && r_is_objc_ptr(selArr) && r_is_objc_ptr(impArr) && r_is_objc_ptr(NSNumber)) {
        uint64_t nCls = r_msg2(NSNumber, "numberWithUnsignedLongLong:", cls, 0, 0, 0);
        uint64_t nSel = r_msg2(NSNumber, "numberWithUnsignedLongLong:", sel, 0, 0, 0);
        uint64_t nImp = r_msg2(NSNumber, "numberWithUnsignedLongLong:", restoreIMP, 0, 0, 0);
        if (r_is_objc_ptr(nCls) && r_is_objc_ptr(nSel) && r_is_objc_ptr(nImp)) {
            r_msg2(clsArr, "addObject:", nCls, 0, 0, 0);
            r_msg2(selArr, "addObject:", nSel, 0, 0, 0);
            r_msg2(impArr, "addObject:", nImp, 0, 0, 0);
        }
    }
    printf("[DUOBAR] suppressed %s.%s (%s, orig=0x%llx)\n",
           clsName, selName, added ? "added-override" : "replaced", (unsigned long long)restoreIMP);
    return true;
}

static int duobar_suppress_stock_items(uint64_t app)
{
    uint64_t NSObject = r_class("NSObject");
    uint64_t isProxySel = r_sel("isProxy");
    if (!r_is_objc_ptr(NSObject) || !isProxySel) return 0;
    uint64_t isProxyMethod = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod",
                                          NSObject, isProxySel, 0, 0, 0, 0, 0, 0);
    uint64_t isProxyIMP = isProxyMethod
        ? r_dlsym_call(R_TIMEOUT, "method_getImplementation", isProxyMethod, 0, 0, 0, 0, 0, 0, 0) : 0;
    if (!isProxyIMP) return 0;

    int count = 0;
    for (size_t i = 0; i < sizeof(kDuoBarSuppressedItemClasses) / sizeof(kDuoBarSuppressedItemClasses[0]); i++) {
        if (duobar_patch_subclass_zero(app, kDuoBarSuppressedItemClasses[i],
                                       "canEnableDisplayItem:fromData:", isProxyIMP)) {
            count++;
        }
    }
    duobar_patch_subclass_zero(app, "STUIStatusBarIndicatorAirplaneModeItem", "imageForUpdate:", isProxyIMP);
    duobar_patch_subclass_zero(app, "STUIStatusBarIndicatorAirplaneModeItem", "systemImageNameForUpdate:", isProxyIMP);
    return count;
}

static void duobar_restore_stock_item_hooks(uint64_t app)
{
    uint64_t clsArr = duobar_remote_array_for_key(app, "darkswordDuoBarHookClasses", false);
    uint64_t selArr = duobar_remote_array_for_key(app, "darkswordDuoBarHookSels", false);
    uint64_t impArr = duobar_remote_array_for_key(app, "darkswordDuoBarHookIMPs", false);
    if (!r_is_objc_ptr(clsArr) || !r_is_objc_ptr(selArr) || !r_is_objc_ptr(impArr)) return;

    uint64_t n = r_msg2(clsArr, "count", 0, 0, 0, 0);
    if (n > 64) n = 64;
    int restored = 0;
    for (uint64_t i = n; i > 0; i--) {
        uint64_t nCls = r_msg2(clsArr, "objectAtIndex:", i - 1, 0, 0, 0);
        uint64_t nSel = r_msg2(selArr, "objectAtIndex:", i - 1, 0, 0, 0);
        uint64_t nImp = r_msg2(impArr, "objectAtIndex:", i - 1, 0, 0, 0);
        if (!r_is_objc_ptr(nCls) || !r_is_objc_ptr(nSel) || !r_is_objc_ptr(nImp)) continue;
        uint64_t cls = r_msg2(nCls, "unsignedLongLongValue", 0, 0, 0, 0);
        uint64_t sel = r_msg2(nSel, "unsignedLongLongValue", 0, 0, 0, 0);
        uint64_t imp = r_msg2(nImp, "unsignedLongLongValue", 0, 0, 0, 0);
        if (!r_is_objc_ptr(cls) || !sel || !imp) continue;
        uint64_t method = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod", cls, sel, 0, 0, 0, 0, 0, 0);
        if (method) {
            r_dlsym_call(R_TIMEOUT, "method_setImplementation", method, imp, 0, 0, 0, 0, 0, 0);
            restored++;
        }
    }
    r_msg2(clsArr, "removeAllObjects", 0, 0, 0, 0);
    r_msg2(selArr, "removeAllObjects", 0, 0, 0, 0);
    r_msg2(impArr, "removeAllObjects", 0, 0, 0, 0);
    printf("[DUOBAR] restored %d stock status-bar item hook(s)\n", restored);
}

static void duobar_refresh_status_bar(uint64_t bar)
{
    if (!r_is_objc_ptr(bar)) return;
    if (r_responds_main(bar, "updateWithAnimations:")) {
        uint64_t NSArray = r_class("NSArray");
        uint64_t empty = r_is_objc_ptr(NSArray) ? r_msg2(NSArray, "array", 0, 0, 0, 0) : 0;
        if (r_is_objc_ptr(empty)) {
            r_msg2_main(bar, "updateWithAnimations:", empty, 0, 0, 0);
        }
    }
    r_msg2_main(bar, "setNeedsLayout", 0, 0, 0, 0);
    r_msg2_main(bar, "layoutIfNeeded", 0, 0, 0, 0);
}

#pragma mark - Status Bar Discovery & Live Data Reading

static void duobar_read_status_from_bar(uint64_t statusBar, DuoBarLiveStatus *st, bool includeBatteryFallback)
{
    if (!r_is_objc_ptr(statusBar) || !st) return;
    uint64_t data = 0;
    if (r_responds_main(statusBar, "currentData")) {
        data = r_msg2_main(statusBar, "currentData", 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(data) && r_responds_main(statusBar, "currentAggregatedData")) {
        data = r_msg2_main(statusBar, "currentAggregatedData", 0, 0, 0, 0);
    }
    if (!r_is_objc_ptr(data)) return;

    if (r_responds_main(data, "mainBatteryEntry")) {
        uint64_t batt = r_msg2_main(data, "mainBatteryEntry", 0, 0, 0, 0);
        if (r_is_objc_ptr(batt)) {
            int64_t cap = (int64_t)r_msg2_main(batt, "capacity", 0, 0, 0, 0);
            int64_t state = (int64_t)r_msg2_main(batt, "state", 0, 0, 0, 0);
            BOOL en = (r_msg2_main(batt, "isEnabled", 0, 0, 0, 0) & 0xff) != 0;
            // SpringBoard's STUIStatusBarDataBatteryEntry carries exact 1% capacity
            // (unlike sandboxed UIDevice/IOKit which quantizes to 5% increments).
            if (cap >= 0 && cap <= 100 && (en || cap > 0)) {
                st->batteryLevel = (CGFloat)cap / 100.0f;
            }
            if (includeBatteryFallback || en) {
                if (state == 1 || state == 2) st->charging = YES;
                else if (state == 0 && includeBatteryFallback) st->charging = NO;
            }
            if (r_responds_main(batt, "saverModeActive")) {
                if ((r_msg2_main(batt, "saverModeActive", 0, 0, 0, 0) & 0xff) != 0) {
                    st->lowPowerMode = YES;
                }
            }
        }
    }
    if (r_responds_main(data, "wifiEntry")) {
        uint64_t wifi = r_msg2_main(data, "wifiEntry", 0, 0, 0, 0);
        if (r_is_objc_ptr(wifi)) {
            BOOL en = (r_msg2_main(wifi, "isEnabled", 0, 0, 0, 0) & 0xff) != 0;
            st->wifiState = en ? (NSInteger)(int64_t)r_msg2_main(wifi, "displayValue", 0, 0, 0, 0) : -1;
        }
    }
    if (r_responds_main(data, "cellularEntry") || r_responds_main(data, "secondaryCellularEntry")) {
        uint64_t cell = r_responds_main(data, "cellularEntry")
            ? r_msg2_main(data, "cellularEntry", 0, 0, 0, 0) : 0;
        BOOL en = r_is_objc_ptr(cell) && ((r_msg2_main(cell, "isEnabled", 0, 0, 0, 0) & 0xff) != 0);
        if (!en && r_responds_main(data, "secondaryCellularEntry")) {
            uint64_t sec = r_msg2_main(data, "secondaryCellularEntry", 0, 0, 0, 0);
            if (r_is_objc_ptr(sec) && ((r_msg2_main(sec, "isEnabled", 0, 0, 0, 0) & 0xff) != 0)) {
                cell = sec;
                en = YES;
            }
        }
        if (r_is_objc_ptr(cell)) {
            st->cellularBars = en ? (NSInteger)(int64_t)r_msg2_main(cell, "displayValue", 0, 0, 0, 0) : -1;
            if (en) {
                st->airplaneMode = NO;
                int64_t cType = r_responds_main(cell, "type")
                    ? (int64_t)r_msg2_main(cell, "type", 0, 0, 0, 0) : 0;
                char cDesc[256] = {0};
                if (r_responds_main(cell, "description")) {
                    uint64_t ns = r_msg2_main(cell, "description", 0, 0, 0, 0);
                    if (r_is_objc_ptr(ns)) (void)r_read_nsstring(ns, cDesc, sizeof(cDesc));
                }
                duobar_format_cellular_badge(cType, cDesc, st->cellularBadge, sizeof(st->cellularBadge));
            }
        }
    }
    if (r_responds_main(data, "airplaneModeEntry")) {
        uint64_t air = r_msg2_main(data, "airplaneModeEntry", 0, 0, 0, 0);
        if (r_is_objc_ptr(air) && (r_msg2_main(air, "isEnabled", 0, 0, 0, 0) & 0xff)) {
            st->airplaneMode = YES;
        }
    }
}

typedef struct {
    bool hasCluster;
    DuoRect64 cluster;
    bool hasBatt;
    DuoRect64 battRect;
    int foundGlyphCount;
    uint64_t sigColor;
    uint64_t lblColor;
    uint64_t hiddenArray;
    int visited;
} DuoWalkContext;

static void duobar_walk_host(uint64_t view, uint64_t host, double rightEdgeX,
                             int depth, DuoWalkContext *ctx)
{
    if (!r_is_objc_ptr(view) || depth > 8 || ctx->visited > 96) return;
    uint64_t subs = r_msg2_main_retained(view, "subviews");
    if (!r_is_objc_ptr(subs)) return;
    uint64_t items[48];
    int n = r_array_items_of_class(subs, 0, items, 48);
    r_release(subs);

    uint64_t mineKey = r_sel("darkswordDuoBarHiddenGlyph");
    uint64_t UILabelCls = r_class("UILabel");
    for (int i = 0; i < n && ctx->visited <= 96; i++) {
        uint64_t sub = items[i];
        if (!r_is_objc_ptr(sub)) continue;
        ctx->visited++;

        if ((uint64_t)r_msg2_main(sub, "tag", 0, 0, 0, 0) == kDuoBarImageViewTag) continue;

        char cn[96] = {0};
        duobar_remote_class_name(sub, cn, sizeof(cn));

        if (!ctx->sigColor && strstr(cn, "SignalView") && r_responds_main(sub, "activeColor")) {
            uint64_t c = r_msg2_main(sub, "activeColor", 0, 0, 0, 0);
            if (r_is_objc_ptr(c)) ctx->sigColor = c;
        }
        if (!ctx->lblColor && r_is_objc_ptr(UILabelCls) && strstr(cn, "String") &&
            (r_msg2_main(sub, "isKindOfClass:", UILabelCls, 0, 0, 0) & 0xff)) {
            uint64_t c = r_msg2_main(sub, "textColor", 0, 0, 0, 0);
            if (r_is_objc_ptr(c)) ctx->lblColor = c;
        }

        DuoRect64 frame = {0};
        bool haveRect = false;
        if (r_msg2_main_struct_ret(sub, "frame", &frame, sizeof(frame),
                                   NULL, 0, NULL, 0, NULL, 0, NULL, 0)) {
            uint64_t sv = r_msg2_main(sub, "superview", 0, 0, 0, 0);
            if (r_is_objc_ptr(sv) && sv != host) {
                DuoRect64 conv = {0};
                if (r_msg2_main_struct_ret(sv, "convertRect:toView:", &conv, sizeof(conv),
                                           &frame, sizeof(frame), &host, sizeof(host),
                                           NULL, 0, NULL, 0)) {
                    frame = conv;
                }
            }
            haveRect = duobar_rect_valid(&frame);
        }

        uint64_t subSubs = r_msg2_main_retained(sub, "subviews");
        uint64_t subCount = r_is_objc_ptr(subSubs) ? r_msg2(subSubs, "count", 0, 0, 0, 0) : 0;
        if (r_is_objc_ptr(subSubs)) r_release(subSubs);

        bool known = duobar_is_known_glyph_class(cn);
        bool leaf = (subCount == 0);
        bool rightRegion = haveRect && ((frame.x + frame.width * 0.5) > rightEdgeX);
        bool match = known || (leaf && rightRegion && duobar_has_status_prefix(cn) && frame.width > 1.0);

        if (match) {
            ctx->foundGlyphCount++;
            if (haveRect) {
                ctx->cluster = ctx->hasCluster ? duobar_rect_union(ctx->cluster, frame) : frame;
                ctx->hasCluster = true;
                if (strstr(cn, "BatteryView") && frame.height > 1.0 && frame.height <= 32.0) {
                    if (!ctx->hasBatt || frame.height > ctx->battRect.height) {
                        ctx->battRect = frame;
                        ctx->hasBatt = true;
                    }
                }
            }
            r_msg2_main(sub, "setHidden:", 1, 0, 0, 0);
            double zeroAlpha = 0.0;
            r_msg2_main_raw(sub, "setAlpha:", &zeroAlpha, sizeof(zeroAlpha), NULL, 0, NULL, 0, NULL, 0);
            if (mineKey) {
                uint64_t NSNumber = r_class("NSNumber");
                uint64_t yesNum = r_is_objc_ptr(NSNumber) ? r_msg2(NSNumber, "numberWithBool:", 1, 0, 0, 0) : 0;
                if (r_is_objc_ptr(yesNum)) {
                    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", sub, mineKey, yesNum, 1, 0, 0, 0, 0);
                }
            }
            duobar_record_unique(ctx->hiddenArray, sub);
        }

        if (subCount > 0) {
            duobar_walk_host(sub, host, rightEdgeX, depth + 1, ctx);
        }
    }
}

static bool duobar_add_unique_ptr(uint64_t ptr, uint64_t *arr, int *count, int cap)
{
    if (!r_is_objc_ptr(ptr) || *count >= cap) return false;
    for (int i = 0; i < *count; i++) {
        if (arr[i] == ptr) return false;
    }
    arr[(*count)++] = ptr;
    return true;
}

static void duobar_find_status_bars_in_view(uint64_t view, uint64_t stuiCls,
                                            int depth, uint64_t *out, int *outCount, int cap,
                                            int *visited)
{
    if (!r_is_objc_ptr(view) || depth > 8 || *outCount >= cap || *visited > 384) return;
    (*visited)++;

    bool isBar = false;
    if (r_is_objc_ptr(stuiCls) && (r_msg2_main(view, "isKindOfClass:", stuiCls, 0, 0, 0) & 0xff)) {
        isBar = true;
    } else {
        char cn[96] = {0};
        if (duobar_remote_class_name(view, cn, sizeof(cn))) {
            if (duobar_should_skip_subtree(cn)) return;
            if (strcmp(cn, "STUIStatusBar") == 0 || strcmp(cn, "_UIStatusBar") == 0) {
                isBar = true;
            }
        }
    }
    if (isBar) {
        duobar_add_unique_ptr(view, out, outCount, cap);
        return;
    }

    uint64_t subs = r_msg2_main_retained(view, "subviews");
    if (!r_is_objc_ptr(subs)) return;
    uint64_t items[32];
    int n = r_array_items_of_class(subs, 0, items, 32);
    r_release(subs);
    for (int i = 0; i < n && *outCount < cap && *visited <= 384; i++) {
        duobar_find_status_bars_in_view(items[i], stuiCls, depth + 1, out, outCount, cap, visited);
    }
}

static int duobar_collect_status_bars(uint64_t app, uint64_t *out, int cap)
{
    int count = 0;
    uint64_t stuiCls = r_class("STUIStatusBar");
    if (!r_is_objc_ptr(stuiCls)) stuiCls = r_class("_UIStatusBar");

    // Fast path: check SpringBoard's primary embedded status bar & window first
    // before walking dozens of unrelated UIWindows (saves ~5s / ~11k RPCs).
    uint64_t fastRoots[4];
    int fastCount = 0;
    if (r_responds_main(app, "statusBarForEmbeddedDisplay")) {
        uint64_t sb = r_msg2_main(app, "statusBarForEmbeddedDisplay", 0, 0, 0, 0);
        duobar_add_unique_ptr(sb, fastRoots, &fastCount, 4);
    }
    if (r_responds_main(app, "statusBarWindow")) {
        uint64_t sbWin = r_msg2_main(app, "statusBarWindow", 0, 0, 0, 0);
        duobar_add_unique_ptr(sbWin, fastRoots, &fastCount, 4);
    }
    for (int i = 0; i < fastCount && count < cap; i++) {
        int visited = 0;
        duobar_find_status_bars_in_view(fastRoots[i], stuiCls, 0, out, &count, cap, &visited);
    }
    if (count > 0) return count;

    uint64_t roots[96];
    int rootCount = 0;

    if (r_responds_main(app, "connectedScenes")) {
        uint64_t scenesSet = r_msg2_main_retained(app, "connectedScenes");
        if (r_is_objc_ptr(scenesSet)) {
            uint64_t scenesArr = r_msg2(scenesSet, "allObjects", 0, 0, 0, 0);
            uint64_t scenes[16];
            int sn = r_is_objc_ptr(scenesArr) ? r_array_items_of_class(scenesArr, 0, scenes, 16) : 0;
            for (int s = 0; s < sn; s++) {
                uint64_t scene = scenes[s];
                if (!r_is_objc_ptr(scene)) continue;
                if (r_responds_main(scene, "statusBarManager")) {
                    uint64_t mgr = r_msg2_main(scene, "statusBarManager", 0, 0, 0, 0);
                    if (r_is_objc_ptr(mgr)) {
                        if (r_responds_main(mgr, "statusBar")) {
                            duobar_add_unique_ptr(r_msg2_main(mgr, "statusBar", 0, 0, 0, 0), roots, &rootCount, 96);
                        }
                        if (r_responds_main(mgr, "statusBarWindow")) {
                            duobar_add_unique_ptr(r_msg2_main(mgr, "statusBarWindow", 0, 0, 0, 0), roots, &rootCount, 96);
                        }
                    }
                }
                if (r_responds_main(scene, "windows")) {
                    uint64_t sw = r_msg2_main_retained(scene, "windows");
                    if (r_is_objc_ptr(sw)) {
                        uint64_t wins[48];
                        int wn = r_array_items_of_class(sw, 0, wins, 48);
                        r_release(sw);
                        for (int w = 0; w < wn; w++) {
                            duobar_add_unique_ptr(wins[w], roots, &rootCount, 96);
                        }
                    }
                }
            }
            r_release(scenesSet);
        }
    }

    uint64_t windows = r_msg2_main_retained(app, "windows");
    if (r_is_objc_ptr(windows)) {
        uint64_t wins[64];
        int wn = r_array_items_of_class(windows, 0, wins, 64);
        r_release(windows);
        for (int w = 0; w < wn; w++) {
            duobar_add_unique_ptr(wins[w], roots, &rootCount, 96);
        }
    }

    for (int i = 0; i < rootCount && count < cap; i++) {
        int visited = 0;
        duobar_find_status_bars_in_view(roots[i], stuiCls, 0, out, &count, cap, &visited);
    }
    return count;
}

#pragma mark - Dedicated SpringBoard Overlay Window Installation

static uint64_t duobar_resolve_window_scene(uint64_t app, uint64_t preferredWin)
{
    if (r_is_objc_ptr(preferredWin) && r_responds_main(preferredWin, "windowScene")) {
        uint64_t s = r_msg2_main(preferredWin, "windowScene", 0, 0, 0, 0);
        if (r_is_objc_ptr(s)) return s;
    }
    uint64_t keyWin = r_msg2_main(app, "keyWindow", 0, 0, 0, 0);
    if (r_is_objc_ptr(keyWin) && r_responds_main(keyWin, "windowScene")) {
        uint64_t s = r_msg2_main(keyWin, "windowScene", 0, 0, 0, 0);
        if (r_is_objc_ptr(s)) return s;
    }
    uint64_t wins = r_msg2_main_retained(app, "windows");
    if (r_is_objc_ptr(wins)) {
        uint64_t arr[16];
        int n = r_array_items_of_class(wins, 0, arr, 16);
        r_release(wins);
        for (int i = 0; i < n; i++) {
            if (r_responds_main(arr[i], "windowScene")) {
                uint64_t s = r_msg2_main(arr[i], "windowScene", 0, 0, 0, 0);
                if (r_is_objc_ptr(s)) return s;
            }
        }
    }
    if (r_responds_main(app, "connectedScenes")) {
        uint64_t set = r_msg2_main_retained(app, "connectedScenes");
        if (r_is_objc_ptr(set)) {
            uint64_t all = r_msg2(set, "allObjects", 0, 0, 0, 0);
            uint64_t uiWinSceneCls = r_class("UIWindowScene");
            uint64_t sc[8];
            int n = r_is_objc_ptr(all) ? r_array_items_of_class(all, uiWinSceneCls, sc, 8) : 0;
            r_release(set);
            if (n > 0) return sc[0];
        }
    }
    return 0;
}

static uint64_t duobar_install_overlay_window(uint64_t app,
                                              uint64_t preferredWin,
                                              uint64_t remoteImage,
                                              DuoRect64 winFrame)
{
    uint64_t assocKey = r_sel("darkswordDuoBarOverlayWindow");
    if (!r_is_objc_ptr(app) || !assocKey || !r_is_objc_ptr(remoteImage)) return 0;

    uint64_t win = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject", app, assocKey, 0, 0, 0, 0, 0, 0);
    if (!r_is_objc_ptr(win)) {
        uint64_t scene = duobar_resolve_window_scene(app, preferredWin);
        uint64_t UIWindowCls = r_class("UIWindow");
        if (!r_is_objc_ptr(scene) || !r_is_objc_ptr(UIWindowCls)) return 0;
        uint64_t alloc = r_msg2_main(UIWindowCls, "alloc", 0, 0, 0, 0);
        win = r_is_objc_ptr(alloc) ? r_msg2_main(alloc, "initWithWindowScene:", scene, 0, 0, 0) : 0;
        if (!r_is_objc_ptr(win)) return 0;
        uint64_t UIColorCls = r_class("UIColor");
        uint64_t clear = r_is_objc_ptr(UIColorCls) ? r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0) : 0;
        if (r_is_objc_ptr(clear)) r_msg2_main(win, "setBackgroundColor:", clear, 0, 0, 0);
        r_msg2_main(win, "setOpaque:", 0, 0, 0, 0);
        r_msg2_main(win, "setClipsToBounds:", 0, 0, 0, 0);
        duobar_make_window_click_through(win);
        r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, assocKey, win, 1, 0, 0, 0, 0);
        r_msg2_main(win, "release", 0, 0, 0, 0);
    }

    r_msg2_main_raw(win, "setFrame:", &winFrame, sizeof(winFrame), NULL, 0, NULL, 0, NULL, 0);
    double level = kDuoBarOverlayWinLevel;
    r_msg2_main_raw(win, "setWindowLevel:", &level, sizeof(level), NULL, 0, NULL, 0, NULL, 0);
    duobar_make_window_click_through(win);

    DuoRect64 ivFrame = { 0.0, 0.0, winFrame.width, winFrame.height };
    uint64_t iv = r_msg2_main(win, "viewWithTag:", kDuoBarImageViewTag, 0, 0, 0);
    if (!r_is_objc_ptr(iv)) {
        uint64_t UIImageViewCls = r_class("UIImageView");
        if (!r_is_objc_ptr(UIImageViewCls)) return 0;
        uint64_t ivAlloc = r_msg2_main(UIImageViewCls, "alloc", 0, 0, 0, 0);
        iv = r_is_objc_ptr(ivAlloc)
            ? r_msg2_main_raw(ivAlloc, "initWithFrame:", &ivFrame, sizeof(ivFrame), NULL, 0, NULL, 0, NULL, 0) : 0;
        if (!r_is_objc_ptr(iv)) return 0;
        r_msg2_main(iv, "setTag:", kDuoBarImageViewTag, 0, 0, 0);
        r_msg2_main(iv, "setUserInteractionEnabled:", 0, 0, 0, 0);
        r_msg2_main(iv, "setContentMode:", 1, 0, 0, 0);
        r_msg2_main(iv, "setOpaque:", 0, 0, 0, 0);
        uint64_t UIColorCls = r_class("UIColor");
        uint64_t clear = r_is_objc_ptr(UIColorCls) ? r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0) : 0;
        if (r_is_objc_ptr(clear)) r_msg2_main(iv, "setBackgroundColor:", clear, 0, 0, 0);
        r_msg2_main(win, "addSubview:", iv, 0, 0, 0);
        r_msg2_main(iv, "release", 0, 0, 0, 0);
    } else {
        r_msg2_main_raw(iv, "setFrame:", &ivFrame, sizeof(ivFrame), NULL, 0, NULL, 0, NULL, 0);
    }

    r_msg2_main(iv, "setImage:", remoteImage, 0, 0, 0);
    double fullAlpha = 1.0;
    r_msg2_main_raw(iv, "setAlpha:", &fullAlpha, sizeof(fullAlpha), NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(iv, "setHidden:", 0, 0, 0, 0);
    r_msg2_main(win, "bringSubviewToFront:", iv, 0, 0, 0);
    r_msg2_main_raw(win, "setAlpha:", &fullAlpha, sizeof(fullAlpha), NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(win, "setHidden:", 0, 0, 0, 0);

    uint64_t viewsArray = duobar_remote_array_for_key(app, "darkswordDuoBarViews", true);
    duobar_record_unique(viewsArray, iv);

    printf("[DUOBAR] overlay window=0x%llx iv=0x%llx level=%.1f frame={%.1f,%.1f,%.1f,%.1f}\n",
           (unsigned long long)win, (unsigned long long)iv, level,
           winFrame.x, winFrame.y, winFrame.width, winFrame.height);
    return iv;
}

static DuoRGBA duobar_resolve_tint_rgba(DuoBarConfig cfg, uint64_t statusBar,
                                        uint64_t sigColor, uint64_t lblColor)
{
    switch (cfg.colorMode) {
        case DuoBarColorWhite:  return duobar_rgba(1, 1, 1, 1);
        case DuoBarColorBlack:  return duobar_rgba(0, 0, 0, 1);
        case DuoBarColorCustom: return duobar_sanitize_rgba(duobar_rgba_from_hex(cfg.customHex), true);
        default: {
            DuoRGBA c = {1, 1, 1, 1};
            if (duobar_read_remote_rgba(sigColor, &c)) return duobar_sanitize_rgba(c, true);
            if (duobar_read_remote_rgba(lblColor, &c)) return duobar_sanitize_rgba(c, true);
            if (r_is_objc_ptr(statusBar) && r_responds_main(statusBar, "foregroundColor")) {
                uint64_t fc = r_msg2_main(statusBar, "foregroundColor", 0, 0, 0, 0);
                if (duobar_read_remote_rgba(fc, &c)) return duobar_sanitize_rgba(c, true);
            }
            return duobar_rgba(1, 1, 1, 1);
        }
    }
}

#pragma mark - Native Instant In-SpringBoard Live Engine (JavaScriptCore + UIKit + CoreAnimation)

static const uint64_t kDuoBarNativeContainerTag = 99426;

static uint64_t duobar_remote_color(double r, double g, double b, double a)
{
    uint64_t UIColorCls = r_class("UIColor");
    if (!r_is_objc_ptr(UIColorCls)) return 0;
    return r_msg2_main_raw(UIColorCls, "colorWithRed:green:blue:alpha:",
                           &r, sizeof(r), &g, sizeof(g),
                           &b, sizeof(b), &a, sizeof(a));
}

static uint64_t duobar_remote_arc_mask_layer(double cx, double cy, double radius,
                                             double a0Deg, double a1Deg,
                                             double lineW, double sz, double scale)
{
    uint64_t UIBezierPathCls = r_class("UIBezierPath");
    uint64_t NSInvocationCls = r_class("NSInvocation");
    uint64_t CAShapeLayerCls = r_class("CAShapeLayer");
    uint64_t UIColorCls      = r_class("UIColor");
    if (!r_is_objc_ptr(UIBezierPathCls) || !r_is_objc_ptr(NSInvocationCls) ||
        !r_is_objc_ptr(CAShapeLayerCls) || !r_is_objc_ptr(UIColorCls)) {
        return 0;
    }

    uint64_t arcSel = r_sel("bezierPathWithArcCenter:radius:startAngle:endAngle:clockwise:");
    if (!arcSel) return 0;
    uint64_t sig = r_msg2_main(UIBezierPathCls, "methodSignatureForSelector:", arcSel, 0, 0, 0);
    if (!r_is_objc_ptr(sig)) return 0;
    uint64_t inv = r_msg2_main(NSInvocationCls, "invocationWithMethodSignature:", sig, 0, 0, 0);
    if (!r_is_objc_ptr(inv)) return 0;

    r_msg2_main(inv, "setTarget:", UIBezierPathCls, 0, 0, 0);
    r_msg2_main(inv, "setSelector:", arcSel, 0, 0, 0);

    struct {
        double cx;
        double cy;
        double r;
        double sA;
        double eA;
        uint8_t cw;
        uint8_t pad[7];
        uint64_t retPath;
    } args;
    memset(&args, 0, sizeof(args));
    args.cx = cx;
    args.cy = cy;
    args.r  = radius;
    args.sA = a0Deg * M_PI / 180.0;
    args.eA = a1Deg * M_PI / 180.0;
    args.cw = 1;

    uint64_t scratch = r_dlsym_call(R_TIMEOUT, "malloc", sizeof(args), 0, 0, 0, 0, 0, 0, 0);
    if (!scratch) return 0;
    uint64_t pathObj = 0;
    if (remote_write(scratch, &args, sizeof(args))) {
        r_msg2_main(inv, "setArgument:atIndex:", scratch + 0,  2, 0, 0); // CGPoint center
        r_msg2_main(inv, "setArgument:atIndex:", scratch + 16, 3, 0, 0); // radius
        r_msg2_main(inv, "setArgument:atIndex:", scratch + 24, 4, 0, 0); // startAngle
        r_msg2_main(inv, "setArgument:atIndex:", scratch + 32, 5, 0, 0); // endAngle
        r_msg2_main(inv, "setArgument:atIndex:", scratch + 40, 6, 0, 0); // clockwise
        r_msg2_main(inv, "invoke", 0, 0, 0, 0);
        r_msg2_main(inv, "getReturnValue:", scratch + 48, 0, 0, 0);
        (void)remote_read(scratch + 48, &pathObj, sizeof(pathObj));
    }
    r_free(scratch);
    if (!r_is_objc_ptr(pathObj)) return 0;

    uint64_t cgPath = r_msg2_main(pathObj, "CGPath", 0, 0, 0, 0);
    if (!cgPath) return 0;

    uint64_t layer = r_msg2_main(CAShapeLayerCls, "layer", 0, 0, 0, 0);
    if (!r_is_objc_ptr(layer)) return 0;

    DuoRect64 bounds = { 0.0, 0.0, sz, sz };
    r_msg2_main_raw(layer, "setFrame:", &bounds, sizeof(bounds), NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main_raw(layer, "setContentsScale:", &scale, sizeof(scale), NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(layer, "setPath:", cgPath, 0, 0, 0);
    r_msg2_main(layer, "setFillColor:", 0, 0, 0, 0);

    uint64_t blackCol = r_msg2_main(UIColorCls, "blackColor", 0, 0, 0, 0);
    uint64_t blackCG  = r_is_objc_ptr(blackCol) ? r_msg2_main(blackCol, "CGColor", 0, 0, 0, 0) : 0;
    if (blackCG) r_msg2_main(layer, "setStrokeColor:", blackCG, 0, 0, 0);
    r_msg2_main_raw(layer, "setLineWidth:", &lineW, sizeof(lineW), NULL, 0, NULL, 0, NULL, 0);

    uint64_t roundStr = r_nsstr_retained("round");
    if (r_is_objc_ptr(roundStr)) {
        r_msg2_main(layer, "setLineCap:", roundStr, 0, 0, 0);
        r_msg2(roundStr, "release", 0, 0, 0, 0);
    }
    double zero = 0.0, one = 1.0;
    r_msg2_main_raw(layer, "setStrokeStart:", &zero, sizeof(zero), NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main_raw(layer, "setStrokeEnd:", &one, sizeof(one), NULL, 0, NULL, 0, NULL, 0);

    // Disable implicit CoreAnimation 0.25s transitions on strokeStart/strokeEnd/hidden
    uint64_t NSMutableDictCls = r_class("NSMutableDictionary");
    uint64_t NSNullCls        = r_class("NSNull");
    uint64_t nullObj = r_is_objc_ptr(NSNullCls) ? r_msg2_main(NSNullCls, "null", 0, 0, 0, 0) : 0;
    uint64_t actions = r_is_objc_ptr(NSMutableDictCls) ? r_msg2_main(NSMutableDictCls, "dictionary", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(actions) && r_is_objc_ptr(nullObj)) {
        const char *const kActionKeys[] = { "strokeStart", "strokeEnd", "hidden" };
        for (size_t i = 0; i < 3; i++) {
            uint64_t ks = r_nsstr_retained(kActionKeys[i]);
            if (r_is_objc_ptr(ks)) {
                r_msg2_main(actions, "setObject:forKey:", nullObj, ks, 0, 0);
                r_msg2(ks, "release", 0, 0, 0, 0);
            }
        }
        r_msg2_main(layer, "setActions:", actions, 0, 0, 0);
    }
    return layer;
}

typedef struct {
    const char *name;
    const char *typeEnc;     // e.g. "@", "q", "B", "d", "f"
    bool        readonly;
    const char *getterName;  // NULL if same as name
} DuoBarJSPropSpec;

static const char *duobar_js_getter_sig(const char *t)
{
    if (!t) return "@16@0:8";
    if (strcmp(t, "@") == 0) return "@16@0:8";
    if (strcmp(t, "q") == 0) return "q16@0:8";
    if (strcmp(t, "d") == 0) return "d16@0:8";
    if (strcmp(t, "f") == 0) return "f16@0:8";
    if (strcmp(t, "B") == 0) return "B16@0:8";
    return "@16@0:8";
}

static const char *duobar_js_setter_sig(const char *t)
{
    if (!t) return "v24@0:8@16";
    if (strcmp(t, "@") == 0) return "v24@0:8@16";
    if (strcmp(t, "q") == 0) return "v24@0:8q16";
    if (strcmp(t, "d") == 0) return "v24@0:8d16";
    if (strcmp(t, "f") == 0) return "v20@0:8f16";
    if (strcmp(t, "B") == 0) return "v20@0:8B16";
    return "v24@0:8@16";
}

static bool duobar_export_class_properties(uint64_t jsExportProto,
                                           const char *protoName,
                                           uint64_t targetCls,
                                           const DuoBarJSPropSpec *props,
                                           size_t propCount)
{
    if (!jsExportProto || !protoName || !r_is_objc_ptr(targetCls) || !props || propCount == 0) {
        return false;
    }
    uint64_t namePtr = r_alloc_str(protoName);
    if (!namePtr) return false;
    uint64_t proto = r_dlsym_call(R_TIMEOUT, "objc_getProtocol", namePtr, 0, 0, 0, 0, 0, 0, 0);
    r_free(namePtr);
    if (proto) {
        r_dlsym_call(R_TIMEOUT, "class_addProtocol", targetCls, proto, 0, 0, 0, 0, 0, 0);
        return true;
    }

    uint64_t nameAlloc = r_alloc_str(protoName);
    if (!nameAlloc) return false;
    proto = r_dlsym_call(R_TIMEOUT, "objc_allocateProtocol", nameAlloc, 0, 0, 0, 0, 0, 0, 0);
    r_free(nameAlloc);
    if (!proto) return false;

    bool verified = false;
    r_dlsym_call(R_TIMEOUT, "protocol_addProtocol", proto, jsExportProto, 0, 0, 0, 0, 0, 0);
    uint64_t kT = r_alloc_str("T");
    uint64_t kN = r_alloc_str("N");
    uint64_t kR = r_alloc_str("R");
    uint64_t kG = r_alloc_str("G");
    uint64_t kEmpty = r_alloc_str("");
    uint64_t attrBuf = r_dlsym_call(R_TIMEOUT, "malloc", 4 * 16, 0, 0, 0, 0, 0, 0, 0);

    uint64_t extPtrs[32];
    size_t extCount = 0;
    uint64_t firstSel = 0;

    if (kT && kN && kR && kG && kEmpty && attrBuf) {
        for (size_t i = 0; i < propCount && extCount + 2 <= 32; i++) {
            const char *gName = props[i].getterName ? props[i].getterName : props[i].name;
            uint64_t gSel = r_sel(gName);
            if (!gSel) continue;
            // Skip property if the target class does not implement its getter (unless CAShapeLayer @dynamic)
            uint64_t gMethod = r_dlsym_call(R_TIMEOUT, "class_getInstanceMethod",
                                            targetCls, gSel, 0, 0, 0, 0, 0, 0);
            bool isDynamicLayer = (strncmp(protoName, "DuoBarJSV3Layer", 15) == 0 ||
                                   strncmp(protoName, "DuoBarJSV2Layer", 15) == 0);
            if (!gMethod && !isDynamicLayer) continue;

            uint64_t pName = r_alloc_str(props[i].name);
            uint64_t tVal  = r_alloc_str(props[i].typeEnc);
            uint64_t gVal  = props[i].getterName ? r_alloc_str(props[i].getterName) : 0;
            if (pName && tVal) {
                uint64_t pairs[8];
                unsigned int ac = 0;
                pairs[ac * 2 + 0] = kT; pairs[ac * 2 + 1] = tVal; ac++;
                pairs[ac * 2 + 0] = kN; pairs[ac * 2 + 1] = kEmpty; ac++;
                if (props[i].readonly) {
                    pairs[ac * 2 + 0] = kR; pairs[ac * 2 + 1] = kEmpty; ac++;
                }
                if (gVal) {
                    pairs[ac * 2 + 0] = kG; pairs[ac * 2 + 1] = gVal; ac++;
                }
                if (remote_write(attrBuf, pairs, (size_t)ac * 16)) {
                    r_dlsym_call(R_TIMEOUT, "protocol_addProperty",
                                 proto, pName, attrBuf, (uint64_t)ac, 1, 1, 0, 0);
                }
            }
            if (gVal) r_free(gVal);
            if (tVal) r_free(tVal);
            if (pName) r_free(pName);

            uint64_t gSig = r_alloc_str(duobar_js_getter_sig(props[i].typeEnc));
            if (gSig) {
                r_dlsym_call(R_TIMEOUT, "protocol_addMethodDescription",
                             proto, gSel, gSig, 1, 1, 0, 0, 0);
                extPtrs[extCount++] = gSig;
                if (!firstSel) firstSel = gSel;
            }

            if (!props[i].readonly) {
                char sName[128];
                char c0 = props[i].name[0];
                if (c0 >= 'a' && c0 <= 'z') c0 = (char)(c0 - 32);
                snprintf(sName, sizeof(sName), "set%c%s:", c0, props[i].name + 1);
                uint64_t sSel = r_sel(sName);
                uint64_t sSig = r_alloc_str(duobar_js_setter_sig(props[i].typeEnc));
                if (sSel && sSig) {
                    r_dlsym_call(R_TIMEOUT, "protocol_addMethodDescription",
                                 proto, sSel, sSig, 1, 1, 0, 0, 0);
                    extPtrs[extCount++] = sSig;
                }
            }
        }
    }
    if (attrBuf) r_free(attrBuf);
    if (kEmpty) r_free(kEmpty);
    if (kG) r_free(kG);
    if (kR) r_free(kR);
    if (kN) r_free(kN);
    if (kT) r_free(kT);

    uint32_t protoSize = 0;
    if (extCount > 0 && remote_read(proto + 0x40, &protoSize, sizeof(protoSize)) && protoSize >= 0x50) {
        uint64_t extArr = r_dlsym_call(R_TIMEOUT, "calloc", extCount, sizeof(uint64_t), 0, 0, 0, 0, 0, 0);
        if (extArr && remote_write(extArr, extPtrs, extCount * sizeof(uint64_t))) {
            (void)remote_write(proto + 0x48, &extArr, sizeof(extArr));
        }
    }
    r_dlsym_call(R_TIMEOUT, "objc_registerProtocol", proto, 0, 0, 0, 0, 0, 0, 0);
    if (firstSel) {
        uint64_t enc = r_dlsym_call(R_TIMEOUT, "_protocol_getMethodTypeEncoding",
                                    proto, firstSel, 1, 1, 0, 0, 0, 0);
        verified = (enc != 0);
        if (!verified) {
            printf("[DUOBAR NATIVE] _protocol_getMethodTypeEncoding failed for %s (size=%u)\n",
                   protoName, protoSize);
        }
    }
    if (!verified) return false;
    r_dlsym_call(R_TIMEOUT, "class_addProtocol", targetCls, proto, 0, 0, 0, 0, 0, 0);
    return true;
}

static void duobar_js_set_global(uint64_t ctx, const char *key, uint64_t obj)
{
    if (!r_is_objc_ptr(ctx) || !key) return;
    uint64_t kStr = r_nsstr_retained(key);
    if (!r_is_objc_ptr(kStr)) return;
    r_msg2_main(ctx, "setObject:forKeyedSubscript:", obj, kStr, 0, 0);
    r_msg2(kStr, "release", 0, 0, 0, 0);
}

static void duobar_teardown_native_live_engine(uint64_t app)
{
    if (!r_is_objc_ptr(app)) return;
    uint64_t timerKey = r_sel("darkswordDuoBarTimer");
    if (timerKey) {
        uint64_t timer = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject", app, timerKey, 0, 0, 0, 0, 0, 0);
        if (r_is_objc_ptr(timer)) {
            r_msg2_main(timer, "invalidate", 0, 0, 0, 0);
            r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, timerKey, 0, 1, 0, 0, 0, 0);
        }
    }
    uint64_t obsKey = r_sel("darkswordDuoBarNotifObserver");
    if (obsKey) {
        uint64_t obs = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject", app, obsKey, 0, 0, 0, 0, 0, 0);
        if (r_is_objc_ptr(obs)) {
            uint64_t centerCls = r_class("NSNotificationCenter");
            uint64_t center = r_is_objc_ptr(centerCls)
                ? r_msg2_main(centerCls, "defaultCenter", 0, 0, 0, 0) : 0;
            if (r_is_objc_ptr(center)) {
                r_msg2_main(center, "removeObserver:", obs, 0, 0, 0);
            }
            r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, obsKey, 0, 1, 0, 0, 0, 0);
        }
    }
    const char *clearKeys[] = {
        "darkswordDuoBarTickInv",
        "darkswordDuoBarJSContext",
    };
    for (size_t i = 0; i < sizeof(clearKeys) / sizeof(clearKeys[0]); i++) {
        uint64_t k = r_sel(clearKeys[i]);
        if (k) r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, k, 0, 1, 0, 0, 0, 0);
    }
}

static uint64_t duobar_add_solid_masked_view(uint64_t container, DuoRect64 bounds,
                                             uint64_t maskLayer, uint64_t initColor)
{
    uint64_t UIViewCls = r_class("UIView");
    if (!r_is_objc_ptr(UIViewCls) || !r_is_objc_ptr(maskLayer)) return 0;
    uint64_t alloc = r_msg2_main(UIViewCls, "alloc", 0, 0, 0, 0);
    uint64_t v = r_is_objc_ptr(alloc)
        ? r_msg2_main_raw(alloc, "initWithFrame:", &bounds, sizeof(bounds), NULL, 0, NULL, 0, NULL, 0) : 0;
    if (!r_is_objc_ptr(v)) return 0;
    r_msg2_main(v, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(v, "setOpaque:", 0, 0, 0, 0);
    if (r_is_objc_ptr(initColor)) r_msg2_main(v, "setBackgroundColor:", initColor, 0, 0, 0);
    uint64_t vLayer = r_msg2_main(v, "layer", 0, 0, 0, 0);
    if (r_is_objc_ptr(vLayer)) {
        r_msg2_main(vLayer, "setMask:", maskLayer, 0, 0, 0);
    }
    r_msg2_main(container, "addSubview:", v, 0, 0, 0);
    r_msg2_main(v, "release", 0, 0, 0, 0);
    return v;
}

static uint64_t duobar_add_template_part_iv(uint64_t container, int part, double sz,
                                            double renderScale, uint64_t tintCol)
{
    NSData *png = duobar_render_part_png(part, sz, renderScale);
    if (!png.length) return 0;
    uint64_t rawImg = duobar_upload_remote_image(png, renderScale, false);
    if (!r_is_objc_ptr(rawImg)) return 0;
    uint64_t tplImg = r_msg2_main(rawImg, "imageWithRenderingMode:", 2, 0, 0, 0); // AlwaysTemplate
    uint64_t useImg = r_is_objc_ptr(tplImg) ? tplImg : rawImg;

    uint64_t UIImageViewCls = r_class("UIImageView");
    uint64_t alloc = r_is_objc_ptr(UIImageViewCls) ? r_msg2_main(UIImageViewCls, "alloc", 0, 0, 0, 0) : 0;
    DuoRect64 f = { 0.0, 0.0, sz, sz };
    uint64_t iv = r_is_objc_ptr(alloc)
        ? r_msg2_main_raw(alloc, "initWithFrame:", &f, sizeof(f), NULL, 0, NULL, 0, NULL, 0) : 0;
    if (r_is_objc_ptr(iv)) {
        r_msg2_main(iv, "setUserInteractionEnabled:", 0, 0, 0, 0);
        r_msg2_main(iv, "setContentMode:", 1, 0, 0, 0);
        r_msg2_main(iv, "setOpaque:", 0, 0, 0, 0);
        r_msg2_main(iv, "setImage:", useImg, 0, 0, 0);
        if (r_is_objc_ptr(tintCol)) r_msg2_main(iv, "setTintColor:", tintCol, 0, 0, 0);
        r_msg2_main(container, "addSubview:", iv, 0, 0, 0);
        r_msg2_main(iv, "release", 0, 0, 0, 0);
    }
    r_msg2_main(rawImg, "release", 0, 0, 0, 0);
    return iv;
}

static const char *const kDuoBarLiveJS =
    "var _lastKey = '';\n"
    "function _isDarkColor(c, fallback) {\n"
    "  if (!c) return !!fallback;\n"
    "  var d = String(c.description || '').replace(/0x[0-9a-fA-F]+/g, '');\n"
    "  var m = d.match(/(?:^|\\s)([-+]?\\d*\\.?\\d+)(?=\\s|$)/g);\n"
    "  if (!m || m.length < 2) return !!fallback;\n"
    "  var r, g, b;\n"
    "  if (m.length >= 4) { r = parseFloat(m[0]); g = parseFloat(m[1]); b = parseFloat(m[2]); }\n"
    "  else { r = g = b = parseFloat(m[0]); }\n"
    "  if (isNaN(r) || isNaN(g) || isNaN(b)) return !!fallback;\n"
    "  return (0.299 * r + 0.587 * g + 0.114 * b) < 0.45;\n"
    "}\n"
    "var _CELL_TYPES = {1:'1x',2:'G',3:'E',4:'3G',5:'4G',6:'LTE',7:'LTE',8:'LTE',9:'5GE',10:'5G',11:'5G+',12:'5G+',13:'5G+',14:'5G+'};\n"
    "function _cellBadge(ce) {\n"
    "  if (!ce || !ce.enabled) return '';\n"
    "  var desc = (typeof ce.description === 'string') ? ce.description : '';\n"
    "  var dm = desc.match(/\\btype\\s*=\\s*([A-Za-z0-9+\\-]+)/);\n"
    "  if (dm && dm[1]) {\n"
    "    var tok = dm[1];\n"
    "    var tl = tok.toLowerCase();\n"
    "    if (!/^\\d+$/.test(tok) && tl !== 'none' && tl !== 'unknown' && tl !== 'notsupported') {\n"
    "      if (tl === 'gprs') return 'G';\n"
    "      if (tl === 'edge') return 'E';\n"
    "      if (tl.indexOf('5g') === 0) return (tl === '5g') ? '5G' : (tl === '5ge' ? '5GE' : '5G+');\n"
    "      if (tl.indexOf('lte') === 0) return 'LTE';\n"
    "      if (tok.length <= 5) return tok;\n"
    "    }\n"
    "  }\n"
    "  if (typeof ce.type === 'number' && _CELL_TYPES[ce.type]) return _CELL_TYPES[ce.type];\n"
    "  return '';\n"
    "}\n"
    "function duobarTick() {\n"
    "  var d = null;\n"
    "  if (bar) {\n"
    "    d = bar.currentData || bar.currentAggregatedData || null;\n"
    "  }\n"
    "  var batt = d ? (d.mainBatteryEntry || null) : null;\n"
    "  var pct = -1;\n"
    "  if (batt && typeof batt.capacity === 'number' && batt.capacity >= 0 && batt.capacity <= 100) {\n"
    "    pct = batt.capacity;\n"
    "  }\n"
    "  if (pct < 0 && dev && typeof dev.batteryLevel === 'number' && dev.batteryLevel >= 0 && dev.batteryLevel <= 1) {\n"
    "    pct = Math.round(dev.batteryLevel * 100);\n"
    "  }\n"
    "  if (pct < 0) pct = 100;\n"
    "  var chg = false;\n"
    "  var devSt = (dev && typeof dev.batteryState === 'number') ? dev.batteryState : 0;\n"
    "  if (devSt === 2 || devSt === 3) chg = true;\n"
    "  else if (devSt === 1) chg = false;\n"
    "  else if (batt && typeof batt.state === 'number') chg = (batt.state === 1 || batt.state === 2);\n"
    "  var lpm = false;\n"
    "  if (proc && typeof proc.lowPowerModeEnabled === 'boolean') lpm = proc.lowPowerModeEnabled;\n"
    "  else if (batt && typeof batt.saverModeActive === 'boolean') lpm = batt.saverModeActive;\n"
    "  var wifiSt = -1;\n"
    "  var we = d ? (d.wifiEntry || null) : null;\n"
    "  if (we && we.enabled) wifiSt = (typeof we.displayValue === 'number') ? we.displayValue : 3;\n"
    "  var cellBars = -1;\n"
    "  var cellBadge = '';\n"
    "  var ce = d ? (d.cellularEntry || null) : null;\n"
    "  if ((!ce || !ce.enabled) && d && d.secondaryCellularEntry) ce = d.secondaryCellularEntry;\n"
    "  if (ce && ce.enabled) {\n"
    "    cellBars = (typeof ce.displayValue === 'number') ? ce.displayValue : 4;\n"
    "    cellBadge = _cellBadge(ce);\n"
    "  }\n"
    "  var air = false;\n"
    "  var ae = d ? (d.airplaneModeEntry || null) : null;\n"
    "  if (ae && ae.enabled) air = true;\n"
    "  var dark = false;\n"
    "  var active = colWhite;\n"
    "  if (cfgColorMode === 1) { active = colWhite; dark = false; }\n"
    "  else if (cfgColorMode === 2) { active = colBlack; dark = true; }\n"
    "  else if (cfgColorMode === 3) { active = colCustom; dark = _isDarkColor(colCustom, false); }\n"
    "  else {\n"
    "    var fc = bar ? (bar.foregroundColor || null) : null;\n"
    "    dark = _isDarkColor(fc, initDark);\n"
    "    active = dark ? colBlack : colWhite;\n"
    "  }\n"
    "  var inactive = dark ? colInactDark : colInactLight;\n"
    "  var key = pct + '|' + (chg?1:0) + '|' + (lpm?1:0) + '|' + wifiSt + '|' + cellBars + '|' + (air?1:0) + '|' + cellBadge + '|' + (dark?1:0);\n"
    "  if (key === _lastKey) return key;\n"
    "  _lastKey = key;\n"
    "  var bcol = chg ? colGreen : (lpm ? colYellow : (pct <= 20 ? colRed : active));\n"
    "  var lvl = Math.max(0.0, Math.min(1.0, pct / 100.0));\n"
    "  if (cfgShowPct) {\n"
    "    var full = (pct >= 100);\n"
    "    var leftTopEnd = full ? 231.0 : 236.0;\n"
    "    var rightTopStart = full ? 309.0 : 304.0;\n"
    "    var lTrackEnd = (leftTopEnd - 151.5) / 84.5;\n"
    "    var rTrackStart = (rightTopStart - 304.0) / 84.5;\n"
    "    if (trackL) trackL.backgroundColor = inactive;\n"
    "    if (trackR) trackR.backgroundColor = inactive;\n"
    "    if (maskTrackL) maskTrackL.strokeEnd = lTrackEnd;\n"
    "    if (maskTrackR) maskTrackR.strokeStart = rTrackStart;\n"
    "    var progEnd = 151.5 + 237.0 * lvl;\n"
    "    var lProgEnd = Math.min(progEnd, leftTopEnd);\n"
    "    var lf = Math.max(0.0, Math.min(1.0, (lProgEnd - 151.5) / 84.5));\n"
    "    if (progL) { progL.backgroundColor = bcol; progL.hidden = (lf <= 0.002); }\n"
    "    if (maskProgL) maskProgL.strokeEnd = lf;\n"
    "    var hasRight = progEnd > rightTopStart;\n"
    "    var rf = Math.max(rTrackStart, Math.min(1.0, (Math.min(progEnd, 388.5) - 304.0) / 84.5));\n"
    "    if (progR) { progR.backgroundColor = bcol; progR.hidden = !hasRight; }\n"
    "    if (maskProgR) { maskProgR.strokeStart = rTrackStart; maskProgR.strokeEnd = rf; }\n"
    "    if (pctLbl) { pctLbl.text = String(pct); pctLbl.textColor = active; }\n"
    "  } else {\n"
    "    if (trackF) trackF.backgroundColor = inactive;\n"
    "    if (progF) { progF.backgroundColor = bcol; progF.hidden = (lvl <= 0.005); }\n"
    "    if (maskProgF) maskProgF.strokeEnd = lvl;\n"
    "  }\n"
    "  var shownCell = air ? 0 : cellBars;\n"
    "  var dots = [dot0, dot1, dot2, dot3];\n"
    "  for (var i = 0; i < 4; i++) {\n"
    "    if (dots[i]) dots[i].backgroundColor = (shownCell > i) ? active : inactive;\n"
    "  }\n"
    "  var wifiConn = (wifiSt >= 0);\n"
    "  if (wifiConn) {\n"
    "    if (wifi0) { wifi0.hidden = false; wifi0.tintColor = (wifiSt >= 2) ? active : inactive; }\n"
    "    if (wifi1) { wifi1.hidden = false; wifi1.tintColor = (wifiSt >= 1) ? active : inactive; }\n"
    "    if (wifi2) { wifi2.hidden = false; wifi2.tintColor = active; }\n"
    "    if (airIV) airIV.hidden = true;\n"
    "    if (netLbl) netLbl.hidden = true;\n"
    "  } else if (air) {\n"
    "    if (wifi0) wifi0.hidden = true;\n"
    "    if (wifi1) wifi1.hidden = true;\n"
    "    if (wifi2) wifi2.hidden = true;\n"
    "    if (airIV) { airIV.hidden = false; airIV.tintColor = active; }\n"
    "    if (netLbl) netLbl.hidden = true;\n"
    "  } else if (cellBadge.length > 0) {\n"
    "    if (wifi0) wifi0.hidden = true;\n"
    "    if (wifi1) wifi1.hidden = true;\n"
    "    if (wifi2) wifi2.hidden = true;\n"
    "    if (airIV) airIV.hidden = true;\n"
    "    if (netLbl) { netLbl.hidden = false; netLbl.text = cellBadge; netLbl.textColor = active; }\n"
    "  } else {\n"
    "    if (wifi0) wifi0.hidden = true;\n"
    "    if (wifi1) wifi1.hidden = true;\n"
    "    if (wifi2) wifi2.hidden = true;\n"
    "    if (airIV) airIV.hidden = true;\n"
    "    if (netLbl) netLbl.hidden = true;\n"
    "  }\n"
    "  return key;\n"
    "}\n";

static bool duobar_install_native_live_engine(uint64_t app,
                                              uint64_t preferredWin,
                                              uint64_t primaryBar,
                                              DuoBarConfig cfg,
                                              DuoRGBA initTint,
                                              DuoRect64 winFrame,
                                              double renderScale,
                                              uint64_t *outContainerView)
{
    duobar_teardown_native_live_engine(app);

    uint64_t jscPath = r_alloc_str("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore");
    if (jscPath) {
        (void)r_dlsym_call(R_TIMEOUT, "dlopen", jscPath, RTLD_NOW, 0, 0, 0, 0, 0, 0);
        r_free(jscPath);
    }

    uint64_t JSContextCls = r_class("JSContext");
    if (!r_is_objc_ptr(JSContextCls)) {
        printf("[DUOBAR NATIVE] JSContext class unavailable in SpringBoard\n");
        return false;
    }

    uint64_t jsExportName = r_alloc_str("JSExport");
    uint64_t jsExportProto = jsExportName
        ? r_dlsym_call(R_TIMEOUT, "objc_getProtocol", jsExportName, 0, 0, 0, 0, 0, 0, 0) : 0;
    if (jsExportName) r_free(jsExportName);
    if (!jsExportProto) {
        printf("[DUOBAR NATIVE] JSExport protocol unavailable\n");
        return false;
    }

    // Ensure overlay window exists
    uint64_t assocKey = r_sel("darkswordDuoBarOverlayWindow");
    if (!assocKey) return false;
    uint64_t win = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject", app, assocKey, 0, 0, 0, 0, 0, 0);
    if (!r_is_objc_ptr(win)) {
        uint64_t scene = duobar_resolve_window_scene(app, preferredWin);
        uint64_t UIWindowCls = r_class("UIWindow");
        if (!r_is_objc_ptr(scene) || !r_is_objc_ptr(UIWindowCls)) return false;
        uint64_t alloc = r_msg2_main(UIWindowCls, "alloc", 0, 0, 0, 0);
        win = r_is_objc_ptr(alloc) ? r_msg2_main(alloc, "initWithWindowScene:", scene, 0, 0, 0) : 0;
        if (!r_is_objc_ptr(win)) return false;
        uint64_t UIColorCls = r_class("UIColor");
        uint64_t clear = r_is_objc_ptr(UIColorCls) ? r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0) : 0;
        if (r_is_objc_ptr(clear)) r_msg2_main(win, "setBackgroundColor:", clear, 0, 0, 0);
        r_msg2_main(win, "setOpaque:", 0, 0, 0, 0);
        r_msg2_main(win, "setClipsToBounds:", 0, 0, 0, 0);
        duobar_make_window_click_through(win);
        r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, assocKey, win, 1, 0, 0, 0, 0);
        r_msg2_main(win, "release", 0, 0, 0, 0);
    }

    r_msg2_main_raw(win, "setFrame:", &winFrame, sizeof(winFrame), NULL, 0, NULL, 0, NULL, 0);
    double level = kDuoBarOverlayWinLevel;
    r_msg2_main_raw(win, "setWindowLevel:", &level, sizeof(level), NULL, 0, NULL, 0, NULL, 0);
    duobar_make_window_click_through(win);

    // Remove previous static IV or native container
    uint64_t oldIV = r_msg2_main(win, "viewWithTag:", kDuoBarImageViewTag, 0, 0, 0);
    if (r_is_objc_ptr(oldIV)) r_msg2_main(oldIV, "removeFromSuperview", 0, 0, 0, 0);
    uint64_t oldCont = r_msg2_main(win, "viewWithTag:", kDuoBarNativeContainerTag, 0, 0, 0);
    if (r_is_objc_ptr(oldCont)) r_msg2_main(oldCont, "removeFromSuperview", 0, 0, 0, 0);

    double sz = winFrame.width;
    double s = sz / 436.0;
    #define NX(v) (sz * 0.5 + ((double)(v) - 237.0) * s)
    #define NY(v) (sz * 0.5 + ((double)(v) - 211.0) * s)

    DuoRect64 localBounds = { 0.0, 0.0, sz, sz };
    uint64_t UIViewCls = r_class("UIView");
    uint64_t cAlloc = r_is_objc_ptr(UIViewCls) ? r_msg2_main(UIViewCls, "alloc", 0, 0, 0, 0) : 0;
    uint64_t container = r_is_objc_ptr(cAlloc)
        ? r_msg2_main_raw(cAlloc, "initWithFrame:", &localBounds, sizeof(localBounds), NULL, 0, NULL, 0, NULL, 0) : 0;
    if (!r_is_objc_ptr(container)) return false;

    uint64_t UIColorCls = r_class("UIColor");
    uint64_t clearCol = r_is_objc_ptr(UIColorCls) ? r_msg2_main(UIColorCls, "clearColor", 0, 0, 0, 0) : 0;
    r_msg2_main(container, "setTag:", kDuoBarNativeContainerTag, 0, 0, 0);
    r_msg2_main(container, "setUserInteractionEnabled:", 0, 0, 0, 0);
    r_msg2_main(container, "setOpaque:", 0, 0, 0, 0);
    r_msg2_main(container, "setClipsToBounds:", 0, 0, 0, 0);
    if (r_is_objc_ptr(clearCol)) r_msg2_main(container, "setBackgroundColor:", clearCol, 0, 0, 0);
    r_msg2_main(win, "addSubview:", container, 0, 0, 0);
    r_msg2_main(container, "release", 0, 0, 0, 0);

    // Pre-create reusable UIColor palette
    uint64_t colWhite      = duobar_remote_color(1.0, 1.0, 1.0, 1.0);
    uint64_t colBlack      = duobar_remote_color(0.0, 0.0, 0.0, 1.0);
    DuoRGBA custRgba       = duobar_sanitize_rgba(duobar_rgba_from_hex(cfg.customHex), true);
    uint64_t colCustom     = duobar_remote_color(custRgba.r, custRgba.g, custRgba.b, custRgba.a);
    uint64_t colInactLight = duobar_remote_color(1.0, 1.0, 1.0, 0x55 / 255.0);
    uint64_t colInactDark  = duobar_remote_color(0.0, 0.0, 0.0, 0x38 / 255.0);
    uint64_t colGreen      = duobar_remote_color(0x34 / 255.0, 0xC7 / 255.0, 0x59 / 255.0, 1.0);
    uint64_t colYellow     = duobar_remote_color(0xFF / 255.0, 0x9F / 255.0, 0x0A / 255.0, 1.0);
    uint64_t colRed        = duobar_remote_color(0xFF / 255.0, 0x3B / 255.0, 0x30 / 255.0, 1.0);
    uint64_t initActive    = duobar_rgba_is_dark(initTint) ? colBlack : colWhite;
    uint64_t initInactive  = duobar_rgba_is_dark(initTint) ? colInactDark : colInactLight;

    // 1) Vector C-ring CAShapeLayer masks + colored UIViews
    double cx = NX(237.0), cy = NY(211.0), rad = 163.0 * s, ringW = 26.0 * s;
    uint64_t trackL = 0, trackR = 0, trackF = 0, progL = 0, progR = 0, progF = 0;
    uint64_t maskTrackL = 0, maskTrackR = 0, maskProgL = 0, maskProgR = 0, maskProgF = 0;
    uint64_t pctLbl = 0;

    if (cfg.showPercent) {
        maskTrackL = duobar_remote_arc_mask_layer(cx, cy, rad, 151.5, 236.0, ringW, sz, renderScale);
        maskTrackR = duobar_remote_arc_mask_layer(cx, cy, rad, 304.0, 388.5, ringW, sz, renderScale);
        maskProgL  = duobar_remote_arc_mask_layer(cx, cy, rad, 151.5, 236.0, ringW, sz, renderScale);
        maskProgR  = duobar_remote_arc_mask_layer(cx, cy, rad, 304.0, 388.5, ringW, sz, renderScale);
        trackL = duobar_add_solid_masked_view(container, localBounds, maskTrackL, initInactive);
        trackR = duobar_add_solid_masked_view(container, localBounds, maskTrackR, initInactive);
        progL  = duobar_add_solid_masked_view(container, localBounds, maskProgL, initActive);
        progR  = duobar_add_solid_masked_view(container, localBounds, maskProgR, initActive);

        // Native UILabel with real San Francisco Pro Bold (exact DuoBarView.m:98)
        double fontSize = fmax(5.0, 92.0 * s);
        double boldWeight = 0.4; // UIFontWeightBold
        uint64_t UILabelCls = r_class("UILabel");
        uint64_t UIFontCls  = r_class("UIFont");
        double labelH = ceil(fontSize * 1.45);
        DuoRect64 lblFrame = { 0.0, NY(60.0) - labelH * 0.5, sz, labelH };
        uint64_t lAlloc = r_is_objc_ptr(UILabelCls) ? r_msg2_main(UILabelCls, "alloc", 0, 0, 0, 0) : 0;
        pctLbl = r_is_objc_ptr(lAlloc)
            ? r_msg2_main_raw(lAlloc, "initWithFrame:", &lblFrame, sizeof(lblFrame), NULL, 0, NULL, 0, NULL, 0) : 0;
        if (r_is_objc_ptr(pctLbl)) {
            uint64_t font = r_is_objc_ptr(UIFontCls)
                ? r_msg2_main_raw(UIFontCls, "systemFontOfSize:weight:",
                                  &fontSize, sizeof(fontSize), &boldWeight, sizeof(boldWeight),
                                  NULL, 0, NULL, 0) : 0;
            if (r_is_objc_ptr(font)) r_msg2_main(pctLbl, "setFont:", font, 0, 0, 0);
            r_msg2_main(pctLbl, "setTextAlignment:", 1, 0, 0, 0); // NSTextAlignmentCenter
            r_msg2_main(pctLbl, "setTextColor:", initActive, 0, 0, 0);
            if (r_is_objc_ptr(clearCol)) r_msg2_main(pctLbl, "setBackgroundColor:", clearCol, 0, 0, 0);
            r_msg2_main(pctLbl, "setClipsToBounds:", 0, 0, 0, 0);
            r_msg2_main(pctLbl, "setUserInteractionEnabled:", 0, 0, 0, 0);
            r_msg2_main(container, "addSubview:", pctLbl, 0, 0, 0);
            r_msg2_main(pctLbl, "release", 0, 0, 0, 0);
        }
    } else {
        uint64_t maskTrackF = duobar_remote_arc_mask_layer(cx, cy, rad, 151.5, 388.5, ringW, sz, renderScale);
        maskProgF = duobar_remote_arc_mask_layer(cx, cy, rad, 151.5, 388.5, ringW, sz, renderScale);
        trackF = duobar_add_solid_masked_view(container, localBounds, maskTrackF, initInactive);
        progF  = duobar_add_solid_masked_view(container, localBounds, maskProgF, initActive);
    }

    // 2) 4 Cellular dot UIViews
    const double dotx[4] = {143.0, 202.0, 272.0, 331.0};
    const double doty[4] = {342.0, 372.0, 372.0, 342.0};
    double dotR = 18.0 * s;
    uint64_t dots[4] = {0, 0, 0, 0};
    for (int i = 0; i < 4; i++) {
        DuoRect64 df = { NX(dotx[i]) - dotR, NY(doty[i]) - dotR, dotR * 2.0, dotR * 2.0 };
        uint64_t da = r_msg2_main(UIViewCls, "alloc", 0, 0, 0, 0);
        uint64_t dv = r_is_objc_ptr(da)
            ? r_msg2_main_raw(da, "initWithFrame:", &df, sizeof(df), NULL, 0, NULL, 0, NULL, 0) : 0;
        if (r_is_objc_ptr(dv)) {
            r_msg2_main(dv, "setUserInteractionEnabled:", 0, 0, 0, 0);
            r_msg2_main(dv, "setBackgroundColor:", initInactive, 0, 0, 0);
            uint64_t dl = r_msg2_main(dv, "layer", 0, 0, 0, 0);
            if (r_is_objc_ptr(dl)) {
                r_msg2_main_raw(dl, "setCornerRadius:", &dotR, sizeof(dotR), NULL, 0, NULL, 0, NULL, 0);
                r_msg2_main(dl, "setMasksToBounds:", 1, 0, 0, 0);
            }
            r_msg2_main(container, "addSubview:", dv, 0, 0, 0);
            r_msg2_main(dv, "release", 0, 0, 0, 0);
            dots[i] = dv;
        }
    }

    // 3) 4 Template UIImageViews (Wi-Fi outer/mid/dot + Airplane) + 5G/4G cellular data label
    uint64_t wifi0 = duobar_add_template_part_iv(container, 0, sz, renderScale, initActive);
    uint64_t wifi1 = duobar_add_template_part_iv(container, 1, sz, renderScale, initActive);
    uint64_t wifi2 = duobar_add_template_part_iv(container, 2, sz, renderScale, initActive);
    uint64_t airIV = duobar_add_template_part_iv(container, 3, sz, renderScale, initActive);
    if (r_is_objc_ptr(airIV)) r_msg2_main(airIV, "setHidden:", 1, 0, 0, 0);

    uint64_t netLbl = 0;
    {
        double netFontSize = fmax(5.0, 108.0 * s);
        double boldWeight  = 0.4; // UIFontWeightBold
        uint64_t UILabelCls = r_class("UILabel");
        uint64_t UIFontCls  = r_class("UIFont");
        double netH = ceil(netFontSize * 1.35);
        DuoRect64 netFrame = { NX(237.0) - 105.0 * s, NY(222.0) - netH * 0.5, 210.0 * s, netH };
        uint64_t na = r_is_objc_ptr(UILabelCls) ? r_msg2_main(UILabelCls, "alloc", 0, 0, 0, 0) : 0;
        netLbl = r_is_objc_ptr(na)
            ? r_msg2_main_raw(na, "initWithFrame:", &netFrame, sizeof(netFrame), NULL, 0, NULL, 0, NULL, 0) : 0;
        if (r_is_objc_ptr(netLbl)) {
            uint64_t nFont = r_is_objc_ptr(UIFontCls)
                ? r_msg2_main_raw(UIFontCls, "systemFontOfSize:weight:",
                                  &netFontSize, sizeof(netFontSize), &boldWeight, sizeof(boldWeight),
                                  NULL, 0, NULL, 0) : 0;
            if (r_is_objc_ptr(nFont)) r_msg2_main(netLbl, "setFont:", nFont, 0, 0, 0);
            r_msg2_main(netLbl, "setTextAlignment:", 1, 0, 0, 0);
            r_msg2_main(netLbl, "setTextColor:", initActive, 0, 0, 0);
            r_msg2_main(netLbl, "setAdjustsFontSizeToFitWidth:", 1, 0, 0, 0);
            double minScale = 0.5;
            r_msg2_main_raw(netLbl, "setMinimumScaleFactor:", &minScale, sizeof(minScale), NULL, 0, NULL, 0, NULL, 0);
            if (r_is_objc_ptr(clearCol)) r_msg2_main(netLbl, "setBackgroundColor:", clearCol, 0, 0, 0);
            r_msg2_main(netLbl, "setUserInteractionEnabled:", 0, 0, 0, 0);
            r_msg2_main(netLbl, "setHidden:", 1, 0, 0, 0);
            r_msg2_main(container, "addSubview:", netLbl, 0, 0, 0);
            r_msg2_main(netLbl, "release", 0, 0, 0, 0);
        }
    }

    #undef NX
    #undef NY

    // 4) Export required properties via dynamic JSExport sub-protocols (protocol_addProperty
    // + protocol_addMethodDescription + protocol_t._extendedMethodTypes)
    const DuoBarJSPropSpec kViewProps[]  = {
        { "backgroundColor", "@", false, NULL },
        { "hidden",          "B", false, "isHidden" },
    };
    const DuoBarJSPropSpec kLabelProps[] = {
        { "text",      "@", false, NULL },
        { "textColor", "@", false, NULL },
    };
    const DuoBarJSPropSpec kIVProps[]    = {
        { "tintColor", "@", false, NULL },
    };
    const DuoBarJSPropSpec kLayerProps[] = {
        { "strokeStart", "d", false, NULL },
        { "strokeEnd",   "d", false, NULL },
        { "hidden",      "B", false, "isHidden" },
    };
    const DuoBarJSPropSpec kColorProps[] = {
        { "description", "@", true, NULL },
    };
    const DuoBarJSPropSpec kDevProps[]   = {
        { "batteryLevel", "f", true, NULL },
        { "batteryState", "q", true, NULL },
    };
    const DuoBarJSPropSpec kProcProps[]  = {
        { "lowPowerModeEnabled", "B", true, "isLowPowerModeEnabled" },
    };
    const DuoBarJSPropSpec kBarProps[]   = {
        { "currentData",           "@", true, NULL },
        { "currentAggregatedData", "@", true, NULL },
        { "foregroundColor",       "@", true, NULL },
    };
    const DuoBarJSPropSpec kDataProps[]  = {
        { "mainBatteryEntry",       "@", true, NULL },
        { "wifiEntry",              "@", true, NULL },
        { "cellularEntry",          "@", true, NULL },
        { "secondaryCellularEntry", "@", true, NULL },
        { "airplaneModeEntry",      "@", true, NULL },
    };
    const DuoBarJSPropSpec kBattProps[]  = {
        { "enabled",         "B", true, "isEnabled" },
        { "capacity",        "q", true, NULL },
        { "state",           "q", true, NULL },
        { "saverModeActive", "B", true, NULL },
    };
    const DuoBarJSPropSpec kEntryProps[] = {
        { "enabled",      "B", true, "isEnabled" },
        { "displayValue", "q", true, NULL },
        { "description",  "@", true, NULL },
    };
    const DuoBarJSPropSpec kCellProps[]  = {
        { "enabled",      "B", true, "isEnabled" },
        { "displayValue", "q", true, NULL },
        { "type",         "q", true, NULL },
        { "description",  "@", true, NULL },
    };

    duobar_export_class_properties(jsExportProto, "DuoBarJSV3View", UIViewCls, kViewProps, 2);
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Label", r_class("UILabel"), kLabelProps, 2);
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3IV", r_class("UIImageView"), kIVProps, 1);
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Layer", r_class("CAShapeLayer"), kLayerProps, 3);
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Color", UIColorCls, kColorProps, 1);
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Dev", r_class("UIDevice"), kDevProps, 2);
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Proc", r_class("NSProcessInfo"), kProcProps, 1);

    // Export both known base classes and live concrete status bar classes
    uint64_t stuiBarCls = r_class("STUIStatusBar");
    uint64_t barCls = r_is_objc_ptr(primaryBar)
        ? r_dlsym_call(R_TIMEOUT, "object_getClass", primaryBar, 0, 0, 0, 0, 0, 0, 0) : stuiBarCls;
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Bar", barCls, kBarProps, 3);
    if (r_is_objc_ptr(stuiBarCls) && stuiBarCls != barCls) {
        duobar_export_class_properties(jsExportProto, "DuoBarJSV3BarBase", stuiBarCls, kBarProps, 3);
    }

    uint64_t liveData = 0;
    if (r_is_objc_ptr(primaryBar)) {
        if (r_responds_main(primaryBar, "currentData"))
            liveData = r_msg2_main(primaryBar, "currentData", 0, 0, 0, 0);
        if (!r_is_objc_ptr(liveData) && r_responds_main(primaryBar, "currentAggregatedData"))
            liveData = r_msg2_main(primaryBar, "currentAggregatedData", 0, 0, 0, 0);
    }
    uint64_t stuiDataCls = r_class("STStatusBarData");
    if (!r_is_objc_ptr(stuiDataCls)) stuiDataCls = r_class("STUIStatusBarData");
    uint64_t dataCls = r_is_objc_ptr(liveData)
        ? r_dlsym_call(R_TIMEOUT, "object_getClass", liveData, 0, 0, 0, 0, 0, 0, 0) : stuiDataCls;
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Data", dataCls, kDataProps, 5);
    if (r_is_objc_ptr(stuiDataCls) && stuiDataCls != dataCls) {
        duobar_export_class_properties(jsExportProto, "DuoBarJSV3DataBase", stuiDataCls, kDataProps, 5);
    }

    uint64_t stuiBattCls = r_class("STStatusBarDataBatteryEntry");
    if (!r_is_objc_ptr(stuiBattCls)) stuiBattCls = r_class("STUIStatusBarDataBatteryEntry");
    uint64_t battCls = stuiBattCls;
    if (r_is_objc_ptr(liveData) && r_responds_main(liveData, "mainBatteryEntry")) {
        uint64_t b = r_msg2_main(liveData, "mainBatteryEntry", 0, 0, 0, 0);
        if (r_is_objc_ptr(b)) battCls = r_dlsym_call(R_TIMEOUT, "object_getClass", b, 0, 0, 0, 0, 0, 0, 0);
    }
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Batt", battCls, kBattProps, 4);
    if (r_is_objc_ptr(stuiBattCls) && stuiBattCls != battCls) {
        duobar_export_class_properties(jsExportProto, "DuoBarJSV3BattBase", stuiBattCls, kBattProps, 4);
    }

    // Export SystemStatus.framework (iOS 17-27 STStatusBarData*) + legacy STUIStatusBarData* + live classes
    uint64_t entryBaseCls = r_class("STStatusBarDataEntry");
    if (!r_is_objc_ptr(entryBaseCls)) entryBaseCls = r_class("STUIStatusBarDataEntry");
    if (!r_is_objc_ptr(entryBaseCls)) entryBaseCls = r_class("_UIStatusBarDataEntry");
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3EntryBase", entryBaseCls, kEntryProps, 3);

    uint64_t intEntryCls = r_class("STStatusBarDataIntegerEntry");
    if (!r_is_objc_ptr(intEntryCls)) intEntryCls = r_class("STUIStatusBarDataIntegerEntry");
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3IntEntry", intEntryCls, kEntryProps, 3);

    uint64_t wifiCls = r_class("STStatusBarDataWifiEntry");
    if (!r_is_objc_ptr(wifiCls)) wifiCls = r_class("STUIStatusBarDataWifiEntry");
    if (r_is_objc_ptr(liveData) && r_responds_main(liveData, "wifiEntry")) {
        uint64_t wObj = r_msg2_main(liveData, "wifiEntry", 0, 0, 0, 0);
        if (r_is_objc_ptr(wObj)) {
            uint64_t wc = r_dlsym_call(R_TIMEOUT, "object_getClass", wObj, 0, 0, 0, 0, 0, 0, 0);
            if (r_is_objc_ptr(wc)) wifiCls = wc;
        }
    }
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Wifi", wifiCls, kEntryProps, 3);

    uint64_t cellCls = r_class("STStatusBarDataCellularEntry");
    if (!r_is_objc_ptr(cellCls)) cellCls = r_class("STUIStatusBarDataCellularEntry");
    if (r_is_objc_ptr(liveData) && r_responds_main(liveData, "cellularEntry")) {
        uint64_t cObj = r_msg2_main(liveData, "cellularEntry", 0, 0, 0, 0);
        if (r_is_objc_ptr(cObj)) {
            uint64_t cc = r_dlsym_call(R_TIMEOUT, "object_getClass", cObj, 0, 0, 0, 0, 0, 0, 0);
            if (r_is_objc_ptr(cc)) cellCls = cc;
        }
    }
    duobar_export_class_properties(jsExportProto, "DuoBarJSV3Cell", cellCls, kCellProps, 4);

    if (r_is_objc_ptr(liveData) && r_responds_main(liveData, "airplaneModeEntry")) {
        uint64_t aObj = r_msg2_main(liveData, "airplaneModeEntry", 0, 0, 0, 0);
        if (r_is_objc_ptr(aObj)) {
            uint64_t ac = r_dlsym_call(R_TIMEOUT, "object_getClass", aObj, 0, 0, 0, 0, 0, 0, 0);
            if (r_is_objc_ptr(ac) && ac != entryBaseCls) {
                duobar_export_class_properties(jsExportProto, "DuoBarJSV3Air", ac, kEntryProps, 3);
            }
        }
    }

    // 5) Create JSContext after all JSExport protocols are attached, bind globals and evaluate script
    uint64_t ctxAlloc = r_msg2_main(JSContextCls, "alloc", 0, 0, 0, 0);
    uint64_t jsCtx = r_is_objc_ptr(ctxAlloc) ? r_msg2_main(ctxAlloc, "init", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(jsCtx)) {
        printf("[DUOBAR NATIVE] JSContext init failed\n");
        return false;
    }

    uint64_t UIDeviceCls = r_class("UIDevice");
    uint64_t uiDev = r_is_objc_ptr(UIDeviceCls) ? r_msg2_main(UIDeviceCls, "currentDevice", 0, 0, 0, 0) : 0;
    if (r_is_objc_ptr(uiDev)) {
        r_msg2_main(uiDev, "setBatteryMonitoringEnabled:", 1, 0, 0, 0);
    }
    uint64_t NSProcessInfoCls = r_class("NSProcessInfo");
    uint64_t procInfo = r_is_objc_ptr(NSProcessInfoCls)
        ? r_msg2_main(NSProcessInfoCls, "processInfo", 0, 0, 0, 0) : 0;
    uint64_t NSNumberCls = r_class("NSNumber");
    uint64_t showPctNum = r_msg2_main(NSNumberCls, "numberWithBool:", cfg.showPercent ? 1 : 0, 0, 0, 0);
    uint64_t colModeNum = r_msg2_main(NSNumberCls, "numberWithInt:", (uint64_t)cfg.colorMode, 0, 0, 0);
    uint64_t initDarkNum = r_msg2_main(NSNumberCls, "numberWithBool:", duobar_rgba_is_dark(initTint) ? 1 : 0, 0, 0, 0);

    duobar_js_set_global(jsCtx, "bar", primaryBar);
    duobar_js_set_global(jsCtx, "dev", uiDev);
    duobar_js_set_global(jsCtx, "proc", procInfo);
    duobar_js_set_global(jsCtx, "cfgShowPct", showPctNum);
    duobar_js_set_global(jsCtx, "cfgColorMode", colModeNum);
    duobar_js_set_global(jsCtx, "initDark", initDarkNum);
    duobar_js_set_global(jsCtx, "colWhite", colWhite);
    duobar_js_set_global(jsCtx, "colBlack", colBlack);
    duobar_js_set_global(jsCtx, "colCustom", colCustom);
    duobar_js_set_global(jsCtx, "colInactLight", colInactLight);
    duobar_js_set_global(jsCtx, "colInactDark", colInactDark);
    duobar_js_set_global(jsCtx, "colGreen", colGreen);
    duobar_js_set_global(jsCtx, "colYellow", colYellow);
    duobar_js_set_global(jsCtx, "colRed", colRed);
    duobar_js_set_global(jsCtx, "trackL", trackL);
    duobar_js_set_global(jsCtx, "trackR", trackR);
    duobar_js_set_global(jsCtx, "trackF", trackF);
    duobar_js_set_global(jsCtx, "progL", progL);
    duobar_js_set_global(jsCtx, "progR", progR);
    duobar_js_set_global(jsCtx, "progF", progF);
    duobar_js_set_global(jsCtx, "maskTrackL", maskTrackL);
    duobar_js_set_global(jsCtx, "maskTrackR", maskTrackR);
    duobar_js_set_global(jsCtx, "maskProgL", maskProgL);
    duobar_js_set_global(jsCtx, "maskProgR", maskProgR);
    duobar_js_set_global(jsCtx, "maskProgF", maskProgF);
    duobar_js_set_global(jsCtx, "pctLbl", pctLbl);
    duobar_js_set_global(jsCtx, "dot0", dots[0]);
    duobar_js_set_global(jsCtx, "dot1", dots[1]);
    duobar_js_set_global(jsCtx, "dot2", dots[2]);
    duobar_js_set_global(jsCtx, "dot3", dots[3]);
    duobar_js_set_global(jsCtx, "wifi0", wifi0);
    duobar_js_set_global(jsCtx, "wifi1", wifi1);
    duobar_js_set_global(jsCtx, "wifi2", wifi2);
    duobar_js_set_global(jsCtx, "airIV", airIV);
    duobar_js_set_global(jsCtx, "netLbl", netLbl);

    uint64_t jsStr = r_nsstr_retained(kDuoBarLiveJS);
    if (r_is_objc_ptr(jsStr)) {
        (void)r_msg2_main(jsCtx, "evaluateScript:", jsStr, 0, 0, 0);
        r_msg2(jsStr, "release", 0, 0, 0, 0);
    }

    uint64_t fnKey = r_nsstr_retained("duobarTick");
    uint64_t jsFn = r_is_objc_ptr(fnKey)
        ? r_msg2_main(jsCtx, "objectForKeyedSubscript:", fnKey, 0, 0, 0) : 0;
    if (r_is_objc_ptr(fnKey)) r_msg2(fnKey, "release", 0, 0, 0, 0);

    uint64_t NSArrayCls = r_class("NSArray");
    uint64_t emptyArr = r_is_objc_ptr(NSArrayCls) ? r_msg2_main(NSArrayCls, "array", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(jsFn) || !r_is_objc_ptr(emptyArr)) {
        r_msg2_main(jsCtx, "release", 0, 0, 0, 0);
        printf("[DUOBAR NATIVE] failed to resolve duobarTick JSValue\n");
        return false;
    }

    // Verify immediate first tick inside SpringBoard
    uint64_t initRes = r_msg2_main(jsFn, "callWithArguments:", emptyArr, 0, 0, 0);
    uint64_t jsExc = r_msg2_main(jsCtx, "exception", 0, 0, 0, 0);
    if (r_is_objc_ptr(jsExc)) {
        uint64_t excStr = r_msg2_main(jsExc, "toString", 0, 0, 0, 0);
        char excBuf[256] = {0};
        if (r_is_objc_ptr(excStr)) {
            uint64_t utf8 = r_msg2_main(excStr, "UTF8String", 0, 0, 0, 0);
            if (utf8) remote_read_string(utf8, excBuf, sizeof(excBuf));
        }
        printf("[DUOBAR NATIVE] JS exception: %s\n", excBuf[0] ? excBuf : "unknown");
        r_msg2_main(jsCtx, "release", 0, 0, 0, 0);
        return false;
    }

    char stateBuf[128] = {0};
    if (r_is_objc_ptr(initRes)) {
        uint64_t rs = r_msg2_main(initRes, "toString", 0, 0, 0, 0);
        uint64_t utf8 = r_is_objc_ptr(rs) ? r_msg2_main(rs, "UTF8String", 0, 0, 0, 0) : 0;
        if (utf8) remote_read_string(utf8, stateBuf, sizeof(stateBuf));
    }

    // 6) Wire NSInvocation -> [jsFn callWithArguments:@[]] + main-thread wrapper for notifications + 0.4s NSTimer
    uint64_t NSInvocationCls = r_class("NSInvocation");
    uint64_t callSel = r_sel("callWithArguments:");
    uint64_t callSig = r_msg2_main(jsFn, "methodSignatureForSelector:", callSel, 0, 0, 0);
    uint64_t tickInv = (r_is_objc_ptr(NSInvocationCls) && r_is_objc_ptr(callSig))
        ? r_msg2_main(NSInvocationCls, "invocationWithMethodSignature:", callSig, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(tickInv)) {
        r_msg2_main(jsCtx, "release", 0, 0, 0, 0);
        return false;
    }
    r_msg2_main(tickInv, "setTarget:", jsFn, 0, 0, 0);
    r_msg2_main(tickInv, "setSelector:", callSel, 0, 0, 0);
    uint64_t argBuf = r_dlsym_call(R_TIMEOUT, "malloc", 24, 0, 0, 0, 0, 0, 0, 0);
    if (!argBuf) {
        r_msg2_main(jsCtx, "release", 0, 0, 0, 0);
        return false;
    }
    if (remote_write(argBuf, &emptyArr, sizeof(emptyArr))) {
        r_msg2_main(tickInv, "setArgument:atIndex:", argBuf, 2, 0, 0);
        r_msg2_main(tickInv, "retainArguments", 0, 0, 0, 0);
    }

    // Main-thread trampoline NSInvocation for NSNotificationCenter (instant on plug/unplug/LPM/battery)
    uint64_t perfSel = r_sel("performSelectorOnMainThread:withObject:waitUntilDone:");
    uint64_t invSel  = r_sel("invoke");
    uint64_t perfSig = r_msg2_main(tickInv, "methodSignatureForSelector:", perfSel, 0, 0, 0);
    uint64_t mainInv = r_is_objc_ptr(perfSig)
        ? r_msg2_main(NSInvocationCls, "invocationWithMethodSignature:", perfSig, 0, 0, 0) : 0;
    if (r_is_objc_ptr(mainInv)) {
        r_msg2_main(mainInv, "setTarget:", tickInv, 0, 0, 0);
        r_msg2_main(mainInv, "setSelector:", perfSel, 0, 0, 0);
        struct {
            uint64_t selArg;
            uint64_t objArg;
            uint8_t  waitNo;
            uint8_t  pad[7];
        } mArgs = { invSel, 0, 0, {0} };
        if (remote_write(argBuf, &mArgs, sizeof(mArgs))) {
            r_msg2_main(mainInv, "setArgument:atIndex:", argBuf + 0,  2, 0, 0);
            r_msg2_main(mainInv, "setArgument:atIndex:", argBuf + 8,  3, 0, 0);
            r_msg2_main(mainInv, "setArgument:atIndex:", argBuf + 16, 4, 0, 0);
            r_msg2_main(mainInv, "retainArguments", 0, 0, 0, 0);
        }

        uint64_t centerCls = r_class("NSNotificationCenter");
        uint64_t center = r_is_objc_ptr(centerCls)
            ? r_msg2_main(centerCls, "defaultCenter", 0, 0, 0, 0) : 0;
        if (r_is_objc_ptr(center)) {
            const char *const kNotifNames[] = {
                "UIDeviceBatteryLevelDidChangeNotification",
                "UIDeviceBatteryStateDidChangeNotification",
                "NSProcessInfoPowerStateDidChangeNotification",
            };
            for (size_t i = 0; i < sizeof(kNotifNames) / sizeof(kNotifNames[0]); i++) {
                uint64_t nStr = r_nsstr_retained(kNotifNames[i]);
                if (r_is_objc_ptr(nStr)) {
                    r_msg2_main(center, "addObserver:selector:name:object:", mainInv, invSel, nStr, 0);
                    r_msg2(nStr, "release", 0, 0, 0, 0);
                }
            }
        }
    }
    r_free(argBuf);

    // 0.25s repeating NSTimer on NSRunLoopCommonModes for exact 1% STUIStatusBarData, Wi-Fi, Cell, Airplane & Tint
    uint64_t NSTimerCls = r_class("NSTimer");
    double interval = 0.25;
    uint8_t repeats = 1;
    uint64_t timer = r_is_objc_ptr(NSTimerCls)
        ? r_msg2_main_raw(NSTimerCls, "timerWithTimeInterval:invocation:repeats:",
                          &interval, sizeof(interval), &tickInv, sizeof(tickInv),
                          &repeats, sizeof(repeats), NULL, 0) : 0;
    if (r_is_objc_ptr(timer)) {
        uint64_t NSRunLoopCls = r_class("NSRunLoop");
        uint64_t mainRL = r_is_objc_ptr(NSRunLoopCls)
            ? r_msg2_main(NSRunLoopCls, "mainRunLoop", 0, 0, 0, 0) : 0;
        uint64_t commonMode = r_nsstr_retained("kCFRunLoopCommonModes");
        if (r_is_objc_ptr(mainRL) && r_is_objc_ptr(commonMode)) {
            r_msg2_main(mainRL, "addTimer:forMode:", timer, commonMode, 0, 0);
        }
        if (r_is_objc_ptr(commonMode)) r_msg2(commonMode, "release", 0, 0, 0, 0);
    }

    // Retain all native live engine handles via associated objects on SpringBoard UIApplication
    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, r_sel("darkswordDuoBarJSContext"), jsCtx, 1, 0, 0, 0, 0);
    r_msg2_main(jsCtx, "release", 0, 0, 0, 0);
    r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, r_sel("darkswordDuoBarTickInv"), tickInv, 1, 0, 0, 0, 0);
    if (r_is_objc_ptr(mainInv)) {
        r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, r_sel("darkswordDuoBarNotifObserver"), mainInv, 1, 0, 0, 0, 0);
    }
    if (r_is_objc_ptr(timer)) {
        r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, r_sel("darkswordDuoBarTimer"), timer, 1, 0, 0, 0, 0);
    }

    double fullAlpha = 1.0;
    r_msg2_main_raw(container, "setAlpha:", &fullAlpha, sizeof(fullAlpha), NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(container, "setHidden:", 0, 0, 0, 0);
    r_msg2_main(win, "bringSubviewToFront:", container, 0, 0, 0);
    r_msg2_main_raw(win, "setAlpha:", &fullAlpha, sizeof(fullAlpha), NULL, 0, NULL, 0, NULL, 0);
    r_msg2_main(win, "setHidden:", 0, 0, 0, 0);

    uint64_t viewsArray = duobar_remote_array_for_key(app, "darkswordDuoBarViews", true);
    duobar_record_unique(viewsArray, container);
    if (outContainerView) *outContainerView = container;

    printf("[DUOBAR NATIVE] instant SpringBoard JS engine active state=%s frame={%.1f,%.1f,%.1f,%.1f}\n",
           stateBuf[0] ? stateBuf : "?", winFrame.x, winFrame.y, winFrame.width, winFrame.height);
    return true;
}

#pragma mark - Cached Helper Live State

static pid_t gDuoHelperSBPid = 0;
static uint64_t gDuoHelperStatusBar = 0;
static uint64_t gDuoHelperImageView = 0;
static DuoRect64 gDuoHelperFrame = {0};
static DuoRGBA gDuoHelperTint = {1, 1, 1, 1};
static double gDuoHelperRenderScale = 3.0;
static uint64_t gDuoHelperAppliedVersion = 0;
static bool gDuoHelperInstalled = false;
static bool gDuoHelperHasLastStatus = false;
static int gDuoHelperLastBattPct = -1;
static BOOL gDuoHelperLastChg = NO;
static BOOL gDuoHelperLastLPM = NO;
static NSInteger gDuoHelperLastWifi = -99;
static NSInteger gDuoHelperLastCell = -99;
static BOOL gDuoHelperLastAir = NO;

#pragma mark - Public API

DuoBarConfig duobar_default_config(void)
{
    DuoBarConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.showPercent = true;
    cfg.colorMode = DuoBarColorAdaptive;
    strlcpy(cfg.customHex, "#FFFFFF", sizeof(cfg.customHex));
    cfg.scalePct = 100;
    cfg.customPosition = false;
    cfg.offsetX = 0;
    cfg.offsetY = 0;
    return cfg;
}

bool duobar_apply_in_session(DuoBarConfig cfg)
{
    uint32_t prevSettleUS = r_settle_us(0);
    if (!terminus_backend_is_helper_process()) {
        duobar_save_live_config(true, cfg);
    }

    uint64_t UIApplication = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(UIApplication)
        ? r_msg2_main(UIApplication, "sharedApplication", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(app)) {
        printf("[DUOBAR] UIApplication sharedApplication unavailable\n");
        r_settle_us(prevSettleUS);
        return false;
    }

    if (cfg.scalePct < 50) cfg.scalePct = 50;
    if (cfg.scalePct > 180) cfg.scalePct = 180;
    double scaleFactor = (double)cfg.scalePct / 100.0;
    double renderScale = 3.0;
    if (!terminus_backend_is_helper_process()) {
        double s = UIScreen.mainScreen.scale;
        if (s >= 2.0 && s <= 3.0) renderScale = s;
    } else {
        (void)duobar_load_live_config(NULL, NULL, &renderScale, NULL);
    }

    DuoBarLiveStatus status = duobar_local_battery_status();
    uint64_t hiddenArray = duobar_remote_array_for_key(app, "darkswordDuoBarHiddenViews", true);

    uint64_t bars[16];
    int barCount = duobar_collect_status_bars(app, bars, 16);
    printf("[DUOBAR] found %d STUIStatusBar instance(s)\n", barCount);

    uint64_t primaryBar = 0;
    uint64_t primaryWin = 0;
    bool haveMeasuredFrame = false;
    DuoRect64 measuredFrame = {0};
    DuoRGBA resolvedTint = duobar_rgba(1, 1, 1, 1);

    for (int i = 0; i < barCount; i++) {
        uint64_t bar = bars[i];
        uint64_t barWin = r_msg2_main(bar, "window", 0, 0, 0, 0);
        char winCN[96] = {0};
        if (r_is_objc_ptr(barWin)) duobar_remote_class_name(barWin, winCN, sizeof(winCN));

        uint64_t host = r_responds_main(bar, "foregroundView")
            ? r_msg2_main(bar, "foregroundView", 0, 0, 0, 0) : 0;
        if (!r_is_objc_ptr(host)) host = bar;

        DuoRect64 hostBounds = {0};
        if (!r_msg2_main_struct_ret(host, "bounds", &hostBounds, sizeof(hostBounds),
                                    NULL, 0, NULL, 0, NULL, 0, NULL, 0) ||
            hostBounds.width < 100.0 || hostBounds.height < 12.0) {
            continue;
        }

        duobar_read_status_from_bar(bar, &status, false);

        DuoWalkContext ctx;
        memset(&ctx, 0, sizeof(ctx));
        ctx.hiddenArray = hiddenArray;
        duobar_walk_host(host, host, hostBounds.width * 0.52, 0, &ctx);

        printf("[DUOBAR] bar[%d]=0x%llx win=%s bounds={%.1f,%.1f} glyphs=%d hasCluster=%d hasBatt=%d battH=%.1f\n",
               i, (unsigned long long)bar, winCN[0] ? winCN : "nil",
               hostBounds.width, hostBounds.height, ctx.foundGlyphCount,
               ctx.hasCluster ? 1 : 0, ctx.hasBatt ? 1 : 0, ctx.battRect.height);

        if (!haveMeasuredFrame || ctx.hasCluster) {
            double anchorH = ctx.hasBatt ? ctx.battRect.height
                           : (ctx.hasCluster ? ctx.cluster.height : 14.5);
            double minBase = (hostBounds.height >= 50.0) ? 39.0 : 35.0;
            double base = anchorH * 3.4;
            if (base < minBase) base = minBase;
            if (base > 40.0) base = 40.0;
            double sz = base * scaleFactor;
            if (sz < 12.0) sz = 12.0;
            if (sz > 64.0) sz = 64.0;

            double addX = cfg.customPosition ? (double)cfg.offsetX : 0.0;
            double addY = cfg.customPosition ? (double)cfg.offsetY : 0.0;
            double cy = (ctx.hasBatt ? (ctx.battRect.y + ctx.battRect.height * 0.5)
                        : (ctx.hasCluster ? (ctx.cluster.y + ctx.cluster.height * 0.5)
                                          : (hostBounds.height * 0.54))) - addY;
            double clusterMidX = (ctx.hasCluster && ctx.cluster.width > 1.0)
                ? (ctx.cluster.x + ctx.cluster.width * 0.5)
                : (hostBounds.width - 68.0);
            double cx = fmax(clusterMidX, hostBounds.width - 72.0) + addX;
            double maxLeft = fmax(hostBounds.width * 0.55, hostBounds.width - sz - 14.0);
            double leftX = round(fmin(maxLeft, fmax(hostBounds.width * 0.52, cx - sz * 0.5)));
            double topY = round(fmax(5.0, fmin(hostBounds.height - sz - 2.0, cy - sz * 0.5)));
            DuoRect64 hostFrame = {
                leftX, topY, round(sz), round(sz)
            };

            DuoRect64 winFrame = hostFrame;
            if (r_is_objc_ptr(barWin) && host != barWin) {
                DuoRect64 conv = {0};
                if (r_msg2_main_struct_ret(host, "convertRect:toView:", &conv, sizeof(conv),
                                           &hostFrame, sizeof(hostFrame), &barWin, sizeof(barWin),
                                           NULL, 0, NULL, 0) &&
                    duobar_rect_valid(&conv)) {
                    winFrame = conv;
                }
            }
            measuredFrame = winFrame;
            haveMeasuredFrame = true;
            primaryBar = bar;
            primaryWin = barWin;
            resolvedTint = duobar_resolve_tint_rgba(cfg, bar, ctx.sigColor, ctx.lblColor);
        }
    }

    if (!haveMeasuredFrame) {
        double screenW = 440.0, screenH = 956.0;
        if (!terminus_backend_is_helper_process()) {
            CGRect bounds = UIScreen.mainScreen.bounds;
            if (bounds.size.width > 100.0) screenW = bounds.size.width;
            if (bounds.size.height > 100.0) screenH = bounds.size.height;
        }
        double topH = (fmax(screenW, screenH) >= 852.0) ? 54.0 : 47.0;
        double sz = (topH >= 50.0 ? 40.0 : 36.0) * scaleFactor;
        if (sz < 12.0) sz = 12.0;
        if (sz > 64.0) sz = 64.0;
        double addX = cfg.customPosition ? (double)cfg.offsetX : 0.0;
        double addY = cfg.customPosition ? (double)cfg.offsetY : 0.0;
        double cx = screenW - 58.0 + addX;
        double cy = (topH * 0.56) - 2.5 - addY;
        measuredFrame = (DuoRect64){ round(cx - sz * 0.5), fmax(4.0, round(cy - sz * 0.5)), round(sz), round(sz) };
        resolvedTint = duobar_resolve_tint_rgba(cfg, 0, 0, 0);
    }

    printf("[DUOBAR] render tint=(%.2f,%.2f,%.2f,%.2f) batt=%.0f%% chg=%d lpm=%d wifi=%ld cell=%ld badge=%s air=%d frame={%.1f,%.1f,%.1f,%.1f}\n",
           resolvedTint.r, resolvedTint.g, resolvedTint.b, resolvedTint.a,
           status.batteryLevel * 100.0, status.charging ? 1 : 0, status.lowPowerMode ? 1 : 0,
           (long)status.wifiState, (long)status.cellularBars,
           status.cellularBadge[0] ? status.cellularBadge : "-",
           status.airplaneMode ? 1 : 0,
           measuredFrame.x, measuredFrame.y, measuredFrame.width, measuredFrame.height);

    uint64_t iv = 0;
    bool nativeLive = duobar_install_native_live_engine(app, primaryWin, primaryBar,
                                                        cfg, resolvedTint,
                                                        measuredFrame, renderScale, &iv);
    if (!nativeLive) {
        NSData *png = duobar_render_png(&status, cfg, resolvedTint, measuredFrame.width, renderScale);
        uint64_t remoteImg = duobar_upload_remote_image(png, renderScale, true);
        if (!r_is_objc_ptr(remoteImg)) {
            r_settle_us(prevSettleUS);
            return false;
        }

        iv = duobar_install_overlay_window(app, primaryWin, remoteImg, measuredFrame);
        r_msg2_main(remoteImg, "release", 0, 0, 0, 0);
    }

    bool ok = r_is_objc_ptr(iv);
    if (ok) {
        int hooked = duobar_suppress_stock_items(app);
        printf("[DUOBAR] suppressed %d stock item class(es) (primaryBar=0x%llx nativeLive=%d)\n",
               hooked, (unsigned long long)primaryBar, nativeLive ? 1 : 0);
        for (int i = 0; i < barCount; i++) {
            duobar_refresh_status_bar(bars[i]);
        }
        if (remote_call_duo_session_active() &&
            !terminus_backend_is_helper_client() &&
            !terminus_backend_is_helper_process()) {
            (void)remote_call_run_main_loop(250);
        }
        gDuoHelperStatusBar = primaryBar;
        gDuoHelperImageView = iv;
        gDuoHelperFrame = measuredFrame;
        gDuoHelperTint = resolvedTint;
        gDuoHelperRenderScale = renderScale;
        gDuoHelperInstalled = true;
        gDuoHelperHasLastStatus = true;
        gDuoHelperLastBattPct = (int)lroundf((float)status.batteryLevel * 100.0f);
        gDuoHelperLastChg = status.charging;
        gDuoHelperLastLPM = status.lowPowerMode;
        gDuoHelperLastWifi = status.wifiState;
        gDuoHelperLastCell = status.cellularBars;
        gDuoHelperLastAir = status.airplaneMode;
        uint64_t liveVer = 0;
        (void)duobar_load_live_config(NULL, NULL, NULL, &liveVer);
        pid_t sbPid = krw_duo_general_session_pid();
        duobar_save_applied_state(sbPid, liveVer, primaryBar, iv,
                                  measuredFrame, resolvedTint,
                                  renderScale, status, nativeLive);
    }
    r_settle_us(prevSettleUS);
    return ok;
}

bool duobar_stop_in_session(void)
{
    uint32_t prevSettleUS = r_settle_us(0);
    if (!terminus_backend_is_helper_process()) {
        duobar_save_live_config(false, duobar_default_config());
    }
    NSString *statePath = duobar_applied_state_path();
    if (statePath.length) {
        [[NSFileManager defaultManager] removeItemAtPath:statePath error:nil];
    }

    uint64_t UIApplication = r_class("UIApplication");
    uint64_t app = r_is_objc_ptr(UIApplication)
        ? r_msg2_main(UIApplication, "sharedApplication", 0, 0, 0, 0) : 0;
    if (!r_is_objc_ptr(app)) return false;

    duobar_teardown_native_live_engine(app);
    duobar_restore_stock_item_hooks(app);

    uint64_t ovKey = r_sel("darkswordDuoBarOverlayWindow");
    if (ovKey) {
        uint64_t ovWin = r_dlsym_call(R_TIMEOUT, "objc_getAssociatedObject", app, ovKey, 0, 0, 0, 0, 0, 0);
        if (r_is_objc_ptr(ovWin)) {
            uint64_t iv = r_msg2_main(ovWin, "viewWithTag:", kDuoBarImageViewTag, 0, 0, 0);
            if (r_is_objc_ptr(iv)) r_msg2_main(iv, "removeFromSuperview", 0, 0, 0, 0);
            uint64_t cont = r_msg2_main(ovWin, "viewWithTag:", kDuoBarNativeContainerTag, 0, 0, 0);
            if (r_is_objc_ptr(cont)) r_msg2_main(cont, "removeFromSuperview", 0, 0, 0, 0);
            r_msg2_main(ovWin, "setHidden:", 1, 0, 0, 0);
            r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", app, ovKey, 0, 1, 0, 0, 0, 0);
        }
    }

    uint64_t viewsArray = duobar_remote_array_for_key(app, "darkswordDuoBarViews", false);
    if (r_is_objc_ptr(viewsArray)) {
        uint64_t items[32];
        int n = r_array_items_of_class(viewsArray, 0, items, 32);
        for (int i = 0; i < n; i++) {
            r_msg2_main(items[i], "removeFromSuperview", 0, 0, 0, 0);
        }
        r_msg2(viewsArray, "removeAllObjects", 0, 0, 0, 0);
    }

    uint64_t hiddenArray = duobar_remote_array_for_key(app, "darkswordDuoBarHiddenViews", false);
    uint64_t mineKey = r_sel("darkswordDuoBarHiddenGlyph");
    if (r_is_objc_ptr(hiddenArray)) {
        uint64_t items[96];
        int n = r_array_items_of_class(hiddenArray, 0, items, 96);
        double fullAlpha = 1.0;
        for (int i = 0; i < n; i++) {
            r_msg2_main(items[i], "setHidden:", 0, 0, 0, 0);
            r_msg2_main_raw(items[i], "setAlpha:", &fullAlpha, sizeof(fullAlpha), NULL, 0, NULL, 0, NULL, 0);
            if (mineKey) {
                r_dlsym_call(R_TIMEOUT, "objc_setAssociatedObject", items[i], mineKey, 0, 1, 0, 0, 0, 0);
            }
        }
        r_msg2(hiddenArray, "removeAllObjects", 0, 0, 0, 0);
    }

    uint64_t bars[16];
    int barCount = duobar_collect_status_bars(app, bars, 16);
    for (int i = 0; i < barCount; i++) {
        duobar_refresh_status_bar(bars[i]);
    }

    if (remote_call_duo_session_active()) {
        (void)remote_call_run_main_loop(200);
    }
    gDuoHelperInstalled = false;
    gDuoHelperHasLastStatus = false;
    gDuoHelperImageView = 0;
    gDuoHelperStatusBar = 0;
    printf("[DUOBAR] stopped and restored stock glyphs\n");
    r_settle_us(prevSettleUS);
    return true;
}

void duobar_forget_remote_state(void)
{
    gDuoHelperSBPid = 0;
    gDuoHelperStatusBar = 0;
    gDuoHelperImageView = 0;
    gDuoHelperInstalled = false;
    gDuoHelperHasLastStatus = false;
    printf("[DUOBAR] forgot remote state\n");
}

#pragma mark - Apple Native Event-Driven Helper Monitor (Zero Polling)

static _Atomic bool gDuoMonitorDirty = false;
static dispatch_queue_t gDuoEventQueue = nil;
static dispatch_source_t gDuoSafetyDispatchTimer = nil;

static void duobar_schedule_live_update(void)
{
    atomic_store_explicit(&gDuoMonitorDirty, true, memory_order_release);
    if (!gDuoEventQueue) return;
    dispatch_async(gDuoEventQueue, ^{
        while (atomic_exchange_explicit(&gDuoMonitorDirty, false, memory_order_acq_rel)) {
            @autoreleasepool {
                duobar_helper_live_tick();
            }
        }
    });
}

static void DuoBarPowerSourceCallback(void *ctx)
{
    (void)ctx;
    duobar_schedule_live_update();
}

static void DuoBarDarwinNotifyCallback(CFNotificationCenterRef center,
                                       void *observer,
                                       CFStringRef name,
                                       const void *object,
                                       CFDictionaryRef userInfo)
{
    (void)center; (void)observer; (void)name; (void)object; (void)userInfo;
    duobar_schedule_live_update();
}

static void DuoBarSafetyTimerCallback(CFRunLoopTimerRef timer, void *info)
{
    (void)timer; (void)info;
    duobar_schedule_live_update();
}

static void *duobar_native_monitor_thread(void *arg)
{
    (void)arg;
    @autoreleasepool {
        CFRunLoopRef rl = CFRunLoopGetCurrent();

        // 1) Apple's native IOKit power source notifications (plug/unplug, +/-1%).
        void *h = duobar_iokit_handle();
        IOPSNotifySourceFn createSrc = h
            ? (IOPSNotifySourceFn)dlsym(h, "IOPSNotificationCreateRunLoopSource") : NULL;
        CFRunLoopSourceRef powerSrc = createSrc
            ? createSrc(DuoBarPowerSourceCallback, NULL) : NULL;
        if (powerSrc) {
            CFRunLoopAddSource(rl, powerSrc, kCFRunLoopDefaultMode);
            CFRelease(powerSrc);
        }

        // 2) Apple's Low Power Mode power state notification.
        [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoPowerStateDidChangeNotification
                                                      object:nil
                                                       queue:nil
                                                  usingBlock:^(NSNotification *note) {
            (void)note;
            duobar_schedule_live_update();
        }];

        // 3) Instant DuoBar settings change notification from Cyanide UI.
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            NULL,
            DuoBarDarwinNotifyCallback,
            CFSTR("com.darksword.duobar/prefsChanged"),
            NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);

        // 4) Direct notifyd subscriptions (delivered immediately by notifyd).
        const char *const kPowerKeys[] = {
            "com.apple.system.powersources",
            "com.apple.system.powersources.percent",
            "com.apple.system.powersources.source",
            "com.apple.system.powersources.chargelimit",
            "com.apple.system.lowpowermode",
            "com.apple.springboard.lockstate",
            "com.apple.springboard.finishedstartup",
            "com.darksword.duobar/prefsChanged",
        };
        int registeredMask = 0;
        for (size_t i = 0; i < sizeof(kPowerKeys) / sizeof(kPowerKeys[0]); i++) {
            int tok = NOTIFY_TOKEN_INVALID;
            if (notify_register_dispatch(kPowerKeys[i], &tok, gDuoEventQueue, ^(int t) {
                (void)t;
                duobar_schedule_live_update();
            }) == NOTIFY_STATUS_OK) {
                registeredMask |= (1 << (int)i);
            }
        }

        // 5) Lightweight in-process safety fallback timer (matches upstream 5s safety backup):
        // checks local IOKit/notifyd status with zero IPC cost and only opens SpringBoard if changed.
        CFRunLoopTimerRef safetyTimer = CFRunLoopTimerCreate(
            kCFAllocatorDefault,
            CFAbsoluteTimeGetCurrent() + 5.0,
            5.0,
            0,
            0,
            DuoBarSafetyTimerCallback,
            NULL);
        if (safetyTimer) {
            CFRunLoopAddTimer(rl, safetyTimer, kCFRunLoopDefaultMode);
            CFRelease(safetyTimer);
        }

        printf("[DUOBAR HELPER] native Apple IOPS monitor active (src=%d mask=0x%x)\n",
               powerSrc != NULL ? 1 : 0, registeredMask);

        CFRunLoopRun();
    }
    return NULL;
}

void duobar_helper_start_native_monitor(void)
{
    if (!terminus_backend_is_helper_process()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gDuoEventQueue = dispatch_queue_create("com.darksword.duobar.live-events",
                                               DISPATCH_QUEUE_SERIAL);
        gDuoSafetyDispatchTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER,
                                                         0, 0, gDuoEventQueue);
        if (gDuoSafetyDispatchTimer) {
            dispatch_source_set_timer(gDuoSafetyDispatchTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                                      2 * NSEC_PER_SEC,
                                      500 * NSEC_PER_MSEC);
            dispatch_source_set_event_handler(gDuoSafetyDispatchTimer, ^{
                duobar_schedule_live_update();
            });
            dispatch_resume(gDuoSafetyDispatchTimer);
        }
        pthread_t tid = NULL;
        if (pthread_create(&tid, NULL, duobar_native_monitor_thread, NULL) == 0 && tid) {
            pthread_detach(tid);
        }
    });
}

void duobar_helper_live_tick(void)
{
    if (!terminus_backend_is_helper_process()) return;

    static int gSkipLogMask = 0;
    static pthread_mutex_t gDuoHelperTickLock = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&gDuoHelperTickLock);
    @try {
        bool enabled = false;
        DuoBarConfig cfg = duobar_default_config();
        double renderScale = 3.0;
        uint64_t version = 0;
        if (!duobar_load_live_config(&enabled, &cfg, &renderScale, &version)) {
            if (!(gSkipLogMask & 1)) {
                gSkipLogMask |= 1;
                printf("[DUOBAR HELPER] idle: no live config at %s\n",
                       duobar_live_config_path().UTF8String ?: "nil");
            }
            return;
        }
        if (!enabled) {
            duobar_forget_remote_state();
            return;
        }

        NSString *statePath = duobar_applied_state_path();
        NSDictionary *applied = statePath.length
            ? [NSDictionary dictionaryWithContentsOfFile:statePath] : nil;
        if (![applied isKindOfClass:NSDictionary.class]) {
            if (!(gSkipLogMask & 2)) {
                gSkipLogMask |= 2;
                printf("[DUOBAR HELPER] waiting for applied state at %s\n",
                       statePath.UTF8String ?: "nil");
            }
            return;
        }
        NSString *curBoot = duobar_boot_session_uuid();
        NSString *savedBoot = applied[@"bootUUID"];
        if (!curBoot.length || ![savedBoot isKindOfClass:NSString.class] ||
            ![savedBoot isEqualToString:curBoot]) {
            if (!(gSkipLogMask & 4)) {
                gSkipLogMask |= 4;
                printf("[DUOBAR HELPER] idle: bootUUID mismatch cur=%s saved=%s\n",
                       curBoot.UTF8String ?: "nil",
                       [savedBoot isKindOfClass:NSString.class] ? savedBoot.UTF8String : "nil");
            }
            return;
        }

        pid_t savedSBPid = [applied[@"sbPid"] intValue];
        uint64_t savedVer = [applied[@"version"] unsignedLongLongValue];
        uint64_t savedSB = [applied[@"statusBar"] unsignedLongLongValue];
        uint64_t savedIV = [applied[@"imageView"] unsignedLongLongValue];
        double savedWidth = [applied[@"frameWidth"] doubleValue];
        int lastBattPct = [applied[@"battPct"] intValue];
        bool lastChg = [applied[@"charging"] boolValue];
        bool lastLPM = [applied[@"lpm"] boolValue];
        bool nativeLive = [applied[@"nativeLive"] boolValue];

        BOOL sessionAlreadyOpen = TerminusDuoGeneralSessionActive();
        if (sessionAlreadyOpen) {
            pid_t activePid = krw_duo_general_session_pid();
            if (savedSBPid > 1 && activePid != savedSBPid) {
                if (!(gSkipLogMask & 8)) {
                    gSkipLogMask |= 8;
                    printf("[DUOBAR HELPER] deferred: Duo session active on pid=%d (sbPid=%d)\n",
                           (int)activePid, (int)savedSBPid);
                }
                return;
            }
        }
        gSkipLogMask = 0;

        // Check in-process first before opening a SpringBoard session.
        DuoBarLiveStatus st = duobar_local_battery_status();
        int battPct = (int)lroundf((float)st.batteryLevel * 100.0f);
        static pid_t gLoggedArmedPid = 0;
        static uint64_t gLoggedArmedVer = 0;
        if (gLoggedArmedPid != savedSBPid || gLoggedArmedVer != savedVer) {
            gLoggedArmedPid = savedSBPid;
            gLoggedArmedVer = savedVer;
            printf("[DUOBAR HELPER] armed sbPid=%d ver=%llu nativeLive=%d baseline=(batt=%d%% chg=%d lpm=%d) live=(batt=%d%% chg=%d lpm=%d)\n",
                   (int)savedSBPid, (unsigned long long)savedVer, nativeLive ? 1 : 0,
                   lastBattPct, lastChg ? 1 : 0, lastLPM ? 1 : 0,
                   battPct, st.charging ? 1 : 0, st.lowPowerMode ? 1 : 0);
        }
        bool versionChanged = (savedVer != version);
        // When the native in-SpringBoard JS engine is active, SpringBoard updates
        // battery (exact 1%), charging, LPM, Wi-Fi, cell, airplane, and tint in <5ms
        // on its own — the helper only needs to intervene on settings edits or respring.
        bool sbResprung = false;
        if (nativeLive && savedSBPid > 1 && kill(savedSBPid, 0) != 0 && errno == ESRCH) {
            sbResprung = true;
        }
        bool stateToggle = !nativeLive && (st.charging != lastChg || st.lowPowerMode != lastLPM);
        bool battChanged = !nativeLive && (battPct != lastBattPct);
        if (!versionChanged && !sbResprung && !stateToggle && !battChanged) {
            return;
        }
        printf("[DUOBAR LIVE] change detected batt=%d->%d chg=%d->%d lpm=%d->%d ver=%llu->%llu respring=%d (sbOpen=%d)\n",
               lastBattPct, battPct, lastChg ? 1 : 0, st.charging ? 1 : 0,
               lastLPM ? 1 : 0, st.lowPowerMode ? 1 : 0,
               (unsigned long long)savedVer, (unsigned long long)version,
               sbResprung ? 1 : 0, sessionAlreadyOpen ? 1 : 0);

        BOOL startedByTick = NO;
        if (!sessionAlreadyOpen) {
            NSString *err = nil;
            if (!TerminusDuoGeneralSessionStart(&err)) {
                printf("[DUOBAR LIVE] session start failed: %s\n",
                       err.UTF8String ?: "unknown");
                return;
            }
            startedByTick = YES;
        }
        @try {
            pid_t sbPid = krw_duo_general_session_pid();
            if (sbPid <= 1) return;
            remote_call_set_duo_session(sbPid);

            if (sbPid != savedSBPid || versionChanged || !r_is_objc_ptr(savedIV) ||
                savedWidth < 8.0 || !r_is_objc_ptr(r_msg2_main(savedIV, "window", 0, 0, 0, 0))) {
                (void)duobar_apply_in_session(cfg);
                return;
            }

            if (r_is_objc_ptr(savedSB)) {
                CGFloat ioProbeLvl = 0;
                BOOL ioProbeChg = NO;
                bool haveIO = duobar_read_iokit_battery(&ioProbeLvl, &ioProbeChg);
                duobar_read_status_from_bar(savedSB, &st, !haveIO);
            }
            DuoRGBA tint = duobar_rgba(
                [applied[@"tintR"] doubleValue],
                [applied[@"tintG"] doubleValue],
                [applied[@"tintB"] doubleValue],
                [applied[@"tintA"] doubleValue]);
            if (tint.a <= 0.0) tint = duobar_rgba(1, 1, 1, 1);
            if (cfg.colorMode == DuoBarColorAdaptive && r_is_objc_ptr(savedSB)) {
                tint = duobar_resolve_tint_rgba(cfg, savedSB, 0, 0);
            }
            NSData *png = duobar_render_png(&st, cfg, tint, savedWidth, renderScale);
            uint64_t remoteImg = duobar_upload_remote_image(png, renderScale, false);
            if (!r_is_objc_ptr(remoteImg)) return;

            r_msg2_main(savedIV, "setImage:", remoteImg, 0, 0, 0);
            r_msg2_main(savedIV, "setNeedsDisplay", 0, 0, 0, 0);
            r_msg2_main(remoteImg, "release", 0, 0, 0, 0);
            (void)remote_call_run_main_loop(80);

            DuoRect64 f = {0, 0, savedWidth, savedWidth};
            int updatedPct = (int)lroundf((float)st.batteryLevel * 100.0f);
            duobar_save_applied_state(sbPid, version, savedSB, savedIV, f, tint, renderScale, st, false);
            printf("[DUOBAR LIVE] updated batt=%d%% chg=%d lpm=%d wifi=%ld cell=%ld air=%d\n",
                   updatedPct, st.charging ? 1 : 0, st.lowPowerMode ? 1 : 0,
                   (long)st.wifiState, (long)st.cellularBars, st.airplaneMode ? 1 : 0);
        } @finally {
            if (startedByTick) {
                TerminusDuoGeneralSessionStop();
            }
        }
    } @finally {
        pthread_mutex_unlock(&gDuoHelperTickLock);
    }
}
