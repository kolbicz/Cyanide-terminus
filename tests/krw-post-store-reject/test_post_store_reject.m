// Exercises the real KRWIsUnkeyedPostStoreReject, expectedFailResult, and
// zero64AtAddress against simulated early-beta ANE post-store errors (#447).
#import "krw.m"
#import "krw_ane_write.m"

@interface KRWContext (PostStoreRejectTestPrivate)
- (BOOL)expectedFailResult:(KRWModelLoadResult *)result
                        op:(NSString *)op
                     error:(NSError **)error;
@end

static KRWModelLoadResult *gFakeResult = nil;
static NSUInteger gLoadCalls = 0;

@interface FakeTransport : KRWTransport
@end
@implementation FakeTransport
- (KRWModelLoadResult *)loadModelData:(NSData *)data
                            operation:(KRWModelOperation)operation
                                error:(NSError **)error {
    gLoadCalls++;
    return gFakeResult;
}
@end

@interface TestContext : KRWContext
@end
@implementation TestContext
- (void)useTarget:(const KRWTarget *)p templateData:(NSData *)t {
    _target = *p;
    _zeroTemplate = t;
    _zeroMapLayout.pairCount = 1;
    _zeroMapLayout.lowMapFileOffsets[0] = 0x100;
    _zeroMapLayout.highMapFileOffsets[0] = 0x500;
    _zeroMapLayoutReady = YES;
    _transport = [FakeTransport new];
    self.scratchAddress = 0xffffffe100010000ULL;
    self.ready = YES;
}
- (void)emit:(NSString *)line {}
- (BOOL)checkExpected:(KRWModelLoadResult *)result error:(NSError **)error {
    return [self expectedFailResult:result op:@"test" error:error];
}
@end

static int Check(BOOL cond, const char *label) {
    printf("%s %s\n", cond ? "ok  " : "FAIL", label);
    return cond ? 0 : 1;
}

static NSError *MakeError(NSString *domain, NSInteger code,
                          NSString *desc, NSDictionary *userInfoExtra) {
    NSMutableDictionary *ui = [NSMutableDictionary dictionary];
    if (desc) ui[NSLocalizedDescriptionKey] = desc;
    if (userInfoExtra) [ui addEntriesFromDictionary:userInfoExtra];
    return [NSError errorWithDomain:domain code:code userInfo:ui];
}

static KRWModelLoadResult *MakeResult(NSError *loadError) {
    KRWModelLoadResult *r = [KRWModelLoadResult new];
    r.loaded = NO;
    r.exceptionRaised = NO;
    r.programHandle = 0;
    r.loadError = loadError;
    r.errorChain = loadError.description;
    return r;
}

static void WriteU32(uint8_t *bytes, NSUInteger off, uint32_t v) {
    memcpy(bytes + off, &v, 4);
}

int main(void) { @autoreleasepool {
    NSString *ane = @"com.apple.appleneuralengine";
    NSError *unkeyed = MakeError(ane, 6, @"Program load failure (0x10004)", nil);
    NSError *slotFull = MakeError(ane, 6, @"createProgramInstance failed (no slots)", nil);
    NSError *keyed = MakeError(ane, 53, @"post-store reject", @{
        @"_ANEErrorUnderlyingStatus": @1, @"_ANEErrorLoadStage": @4
    });
    NSError *otherDomain = MakeError(@"com.example.other", 6, @"failed (0x10004)", nil);
    NSError *wrapped = MakeError(ane, 4, @"load wrapper failed",
        @{NSUnderlyingErrorKey: unkeyed});

    int bad = 0;
    bad += Check(KRWIsUnkeyedPostStoreReject(unkeyed),
                 "code 6 with (0x10004) and no userInfo is unkeyed post-store reject");
    bad += Check(KRWIsUnkeyedPostStoreReject(wrapped),
                 "unkeyed post-store reject is found through underlying chain");
    bad += Check(!KRWIsUnkeyedPostStoreReject(slotFull),
                 "plain ANE code 6 slot exhaustion is not post-store reject");
    bad += Check(!KRWIsUnkeyedPostStoreReject(keyed),
                 "keyed code 53 reject is not unkeyed predicate");
    bad += Check(!KRWIsUnkeyedPostStoreReject(otherDomain),
                 "0x10004 text in another error domain is rejected");
    bad += Check(!KRWIsUnkeyedPostStoreReject(nil), "nil error is rejected");

    // Minimal one-map zero template that satisfies zero64AtAddress checks.
    NSMutableData *tmpl = [NSMutableData dataWithLength:0x1000];
    uint8_t *bytes = tmpl.mutableBytes;
    WriteU32(bytes, 0x100 + 0x34, 0x00080002);
    WriteU32(bytes, 0x500 + 0x34, 0x00080001);
    WriteU32(bytes, 0x100 + 0x64, 105);
    WriteU32(bytes, 0x500 + 0x64, 106);

    KRWTarget t = {0};
    t.hwxCPUSubtype = 5;
    t.zeroMapCount = 1;
    t.zeroTemplateSize = 0x1000;
    t.zeroTemplate = "test_zero_template";
    TestContext *ctx = class_createInstance([TestContext class], 0);
    [ctx useTarget:&t templateData:tmpl];
    const uint64_t targetAddr = 0xffffffe1d64497c8ULL;

    gFakeResult = MakeResult(unkeyed);
    NSError *error = nil;
    gLoadCalls = 0;
    BOOL ok = [ctx zero64AtAddress:targetAddr error:&error];
    bad += Check(ok && error == nil && gLoadCalls == 1,
                 "zero64AtAddress accepts unkeyed (0x10004) reject without retrying");

    bad += Check([ctx checkExpected:MakeResult(keyed) error:NULL],
                 "keyed 53 status 1 stage 4 reject still accepted");

    KRWModelLoadResult *r = MakeResult(unkeyed);
    r.programHandle = 42;
    bad += Check(![ctx checkExpected:r error:NULL],
                 "handle != 0 is not accepted even with (0x10004)");

    r = MakeResult(unkeyed);
    r.loaded = YES;
    bad += Check(![ctx checkExpected:r error:NULL],
                 "loaded == YES is not accepted");

    r = MakeResult(unkeyed);
    r.exceptionRaised = YES;
    bad += Check(![ctx checkExpected:r error:NULL],
                 "exceptionRaised is not accepted");

    bad += Check(![ctx checkExpected:MakeResult(slotFull) error:NULL],
                 "slot-exhaustion code 6 is not accepted as post-store failure");

    printf("post-store reject checks %s\n", bad ? "FAILED" : "passed");
    return bad != 0;
} }
