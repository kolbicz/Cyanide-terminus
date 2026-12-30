#import <Foundation/Foundation.h>
#import <JavaScriptCore/JavaScriptCore.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <ctype.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

extern const char *_protocol_getMethodTypeEncoding(Protocol *p, SEL sel,
                                                   BOOL isRequiredMethod,
                                                   BOOL isInstanceMethod);

@interface MockBattEntry : NSObject
@property (nonatomic, assign) NSInteger capacity;
@property (nonatomic, assign) NSInteger state;
@property (nonatomic, assign) BOOL saverModeActive;
@property (nonatomic, assign, getter=isEnabled) BOOL enabled;
@end

@implementation MockBattEntry
@end

@interface MockWifiEntry : NSObject
@property (nonatomic, assign, getter=isEnabled) BOOL enabled;
@property (nonatomic, assign) NSInteger displayValue;
@end

@implementation MockWifiEntry
@end

@interface MockCellEntry : NSObject
@property (nonatomic, assign, getter=isEnabled) BOOL enabled;
@property (nonatomic, assign) NSInteger displayValue;
@property (nonatomic, assign) NSInteger type;
@property (nonatomic, copy) NSString *mockDesc;
@end

@implementation MockCellEntry
- (NSString *)description {
    return self.mockDesc ?: [super description];
}
@end

@interface MockBarData : NSObject
@property (nonatomic, strong) MockBattEntry *mainBatteryEntry;
@property (nonatomic, strong) MockWifiEntry *wifiEntry;
@property (nonatomic, strong) MockCellEntry *cellularEntry;
@end

@implementation MockBarData
@end

@interface MockStatusBar : NSObject
@property (nonatomic, strong) MockBarData *currentData;
@end

@implementation MockStatusBar
@end

@interface MockLabel : NSObject
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign, getter=isHidden) BOOL hidden;
@end

@implementation MockLabel
@end

typedef struct {
    const char *name;
    const char *typeEnc;
    BOOL        readonly;
    const char *getterName;
} PropSpec;

static const char *getterSigForType(const char *t) {
    if (strcmp(t, "@") == 0) return "@16@0:8";
    if (strcmp(t, "q") == 0) return "q16@0:8";
    if (strcmp(t, "d") == 0) return "d16@0:8";
    if (strcmp(t, "f") == 0) return "f16@0:8";
    if (strcmp(t, "B") == 0) return "B16@0:8";
    return "@16@0:8";
}

static const char *setterSigForType(const char *t) {
    if (strcmp(t, "@") == 0) return "v24@0:8@16";
    if (strcmp(t, "q") == 0) return "v24@0:8q16";
    if (strcmp(t, "d") == 0) return "v24@0:8d16";
    if (strcmp(t, "f") == 0) return "v20@0:8f16";
    if (strcmp(t, "B") == 0) return "v20@0:8B16";
    return "v24@0:8@16";
}

