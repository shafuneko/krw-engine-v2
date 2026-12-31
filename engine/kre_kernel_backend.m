#import "kre_kernel_backend.h"

#import <string.h>

// Kernel layout constants verified on the supported iOS 27 (24B156) kernels.
// They live here as defaults so both backend A (Terminus/demo_target) and
// backend B (jinsb) share one definition.
static const uint32_t kKREProcListNextOffset = 0;
static const uint32_t kKREProcROTaskOffset = 0x8;
static const uint32_t kKREProcROUcredOffset = 0x30;
static const uint32_t kKREUcredUidOffset = 0x18;
static const uint32_t kKREUcredGidOffset = 0x28;
static const uint32_t kKRETaskMapOffset = 0x28;
static const uint32_t kKREVMMapPmapOffset = 0x58;
static const uint32_t kKREPmapRootVAOffset = 0;
static const uint32_t kKREPmapRootPAOffset = 8;
static const uint32_t kKREMapHdrOffset = 0x0;
static const uint32_t kKREMapHdrNextOffset = 0x0;
static const uint32_t kKREMapHdrNEntriesOffset = 0x28;
static const uint32_t kKREEntryNextOffset = 0x08;
static const uint32_t kKREEntryStartOffset = 0x10;
static const uint32_t kKREEntryEndOffset = 0x18;
static const uint32_t kKREEntryObjectOffset = 0x28;
static const uint32_t kKREEntryFlagsOffset = 0x38;
static const uint32_t kKREEntryProtShift = 4;
static const uint32_t kKREEntryProtMask = 0x7;

static KREKernelBackend *gKREKernelBackend = NULL;
static NSLock *KREBackendLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSLock new];
        lock.name = @"KRWEngine.backend";
    });
    return lock;
}

void KREKernelBackendSetCurrent(KREKernelBackend *backend) {
    NSLock *lock = KREBackendLock();
    [lock lock];
    gKREKernelBackend = backend;
    [lock unlock];
}

KREKernelBackend *KREKernelBackendCurrent(void) {
    NSLock *lock = KREBackendLock();
    [lock lock];
    KREKernelBackend *backend = gKREKernelBackend;
    [lock unlock];
    return backend;
}

static BOOL KREBackendHasOps(KREKernelBackend *backend) {
    return backend != NULL && backend->ops != NULL;
}

BOOL KREKernelBackendReady(KREKernelBackend *backend) {
    if (!KREBackendHasOps(backend) || !backend->ops->isReady) return NO;
    return backend->ops->isReady(backend->context) ? YES : NO;
}

BOOL KREKernelBackendRead(KREKernelBackend *backend, uint64_t address,
                          void *output, size_t size) {
    if (!KREBackendHasOps(backend) || !backend->ops->kread) return NO;
    if (size == 0) return YES;
    if (!output) return NO;
    return backend->ops->kread(backend->context, address, output, size) == 0;
}

BOOL KREKernelBackendWrite(KREKernelBackend *backend, uint64_t address,
                           const void *input, size_t size) {
    if (!KREBackendHasOps(backend) || !backend->ops->kwrite) return NO;
    if (size == 0) return YES;
    if (!input) return NO;
    return backend->ops->kwrite(backend->context, address, input, size) == 0;
}

BOOL KREKernelBackendRead64(KREKernelBackend *backend, uint64_t address,
                            uint64_t *value) {
    if (!value) return NO;
    return KREKernelBackendRead(backend, address, value, sizeof(*value));
}

BOOL KREKernelBackendRead32(KREKernelBackend *backend, uint64_t address,
                            uint32_t *value) {
    if (!value) return NO;
    return KREKernelBackendRead(backend, address, value, sizeof(*value));
}

uint64_t KREKernelCanonicalizePointer(uint64_t raw, uint32_t vaBits) {
    if (vaBits != 39 && vaBits != 42) return 0;
    const uint64_t mask = (UINT64_C(1) << vaBits) - 1;
    uint64_t value = raw & mask;
    if (value & (UINT64_C(1) << (vaBits - 1))) value |= ~mask;
    return value;
}

uint64_t KREKernelPointerForAccess(uint64_t raw, uint32_t vaBits) {
    const uint64_t canonical = KREKernelCanonicalizePointer(raw, vaBits);
    const uint64_t tagMask = UINT64_C(0x0f00000000000000);
    return vaBits == 42 ?
        (canonical & ~tagMask) | (raw & tagMask) : canonical;
}

