#import <Foundation/Foundation.h>
#import <sys/types.h>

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

FOUNDATION_EXPORT NSNotificationName const KREAttachDidChangeNotification;

/// Posted on the main queue after an exploit run or Stop/Cleanup operation
/// finishes (whether it was started from the SwiftUI UI or from MCP
/// run_exploit/stop_exploit). EngineModel uses it to re-sync its state.
FOUNDATION_EXPORT NSNotificationName const KREExploitDidChangeNotification;

/// Shared attached-process state (used by the native UI, H5GG JS context, and MCP).
FOUNDATION_EXPORT void KRESetAttachedProcess(pid_t pid,
                                             NSString * _Nullable name);
/// Extended attach setter used by process selection: records uid, gid and the
/// kernel proc address alongside pid/name for MCP/status display.
FOUNDATION_EXPORT void KRESetAttachedProcessInfo(pid_t pid,
                                                 NSString * _Nullable name,
                                                 uint32_t uid,
                                                 uint32_t gid,
                                                 uint64_t kaddr);
FOUNDATION_EXPORT pid_t KREAttachedPID(void);
FOUNDATION_EXPORT NSString *KREAttachedName(void);
FOUNDATION_EXPORT uint32_t KREAttachedUID(void);
FOUNDATION_EXPORT uint32_t KREAttachedGID(void);
FOUNDATION_EXPORT uint64_t KREAttachedKaddr(void);
FOUNDATION_EXPORT NSString *KREEngineVersion(void);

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

FOUNDATION_EXPORT BOOL KREExploitReady(void);
FOUNDATION_EXPORT KREExploitStage KREExploitStageNow(void);
FOUNDATION_EXPORT NSString *KREExploitStageName(KREExploitStage stage);
FOUNDATION_EXPORT NSString *KREExploitSummary(void);
FOUNDATION_EXPORT NSString *KREExploitFailureText(void);
FOUNDATION_EXPORT NSString *KREKernelSlideText(void);
FOUNDATION_EXPORT NSString *KREKernelBaseText(void);
FOUNDATION_EXPORT NSString *KRECarrierText(void);

/// Kernel R/W process enumeration (allproc list, PID hash fallback). kernel_task
/// (pid 0) is excluded. Entries include pid, name, uid, gid, proc (kaddr), and
/// nameSource.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KREListProcesses(NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KREListProcessesMatching(NSString * _Nullable search,
                         NSString * _Nullable * _Nullable error);

/// Process memory read/write through the target task's page tables and the
/// 42-bit physical aperture. Writes are refused while the write gate is closed.
FOUNDATION_EXPORT BOOL KREReadMemory(pid_t pid, uint64_t address, size_t length,
                                     NSData * _Nullable * _Nullable output,
                                     NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL KREWriteMemory(pid_t pid, uint64_t address,
                                      NSData *data,
                                      NSString * _Nullable * _Nullable error);

/// vm_map region listing for a process.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KREListRegions(pid_t pid, NSString * _Nullable * _Nullable error);

/// Formats bytes as a classic hex dump.
FOUNDATION_EXPORT NSString *KREHexDump(NSData *data, uint64_t baseAddress);

/// Parses "0x1234", "1234", or "ff" into an unsigned 64-bit value.
FOUNDATION_EXPORT BOOL KREParseHexUInt64(NSString *text,
                                         uint64_t * _Nonnull value);

/// Parses "de ad be ef", "0xde 0xad 0xbe 0xef", or "deadbeef" into bytes.
FOUNDATION_EXPORT NSData * _Nullable KREParseHexBytes(NSString *text);

NS_ASSUME_NONNULL_END