static void exportProps(Protocol *jsExport, const char *pName, Class cls,
                        const PropSpec *props, size_t count) {
    Protocol *p = objc_allocateProtocol(pName);
    if (!p) { fprintf(stderr, "FAIL: objc_allocateProtocol %s\n", pName); exit(2); }
    protocol_addProtocol(p, jsExport);

    const char **extTypes = calloc(count * 2, sizeof(const char *));
    size_t extCount = 0;
    SEL firstSel = NULL;

    for (size_t i = 0; i < count; i++) {
        objc_property_attribute_t attrs[4];
        unsigned int ac = 0;
        attrs[ac++] = (objc_property_attribute_t){ "T", props[i].typeEnc };
        attrs[ac++] = (objc_property_attribute_t){ "N", "" };
        if (props[i].readonly) attrs[ac++] = (objc_property_attribute_t){ "R", "" };
        if (props[i].getterName) attrs[ac++] = (objc_property_attribute_t){ "G", props[i].getterName };
        protocol_addProperty(p, props[i].name, attrs, ac, YES, YES);

        const char *gName = props[i].getterName ? props[i].getterName : props[i].name;
        SEL gSel = sel_registerName(gName);
        const char *gTypes = strdup(getterSigForType(props[i].typeEnc));
        protocol_addMethodDescription(p, gSel, gTypes, YES, YES);
        extTypes[extCount++] = gTypes;
        if (!firstSel) firstSel = gSel;

        if (!props[i].readonly) {
            char sBuf[128];
            snprintf(sBuf, sizeof(sBuf), "set%c%s:", toupper((unsigned char)props[i].name[0]), props[i].name + 1);
            SEL sSel = sel_registerName(sBuf);
            const char *sTypes = strdup(setterSigForType(props[i].typeEnc));
            protocol_addMethodDescription(p, sSel, sTypes, YES, YES);
            extTypes[extCount++] = sTypes;
        }
    }

    // Populate protocol_t::_extendedMethodTypes (offset 0x48 on 64-bit Apple objc4)
    // before objc_registerProtocol so _protocol_getMethodTypeEncoding / JSC JSWrapperMap resolve them.
    uint8_t *rawProto = (__bridge void *)p;
    uint32_t protoSize = 0;
    memcpy(&protoSize, rawProto + 0x40, sizeof(protoSize));
    if (protoSize < 0x50) {
        fprintf(stderr, "FAIL: unexpected protocol_t.size=%u for %s\n", protoSize, pName);
        exit(3);
    }
    memcpy(rawProto + 0x48, &extTypes, sizeof(extTypes));

    objc_registerProtocol(p);
    const char *chk = firstSel ? _protocol_getMethodTypeEncoding(p, firstSel, YES, YES) : NULL;
    if (!chk) {
        fprintf(stderr, "FAIL: _protocol_getMethodTypeEncoding returned NULL for %s.%s\n",
                pName, firstSel ? sel_getName(firstSel) : "nil");
        exit(4);
    }
    class_addProtocol(cls, p);
}

