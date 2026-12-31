#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"

/// Engine-native kernel layout offsets (bytes from the object named by each
/// field). Backend A fills this from the v3-clean Terminus/demo_target layout;
/// backend B fills it from jinsb's `krw_process_layout()` plus the 24B156
/// defaults/self-calibration in `kre_backend_jinsb.m`.
///
/// `allproc` is the *unslid* address of the kernel `struct proc` list head
/// (`LIST_HEAD(allproc)`); 0 when the backend cannot provide it and process
/// resolution must use the PID hash instead.
typedef struct {
    uint32_t kernelVaBits;
    uint64_t allproc;
    uint32_t procListNext;
    uint32_t procPid;
    uint32_t procPidHashLink;
    uint32_t procRO;
    uint32_t procROTask;
    uint32_t procROUcred;
    uint32_t procComm;
    uint32_t procName;
    uint32_t procNameCount;
    uint32_t procNameOffsets[4];
    uint32_t procUid;
    uint32_t procGid;
    uint32_t ucredUid;
    uint32_t ucredGid;
    uint32_t taskMap;
    uint32_t vmMapPmap;
    uint32_t pmapRootVA;
    uint32_t pmapRootPA;
    uint32_t vmMapHdr;
    uint32_t vmMapHdrNext;
    uint32_t vmMapHdrNEntries;
    uint32_t vmEntryNext;
    uint32_t vmEntryStart;
    uint32_t vmEntryEnd;
    uint32_t vmEntryObject;
    uint32_t vmEntryFlags;
    uint32_t vmEntryProtShift;
    uint32_t vmEntryProtMask;
} KREKernelOffsets;

/// Minimal kernel backend function table. Every backend supplies the kernel
/// read/write primitive, kernel base/slide, the layout offsets, and whichever
/// of the PID-hash / physical-aperture accessors it can provide. Optional
/// hooks let a backend bypass the generic resolvers.
typedef struct KREKernelBackendOps {
    const char *name;
    /// YES when the backend's kernel R/W session is open and usable.
    BOOL (*isReady)(void *context);
    /// Kernel read/write. Return 0 on success, non-zero on failure.
    int (*kread)(void *context, uint64_t address, void *output, size_t size);
    int (*kwrite)(void *context, uint64_t address, const void *input, size_t size);
    uint64_t (*kernelBase)(void *context);
    uint64_t (*kernelSlide)(void *context);
    NSString *(*lastError)(void *context);
    /// Returns the offsets for the active boot/layout. NO when the layout has
    /// not been resolved yet.
    BOOL (*getOffsets)(void *context, KREKernelOffsets *offsets);
    /// Runtime (slid) address of the PID-hash descriptor; optional.
    BOOL (*pidHashDescriptor)(void *context, uint64_t *runtimeAddress);
    /// Runtime (slid) addresses of the physical-aperture globals; optional if
    /// `mapPhysical` is supplied instead.
    BOOL (*physicalApertureGlobals)(void *context,
                                    uint64_t *countPointerAddress,
                                    uint64_t *tablePointerAddress);
    /// Optional direct physical -> kernel-alias mapping (0 = success). When
    /// NULL the engine uses `physicalApertureGlobals` plus kread.
    int (*mapPhysical)(void *context, uint64_t physical, uint64_t *alias);
    /// Optional process resolver (e.g. v3-clean's demo_target PID hash). When
    /// NULL the generic PID-hash / allproc resolver is used.
    BOOL (*resolveProc)(void *context, pid_t pid, uint64_t *proc,
                        NSString * _Nullable * _Nullable error);
    /// Optional carrier name for status ("socket", "kernel R/W", ...).
    NSString *(*carrierName)(void *context);
} KREKernelBackendOps;

typedef struct KREKernelBackend {
    const KREKernelBackendOps *ops;
    void *context;
} KREKernelBackend;

#pragma clang diagnostic pop

/// Process-wide backend slot. Backend A / B constructors install themselves;
/// host tests install a mock. Passing NULL clears the slot.
FOUNDATION_EXPORT void KREKernelBackendSetCurrent(KREKernelBackend * _Nullable backend);
FOUNDATION_EXPORT KREKernelBackend * _Nullable KREKernelBackendCurrent(void);

