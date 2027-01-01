// Exercises the real installStableSocketCarrierWithError page-table walk in
// krw_socket.m against a simulated 42-bit MTE kernel memory map. The walk is
// considered to have succeeded when the error reported afterwards is our
// sentinel for the receive file-table pointer (deliberately left zero),
// which sits AFTER both mapPhysical(pagePhysical) and the shared-page alias
// marker readback.

#import "krw.m"
#import "krw_ane_write.m"
#import "krw_bulk.m"
#import "krw_socket.m"

@implementation KRWTransport
- (void)setStopReadRetriesAfterObservedStore:(BOOL)enabled { (void)enabled; }
@end

static const uint64_t kMarkerValue = UINT64_C(0x4d4255464f524947);

static const uint64_t kDescSlot = UINT64_C(0xfffffe0007000000);
static const uint64_t kCountPtrSlot = UINT64_C(0xfffffe0007000100);
static const uint64_t kCountAddr = UINT64_C(0xfffffe0007000200);
static const uint64_t kPaptPtrSlot = UINT64_C(0xfffffe0007000300);
static const uint64_t kPaptTableVA = UINT64_C(0xfffffe0007200000);
static const uint64_t kHashTableVA = UINT64_C(0xfffffe0007300000);
static const uint64_t kSelfProcVA = UINT64_C(0xfffffe0007400000);
static const uint64_t kProcROVA = UINT64_C(0xfffffe0007401000);
static const uint64_t kTaskVA = UINT64_C(0xfffffe0007402000);
static const uint64_t kMapVA = UINT64_C(0xfffffe0007403000);
static const uint64_t kPmapVA = UINT64_C(0xfffffe0007404000);

static const uint64_t kRootPA = UINT64_C(0x801000000);
static const uint64_t kL1PA = UINT64_C(0x801100000);
static const uint64_t kL2PA = UINT64_C(0x801200000);
static const uint64_t kPagePA = UINT64_C(0x802000000);

@interface SimSocketContext : KRWContext
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *mem;
@property(nonatomic, assign) uint64_t level0VA;
@property(nonatomic, assign) uint64_t level1VA;
@property(nonatomic, assign) uint64_t level2VA;
@property(nonatomic, assign) uint64_t markerVA;
@property(nonatomic, assign) uint64_t leafPhys;
@property(nonatomic, assign) uint64_t ioFailAddr;
- (void)setupTarget:(KRWTarget)t;
- (void)put64:(uint64_t)addr value:(uint64_t)value;
- (void)put32:(uint64_t)addr value:(uint32_t)value;
@end

@implementation SimSocketContext
- (void)setupTarget:(KRWTarget)t {
    _target = t;
    self.ready = YES;
    self.mem = [NSMutableDictionary dictionary];
    self.leafPhys = kPagePA;
}
- (uint64_t)slide { return 0; }
- (void)emit:(NSString *)line { (void)line; }
- (BOOL)beginBulkReadSessionWithError:(NSError **)error { return YES; }
- (BOOL)endBulkReadSessionWithError:(NSError **)error { return YES; }
- (BOOL)isBulkReadSessionActive { return YES; }
- (void)put64:(uint64_t)addr value:(uint64_t)value {
    for (unsigned i = 0; i < 8; ++i)
        self.mem[@(addr + i)] = @((value >> (i * 8)) & 0xff);
}
- (void)put32:(uint64_t)addr value:(uint32_t)value {
    for (unsigned i = 0; i < 4; ++i)
        self.mem[@(addr + i)] = @((value >> (i * 8)) & 0xff);
}
- (BOOL)readAtAddress:(uint64_t)address
               output:(void *)output
                 size:(size_t)size
                error:(NSError **)error {
    if (self.ioFailAddr && address == self.ioFailAddr) {
        if (error) *error = [NSError errorWithDomain:@"sim" code:77
            userInfo:@{NSLocalizedDescriptionKey: @"simulated read error"}];
        return NO;
    }
    if (size == sizeof(uint64_t)) {
        uint64_t val = 0;
        if (address >= self.level0VA &&
            address - self.level0VA < 0x4000) {
            val = kL1PA | 3;
        } else if (address >= self.level1VA &&
                   address - self.level1VA < 0x4000) {
            val = kL2PA | 3;
        } else if (address >= self.level2VA &&
                   address - self.level2VA < 0x4000) {
            val = self.leafPhys | 3;
        } else if (address == self.markerVA) {
            val = kMarkerValue;
        }
        if (val) {
            memcpy(output, &val, sizeof(val));
            return YES;
        }
    }
    uint8_t buf[8] = {0};
    for (size_t i = 0; i < size && i < sizeof(buf); ++i) {
        NSNumber *b = self.mem[@(address + i)];
        if (b) buf[i] = b.unsignedCharValue;
    }
    memcpy(output, buf, size);
    return YES;
}
@end