BOOL KREKernelIsKernelPointer(uint64_t value, uint32_t vaBits) {
    const uint64_t canonical = KREKernelCanonicalizePointer(value, vaBits);
    if (!canonical) return NO;
    const uint64_t top = canonical >> 32;
    return vaBits == 39 ?
        (top >= UINT64_C(0xffffffc0) && top <= UINT64_C(0xfffffff0)) :
        (top >= UINT64_C(0xfffffc00) && top <= UINT64_C(0xfffffeff));
}

BOOL KREKernelIsAperturePointer(uint64_t value, uint32_t vaBits) {
    return vaBits == 42 && value != 0 && value != UINT64_MAX &&
        (value >> 40) == UINT64_C(0xfffffd);
}

BOOL KREKernelBackendReadPointer(KREKernelBackend *backend, uint64_t address,
                                 uint32_t vaBits, uint64_t *value) {
    uint64_t raw = 0;
    if (!KREKernelBackendRead64(backend, address, &raw)) return NO;
    uint64_t resolved = KREKernelPointerForAccess(raw, vaBits);
    if (!KREKernelIsKernelPointer(resolved, vaBits)) return NO;
    if (value) *value = resolved;
    return YES;
}

BOOL KREKernelBackendOffsets(KREKernelBackend *backend, KREKernelOffsets *offsets) {
    if (!offsets) return NO;
    memset(offsets, 0, sizeof(*offsets));
    if (!KREBackendHasOps(backend) || !backend->ops->getOffsets) return NO;
    if (!backend->ops->getOffsets(backend->context, offsets)) return NO;
    KREKernelOffsetsApplyDefaults(offsets);
    return YES;
}

BOOL KREKernelBackendPIDHashDescriptor(KREKernelBackend *backend,
                                       uint64_t *runtimeAddress) {
    if (!runtimeAddress) return NO;
    if (!KREBackendHasOps(backend) || !backend->ops->pidHashDescriptor) return NO;
    uint64_t address = 0;
    if (!backend->ops->pidHashDescriptor(backend->context, &address) || !address) {
        return NO;
    }
    *runtimeAddress = address;
    return YES;
}

BOOL KREKernelBackendApertureGlobals(KREKernelBackend *backend,
                                     uint64_t *countPointerAddress,
                                     uint64_t *tablePointerAddress) {
    if (!countPointerAddress || !tablePointerAddress) return NO;
    if (!KREBackendHasOps(backend) ||
        !backend->ops->physicalApertureGlobals) return NO;
    uint64_t countPointer = 0, tablePointer = 0;
    if (!backend->ops->physicalApertureGlobals(backend->context, &countPointer,
                                               &tablePointer) ||
        !countPointer || !tablePointer) {
        return NO;
    }
    *countPointerAddress = countPointer;
    *tablePointerAddress = tablePointer;
    return YES;
}

uint64_t KREKernelBackendKernelBase(KREKernelBackend *backend) {
    if (!KREBackendHasOps(backend) || !backend->ops->kernelBase) return 0;
    return backend->ops->kernelBase(backend->context);
}

uint64_t KREKernelBackendKernelSlide(KREKernelBackend *backend) {
    if (!KREBackendHasOps(backend) || !backend->ops->kernelSlide) return 0;
    return backend->ops->kernelSlide(backend->context);
}

NSString *KREKernelBackendName(KREKernelBackend *backend) {
    if (!KREBackendHasOps(backend) || !backend->ops->name) return @"none";
    const char *name = backend->ops->name;
    return name ? [NSString stringWithUTF8String:name] : @"none";
}

NSString *KREKernelBackendLastError(KREKernelBackend *backend) {
    if (!KREBackendHasOps(backend) || !backend->ops->lastError) return @"";
    return backend->ops->lastError(backend->context) ?: @"";
}

NSString *KREKernelBackendCarrierName(KREKernelBackend *backend) {
    if (!KREBackendHasOps(backend) || !backend->ops->carrierName) return nil;
    return backend->ops->carrierName(backend->context);
}

static uint32_t KREBackendPIDHash(uint32_t pid) {
    pid ^= pid >> 16;
    pid *= UINT32_C(0x7feb352d);
    pid ^= pid >> 15;
    pid *= UINT32_C(0x846ca68b);
    pid ^= pid >> 16;
    return pid;
}

