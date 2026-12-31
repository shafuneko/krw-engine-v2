#import <Foundation/Foundation.h>
#import <sys/types.h>

#import "engine_mem.h"
#import "engine_process.h"
#import "kre_engine_runtime.h"
#import "kre_engine_util.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^KRELogBlock)(NSString *line);
typedef void (^KREProgressBlock)(NSInteger stage, NSString *detail);

/// Ordered exploit stages (KASLR -> ANE -> carrier -> layout/self-test -> ready).
typedef NS_ENUM(NSInteger, KREExploitStage) {
    KREExploitStageIdle = 0,
    KREExploitStageKASLR = 1,
    KREExploitStageANE = 2,
    KREExploitStageCarrier = 3,
    KREExploitStageLayout = 4,
    KREExploitStageReady = 5,
};

/// Posted on the main queue after an exploit run or Stop/Cleanup operation
/// finishes (whether it was started from the SwiftUI UI or from MCP
/// run_exploit/stop_exploit). EngineModel uses it to re-sync its state.
FOUNDATION_EXPORT NSNotificationName const KREExploitDidChangeNotification;

/// Runs KASLR recovery + the Terminus exploit + live 42-bit layout resolution +
/// the process-memory read self-test. Call from a background thread. Returns
/// YES when kernel R/W and the live layout are ready. The write gate stays
/// closed (read-only mode) until the user explicitly opts in.
FOUNDATION_EXPORT BOOL KRERunExploit(KRELogBlock log,
                                     KREProgressBlock _Nullable progress);

/// Restores kernel state owned by KRW, closes the write gate, clears scanner
/// results and the JS context, and releases the attached target.
FOUNDATION_EXPORT BOOL KREStopExploit(KRELogBlock log);

/// YES while a KRERunExploit/KREStopExploit operation is executing. Concurrent
/// operations are refused so the kernel session is never opened or closed
/// twice at once.
FOUNDATION_EXPORT BOOL KREExploitOperationBusy(void);

/// YES when backend A's kernel R/W session is open and the live layout is
/// resolved. The portable engine core uses `KREEngineReady()` (installed below
/// to return this same value by `engine_bridge.m`).
FOUNDATION_EXPORT BOOL KREExploitReady(void);
FOUNDATION_EXPORT KREExploitStage KREExploitStageNow(void);
FOUNDATION_EXPORT NSString *KREExploitStageName(KREExploitStage stage);
FOUNDATION_EXPORT NSString *KREExploitSummary(void);
FOUNDATION_EXPORT NSString *KREExploitFailureText(void);
FOUNDATION_EXPORT NSString *KREKernelSlideText(void);
FOUNDATION_EXPORT NSString *KREKernelBaseText(void);
FOUNDATION_EXPORT NSString *KRECarrierText(void);

NS_ASSUME_NONNULL_END