typedef struct {
    const char *name;
    uint64_t rawRootVA;
    uint64_t rootMappedVA;      // expected alias of kRootPA
    uint64_t l1Virt, l2Virt, pageVirt; // expected virtualStart values
    uint32_t rangeCount;
    BOOL padCountBytes;
    BOOL skipBadSlots;
    BOOL leaveUnmappedPage;
    uint64_t ioFailAddr;
} Scenario;

static void WriteRange(SimSocketContext *c, unsigned index,
                       uint64_t phys, uint64_t virt, uint32_t pages,
                       BOOL padBytes) {
    uint64_t e = kPaptTableVA + (uint64_t)index * 24;
    [c put64:e value:phys];
    [c put64:e + 8 value:virt];
    [c put32:e + 16 value:pages];
    if (padBytes) [c put32:e + 20 value:UINT32_C(0xa5a5a5a5)];
}

static int Check(int cond, const char *label, NSString *detail) {
    if (cond) {
        printf("ok   %s\n", label);
        return 0;
    }
    printf("FAIL %s: %s\n", label, detail.UTF8String ?: "");
    return 1;
}

static int RunScenario(Scenario s) {
    KRWTarget t;
    memset(&t, 0, sizeof(t));
    t.staticKernelBase = UINT64_C(0xfffffe000700c000); // vaBits = 42
    t.kernelUsesMTE = YES;
    t.hwxCPUSubtype = 10;
    t.socketCompatible = YES;
    t.socketPIDHashDescriptor = kDescSlot;
    t.socketApertureCountPointer = kCountPtrSlot;
    t.socketApertureTablePointer = kPaptPtrSlot;
    t.socketDebug = UINT64_C(0xfffffe0007000900);

    SimSocketContext *c = [[SimSocketContext alloc] init];
    [c setupTarget:t];
    c.ioFailAddr = s.ioFailAddr;

    // Process-hash bucket -> selfProc chain (all canonical kernel VAs).
    const uint64_t shift = 32; // mask = 0xffffffff
    uint64_t descriptor = UINT64_C(0xff00000000000000) | (shift << 48) |
        (kHashTableVA & ((UINT64_C(1) << 42) - 1));
    [c put64:kDescSlot value:descriptor];
    uint64_t mask = UINT64_MAX >> shift;
    uint64_t index = SocketPIDHash((uint32_t)getpid()) & mask;
    uint64_t link = kSelfProcVA + 0xa0;
    [c put64:kHashTableVA + index * 8 value:link];
    [c put32:link - 0x40 value:(uint32_t)getpid()];
    [c put64:kSelfProcVA + 0x18 value:kProcROVA];
    [c put64:kProcROVA + 8 value:kTaskVA];
    [c put64:kTaskVA + 0x28 value:kMapVA];
    [c put64:kMapVA + 0x58 value:kPmapVA];
    [c put64:kPmapVA value:s.rawRootVA];
    [c put64:kPmapVA + 8 value:kRootPA];

    // Aperture count pointer and live count (32-bit + upper padding).
    [c put64:kCountPtrSlot value:kCountAddr];
    [c put32:kCountAddr value:s.rangeCount];
    if (s.padCountBytes) [c put32:kCountAddr + 4 value:UINT32_C(0xdeadbeef)];
    [c put64:kPaptPtrSlot value:kPaptTableVA];

    if (s.leaveUnmappedPage) {
        WriteRange(c, 0, kRootPA, s.rootMappedVA, 2, s.padCountBytes);
        WriteRange(c, 1, kL1PA, s.l1Virt, 1, s.padCountBytes);
        WriteRange(c, 2, kL2PA, s.l2Virt, 1, s.padCountBytes);
        WriteRange(c, 3, kPagePA, s.pageVirt, 1, s.padCountBytes);
        c.leafPhys = UINT64_C(0x803000000); // unmapped page-table leaf
        c.level0VA = s.rootMappedVA;
        c.level1VA = s.l1Virt;
        c.level2VA = s.l2Virt;
    } else if (s.skipBadSlots) {
        // Slot 0: completely empty (count 0).
        WriteRange(c, 0, 0, 0, 0, s.padCountBytes);
        // Slot 1: misaligned physicalStart.
        WriteRange(c, 1, kRootPA + 0x400, s.rootMappedVA, 4, s.padCountBytes);
        // Slot 2: overlapping physical target with an invalid virtualStart;
        // must be skipped rather than aborting the scan.
        WriteRange(c, 2, kRootPA, 0x1234, 0x100, s.padCountBytes);
        // Slot 3: overlapping kPagePA with an invalid mapped span crossing
        // outside kernel VA space (virtualStart near UINT64_MAX).
        WriteRange(c, 3, kPagePA - 0x4000, UINT64_C(0xffffffffffffc000), 8,
                   s.padCountBytes);
        // Valid ranges placed after all the bad slots.
        WriteRange(c, 4, kRootPA, s.rootMappedVA, 1, s.padCountBytes);
        WriteRange(c, 5, kL1PA, s.l1Virt, 1, s.padCountBytes);
        WriteRange(c, 6, kL2PA, s.l2Virt, 1, s.padCountBytes);
        WriteRange(c, 7, kPagePA, s.pageVirt, 1, s.padCountBytes);
        // Slot 8 left zero (within rangeCount=10); slots 8..9 unused.
        c.level0VA = s.rootMappedVA;
        c.level1VA = s.l1Virt;
        c.level2VA = s.l2Virt;
        c.markerVA = s.pageVirt + 0x300;
    } else {
        WriteRange(c, 0, kRootPA, s.rootMappedVA, 2, s.padCountBytes);
        WriteRange(c, 1, kL1PA, s.l1Virt, 1, s.padCountBytes);
        WriteRange(c, 2, kL2PA, s.l2Virt, 1, s.padCountBytes);
        WriteRange(c, 3, kPagePA, s.pageVirt, 1, s.padCountBytes);
        c.level0VA = s.rootMappedVA;
        c.level1VA = s.l1Virt;
        c.level2VA = s.l2Virt;
        c.markerVA = s.pageVirt + 0x300;
    }

    NSError *err = nil;
    BOOL ok = [c openStableSocketCarrierWithError:&err];
    NSString *msg = err.localizedDescription ?: @"(no error)";
    int bad = 0;
    if (s.ioFailAddr) {
        bad += Check(!ok && [msg containsString:@"physical-aperture range start read failed"],
                     s.name, msg);
    } else if (s.leaveUnmappedPage) {
        bad += Check(!ok && [msg containsString:@"absent from aperture ranges"],
                     s.name, msg);
    } else {
        bad += Check(!ok && [msg containsString:@"process file table is not a kernel pointer"],
                     s.name, msg);
    }
    return bad;
}

