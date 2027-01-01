#import <Foundation/Foundation.h>
#import "target.h"

NS_ASSUME_NONNULL_BEGIN

// Identifies the model behavior that the transport must account for. Read
// models have a different retry rule during socket-carrier setup because a
// rejected load can still complete its mapped store.
typedef NS_ENUM(NSUInteger, KRWModelOperation) {
    KRWModelOperationZero,
    KRWModelOperationMaximum,
    KRWModelOperationExactWrite,
    KRWModelOperationRead,
};

@interface KRWModelLoadResult : NSObject
@property(nonatomic) BOOL loaded;
@property(nonatomic) BOOL exceptionRaised;
@property(nonatomic) uint64_t programHandle;
@property(nonatomic) uint32_t numInputs;
@property(nonatomic) uint32_t numOutputs;
@property(nonatomic, copy) NSString *errorChain;
@property(nonatomic, strong, nullable) NSError *loadError;
@end

@interface KRWTransport : NSObject

- (BOOL)startForTarget:(const KRWTarget *)target error:(NSError **)error;
- (nullable KRWModelLoadResult *)loadModelData:(NSData *)data
                                     operation:(KRWModelOperation)operation
                                         error:(NSError **)error;
- (BOOL)acknowledgeObservedLoadResult:(KRWModelLoadResult *)result
                                error:(NSError **)error;
- (void)setStopReadRetriesAfterObservedStore:(BOOL)enabled;
- (BOOL)drainPendingUnloadsWithTimeout:(NSTimeInterval)timeout
                                 error:(NSError **)error;

@end

// Early iOS 27 betas (for example 24A5380h) report the pinned post-store
// reject (underlying status 1 at load stage 4) with the general ANE code 6 and
// the values only in the text: "Program load failure (0x10004)".
// Other ANE code 6 errors can be genuine slot exhaustion and stay retryable.
BOOL KRWIsUnkeyedPostStoreReject(NSError * _Nullable error);

NS_ASSUME_NONNULL_END