int main(void) {
    @autoreleasepool {
        JSContext *ctx = [[JSContext alloc] init];
        Protocol *jsExport = objc_getProtocol("JSExport");
        if (!jsExport) {
            fprintf(stderr, "FAIL: objc_getProtocol(\"JSExport\") returned NULL\n");
            return 10;
        }

        const PropSpec barProps[]  = { { "currentData", "@", YES, NULL } };
        const PropSpec dataProps[] = {
            { "mainBatteryEntry", "@", YES, NULL },
            { "wifiEntry", "@", YES, NULL },
            { "cellularEntry", "@", YES, NULL },
        };
        const PropSpec battProps[] = {
            { "enabled", "B", YES, "isEnabled" },
            { "capacity", "q", YES, NULL },
            { "state", "q", YES, NULL },
            { "saverModeActive", "B", YES, NULL },
        };
        const PropSpec entryProps[] = {
            { "enabled", "B", YES, "isEnabled" },
            { "displayValue", "q", YES, NULL },
        };
        const PropSpec cellProps[] = {
            { "enabled", "B", YES, "isEnabled" },
            { "displayValue", "q", YES, NULL },
            { "type", "q", YES, NULL },
            { "description", "@", YES, NULL },
        };
        const PropSpec lblProps[]  = {
            { "text", "@", NO, NULL },
            { "hidden", "B", NO, "isHidden" },
        };
        const PropSpec layProps[]  = {
            { "strokeStart", "d", NO, NULL },
            { "strokeEnd", "d", NO, NULL },
            { "hidden", "B", NO, "isHidden" },
        };

        exportProps(jsExport, "TestDuoBarPBar",  [MockStatusBar class], barProps, 1);
        exportProps(jsExport, "TestDuoBarPData", [MockBarData class], dataProps, 3);
        exportProps(jsExport, "TestDuoBarPBatt", [MockBattEntry class], battProps, 4);
        exportProps(jsExport, "TestDuoBarPWifi", [MockWifiEntry class], entryProps, 2);
        exportProps(jsExport, "TestDuoBarPCell", [MockCellEntry class], cellProps, 4);
        exportProps(jsExport, "TestDuoBarPLbl",  [MockLabel class], lblProps, 2);
        exportProps(jsExport, "TestDuoBarPLay",  [CAShapeLayer class], layProps, 3);

        MockBattEntry *batt = [MockBattEntry new];
        batt.enabled = YES;
        batt.capacity = 37;
        batt.state = 1;
        batt.saverModeActive = NO;

        MockWifiEntry *wifi = [MockWifiEntry new];
        wifi.enabled = YES;
        wifi.displayValue = 3;

        MockCellEntry *cell = [MockCellEntry new];
        cell.enabled = YES;
        cell.displayValue = 3;
        cell.type = 10; // 5G
        cell.mockDesc = @"<STStatusBarDataCellularEntry: 0x1; enabled = YES; type = 5G; string = Orange F; displayValue = 3>";

        MockBarData *data = [MockBarData new];
        data.mainBatteryEntry = batt;
        data.wifiEntry = wifi;
        data.cellularEntry = cell;

        MockStatusBar *bar = [MockStatusBar new];
        bar.currentData = data;

        MockLabel *lbl = [MockLabel new];
        MockLabel *netLbl = [MockLabel new];
        netLbl.hidden = YES;
        CAShapeLayer *layer = [CAShapeLayer layer];
        layer.actions = @{ @"strokeStart": [NSNull null], @"strokeEnd": [NSNull null] };

        ctx[@"bar"] = bar;
        ctx[@"lbl"] = lbl;
        ctx[@"netLbl"] = netLbl;
        ctx[@"layer"] = layer;

        [ctx evaluateScript:
            @"var tickCount = 0;\n"
             "var _CT = {5:'4G',6:'LTE',10:'5G',11:'5G+'};\n"
             "function _cb(c) {\n"
             "  if (!c || !c.enabled) return '';\n"
             "  var d = (typeof c.description === 'string') ? c.description : '';\n"
             "  var m = d.match(/\\btype\\s*=\\s*([A-Za-z0-9+\\-]+)/);\n"
             "  if (m && m[1] && !/^\\d+$/.test(m[1]) && m[1].toLowerCase() !== 'none') return m[1];\n"
             "  return _CT[c.type] || '';\n"
             "}\n"
             "function duobarTick() {\n"
             "  tickCount++;\n"
             "  var d = bar.currentData;\n"
             "  var b = d.mainBatteryEntry;\n"
             "  var pct = b.capacity;\n"
             "  lbl.text = String(pct);\n"
             "  layer.strokeEnd = pct / 100.0;\n"
             "  layer.hidden = (pct <= 0);\n"
             "  var w = d.wifiEntry;\n"
             "  var c = d.cellularEntry;\n"
             "  if (w && w.enabled) {\n"
             "    netLbl.hidden = true;\n"
             "  } else if (c && c.enabled) {\n"
             "    var s = _cb(c);\n"
             "    netLbl.hidden = (s.length === 0);\n"
             "    if (s.length) netLbl.text = s;\n"
             "  }\n"
             "  return pct + '|' + b.state + '|' + (b.saverModeActive ? 1 : 0) + '|' + (b.enabled ? 1 : 0);\n"
             "}\n"];
        if (ctx.exception) {
            fprintf(stderr, "FAIL: eval exc=%s\n", [[ctx.exception toString] UTF8String]);
            return 11;
        }

        JSValue *fn = ctx[@"duobarTick"];
        NSArray *empty = @[];
        JSValue *res = [fn callWithArguments:empty];
        if (ctx.exception) {
            fprintf(stderr, "FAIL: call exc=%s\n", [[ctx.exception toString] UTF8String]);
            return 12;
        }
        if (![[res toString] isEqualToString:@"37|1|0|1"]) {
            fprintf(stderr, "FAIL: res=%s expected=37|1|0|1\n", [[res toString] UTF8String]);
            return 13;
        }
        if (layer.hidden) {
            fprintf(stderr, "FAIL: layer.hidden should be NO\n");
            return 13;
        }
        if (![lbl.text isEqualToString:@"37"]) {
            fprintf(stderr, "FAIL: lbl=%s expected=37\n", lbl.text.UTF8String ?: "nil");
            return 14;
        }
        if (fabs(layer.strokeEnd - 0.37) >= 0.001) {
            fprintf(stderr, "FAIL: strokeEnd=%f expected=0.37\n", layer.strokeEnd);
            return 15;
        }

        if (!netLbl.hidden) {
            fprintf(stderr, "FAIL: netLbl should be hidden while Wi-Fi is connected\n");
            return 15;
        }

        SEL callSel = @selector(callWithArguments:);
        NSInvocation *tickInv = [NSInvocation invocationWithMethodSignature:[fn methodSignatureForSelector:callSel]];
        [tickInv setTarget:fn];
        [tickInv setSelector:callSel];
        [tickInv setArgument:&empty atIndex:2];
        [tickInv retainArguments];

        SEL perfSel = @selector(performSelectorOnMainThread:withObject:waitUntilDone:);
        SEL invSel = @selector(invoke);
        NSInvocation *mainInv = [NSInvocation invocationWithMethodSignature:[tickInv methodSignatureForSelector:perfSel]];
        [mainInv setTarget:tickInv];
        [mainInv setSelector:perfSel];
        id nilObj = nil;
        BOOL waitNo = NO;
        [mainInv setArgument:&invSel atIndex:2];
        [mainInv setArgument:&nilObj atIndex:3];
        [mainInv setArgument:&waitNo atIndex:4];
        [mainInv retainArguments];

        [[NSNotificationCenter defaultCenter] addObserver:mainInv
                                                 selector:invSel
                                                     name:@"TestDuoBarPowerNotif"
                                                   object:nil];

        NSTimer *timer = [NSTimer timerWithTimeInterval:0.05 invocation:tickInv repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:@"kCFRunLoopCommonModes"];

        batt.capacity = 38;
        batt.saverModeActive = YES;
        wifi.enabled = NO;
        dispatch_async(dispatch_get_global_queue(0, 0), ^{
            [[NSNotificationCenter defaultCenter] postNotificationName:@"TestDuoBarPowerNotif" object:nil];
        });

        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
        if (netLbl.hidden || ![netLbl.text isEqualToString:@"5G"]) {
            fprintf(stderr, "FAIL: expected netLbl=5G when wifi off (hidden=%d text=%s)\n",
                    netLbl.hidden ? 1 : 0, netLbl.text.UTF8String ?: "nil");
            return 17;
        }

        cell.type = 5;
        cell.mockDesc = @"<STStatusBarDataCellularEntry: 0x1; enabled = YES; type = 5; string = Orange F>";
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.12]];
        [timer invalidate];
        [[NSNotificationCenter defaultCenter] removeObserver:mainInv];

        if (ctx.exception) {
            fprintf(stderr, "FAIL: post-tick exc=%s\n", [[ctx.exception toString] UTF8String]);
            return 16;
        }
        if (![lbl.text isEqualToString:@"38"]) {
            fprintf(stderr, "FAIL: post-tick lbl=%s expected=38\n", lbl.text.UTF8String ?: "nil");
            return 17;
        }
        if (netLbl.hidden || ![netLbl.text isEqualToString:@"4G"]) {
            fprintf(stderr, "FAIL: expected netLbl=4G on type fallback (hidden=%d text=%s)\n",
                    netLbl.hidden ? 1 : 0, netLbl.text.UTF8String ?: "nil");
            return 17;
        }
        if (fabs(layer.strokeEnd - 0.38) >= 0.001) {
            fprintf(stderr, "FAIL: post-tick strokeEnd=%f expected=0.38\n", layer.strokeEnd);
            return 18;
        }
        if ([ctx[@"tickCount"] toInt32] < 3) {
            fprintf(stderr, "FAIL: tickCount=%d expected>=3\n", [ctx[@"tickCount"] toInt32]);
            return 19;
        }
        printf("PASS: DuoBar native JSC JSExport + 5G/4G fallback + NSInvocation + NSTimer runtime test (ticks=%d, pct=%s, net=%s)\n",
               [ctx[@"tickCount"] toInt32], lbl.text.UTF8String, netLbl.text.UTF8String);
    }
    return 0;
}
