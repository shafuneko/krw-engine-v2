#import "kre_backend_jinsb.h"

#if defined(KRE_JINSB_PORT) || \
    (defined(__has_include) && __has_include("Kernel.h") && \
     __has_include("krw_ext.h"))
#define KRE_JINSB_BACKEND_AVAILABLE 1
#import "Kernel.h"
#import "krw.h"
#import "krw_ext.h"
#else
#define KRE_JINSB_BACKEND_AVAILABLE 0
#endif

#import "proc_util.h"

#import <string.h>
#import <unistd.h>

// jinsb's Kernel.h exports proc_name via libproc; declare it here to avoid a
// libproc.h dependency on older SDKs (same approach as demo_target.m).
extern int proc_name(int pid, void *buffer, uint32_t bufferSize);

#if KRE_JINSB_BACKEND_AVAILABLE

// Required additions to jinsb/terminus/krw/krw_ext.h + krw_ext.m. Declared
// here as well so the adapter gives a clear link error until they are added.
// See PORTING.md for reference implementations.
extern int krw_pid_hash_descriptor(uint64_t *address);
extern int krw_physical_aperture_globals(uint64_t *countPointerAddress,
                                         uint64_t *tablePointerAddress);

static NSObject *KREJinsbLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSObject new];
    });
    return lock;
}

static KREKernelOffsets gKREJinsbOffsets;
static BOOL gKREJinsbOffsetsReady = NO;
static NSString *gKREJinsbLastError = @"";

static NSString *KREJinsbSetError(NSString *message) {
    @synchronized(KREJinsbLock()) {
        gKREJinsbLastError = [message copy] ?: @"";
    }
    return message;
}

static BOOL KREJinsbRead64(uint64_t address, uint64_t *value) {
    return value && krw_kreadbuf(address, value, sizeof(*value)) == KRWStatusOK;
}

static BOOL KREJinsbReadPointer(uint64_t address, uint32_t vaBits,
                                uint64_t *value) {
    uint64_t raw = 0;
    if (!KREJinsbRead64(address, &raw)) return NO;
    uint64_t resolved = KREKernelPointerForAccess(raw, vaBits);
    if (!KREKernelIsKernelPointer(resolved, vaBits)) return NO;
    if (value) *value = resolved;
    return YES;
}

static BOOL KREJinsbNameFieldMatches(const uint8_t *bytes, size_t size,
                                     size_t maxLen, const char *selfName) {
    size_t length = kreproc_name_valid_length(bytes, size, maxLen);
    if (length == 0) return NO;
    size_t selfLength = strnlen(selfName, 256);
    size_t compare = selfLength < maxLen ? selfLength : maxLen;
    if (compare == 0 || length < compare) return NO;
    return memcmp(bytes, selfName, compare) == 0;
}

