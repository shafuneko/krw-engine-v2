#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

/// Global write gate. Defaults to NO (read-only mode). While NO, KREPMWrite
/// refuses every write. Only an explicit user opt-in may enable it.
FOUNDATION_EXPORT void KRESetWriteAccess(BOOL enabled);
FOUNDATION_EXPORT BOOL KREWriteAccessEnabled(void);

/// Reads `length` bytes from user virtual address `address` in process `pid`
/// using the active `KREKernelBackend`: target task -> vm_map -> pmap ->
/// 42-bit page-table walk, then the physical aperture for the data page. Fails
/// closed on any invalid descriptor. Also accepts a canonical kernel address
/// for direct kernel reads.
FOUNDATION_EXPORT BOOL KREPMRead(pid_t pid,
                                 uint64_t address,
                                 size_t length,
                                 NSData * _Nullable * _Nullable output,
                                 NSString * _Nullable * _Nullable error);

/// Writes `data` to user virtual address `address` in process `pid` through
/// the same page-table walk and physical aperture, then reads the bytes back
/// and verifies them. Refused while the write gate is closed (read-only mode).
FOUNDATION_EXPORT BOOL KREPMWrite(pid_t pid,
                                  uint64_t address,
                                  NSData *data,
                                  NSString * _Nullable * _Nullable error);

/// Batch read of small (1..8 byte) values at `count` user addresses using one
/// resolved task/pmap context. `output8` has a stride of 8 bytes per entry and
/// `ok` receives 1 for each address that read successfully, 0 otherwise.
FOUNDATION_EXPORT void KREPMReadBatch(pid_t pid,
                                      const uint64_t *addresses,
                                      size_t count,
                                      size_t size,
                                      uint8_t * _Nullable output8,
                                      uint8_t * _Nullable ok);

/// Reads a private marker in this app through the pm path to prove the live
/// task/pmap/aperture chain.
FOUNDATION_EXPORT BOOL KREPMSelfTest(NSString * _Nullable * _Nullable error);

/// Runs only the write/readback self-test on this app's own marker. Callers
/// must have enabled write access first.
FOUNDATION_EXPORT BOOL KREPMWriteSelfTest(NSString * _Nullable * _Nullable error);

/// Lists vm_map regions of `pid`. Each dictionary contains:
///   @"start" NSNumber (uint64), @"end" NSNumber (uint64), @"size" NSNumber
///   @"prot" NSNumber (vm_prot bits), @"protString" NSString ("rw-", "r-x", ...)
///   @"isSubMap" NSNumber (BOOL)
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KRERegions(pid_t pid, NSString * _Nullable * _Nullable error);

/// Ready-checked wrappers shared by the app bridge and `KREEngineMCPDispatch`.
FOUNDATION_EXPORT BOOL KREReadMemory(pid_t pid, uint64_t address, size_t length,
                                     NSData * _Nullable * _Nullable output,
                                     NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL KREWriteMemory(pid_t pid, uint64_t address,
                                      NSData *data,
                                      NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KREListRegions(pid_t pid, NSString * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
