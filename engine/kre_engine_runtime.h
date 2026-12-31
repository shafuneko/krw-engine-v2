#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

/// Portable engine runtime state shared by the memory engine, scanner and MCP
/// handlers. UI/MCP/HTTP never live here; the host app installs a readiness
/// provider and optional status extras so the same engine core works both in
/// v3-clean (backend A) and inside the jinsb fork (backend B).

typedef BOOL (*KREEngineReadyProvider)(void * _Nullable context);
typedef NSDictionary<NSString *, id> * _Nullable
    (*KREEngineStatusExtrasProvider)(void * _Nullable context);

/// Readiness provider used by `KREEngineReady()`. When unset, readiness is
/// `KREKernelBackendReady(KREKernelBackendCurrent())`. v3-clean installs its
/// full exploit-ready check (KRW ready + resolved layout) so behaviour matches
/// the pre-port engine; jinsb can install its own layout check or rely on the
/// default.
FOUNDATION_EXPORT void KREEngineRuntimeSetReadyProvider(
    KREEngineReadyProvider _Nullable provider, void * _Nullable context);
FOUNDATION_EXPORT BOOL KREEngineReady(void);

/// Optional extra fields merged into `engine_status` (exploit stage, carrier,
/// MCP info, overlay status, ...) by `KREEngineMCPDispatch`. Values returned
/// by the provider override the core fields of the same name.
FOUNDATION_EXPORT void KREEngineRuntimeSetStatusExtrasProvider(
    KREEngineStatusExtrasProvider _Nullable provider, void * _Nullable context);
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable
KREEngineStatusExtras(void);

/// Engine version string reported by status/MCP (default "3.0.0").
FOUNDATION_EXPORT void KREEngineRuntimeSetVersion(NSString *version);
FOUNDATION_EXPORT NSString *KREEngineVersion(void);

/// Clears attached target, providers and version (host tests / teardown).
FOUNDATION_EXPORT void KREEngineRuntimeReset(void);

/// Shared attached-process state (moved out of engine_bridge.m so the core
/// engine, scanner and MCP dispatch do not depend on the app exploit bridge).
FOUNDATION_EXPORT NSNotificationName const KREAttachDidChangeNotification;
FOUNDATION_EXPORT void KRESetAttachedProcess(pid_t pid,
                                             NSString * _Nullable name);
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

NS_ASSUME_NONNULL_END