// Calibrates p_comm/p_name against this process's libproc name and adds the
// resolved candidates to procNameOffsets (same classification rules as
// engine/demo_target.m).
static void KREJinsbCalibrateNames(uint64_t selfProc,
                                   KREKernelOffsets *offsets) {
    uint32_t comm = KRE_PROC_COMM_OFFSET_24B156;
    uint32_t name = KRE_PROC_NAME_OFFSET_24B156;
    char selfName[64] = {0};
    if (proc_name(getpid(), selfName, sizeof(selfName)) > 0 &&
        selfName[0] != '\0') {
        uint8_t commBytes[33] = {0};
        uint8_t nameBytes[33] = {0};
        BOOL commMatches = krw_kreadbuf(selfProc + comm, commBytes, 17) ==
                KRWStatusOK &&
            KREJinsbNameFieldMatches(commBytes, 17, 16, selfName);
        BOOL nameMatches = krw_kreadbuf(selfProc + name, nameBytes, 33) ==
                KRWStatusOK &&
            KREJinsbNameFieldMatches(nameBytes, 33, 32, selfName);
        if (!commMatches || !nameMatches) {
            enum { scanStart = 0x500, scanSize = 0x100 };
            uint8_t window[scanSize] = {0};
            size_t need = strnlen(selfName, sizeof(selfName)) + 1;
            uint32_t found[4] = {0};
            unsigned foundCount = 0;
            if (need >= 2 && krw_kreadbuf(selfProc + scanStart, window,
                                          sizeof(window)) == KRWStatusOK) {
                for (uint32_t offset = 0;
                     offset + need <= sizeof(window) && foundCount < 4;
                     ++offset) {
                    if (memcmp(window + offset, selfName, need) == 0) {
                        found[foundCount++] = scanStart + offset;
                    }
                }
            }
            BOOL commSet = commMatches;
            BOOL nameSet = nameMatches;
            for (unsigned i = 0; i < foundCount; ++i) {
                for (unsigned j = i + 1; j < foundCount; ++j) {
                    if (found[j] == found[i] + 0x11) {
                        if (!commSet) { comm = found[i]; commSet = YES; }
                        if (!nameSet) { name = found[j]; nameSet = YES; }
                    }
                }
            }
            if (!commSet && !nameSet && foundCount > 0) {
                comm = found[0];
                name = found[0];
                commSet = YES;
                nameSet = YES;
            }
            if (!commSet && !nameSet) {
                // Keep the verified 24B156 defaults when this process's name
                // could not be observed (e.g. unusual process name).
                comm = KRE_PROC_COMM_OFFSET_24B156;
                name = KRE_PROC_NAME_OFFSET_24B156;
            }
        }
    }
    offsets->procComm = comm;
    offsets->procName = name;
    offsets->procNameCount = 0;
    uint32_t candidates[2] = {comm, name};
    for (unsigned i = 0; i < 2; ++i) {
        uint32_t offset = candidates[i];
        if (offset == 0) continue;
        BOOL present = NO;
        for (uint32_t j = 0; j < offsets->procNameCount; ++j) {
            if (offsets->procNameOffsets[j] == offset) {
                present = YES;
                break;
            }
        }
        if (!present && offsets->procNameCount < 4) {
            offsets->procNameOffsets[offsets->procNameCount++] = offset;
        }
    }
}

static void KREJinsbCalibrateCredentials(uint64_t selfProc,
                                         KREKernelOffsets *offsets) {
    enum { scanStart = 0x20, scanSize = 0x40 };
    uint8_t bytes[scanSize] = {0};
    uint32_t selfUID = (uint32_t)getuid();
    uint32_t selfGID = (uint32_t)getgid();
    if (krw_kreadbuf(selfProc + scanStart, bytes, sizeof(bytes)) !=
        KRWStatusOK) {
        offsets->procUid = 0;
        offsets->procGid = 0;
        return;
    }
    for (uint32_t offset = 0; offset + 8 <= sizeof(bytes); offset += 4) {
        uint32_t uid = 0, gid = 0;
        memcpy(&uid, bytes + offset, sizeof(uid));
        memcpy(&gid, bytes + offset + sizeof(uid), sizeof(gid));
        if (uid == selfUID && gid == selfGID) {
            offsets->procUid = scanStart + offset;
            offsets->procGid = scanStart + offset + sizeof(uid);
            return;
        }
    }
    // Calibration was inconclusive: leave direct p_uid/p_gid offsets unset so
    // engine_process uses proc_ro -> ucred (KPF offsets) instead.
    offsets->procUid = 0;
    offsets->procGid = 0;
}

