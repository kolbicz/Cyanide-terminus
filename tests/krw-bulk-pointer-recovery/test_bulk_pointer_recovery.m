// Runs real krw_bulk.m begin/end and krw.m endBulkSessionIfActive against a
// simulated kernel cache-entry memory model with fault injection (#263, #447).
#import "krw.m"
#import "krw_ane_write.m"
#import "krw_bulk.m"

@implementation KRWTransport // transport calls are not used by simulated writes
@end

static NSMutableDictionary<NSNumber *, NSNumber *> *gSimMem = nil;
static uint64_t gSimControl = 0;
static uint64_t gSimAckControl = 0;
static uint64_t gSimOriginalData = 0;
static uint64_t gSimAckOriginalData = 0;
static BOOL gFailExactWrites = NO;
static BOOL gFailZeroRearm = NO;
static BOOL gZeroPrimaryBeforePrePrimeFailure = NO;
static BOOL gFailAckReadOnce = NO;
static BOOL gSimCopyoutFault = NO;

static uint64_t ReadSim(uint64_t addr) {
    NSNumber *v = gSimMem[@(addr)];
    return v ? v.unsignedLongLongValue : 0;
}
static void WriteSim(uint64_t addr, uint64_t value) {
    gSimMem[@(addr)] = @(value);
}

@interface SimContext : KRWContext
- (void)resetSim;
@end
@implementation SimContext
- (void)emit:(NSString *)line {}
- (void)selectRuntimePrimitives {}

- (void)resetSim {
    gSimMem = [NSMutableDictionary dictionary];
    self.slide = 0x3fa68000ULL;
    self.runtimeKernelBase = 0xfffffe0007004000ULL + self.slide;
    KRWTarget t = {0};
    t.hwxCPUSubtype = 5;
    t.zeroMapCount = 2;
    t.transientZeroWrite = NO;
    t.bulkReadControlBase = 0xfffffe000b6341e0ULL;
    t.bulkReadDataBase = 0xfffffe000b6c18ecULL;
    t.bulkReadAckControlBase = 0xfffffe000b634118ULL;
    t.bulkReadAckDataBase = 0xfffffe000b6c17f0ULL;
    t.bulkReadFlavor = 3;
    t.bulkReadCount = 4;
    t.bulkReadAckFlavor = 5;
    t.bulkReadAckCount = 12;
    t.imageSize = 0x20000000ULL;
    _target = t;
    self.ready = YES;

    gSimControl = t.bulkReadControlBase + self.slide;
    gSimAckControl = t.bulkReadAckControlBase + self.slide;
    gSimOriginalData = t.bulkReadDataBase + self.slide;
    gSimAckOriginalData = t.bulkReadAckDataBase + self.slide;
    memset(&_bulk, 0, sizeof(_bulk));
    gFailExactWrites = NO;
    gFailZeroRearm = NO;
    gZeroPrimaryBeforePrePrimeFailure = NO;
    gFailAckReadOnce = NO;
    gSimCopyoutFault = NO;
    WriteSim(gSimControl + 0x18, gSimOriginalData);
    WriteSim(gSimAckControl + 0x18, gSimAckOriginalData);
}

- (BOOL)zero64AtAddress:(uint64_t)a
            loadResult:(KRWModelLoadResult **)r error:(NSError **)e {
    WriteSim(a, 0);
    if (gFailZeroRearm) {
        if (e) *e = [NSError errorWithDomain:@"sim" code:11 userInfo:nil];
        return NO;
    }
    return YES;
}

- (BOOL)write64MaxAtAddress:(uint64_t)a value:(uint64_t)v
                 loadResult:(KRWModelLoadResult **)r error:(NSError **)e {
    WriteSim(a, MAX(ReadSim(a), v));
    return YES;
}

- (BOOL)write64ExactAtAddress:(uint64_t)a value:(uint64_t)v error:(NSError **)e {
    if (gFailExactWrites) {
        if (a == gSimControl + 0x18) WriteSim(a, 0); // zero64 landed, exact store failed
        if (e) *e = [NSError errorWithDomain:@"com.apple.appleneuralengine" code:6
            userInfo:@{NSLocalizedDescriptionKey: @"Program load failure (0x10004)"}];
        return NO;
    }
    if (gZeroPrimaryBeforePrePrimeFailure && a == gSimControl + 0x18 &&
        v == gSimOriginalData && !_bulk.active) {
        gZeroPrimaryBeforePrePrimeFailure = NO;
        WriteSim(a, 0); // zero64 landed on the global pointer, write64Max failed
        if (e) *e = [NSError errorWithDomain:@"com.apple.appleneuralengine" code:6
            userInfo:@{NSLocalizedDescriptionKey: @"Program load failure (0x10004)"}];
        return NO;
    }
    WriteSim(a, v);
    return YES;
}

- (BOOL)copyBulkReadAcknowledgedPointer:(uint64_t *)value error:(NSError **)error {
    if (gFailAckReadOnce) {
        gFailAckReadOnce = NO;
        if (error) *error = [NSError errorWithDomain:@"sim" code:12 userInfo:nil];
        return NO;
    }
    uint64_t ackPtr = ReadSim(_bulk.ackControl + 0x18);
    NSNumber *observed = gSimMem[@(ackPtr)];
    if (!observed || ackPtr == 0) {
        // Real kernel would memcpy from a NULL/wild global cache pointer.
        gSimCopyoutFault = YES;
        if (error) *error = [NSError errorWithDomain:@"sim" code:13 userInfo:nil];
        return NO;
    }
    if (value) *value = observed.unsignedLongLongValue;
    return YES;
}
@end

