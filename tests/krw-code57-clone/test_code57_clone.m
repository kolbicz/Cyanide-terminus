// Tests real KRWTransport loadModelData direct-to-clone fallback on ANE code 57.
#import "transport.m"

static int gDirectAttempts = 0;
static int gCloneCalls = 0;
static KRWModelOperation gLastCloneOp = 999;
static NSError *gDirectError = nil;

@interface FakeANEModel : NSObject
+ (instancetype)modelAtURL:(id)url key:(id)key;
+ (instancetype)modelAtURL:(id)url key:(id)key mpsConstants:(id)c;
- (uint64_t)programHandle;
- (uint32_t)numInputs;
- (uint32_t)numOutputs;
@end
@implementation FakeANEModel
+ (instancetype)modelAtURL:(id)url key:(id)key { return [FakeANEModel new]; }
+ (instancetype)modelAtURL:(id)url key:(id)key mpsConstants:(id)c { return nil; }
- (uint64_t)programHandle { return 0; }
- (uint32_t)numInputs { return 0; }
- (uint32_t)numOutputs { return 0; }
@end

@interface FakeANEClient : NSObject
- (BOOL)loadModel:(id)m options:(id)o qos:(unsigned int)q error:(NSError **)e;
- (BOOL)compileModel:(id)m options:(id)o qos:(unsigned int)q error:(NSError **)e;
- (id)connectionForLoadingModel:(id)m options:(id)o;
@end
@implementation FakeANEClient
- (BOOL)loadModel:(id)m options:(id)o qos:(unsigned int)q error:(NSError **)e {
    gDirectAttempts++;
    if (e) *e = gDirectError;
    return NO;
}
- (BOOL)compileModel:(id)m options:(id)o qos:(unsigned int)q error:(NSError **)e { return NO; }
- (id)connectionForLoadingModel:(id)m options:(id)o { return nil; }
@end

@interface Code57Transport : KRWTransport
@end
@implementation Code57Transport
- (NSString *)deviceCloneArchitectureName { return @"h13"; }
- (BOOL)waitForLoadCapacityWithTimeout:(NSTimeInterval)t error:(NSError **)e { return YES; }
- (BOOL)drainPendingUnloadsWithTimeout:(NSTimeInterval)t error:(NSError **)e { return YES; }
- (KRWModelLoadResult *)loadClonedModelData:(NSData *)data
                                  operation:(KRWModelOperation)operation
                                      error:(NSError **)error {
    gCloneCalls++;
    gLastCloneOp = operation;
    KRWModelLoadResult *r = [KRWModelLoadResult new];
    r.loaded = NO;
    r.programHandle = 0x7777; // marker proving clone path ran
    return r;
}
@end

static int Check(BOOL cond, const char *label) {
    printf("%s %s\n", cond ? "ok  " : "FAIL", label);
    fflush(stdout);
    return cond ? 0 : 1;
}

#import <objc/runtime.h>
static Ivar FIV(id obj, const char *name) {
    Ivar iv = NULL;
    for (Class c = [obj class]; c && !iv; c = class_getSuperclass(c)) iv = class_getInstanceVariable(c, name);
    return iv;
}
static void SetO(id obj, const char *name, id v) { object_setIvar(obj, FIV(obj, name), v); }
static id GetO(id obj, const char *name) { return object_getIvar(obj, FIV(obj, name)); }
static void SetBytes(id obj, const char *name, const void *src, size_t n) {
    memcpy((char *)(__bridge void *)obj + ivar_getOffset(FIV(obj, name)), src, n);
}
static void SetSELIv(id obj, const char *key, SEL s) { SetBytes(obj, key, &s, sizeof(s)); }
static BOOL GetBool(id obj, const char *key) {
    BOOL v = NO;
    memcpy(&v, (const char *)(__bridge void *)obj + ivar_getOffset(FIV(obj, key)), sizeof(v));
    return v;
}
static void SetB(id obj, const char *key, BOOL v) { SetBytes(obj, key, &v, sizeof(v)); }