static BOOL KREJinsbValidateLayout(uint64_t selfProc,
                                   const KREKernelOffsets *offsets,
                                   NSString **error) {
    uint32_t vaBits = offsets->kernelVaBits;
    uint64_t procRO = 0, task = 0, map = 0, pmap = 0;
    if (!KREJinsbReadPointer(selfProc + offsets->procRO, vaBits, &procRO) ||
        !KREJinsbReadPointer(procRO + offsets->procROTask, vaBits, &task) ||
        !KREJinsbReadPointer(task + offsets->taskMap, vaBits, &map) ||
        !KREJinsbReadPointer(map + offsets->vmMapPmap, vaBits, &pmap)) {
        if (error) *error = [NSString stringWithFormat:
            @"jinsb layout validation failed: proc 0x%llx -> proc_ro -> task -> map -> pmap did not resolve",
            selfProc];
        return NO;
    }
    uint64_t rootVA = 0, rootPA = 0;
    if (!KREJinsbRead64(pmap + offsets->pmapRootVA, &rootVA) ||
        !KREJinsbRead64(pmap + offsets->pmapRootPA, &rootPA)) {
        if (error) *error =
            @"jinsb layout validation failed: pmap root words are unreadable";
        return NO;
    }
    if (!rootVA && !rootPA) {
        if (error) *error =
            @"jinsb layout validation failed: pmap root is empty";
        return NO;
    }
    return YES;
}

static BOOL KREJinsbResolveOffsets(KREKernelOffsets *out, NSString **error) {
    KRWInfo info = krw_info();
    if (!krw_is_ready() || info.kernelBase == 0) {
        if (error) *error = @"KRW is not initialized";
        return NO;
    }
    uint32_t vaBits = (info.kernelBase >> 40) == 0xffffff ? 39 : 42;
    KREKernelOffsets offsets = KREKernelOffsetsDefault24B156(vaBits);
    KRWProcessLayout processLayout;
    memset(&processLayout, 0, sizeof(processLayout));
    if (!krw_process_layout(&processLayout) || !processLayout.allproc ||
        !processLayout.procPidOffset || !processLayout.procROOffset) {
        if (error) *error = [NSString stringWithFormat:
            @"jinsb process layout unavailable: %@",
            krw_ext_last_error() ?: @"unknown error"];
        return NO;
    }
    offsets.allproc = processLayout.allproc;
    offsets.procPid = processLayout.procPidOffset;
    offsets.procRO = processLayout.procROOffset;
    if (processLayout.procROCredOffset) {
        offsets.procROUcred = processLayout.procROCredOffset;
    }
    offsets.procListNext = 0;
    offsets.procPidHashLink = 0xa0;  // 24B156 p_pidhash link (jinsb krw_socket.m)
    uint64_t selfProc = fc_proc();
    if (!selfProc) {
        if (error) *error =
            @"fc_proc() is unavailable; open the jinsb kernel session and call KREBackendJinsbInstall() inside kernel_run()";
        return NO;
    }
    if (!KREKernelIsKernelPointer(selfProc, vaBits)) {
        if (error) *error = [NSString stringWithFormat:
            @"jinsb self proc pointer 0x%llx is not a kernel pointer", selfProc];
        return NO;
    }
    KREJinsbCalibrateNames(selfProc, &offsets);
    KREJinsbCalibrateCredentials(selfProc, &offsets);
    if (!KREJinsbValidateLayout(selfProc, &offsets, error)) return NO;
    *out = offsets;
    return YES;
}

static BOOL KREJinsbBackendReady(void *context) {
    (void)context;
    return krw_is_ready() ? YES : NO;
}

static int KREJinsbBackendRead(void *context, uint64_t address, void *output,
                               size_t size) {
    (void)context;
    return krw_kreadbuf(address, output, size) == KRWStatusOK ? 0 : -1;
}

static int KREJinsbBackendWrite(void *context, uint64_t address,
                                const void *input, size_t size) {
    (void)context;
    return krw_kwritebuf(address, input, size) == KRWStatusOK ? 0 : -1;
}

static uint64_t KREJinsbBackendKernelBase(void *context) {
    (void)context;
    KRWInfo info = krw_info();
    return info.kernelBase;
}

static uint64_t KREJinsbBackendKernelSlide(void *context) {
    (void)context;
    KRWInfo info = krw_info();
    return info.kernelSlide;
}

static NSString *KREJinsbBackendLastError(void *context) {
    (void)context;
    @synchronized(KREJinsbLock()) {
        if (gKREJinsbLastError.length) return gKREJinsbLastError;
    }
    return krw_last_error() ?: @"";
}