/// NULL-safe wrappers around the optional function table.
FOUNDATION_EXPORT BOOL KREKernelBackendReady(KREKernelBackend * _Nullable backend);
FOUNDATION_EXPORT BOOL KREKernelBackendRead(KREKernelBackend * _Nullable backend,
                                            uint64_t address, void *output,
                                            size_t size);
FOUNDATION_EXPORT BOOL KREKernelBackendWrite(KREKernelBackend * _Nullable backend,
                                             uint64_t address, const void *input,
                                             size_t size);
FOUNDATION_EXPORT BOOL KREKernelBackendRead64(KREKernelBackend * _Nullable backend,
                                              uint64_t address, uint64_t *value);
FOUNDATION_EXPORT BOOL KREKernelBackendRead32(KREKernelBackend * _Nullable backend,
                                              uint64_t address, uint32_t *value);
FOUNDATION_EXPORT BOOL KREKernelBackendReadPointer(KREKernelBackend * _Nullable backend,
                                                   uint64_t address,
                                                   uint32_t vaBits,
                                                   uint64_t *value);
FOUNDATION_EXPORT BOOL KREKernelBackendOffsets(KREKernelBackend * _Nullable backend,
                                               KREKernelOffsets *offsets);
FOUNDATION_EXPORT BOOL KREKernelBackendPIDHashDescriptor(
    KREKernelBackend * _Nullable backend, uint64_t *runtimeAddress);
FOUNDATION_EXPORT BOOL KREKernelBackendApertureGlobals(
    KREKernelBackend * _Nullable backend, uint64_t *countPointerAddress,
    uint64_t *tablePointerAddress);
FOUNDATION_EXPORT uint64_t KREKernelBackendKernelBase(
    KREKernelBackend * _Nullable backend);
FOUNDATION_EXPORT uint64_t KREKernelBackendKernelSlide(
    KREKernelBackend * _Nullable backend);
FOUNDATION_EXPORT NSString *KREKernelBackendName(
    KREKernelBackend * _Nullable backend);
FOUNDATION_EXPORT NSString *KREKernelBackendLastError(
    KREKernelBackend * _Nullable backend);
FOUNDATION_EXPORT NSString * _Nullable KREKernelBackendCarrierName(
    KREKernelBackend * _Nullable backend);

/// Resolves a PID to a kernel `struct proc` address using the backend's
/// optional resolver, the runtime PID-hash descriptor, or the unslid allproc
/// head (in that order).
FOUNDATION_EXPORT BOOL KREKernelBackendResolveProc(
    KREKernelBackend * _Nullable backend, const KREKernelOffsets *offsets,
    pid_t pid, uint64_t *proc, NSString * _Nullable * _Nullable error);

/// 39/42-bit kernel pointer helpers shared by engine_mem, engine_process, and
/// the backends (canonicalization, 4-bit MTE tag preservation).
FOUNDATION_EXPORT uint64_t KREKernelCanonicalizePointer(uint64_t raw,
                                                        uint32_t vaBits);
FOUNDATION_EXPORT uint64_t KREKernelPointerForAccess(uint64_t raw,
                                                     uint32_t vaBits);
FOUNDATION_EXPORT BOOL KREKernelIsKernelPointer(uint64_t value,
                                                uint32_t vaBits);
FOUNDATION_EXPORT BOOL KREKernelIsAperturePointer(uint64_t value,
                                                  uint32_t vaBits);

/// Defaults for the supported iOS 27 (24B156) kernel: vm_map/vm_map_entry,
/// task->map, vm_map->pmap, pmap roots, ucred offsets and proc name offsets.
/// Everything is filled; `allproc`, `procPid`, `procRO`, `procROTask`,
/// `procComm`/`procName`, `procUid`/`procGid` are left for the backend.
FOUNDATION_EXPORT KREKernelOffsets KREKernelOffsetsDefault24B156(
    uint32_t kernelVaBits);
FOUNDATION_EXPORT void KREKernelOffsetsApplyDefaults(KREKernelOffsets *offsets);

/// 24B156 struct proc field offsets used by backend B's self-calibration
/// fallbacks (p_comm / p_name / p_uid / p_gid).
enum {
    KRE_PROC_COMM_OFFSET_24B156 = 0x55c,
    KRE_PROC_NAME_OFFSET_24B156 = 0x56d,
    KRE_PROC_UID_OFFSET_24B156 = 0x28,
    KRE_PROC_GID_OFFSET_24B156 = 0x2c,
};

NS_ASSUME_NONNULL_END