static BOOL KREBackendResolveProcByPIDHash(KREKernelBackend *backend,
                                           const KREKernelOffsets *offsets,
                                           pid_t pid, uint64_t *proc,
                                           NSString **error) {
    uint64_t descriptorAddress = 0;
    if (!KREKernelBackendPIDHashDescriptor(backend, &descriptorAddress)) {
        if (error) *error = @"resolved PID-hash descriptor is unavailable";
        return NO;
    }
    uint64_t descriptor = 0;
    if (!KREKernelBackendRead64(backend, descriptorAddress, &descriptor)) {
        if (error) *error = @"could not read the PID-hash descriptor";
        return NO;
    }
    unsigned shift = (unsigned)((descriptor >> 48) & 0x3f);
    if (shift < 32 || shift > 63) {
        if (error) *error = @"PID-hash descriptor has an invalid shift";
        return NO;
    }
    uint64_t mask = UINT64_MAX >> shift;
    if (mask < 7 || mask > UINT32_MAX || (mask & (mask + 1)) != 0) {
        if (error) *error = @"PID-hash descriptor has an invalid mask";
        return NO;
    }
    uint64_t table = KREKernelPointerForAccess(descriptor, offsets->kernelVaBits);
    uint64_t index = KREBackendPIDHash((uint32_t)pid) & (uint32_t)mask;
    if (!KREKernelIsKernelPointer(table, offsets->kernelVaBits) ||
        (table & 7) != 0 || index > mask) {
        if (error) *error = @"PID-hash table address is invalid";
        return NO;
    }
    uint64_t rawLink = 0;
    if (!KREKernelBackendRead64(backend, table + index * sizeof(uint64_t),
                                &rawLink)) {
        if (error) *error = @"could not read the PID-hash bucket";
        return NO;
    }
    for (unsigned chain = 0; chain < 24 && rawLink; ++chain) {
        uint64_t link = KREKernelPointerForAccess(rawLink, offsets->kernelVaBits);
        if (!KREKernelIsKernelPointer(link, offsets->kernelVaBits) ||
            link < offsets->procPidHashLink) {
            break;
        }
        uint64_t candidate = link - offsets->procPidHashLink;
        uint32_t candidatePid = UINT32_MAX;
        if (!KREKernelBackendRead32(backend, candidate + offsets->procPid,
                                    &candidatePid)) {
            if (error) *error = @"could not validate a PID-hash entry";
            return NO;
        }
        if (candidatePid == (uint32_t)pid) {
            if (proc) *proc = candidate;
            return YES;
        }
        if (!KREKernelBackendRead64(backend, link, &rawLink)) {
            if (error) *error = @"could not follow the PID-hash chain";
            return NO;
        }
    }
    if (error) {
        *error = [NSString stringWithFormat:
            @"PID %d is absent from its kernel hash bucket", pid];
    }
    return NO;
}

static BOOL KREBackendResolveProcByAllProc(KREKernelBackend *backend,
                                           const KREKernelOffsets *offsets,
                                           pid_t pid, uint64_t *proc,
                                           NSString **error) {
    if (!offsets->allproc || !offsets->procPid) {
        if (error) *error = @"process layout has no allproc head or pid offset";
        return NO;
    }
    uint64_t head = offsets->allproc + KREKernelBackendKernelSlide(backend);
    uint64_t rawNext = 0;
    if (!KREKernelBackendRead64(backend, head, &rawNext)) {
        if (error) *error = @"could not read the allproc list head";
        return NO;
    }
    uint64_t seen[256] = {0};
    for (uint32_t step = 0; step < 16384 && rawNext; ++step) {
        uint64_t entry = KREKernelPointerForAccess(rawNext, offsets->kernelVaBits);
        if (!KREKernelIsKernelPointer(entry, offsets->kernelVaBits)) break;
        BOOL repeated = NO;
        for (unsigned index = 0; index < sizeof(seen) / sizeof(seen[0]); ++index) {
            if (seen[index] == entry) { repeated = YES; break; }
        }
        if (repeated) break;
        seen[step % (sizeof(seen) / sizeof(seen[0]))] = entry;
        uint32_t candidatePid = UINT32_MAX;
        if (!KREKernelBackendRead32(backend, entry + offsets->procPid,
                                    &candidatePid)) {
            if (error) *error = @"could not read an allproc entry";
            return NO;
        }
        if (candidatePid == (uint32_t)pid) {
            if (proc) *proc = entry;
            return YES;
        }
        rawNext = 0;
        if (!KREKernelBackendRead64(backend, entry + offsets->procListNext,
                                    &rawNext)) break;
    }
    if (error) {
        *error = [NSString stringWithFormat:
            @"PID %d is absent from the allproc list", pid];
    }
    return NO;
}