static BOOL KREJinsbBackendGetOffsets(void *context,
                                      KREKernelOffsets *offsets) {
    (void)context;
    if (!offsets) return NO;
    @synchronized(KREJinsbLock()) {
        if (gKREJinsbOffsetsReady) {
            *offsets = gKREJinsbOffsets;
            return YES;
        }
    }
    KREKernelOffsets resolved;
    memset(&resolved, 0, sizeof(resolved));
    NSString *error = nil;
    if (!KREJinsbResolveOffsets(&resolved, &error)) {
        KREJinsbSetError(error ?: @"jinsb layout resolution failed");
        return NO;
    }
    @synchronized(KREJinsbLock()) {
        gKREJinsbOffsets = resolved;
        gKREJinsbOffsetsReady = YES;
        gKREJinsbLastError = @"";
    }
    *offsets = resolved;
    return YES;
}

static BOOL KREJinsbBackendPIDHashDescriptor(void *context,
                                             uint64_t *address) {
    (void)context;
    if (!address) return NO;
    uint64_t runtime = 0;
    if (krw_pid_hash_descriptor(&runtime) != KRWStatusOK || !runtime) return NO;
    *address = runtime;
    return YES;
}

static BOOL KREJinsbBackendApertureGlobals(void *context,
                                           uint64_t *countPointerAddress,
                                           uint64_t *tablePointerAddress) {
    (void)context;
    if (!countPointerAddress || !tablePointerAddress) return NO;
    uint64_t countPointer = 0, tablePointer = 0;
    if (krw_physical_aperture_globals(&countPointer, &tablePointer) !=
            KRWStatusOK ||
        !countPointer || !tablePointer) {
        return NO;
    }
    *countPointerAddress = countPointer;
    *tablePointerAddress = tablePointer;
    return YES;
}

static NSString *KREJinsbBackendCarrierName(void *context) {
    (void)context;
    if (!krw_is_ready()) return @"-";
    return krw_ext_socket_carrier() ? @"socket" : @"kernel R/W";
}

static const KREKernelBackendOps gKREJinsbOps = {
    .name = "jinsb",
    .isReady = KREJinsbBackendReady,
    .kread = KREJinsbBackendRead,
    .kwrite = KREJinsbBackendWrite,
    .kernelBase = KREJinsbBackendKernelBase,
    .kernelSlide = KREJinsbBackendKernelSlide,
    .lastError = KREJinsbBackendLastError,
    .getOffsets = KREJinsbBackendGetOffsets,
    .pidHashDescriptor = KREJinsbBackendPIDHashDescriptor,
    .physicalApertureGlobals = KREJinsbBackendApertureGlobals,
    .mapPhysical = NULL,
    .resolveProc = NULL,
    .carrierName = KREJinsbBackendCarrierName,
};

static KREKernelBackend gKREJinsbBackend = {
    .ops = &gKREJinsbOps,
    .context = NULL,
};

BOOL KREBackendJinsbAvailable(void) {
    return YES;
}

KREKernelBackend *KREBackendJinsbShared(void) {
    return &gKREJinsbBackend;
}

void KREBackendJinsbResetLayout(void) {
    @synchronized(KREJinsbLock()) {
        memset(&gKREJinsbOffsets, 0, sizeof(gKREJinsbOffsets));
        gKREJinsbOffsetsReady = NO;
        gKREJinsbLastError = @"";
    }
}

void KREBackendJinsbInstall(void) {
    KREBackendJinsbResetLayout();
    KREKernelBackendSetCurrent(&gKREJinsbBackend);
}

__attribute__((constructor)) static void KREBackendJinsbAutoInstall(void) {
    KREBackendJinsbInstall();
}

#else

typedef int KREJinsbBackendUnavailable;

BOOL KREBackendJinsbAvailable(void) {
    return NO;
}

KREKernelBackend *KREBackendJinsbShared(void) {
    return NULL;
}

void KREBackendJinsbInstall(void) {
}

void KREBackendJinsbResetLayout(void) {
}

#endif
