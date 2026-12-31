#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

/// Enumerates live processes through kernel R/W. Requires an active KRW session
/// and a resolved target layout. Each dictionary contains:
///   @"pid"        NSNumber (uint32)
///   @"name"       NSString (p_comm primary, validated p_name fallback)
///   @"uid"        NSNumber (uint32)
///   @"gid"        NSNumber (uint32)
///   @"proc"       NSString (kernel proc address, 0x-prefixed hex = kaddr)
///   @"nameSource" NSString (@"p_comm", @"p_name", @"resolved", or @"unknown")
/// The allproc list is preferred; the PID hash table is the fallback.
/// kernel_task (pid 0), invalid/empty names, and duplicate PIDs are excluded.
/// Results are capped at 2048 entries. This is intentionally lightweight:
/// no vnode walk, proc_pidpath, LSApplicationWorkspace, NSBundle, or ppid
/// lookups are performed.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KRESnapshotProcesses(NSString * _Nullable * _Nullable error);

/// Same as KRESnapshotProcesses with an optional case-insensitive substring
/// filter over name, pid, uid, gid, kaddr (with or without 0x), and nameSource.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KRESnapshotProcessesMatching(NSString * _Nullable search,
                             NSString * _Nullable * _Nullable error);

/// One-line description of where the last successful snapshot came from.
FOUNDATION_EXPORT NSString *KREProcessSnapshotSource(void);

/// Ready-checked wrappers shared by the app bridge and `KREEngineMCPDispatch`.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KREListProcesses(NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KREListProcessesMatching(NSString * _Nullable search,
                         NSString * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