static int Check(BOOL cond, const char *label) {
    printf("%s %s\n", cond ? "ok  " : "FAIL", label);
    return cond ? 0 : 1;
}

int main(void) { @autoreleasepool {
    int bad = 0;

    // Scenario 1: pre-prime zero64 zeroes control+0x18 and fails; cleanup restores it.
    SimContext *s1 = class_createInstance([SimContext class], 0);
    [s1 resetSim];
    gZeroPrimaryBeforePrePrimeFailure = YES;
    NSError *err = nil;
    BOOL ok1 = [s1 beginBulkReadSessionWithError:&err];
    bad += Check(!ok1 &&
                 err.localizedDescription &&
                 [err.localizedDescription containsString:@"bulk pre-prime output pointer restore failed"] &&
                 [err.localizedDescription containsString:@"cleanup=succeeded"],
                 "pre-prime zero-then-fail reports failure with successful cleanup");
    bad += Check(ReadSim(gSimControl + 0x18) == gSimOriginalData &&
                 ReadSim(gSimAckControl + 0x18) == gSimAckOriginalData &&
                 !s1-> _bulk.active && !s1-> _bulk.restorePending,
                 "pre-prime failure leaves no NULL pointer and no restorePending");
    bad += Check(!gSimCopyoutFault, "scenario 1 caused no simulated cache copyout fault");

    // Scenario 2: persistent pre-prime failure leaves restorePending; endBulkSessionIfActive retries.
    SimContext *s2 = class_createInstance([SimContext class], 0);
    [s2 resetSim];
    gFailExactWrites = YES;
    NSError *err2 = nil;
    BOOL ok2 = [s2 beginBulkReadSessionWithError:&err2];
    bad += Check(!ok2 && !s2-> _bulk.active && s2-> _bulk.restorePending &&
                 ReadSim(gSimControl + 0x18) == 0,
                 "persistent pre-prime failure keeps restorePending and active=NO");
    // While pointers are still poisoned, ANE teardown helper must refuse (return NO).
    NSError *deinitDirtyErr = nil;
    BOOL dirtyEnd = [s2 endBulkSessionIfActiveWithError:&deinitDirtyErr];
    bad += Check(!dirtyEnd && s2-> _bulk.restorePending,
                 "endBulkSessionIfActive refuses ANE teardown while pointers unrestored");
    // Now ANE recovers: teardown helper retries restore despite active == NO.
    gFailExactWrites = NO;
    NSError *deinitErr = nil;
    BOOL cleanEnd = [s2 endBulkSessionIfActiveWithError:&deinitErr];
    bad += Check(cleanEnd &&
                 ReadSim(gSimControl + 0x18) == gSimOriginalData &&
                 ReadSim(gSimAckControl + 0x18) == gSimAckOriginalData &&
                 !s2-> _bulk.restorePending,
                 "endBulkSessionIfActive retries and restores pointers after active was cleared");

    // Scenario 3: ack redirect done, ack read fails before ackReady; both pointers restored.
    SimContext *s3 = class_createInstance([SimContext class], 0);
    [s3 resetSim];
    gFailAckReadOnce = YES;
    NSError *err3 = nil;
    BOOL ok3 = [s3 beginBulkReadSessionWithError:&err3];
    bad += Check(!ok3 &&
                 [err3.localizedDescription containsString:@"cleanup=succeeded"] &&
                 ReadSim(gSimControl + 0x18) == gSimOriginalData &&
                 ReadSim(gSimAckControl + 0x18) == gSimAckOriginalData &&
                 !s3-> _bulk.restorePending,
                 "pre-ackReady failure restores redirected ackControl+0x18 as well as primary");
    bad += Check(!gSimCopyoutFault, "scenario 3 caused no simulated cache copyout fault");

    // Scenario 4: teardown rearm fails after session established; fallback restores pointers.
    SimContext *s4 = class_createInstance([SimContext class], 0);
    [s4 resetSim];
    NSError *err4 = nil;
    BOOL begun4 = [s4 beginBulkReadSessionWithError:&err4];
    bad += Check(begun4 && s4-> _bulk.active && s4-> _bulk.ackReady,
                 "baseline bulk session begins cleanly");
    gFailZeroRearm = YES; // rearm at end of teardown fails; pointer fallback does not use zero64
    NSError *endErr4 = nil;
    BOOL ended4 = [s4 endBulkReadSessionWithError:&endErr4];
    bad += Check(!ended4 && !s4-> _bulk.active && !s4-> _bulk.restorePending &&
                 ReadSim(gSimControl + 0x18) == gSimOriginalData &&
                 ReadSim(gSimAckControl + 0x18) == gSimAckOriginalData,
                 "ordered teardown failure falls back to restoring both global pointers");
    NSError *deinitErr4 = nil;
    bad += Check([s4 endBulkSessionIfActiveWithError:&deinitErr4] && !gSimCopyoutFault,
                 "post-failure session is safe for ANE teardown and later reads");

    printf("bulk pointer recovery checks %s\n", bad ? "FAILED" : "passed");
    return bad != 0;
} }
