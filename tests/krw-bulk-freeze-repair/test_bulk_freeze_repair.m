// Verifies post-freeze settle, unconditional primary pointer repair, and
// stability verification against a simulated late foreign tagged store
// (#214, #291, #311, #392, #107 Family A).
#import "krw.m"
#import "krw_ane_write.m"
#import "krw_bulk.m"

@implementation KRWTransport
@end

static const uint64_t kForeignTaggedPointer = 0xf7fffe29ddfc07c0ULL;
static NSMutableDictionary<NSNumber *, NSNumber *> *gMem = nil;
static NSMutableArray<NSString *> *gEvents = nil;
static BOOL gInjectLateStoreAfterCleanSample = NO;
static BOOL gLateStorePending = NO;
static BOOL gFailPostFreezeRepair = NO;
static BOOL gFreezeIssued = NO;
static uint64_t gSimControl = 0;
static uint64_t gSimAckControl = 0;

static uint64_t ReadQ(uint64_t addr) {
    NSNumber *v = gMem[@(addr)];
    return v ? v.unsignedLongLongValue : 0;
}
static void WriteQ(uint64_t addr, uint64_t val) {
    gMem[@(addr)] = @(val);
}

@interface FreezeContext : KRWContext
- (void)resetSim:(BOOL)injectLateStore;
@end
@implementation FreezeContext
- (void)emit:(NSString *)line {
    if (line) [gEvents addObject:line];
}
- (void)selectRuntimePrimitives {}

- (void)resetSim:(BOOL)injectLateStore {
    gMem = [NSMutableDictionary dictionary];
    gEvents = [NSMutableArray array];
    self.slide = 0x3fa68000ULL;
    self.runtimeKernelBase = 0xfffffe0007004000ULL + self.slide;
    KRWTarget t = {0};
    t.hwxCPUSubtype = 5;
    t.zeroMapCount = 2;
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
    WriteQ(gSimControl + 0x18, t.bulkReadDataBase + self.slide);
    WriteQ(gSimAckControl + 0x18, t.bulkReadAckDataBase + self.slide);
    gInjectLateStoreAfterCleanSample = injectLateStore;
    gLateStorePending = NO;
    gFailPostFreezeRepair = NO;
    gFreezeIssued = NO;
    memset(&_bulk, 0, sizeof(_bulk));
}

- (BOOL)zero64AtAddress:(uint64_t)a
             loadResult:(KRWModelLoadResult **)r error:(NSError **)e {
    WriteQ(a, 0);
    return YES;
}

- (BOOL)write64MaxAtAddress:(uint64_t)a value:(uint64_t)v
                 loadResult:(KRWModelLoadResult **)r error:(NSError **)e {
    WriteQ(a, MAX(ReadQ(a), v));
    if (a == gSimControl && v == UINT64_MAX) {
        gFreezeIssued = YES;
        [gEvents addObject:@"freeze_max"];
    }
    return YES;
}

- (BOOL)write64ExactAtAddress:(uint64_t)a value:(uint64_t)v error:(NSError **)e {
    uint64_t primaryField = gSimControl + 0x18;
    if (gLateStorePending && a == primaryField) {
        // Late trailing max-carrier store lands after the clean readback and
        // before our repair store.
        WriteQ(primaryField, kForeignTaggedPointer);
        [gEvents addObject:@"late_store_landed"];
        gLateStorePending = NO;
    }
    if (gFailPostFreezeRepair && gFreezeIssued && a == primaryField) {
        gFailPostFreezeRepair = NO; // transient one-time repair store failure
        if (e) *e = [NSError errorWithDomain:@"sim" code:31 userInfo:nil];
        return NO;
    }
    WriteQ(a, v);
    if (a == primaryField) {
        [gEvents addObject:[NSString stringWithFormat:@"write_primary:%@",
                            KRWHex64(v)]];
    }
    return YES;
}

