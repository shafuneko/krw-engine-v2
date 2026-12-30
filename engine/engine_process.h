#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

/// Enumerates live processes through kernel R/W. Requires an active KRW session
/// and a resolved target layout. Each dictionary contains:
///   @"pid"        NSNumber (uint32)
///   @"name"       NSString (p_comm primary, validated p_name fallback)
///   @"uid"        NSNumber (uint32, effective uid from ucred / p_uid)
///   @"gid"        NSNumber (uint32, effective gid from ucred / p_gid)
///   @"proc"       NSString (kernel proc address, 0x-prefixed hex = kaddr)
///   @"path"       NSString (executable path via libproc when available, else "")
///   @"nameSource" NSString (@"p_comm", @"p_name", @"resolved", or @"unknown")
/// The allproc list is preferred; the PID hash table is the fallback.
/// kernel_task (pid 0) is excluded. Results are capped at 2048 entries.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KRESnapshotProcesses(NSString * _Nullable * _Nullable error);

/// Same as KRESnapshotProcesses, with an optional case-insensitive substring
/// filter over name, pid, uid, gid, kernel address (hex with or without 0x),
/// and executable path. An empty/nil search lists all processes.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KRESnapshotProcessesMatching(NSString * _Nullable search,
                             NSString * _Nullable * _Nullable error);

/// One-line description of where the last successful snapshot came from.
FOUNDATION_EXPORT NSString *KREProcessSnapshotSource(void);

NS_ASSUME_NONNULL_END
