#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

/// Enumerates live processes through kernel R/W in LIGHTWEIGHT mode (safe for
/// the picker on memory-constrained exploit sessions). No vnode walk,
/// proc_pidpath, LSApplicationWorkspace, NSBundle or ppid reads are performed;
/// use KREProcessDetailsForProcess for a single tapped row.
///
/// Each dictionary contains:
///   @"pid"        NSNumber (uint32)
///   @"name"       NSString (p_comm primary, validated p_name fallback)
///   @"uid"        NSNumber (uint32)
///   @"gid"        NSNumber (uint32)
///   @"ppid"       NSNumber (0 in lightweight mode; filled by details)
///   @"proc"       NSString (kernel proc address, 0x-prefixed hex = kaddr)
///   @"path"       NSString ("" in lightweight mode; filled by details)
///   @"pathSource" NSString ("" in lightweight mode)
///   @"bundleIdentifier" NSString ("" in lightweight mode)
///   @"displayName" NSString ("" in lightweight mode)
///   @"nameSource" NSString (@"p_comm", @"p_name", @"resolved", or @"unknown")
/// The allproc list is preferred; the PID hash table is the fallback.
/// kernel_task (pid 0) is excluded. Results are capped at 2048 entries.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KRESnapshotProcesses(NSString * _Nullable * _Nullable error);

/// Same as KRESnapshotProcesses with an optional case-insensitive substring
/// filter over the lightweight fields (name, pid, uid, gid, kaddr).
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KRESnapshotProcessesMatching(NSString * _Nullable search,
                             NSString * _Nullable * _Nullable error);

/// Lazily resolves metadata for ONE process row (called when the user taps a
/// row). Bounded and defensive: vnode walk depth <= 16, cumulative path <=
/// 1024 bytes, LSApplicationWorkspace cache built once on the main thread,
/// NSBundle fallback capped, and results/failures cached (max 256 entries,
/// 60 s). Returns nil on invalid input/KRW not ready; on metadata failure it
/// returns a dictionary with empty path/app values (never throws).
///
/// Result keys: @"ppid" NSNumber, @"path" NSString, @"pathSource" NSString,
/// @"bundleIdentifier" NSString, @"displayName" NSString.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable
KREProcessDetailsForProcess(pid_t pid, uint64_t proc,
                            NSString * _Nullable name,
                            BOOL includeAppInfo,
                            NSString * _Nullable * _Nullable error);

/// One-line description of where the last successful snapshot came from.
FOUNDATION_EXPORT NSString *KREProcessSnapshotSource(void);

NS_ASSUME_NONNULL_END