- (BOOL)copyBulkReadAcknowledgedPointer:(uint64_t *)value error:(NSError **)error {
    uint64_t ackPtr = ReadQ(_bulk.ackControl + 0x18);
    NSNumber *observed = gMem[@(ackPtr)];
    if (!observed || ackPtr == 0) {
        [gEvents addObject:@"ACK_COPYOUT_FAULT"];
        if (error) *error = [NSError errorWithDomain:@"sim" code:32 userInfo:nil];
        return NO;
    }
    uint64_t v = observed.unsignedLongLongValue;
    [gEvents addObject:[NSString stringWithFormat:@"ack_read:%@", KRWHex64(v)]];
    if (gInjectLateStoreAfterCleanSample && ackPtr == gSimControl + 0x18 &&
        !gLateStorePending) {
        gLateStorePending = YES; // land late store right after this clean sample
    }
    if (value) *value = v;
    return YES;
}
@end

static int Check(BOOL cond, const char *label) {
    printf("%s %s\n", cond ? "ok  " : "FAIL", label);
    return cond ? 0 : 1;
}

static NSUInteger EventIndex(NSArray<NSString *> *events, NSString *needle) {
    for (NSUInteger i = 0; i < events.count; i++) {
        if ([events[i] containsString:needle]) return i;
    }
    return NSUIntegerMax;
}

int main(void) { @autoreleasepool {
    int bad = 0;

    // Case 1: clean initial readback (observed == expected), then late tagged store.
    FreezeContext *c1 = class_createInstance([FreezeContext class], 0);
    [c1 resetSim:YES];
    NSError *e1 = nil;
    BOOL ok1 = [c1 beginBulkReadSessionWithError:&e1];
    uint64_t primaryField = gSimControl + 0x18;
    NSUInteger lateIdx = EventIndex(gEvents, @"late_store_landed");
    NSUInteger lastWriteIdx = 0;
    for (NSUInteger i = 0; i < gEvents.count; i++) {
        if ([gEvents[i] containsString:@"write_primary:"]) lastWriteIdx = i;
    }
    const uint64_t expectedOriginal = 0xfffffe000b6c18ecULL + 0x3fa68000ULL;
    bad += Check(ok1, "session begin succeeds with late store injection");
    bad += Check(lateIdx != NSUIntegerMax &&
                 EventIndex(gEvents, @"freeze_max") < lateIdx &&
                 lastWriteIdx > lateIdx &&
                 ReadQ(primaryField) == expectedOriginal,
                 "unconditional repair overwrites late store after clean sample");
    bad += Check(![gEvents containsObject:@"ACK_COPYOUT_FAULT"],
                 "no primary copyout saw the foreign tagged pointer");
    bad += Check([c1 endBulkReadSessionWithError:NULL] &&
                 ReadQ(primaryField) == expectedOriginal,
                 "session with late-store injection tears down with clean pointer");

    // Case 2: no fault injection -> unconditional post-freeze repair still runs.
    FreezeContext *c2 = class_createInstance([FreezeContext class], 0);
    [c2 resetSim:NO];
    NSError *e2 = nil;
    BOOL ok2 = [c2 beginBulkReadSessionWithError:&e2];
    NSUInteger freezeIdx = EventIndex(gEvents, @"freeze_max");
    NSUInteger postFreezeWriteIdx = NSUIntegerMax;
    for (NSUInteger i = 0; i < gEvents.count; i++) {
        if (i > freezeIdx && [gEvents[i] containsString:@"write_primary:"]) {
            postFreezeWriteIdx = i;
            break;
        }
    }
    bad += Check(ok2 && freezeIdx != NSUIntegerMax && postFreezeWriteIdx != NSUIntegerMax &&
                 postFreezeWriteIdx > freezeIdx,
                 "post-freeze repair runs even when initial readback matches expected");
    [c2 endBulkReadSessionWithError:NULL];

    // Case 3: repair write fails -> session fails closed, restores pointers, no fault.
    FreezeContext *c3 = class_createInstance([FreezeContext class], 0);
    [c3 resetSim:NO];
    gFailPostFreezeRepair = YES;
    NSError *e3 = nil;
    BOOL ok3 = [c3 beginBulkReadSessionWithError:&e3];
    bad += Check(!ok3 &&
                 [e3.localizedDescription containsString:@"bulk primary-cache pointer restore failed"] &&
                 ![c3 isBulkReadSessionActive] &&
                 !c3-> _bulk.restorePending &&
                 ReadQ(primaryField) == (0xfffffe000b6c18ecULL + 0x3fa68000ULL),
                 "failed post-freeze repair aborts cleanly with pointers restored");

    printf("bulk freeze repair checks %s\n", bad ? "FAILED" : "passed");
    return bad != 0;
} }