int main(void) { @autoreleasepool {
    int bad = 0;

    // Direct pointer helper checks for all 16 MTE tag nibbles.
    int apOK = 1;
    for (uint64_t tag = 0; tag < 16; ++tag) {
        // Byte 7 = 0xf0 | tag, byte 6 = 0xff, byte 5 = 0xfd.
        uint64_t raw = ((0xf0ULL | tag) << 56) |
            (UINT64_C(0xfffd) << 40) | UINT64_C(0x123456000);
        if (!IsSocketAperturePointer(raw, 42)) apOK = 0;
        if (SocketMappingPointer(raw, 42, YES) != raw) apOK = 0;
        if (IsSocketAperturePointer(raw, 39)) apOK = 0;
    }
    bad += Check(apOK, "IsSocketAperturePointer accepts all tag nibbles raw and rejects 39-bit",
                 @"helper mismatch");
    bad += Check(!IsSocketAperturePointer(UINT64_C(0x05fffd0123456000), 42) &&
                 !IsSocketAperturePointer(UINT64_C(0xfffffe0123456000), 42) &&
                 IsSocketAperturePointer(UINT64_C(0xfffffd0123456000), 42),
                 "IsSocketAperturePointer rejects non-aperture addresses and accepts untagged",
                 @"helper false positive");

    bad += RunScenario((Scenario){
        .name = "baseline untagged aperture walk",
        .rawRootVA = UINT64_C(0xfffffd0000100000),
        .rootMappedVA = UINT64_C(0xfffffd0000100000),
        .l1Virt = UINT64_C(0xfffffd0000200000),
        .l2Virt = UINT64_C(0xfffffd0000300000),
        .pageVirt = UINT64_C(0xfffffd0000400000),
        .rangeCount = 4,
    });

    bad += RunScenario((Scenario){
        .name = "MTE-tagged aperture root and range virtualStart VAs",
        .rawRootVA = UINT64_C(0xf3fffd0000100000),
        .rootMappedVA = UINT64_C(0xf3fffd0000100000),
        .l1Virt = UINT64_C(0xf5fffd0000200000),
        .l2Virt = UINT64_C(0xf7fffd0000300000),
        .pageVirt = UINT64_C(0xf9fffd0000400000),
        .rangeCount = 4,
    });

    bad += RunScenario((Scenario){
        .name = "32-bit pageCount and range count ignore nonzero padding",
        .rawRootVA = UINT64_C(0xfffffd0000100000),
        .rootMappedVA = UINT64_C(0xfffffd0000100000),
        .l1Virt = UINT64_C(0xfffffd0000200000),
        .l2Virt = UINT64_C(0xfffffd0000300000),
        .pageVirt = UINT64_C(0xfffffd0000400000),
        .rangeCount = 4,
        .padCountBytes = YES,
    });

    bad += RunScenario((Scenario){
        .name = "empty, malformed, and bad-alias early slots are skipped",
        .rawRootVA = UINT64_C(0xfffffd0000100000),
        .rootMappedVA = UINT64_C(0xfffffd0000100000),
        .l1Virt = UINT64_C(0xfffffd0000200000),
        .l2Virt = UINT64_C(0xfffffd0000300000),
        .pageVirt = UINT64_C(0xfffffd0000400000),
        .rangeCount = 10,
        .padCountBytes = NO,
        .skipBadSlots = YES,
    });

    bad += RunScenario((Scenario){
        .name = "unmapped page physical still fails closed",
        .rawRootVA = UINT64_C(0xfffffd0000100000),
        .rootMappedVA = UINT64_C(0xfffffd0000100000),
        .l1Virt = UINT64_C(0xfffffd0000200000),
        .l2Virt = UINT64_C(0xfffffd0000300000),
        .pageVirt = UINT64_C(0xfffffd0000400000),
        .rangeCount = 4,
        .leaveUnmappedPage = YES,
    });

    bad += RunScenario((Scenario){
        .name = "kernel I/O read failure on aperture table entry aborts closed",
        .rawRootVA = UINT64_C(0xfffffd0000100000),
        .rootMappedVA = UINT64_C(0xfffffd0000100000),
        .l1Virt = UINT64_C(0xf5fffd0000200000),
        .l2Virt = UINT64_C(0xf7fffd0000300000),
        .pageVirt = UINT64_C(0xf9fffd0000400000),
        .rangeCount = 4,
        .ioFailAddr = kPaptTableVA + 24,
    });

    if (bad) { printf("%d socket aperture checks failed\n", bad); return 1; }
    puts("all socket aperture / PTOV range checks passed");
    return 0;
} }
