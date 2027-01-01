// Exercises real KRWTargetConfigure socketOptional and KRWContext
// activatePrimitiveWithError fallback behavior on clean vs unclean socket
// setup failures.
#import "krw.m"
#import "krw_ane_write.m"
#import "krw_bulk.m"

@implementation KRWTransport
@end

static BOOL gSimSocketActive = NO;
static NSString *gSimSocketError = nil;
static BOOL gSelectedPrimitives = NO;

@interface SocketSimContext : KRWContext
- (void)setupTarget:(KRWTarget)t;
@end
@implementation SocketSimContext
- (void)emit:(NSString *)line {}
- (void)selectRuntimePrimitives { gSelectedPrimitives = YES; }
- (void)setupTarget:(KRWTarget)t { _target = t; self.ready = YES; }
- (BOOL)supportsStableSocketCarrier { return _target.socketCompatible; }
- (BOOL)isStableSocketCarrierActive { return gSimSocketActive; }
- (BOOL)openStableSocketCarrierWithError:(NSError **)error {
    if (gSimSocketError) {
        if (error) *error = [NSError errorWithDomain:@"sim" code:44
            userInfo:@{NSLocalizedDescriptionKey: gSimSocketError}];
        return NO;
    }
    return YES;
}
@end

static int Check(BOOL cond, const char *label) {
    printf("%s %s\n", cond ? "ok  " : "FAIL", label);
    return cond ? 0 : 1;
}

static KRWKernelLayout BaseLayout(void) {
    KRWKernelLayout l;
    memset(&l, 0, sizeof(l));
    l.staticKernelBase = 0xfffffe000700c000ULL;
    l.imageSize = 0x5000000;
    l.aneGeneration = KRWANEGenerationH16;
    l.scratchBase = l.staticKernelBase + 0x3d00000; l.scratchSize = 0x3000;
    l.traceRingBase = l.staticKernelBase + 0x3800000;
    l.traceRingCounter = l.traceRingBase + 0x18000;
    l.hostVMInfo64ControlBase = l.staticKernelBase + 0x3c00000;
    l.hostVMInfo64DataBase = l.staticKernelBase + 0x3c10000;
    l.hostVMInfo64Size = 0x1a0;
    l.bulkReadControlBase = l.hostVMInfo64ControlBase + 0xf0;
    l.bulkReadDataBase = l.staticKernelBase + 0x3c20000;
    l.bulkReadAckControlBase = l.hostVMInfo64ControlBase + 0x28;
    l.bulkReadAckDataBase = l.staticKernelBase + 0x3c30000;
    l.socketPIDHashDescriptor = l.staticKernelBase + 0x3e00000;
    l.socketApertureCountPointer = l.staticKernelBase + 0x3e01000;
    l.socketApertureTablePointer = l.staticKernelBase + 0x3e02000;
    l.socketDebug = l.staticKernelBase + 0x3e03000;
    return l;
}

int main(void) { @autoreleasepool {
    int bad = 0;
    // Subtype 10 (H16 gen) legacy vs redirect socketOptional flags.
    KRWTarget tLegacy, tRedirect;
    KRWKernelLayout l = BaseLayout();
    l.readSinkLowPlane = 235; l.readSinkHighPlane = 236;
    l.writeLowPlane = 91; l.writeHighPlane = 92;
    l.readPostObjectLinkOffset = 0;
    NSString *err = nil;
    bad += Check(KRWTargetConfigure(&l, 10, &tLegacy, &err) && !tLegacy.socketOptional,
                 "legacy geometry sets socketOptional = NO");
    l.readSinkLowPlane = 237; l.readSinkHighPlane = 238;
    l.writeLowPlane = 93; l.writeHighPlane = 94;
    l.readPostObjectLinkOffset = 0x2710;
    bad += Check(KRWTargetConfigure(&l, 10, &tRedirect, &err) && tRedirect.socketOptional,
                 "redirect geometry sets socketOptional = YES");

    // Clean socket failure with socketOptional=YES -> falls back to ANE.
    KRWTarget cfg = tRedirect;
    cfg.socketCompatible = YES;
    SocketSimContext *c1 = class_createInstance([SocketSimContext class], 0);
    [c1 setupTarget:cfg];
    gSimSocketActive = NO;
    gSelectedPrimitives = NO;
    gSimSocketError = @"socket queue preflight marker mismatch";
    NSError *outErr = nil;
    BOOL ok1 = [c1 activatePrimitiveWithError:&outErr];
    bad += Check(ok1 && outErr == nil && !c1-> _target.socketCompatible && gSelectedPrimitives,
                 "clean optional socket failure falls back to ANE and clears socketCompatible");

    // Unclean socket failure -> must not fall back.
    for (NSString *badReason in @[@"socket cleanup failed",
                                  @"primary restore failed",
                                  @"pages retained after failure"]) {
        SocketSimContext *c2 = class_createInstance([SocketSimContext class], 0);
        [c2 setupTarget:cfg];
        gSimSocketActive = NO;
        gSimSocketError = badReason;
        NSError *e2 = nil;
        BOOL ok2 = [c2 activatePrimitiveWithError:&e2];
        bad += Check(!ok2 && e2 != nil && c2-> _target.socketCompatible,
                     "unclean socket failure fails closed without ANE fallback");
    }

    // socketOptional = NO (legacy) clean failure -> still fails as before.
    KRWTarget legacyCfg = tLegacy;
    legacyCfg.socketCompatible = YES;
    SocketSimContext *c3 = class_createInstance([SocketSimContext class], 0);
    [c3 setupTarget:legacyCfg];
    gSimSocketActive = NO;
    gSimSocketError = @"socket queue preflight marker mismatch";
    NSError *e3 = nil;
    BOOL ok3 = [c3 activatePrimitiveWithError:&e3];
    bad += Check(!ok3 && e3 != nil && c3-> _target.socketCompatible,
                 "non-optional socket failure keeps strict failure behavior");

    // Socket actually active despite reported error -> must not fall back.
    SocketSimContext *c4 = class_createInstance([SocketSimContext class], 0);
    [c4 setupTarget:cfg];
    gSimSocketActive = YES;
    gSimSocketError = @"late marker error";
    NSError *e4 = nil;
    BOOL ok4 = [c4 activatePrimitiveWithError:&e4];
    bad += Check(!ok4 && c4-> _target.socketCompatible,
                 "active socket after error never falls back to ANE");
    gSimSocketActive = NO;

    printf("socket fallback checks %s\n", bad ? "FAILED" : "passed");
    return bad != 0;
} }