BOOL KREKernelBackendResolveProc(KREKernelBackend *backend,
                                 const KREKernelOffsets *offsets, pid_t pid,
                                 uint64_t *proc, NSString **error) {
    if (error) *error = nil;
    if (!proc) {
        if (error) *error = @"missing proc output";
        return NO;
    }
    if (!KREKernelBackendReady(backend)) {
        if (error) *error = @"KRW is not ready; run the exploit first";
        return NO;
    }
    if (!offsets) {
        if (error) *error = @"target layout is not resolved";
        return NO;
    }
    if (pid <= 0) {
        if (error) *error =
            @"kernel_task (pid 0) has no user address space; attach an app process";
        return NO;
    }
    if (KREBackendHasOps(backend) && backend->ops->resolveProc) {
        return backend->ops->resolveProc(backend->context, pid, proc, error);
    }
    if (offsets->procPidHashLink && offsets->procPid && backend->ops &&
        backend->ops->pidHashDescriptor) {
        if (KREBackendResolveProcByPIDHash(backend, offsets, pid, proc, error)) {
            return YES;
        }
        // Fall through to allproc when the PID hash is unavailable/failed and
        // the layout provides the list head.
    }
    if (offsets->allproc && offsets->procPid) {
        return KREBackendResolveProcByAllProc(backend, offsets, pid, proc, error);
    }
    if (error && !*error) {
        *error = [NSString stringWithFormat:@"PID %d could not be resolved", pid];
    }
    return NO;
}

void KREKernelOffsetsApplyDefaults(KREKernelOffsets *offsets) {
    if (!offsets) return;
    if (offsets->procROTask == 0) offsets->procROTask = kKREProcROTaskOffset;
    if (offsets->procROUcred == 0) offsets->procROUcred = kKREProcROUcredOffset;
    if (offsets->ucredUid == 0) offsets->ucredUid = kKREUcredUidOffset;
    if (offsets->ucredGid == 0) offsets->ucredGid = kKREUcredGidOffset;
    if (offsets->taskMap == 0) offsets->taskMap = kKRETaskMapOffset;
    if (offsets->vmMapPmap == 0) offsets->vmMapPmap = kKREVMMapPmapOffset;
    if (offsets->pmapRootVA == 0 && offsets->pmapRootPA == 0) {
        offsets->pmapRootVA = kKREPmapRootVAOffset;
        offsets->pmapRootPA = kKREPmapRootPAOffset;
    }
    if (offsets->vmMapHdrNext == 0 && offsets->vmMapHdrNEntries == 0) {
        offsets->vmMapHdr = kKREMapHdrOffset;
        offsets->vmMapHdrNext = kKREMapHdrNextOffset;
        offsets->vmMapHdrNEntries = kKREMapHdrNEntriesOffset;
    }
    if (offsets->vmEntryNext == 0 && offsets->vmEntryStart == 0 &&
        offsets->vmEntryEnd == 0) {
        offsets->vmEntryNext = kKREEntryNextOffset;
        offsets->vmEntryStart = kKREEntryStartOffset;
        offsets->vmEntryEnd = kKREEntryEndOffset;
        offsets->vmEntryObject = kKREEntryObjectOffset;
        offsets->vmEntryFlags = kKREEntryFlagsOffset;
    }
    if (offsets->vmEntryProtShift == 0 && offsets->vmEntryProtMask == 0) {
        offsets->vmEntryProtShift = kKREEntryProtShift;
        offsets->vmEntryProtMask = kKREEntryProtMask;
    }
}

KREKernelOffsets KREKernelOffsetsDefault24B156(uint32_t kernelVaBits) {
    KREKernelOffsets offsets;
    memset(&offsets, 0, sizeof(offsets));
    offsets.kernelVaBits = kernelVaBits ? kernelVaBits : 42;
    offsets.procListNext = kKREProcListNextOffset;
    offsets.procROTask = kKREProcROTaskOffset;
    offsets.procROUcred = kKREProcROUcredOffset;
    offsets.ucredUid = kKREUcredUidOffset;
    offsets.ucredGid = kKREUcredGidOffset;
    offsets.taskMap = kKRETaskMapOffset;
    offsets.vmMapPmap = kKREVMMapPmapOffset;
    offsets.pmapRootVA = kKREPmapRootVAOffset;
    offsets.pmapRootPA = kKREPmapRootPAOffset;
    offsets.vmMapHdr = kKREMapHdrOffset;
    offsets.vmMapHdrNext = kKREMapHdrNextOffset;
    offsets.vmMapHdrNEntries = kKREMapHdrNEntriesOffset;
    offsets.vmEntryNext = kKREEntryNextOffset;
    offsets.vmEntryStart = kKREEntryStartOffset;
    offsets.vmEntryEnd = kKREEntryEndOffset;
    offsets.vmEntryObject = kKREEntryObjectOffset;
    offsets.vmEntryFlags = kKREEntryFlagsOffset;
    offsets.vmEntryProtShift = kKREEntryProtShift;
    offsets.vmEntryProtMask = kKREEntryProtMask;
    return offsets;
}