static Code57Transport *NewTransport(void) {
    Code57Transport *t = [Code57Transport new];
    SetB(t, "_started", YES);
    SetO(t, "_heldObjects", [NSMutableArray array]);
    SetO(t, "_loadAdmissionLock", [NSLock new]);
    Class mc = [FakeANEModel class];
    SetBytes(t, "_modelClass", &mc, sizeof(mc));
    SetO(t, "_client", [FakeANEClient new]);
    SetSELIv(t, "_modelSelector", NSSelectorFromString(@"modelAtURL:key:"));
    SetSELIv(t, "_loadSelector", NSSelectorFromString(@"loadModel:options:qos:error:"));
    SetSELIv(t, "_handleSelector", NSSelectorFromString(@"programHandle"));
    SetSELIv(t, "_inputsSelector", NSSelectorFromString(@"numInputs"));
    SetSELIv(t, "_outputsSelector", NSSelectorFromString(@"numOutputs"));
    NSUInteger qos = 0x15; SetBytes(t, "_qos", &qos, sizeof(qos));
    SetO(t, "_modelDirectory", [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]);
    SetB(t, "_useCloneTransport", NO);
    SetB(t, "_cloneOnDirectFailure", NO);
    SetB(t, "_code57CloneFallbackTried", NO);
    return t;
}

int main(void) { @autoreleasepool {
    int bad = 0;
    NSData *data = [NSData dataWithBytes:"\x00\x01\x02\x03" length:4];
    NSString *ane = @"com.apple.appleneuralengine";
    gDirectError = [NSError errorWithDomain:ane code:57
        userInfo:@{NSLocalizedDescriptionKey: @"Program load failed - operation not permitted (check entitlements)"}];

    Code57Transport *t1 = NewTransport();
    gDirectAttempts = 0; gCloneCalls = 0; gLastCloneOp = 999;
    KRWModelLoadResult *r1 = [t1 loadModelData:data operation:KRWModelOperationZero error:NULL];
    bad += Check(r1.programHandle == 0x7777 && gCloneCalls == 1 && gDirectAttempts == 1 &&
                 gLastCloneOp == KRWModelOperationZero && GetBool(t1, "_useCloneTransport") &&
                 GetBool(t1, "_code57CloneFallbackTried") &&
                 [(NSString *)GetO(t1, "_cloneArchitecture") isEqualToString:@"h13"] &&
                 [(NSData *)GetO(t1, "_cloneMLIR") length] == 1917 &&
                 [(NSData *)GetO(t1, "_legacyCloneMLIR") length] == 1917,
                 "code 57 direct refusal triggers clone load once with valid MLIR");

    gDirectAttempts = 0; gCloneCalls = 0;
    [t1 loadModelData:data operation:KRWModelOperationZero error:NULL];
    bad += Check(gDirectAttempts == 0 && gCloneCalls == 1,
                 "subsequent loads stay on clone transport without direct retries");

    Code57Transport *t2 = NewTransport();
    gDirectError = [NSError errorWithDomain:ane code:4
        userInfo:@{NSLocalizedDescriptionKey: @"other load failure"}];
    gDirectAttempts = 0; gCloneCalls = 0;
    [t2 loadModelData:data operation:KRWModelOperationMaximum error:NULL];
    bad += Check(gCloneCalls == 0 && !GetBool(t2, "_useCloneTransport") && gDirectAttempts == 1,
                 "non-code-57 refusal does not trigger clone fallback");
    gDirectError = [NSError errorWithDomain:ane code:57 userInfo:nil];

    Code57Transport *t3 = NewTransport();
    SetB(t3, "_cloneOnDirectFailure", YES);
    gCloneCalls = 0; gDirectAttempts = 0;
    [t3 loadModelData:data operation:KRWModelOperationMaximum error:NULL];
    bad += Check(gDirectAttempts == 1 && gCloneCalls == 1 && !GetBool(t3, "_code57CloneFallbackTried"),
                 "cloneOnDirectFailure path handled by existing handler only");

    Code57Transport *t4 = NewTransport();
    gDirectError = [NSError errorWithDomain:ane code:6
        userInfo:@{NSLocalizedDescriptionKey: @"Program load failure (0x10004)"}];
    gCloneCalls = 0; gDirectAttempts = 0;
    KRWModelLoadResult *r4 = [t4 loadModelData:data operation:KRWModelOperationZero error:NULL];
    bad += Check(gDirectAttempts == 1 && gCloneCalls == 0 && !GetBool(t4, "_useCloneTransport") &&
                 r4.programHandle == 0,
                 "unkeyed 0x10004 reject is not retried or sent to clone");

    KRWTransport *plain = [KRWTransport new];
    bad += Check([plain deviceCloneArchitectureName] == nil,
                 "deviceCloneArchitectureName returns nil safely when ANE info absent");

    printf("code 57 clone checks %s\n", bad ? "FAILED" : "passed");
    return bad != 0;
} }
