#import "engine_mem.h"

#import "engine_log.h"
#import "kre_engine_runtime.h"
#import "kre_kernel_backend.h"
#import "pm_walk.h"

#import <stdatomic.h>
#import <string.h>
#import <unistd.h>

// Engine-side vm_map walking limits. Object offsets (task->map, vm_map->pmap,
// pmap roots, vm_map/vm_map_entry layout) come from `KREKernelOffsets` filled
// by the active `KREKernelBackend` (backend A: demo_target/24B156 layout,
// backend B: jinsb krw_process_layout + 24B156 defaults).
static const uint32_t kKREMaxRegions = 2000000;
static const uint64_t kKREMaxUserAddress = 0x10000000000ULL;

static const uint64_t kKREPageSize = 0x4000ULL;
static const uint64_t kKREPageMask = 0x3fffULL;
static const uint64_t kKRETableMask = 0x0000ffffffffc000ULL;
static const uint64_t kKREUserVAMax = 0x7fffffffffULL;
static const uint64_t kKREMaxTransfer = 1ULL << 20;
static const unsigned kKREMaxApertureRanges = 64;

static _Atomic BOOL gKREWriteAccessAllowed = NO;

void KRESetWriteAccess(BOOL enabled) {
    atomic_store_explicit(&gKREWriteAccessAllowed, enabled ? YES : NO,
                          memory_order_release);
}

BOOL KREWriteAccessEnabled(void) {
    return atomic_load_explicit(&gKREWriteAccessAllowed, memory_order_acquire);
}

typedef struct {
    uint64_t physicalStart;
    uint64_t virtualStart;
    uint64_t pageCount;
    BOOL loaded;
} KREApertureRange;

typedef struct {
    KREKernelBackend *backend;
    KREKernelOffsets offsets;
    uint64_t countPointerAddress;
    uint64_t tablePointerAddress;
    uint64_t tablePointer;
    unsigned rangeCount;
    BOOL rangeCountLoaded;
    KREApertureRange ranges[kKREMaxApertureRanges];
    KREWalkState walk;
} KREPMContext;

static volatile uint64_t gKREPMSelfTestWord = 0x4b6e697665734855ULL;

static BOOL KREPMFail(NSString **error, NSString *message) {
    if (error) *error = message;
    return NO;
}

static uint64_t KREPMPointerForAccess(uint64_t raw, uint32_t bits) {
    return KREKernelPointerForAccess(raw, bits);
}

static BOOL KREPMIsAperturePointer(uint64_t value, uint32_t bits) {
    return KREKernelIsAperturePointer(value, bits);
}

static BOOL KREPMIsKernelPointer(uint64_t value, uint32_t bits) {
    return KREKernelIsKernelPointer(value, bits);
}

static uint64_t KREPMMappingPointer(uint64_t raw, uint32_t bits) {
    return KREPMIsAperturePointer(raw, bits) ?
        raw : KREPMPointerForAccess(raw, bits);
}

static BOOL KREPMIsMappingPointer(uint64_t value, uint32_t bits) {
    return KREPMIsAperturePointer(value, bits) ||
        KREPMIsKernelPointer(value, bits);
}

static BOOL KREPMRead64(KREPMContext *context, uint64_t address,
                        uint64_t *value) {
    return KREKernelBackendRead64(context->backend, address, value);
}

static BOOL KREPMRead32(KREPMContext *context, uint64_t address,
                        uint32_t *value) {
    return KREKernelBackendRead32(context->backend, address, value);
}

static BOOL KREPMReadPointer(KREPMContext *context, uint64_t address,
                             uint32_t bits, uint64_t *value) {
    uint64_t raw = 0;
    if (!KREPMRead64(context, address, &raw)) return NO;
    uint64_t resolved = KREPMPointerForAccess(raw, bits);
    if (!KREPMIsKernelPointer(resolved, bits)) return NO;
    *value = resolved;
    return YES;
}

static BOOL KREPMLoadApertureRanges(KREPMContext *context, NSString **error) {
    if (context->rangeCountLoaded) return YES;
    uint64_t countPointer = 0, countWord = 0;
    uint64_t tablePointer = 0;
    if (!KREPMReadPointer(context, context->countPointerAddress,
                          context->offsets.kernelVaBits, &countPointer) ||
        !KREPMRead64(context, countPointer, &countWord) ||
        !KREPMReadPointer(context, context->tablePointerAddress,
                          context->offsets.kernelVaBits, &tablePointer)) {
        return KREPMFail(error,
            @"physical-aperture globals could not be read");
    }
    if (countWord == 0 || countWord > kKREMaxApertureRanges) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"physical-aperture range count is invalid: %llu", countWord]);
    }
    if (!KREPMIsMappingPointer(tablePointer, context->offsets.kernelVaBits)) {
        return KREPMFail(error,
            @"physical-aperture range table pointer is invalid");
    }
    context->tablePointer = tablePointer;
    context->rangeCount = (unsigned)countWord;
    context->rangeCountLoaded = YES;
    return YES;
}

static BOOL KREPMMapPhysicalAny(KREPMContext *context, uint64_t physical,
                                uint64_t *alias, NSString **error) {
    if (!physical || (physical >> 48) != 0) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"physical address 0x%016llx is invalid", physical]);
    }
    uint64_t pagePhysical = physical & ~kKREPageMask;
    uint64_t pageOffset = physical & kKREPageMask;
    if (!KREPMLoadApertureRanges(context, error)) return NO;
    for (unsigned index = 0; index < context->rangeCount; ++index) {
        KREApertureRange *range = &context->ranges[index];
        uint64_t entry = context->tablePointer + (uint64_t)index * 24;
        if (!range->loaded) {
            uint64_t start = 0, virtualStartRaw = 0, pageCount = 0;
            if (!KREPMRead64(context, entry, &start) ||
                !KREPMRead64(context, entry + 8, &virtualStartRaw) ||
                !KREPMRead64(context, entry + 16, &pageCount)) {
                return KREPMFail(error,
                    @"physical-aperture range entry could not be read");
            }
            uint64_t virtualStart =
                KREPMMappingPointer(virtualStartRaw,
                                    context->offsets.kernelVaBits);
            if (!KREPMIsMappingPointer(virtualStart,
                                       context->offsets.kernelVaBits) ||
                (virtualStart & kKREPageMask) != 0) {
                return KREPMFail(error,
                    @"physical-aperture mapped start is invalid");
            }
            range->physicalStart = start;
            range->virtualStart = virtualStart;
            range->pageCount = pageCount;
            range->loaded = YES;
        }
        uint64_t span = 0, end = 0;
        if (!range->physicalStart ||
            (range->physicalStart & kKREPageMask) != 0 ||
            range->pageCount == 0 || range->pageCount > 0x100000 ||
            __builtin_mul_overflow(range->pageCount, kKREPageSize, &span) ||
            __builtin_add_overflow(range->physicalStart, span, &end)) {
            return KREPMFail(error,
                @"physical-aperture range bounds are invalid");
        }
        if (pagePhysical < range->physicalStart || pagePhysical >= end) continue;
        uint64_t mapped = 0;
        if (__builtin_add_overflow(range->virtualStart,
                                   pagePhysical - range->physicalStart,
                                   &mapped) ||
            __builtin_add_overflow(mapped, pageOffset, &mapped) ||
            !KREPMIsMappingPointer(mapped, context->offsets.kernelVaBits)) {
            return KREPMFail(error,
                @"physical-aperture alias is outside the kernel space");
        }
        *alias = mapped;
        return YES;
    }
    return KREPMFail(error, [NSString stringWithFormat:
        @"physical page 0x%016llx is absent from the aperture ranges",
        pagePhysical]);
}

static BOOL KREPMMapPhysical(KREPMContext *context, uint64_t physical,
                             uint64_t *alias, NSString **error) {
    if (!physical || (physical & kKREPageMask) != 0) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"physical address 0x%016llx is not a 16 KiB page", physical]);
    }
    if (context->backend && context->backend->ops &&
        context->backend->ops->mapPhysical) {
        uint64_t mapped = 0;
        if (context->backend->ops->mapPhysical(context->backend->context,
                                               physical, &mapped) == 0 &&
            mapped) {
            *alias = mapped;
            return YES;
        }
    }
    return KREPMMapPhysicalAny(context, physical, alias, error);
}

static BOOL KREPMAddRoot(KREPMContext *context, uint64_t candidate) {
    if (!candidate ||
        !KREPMIsMappingPointer(candidate, context->offsets.kernelVaBits)) {
        return NO;
    }
    return krewalk_add_root(&context->walk, candidate) == 0;
}

static BOOL KREPMResolveRoot(KREPMContext *context, uint64_t task,
                             NSString **error) {
    uint32_t bits = context->offsets.kernelVaBits;
    uint64_t map = 0, pmap = 0, rawRootVA = 0, rawRootPA = 0;
    if (!KREPMReadPointer(context, task + context->offsets.taskMap, bits,
                          &map) ||
        !KREPMReadPointer(context, map + context->offsets.vmMapPmap, bits,
                          &pmap) ||
        !KREPMRead64(context, pmap + context->offsets.pmapRootVA,
                     &rawRootVA) ||
        !KREPMRead64(context, pmap + context->offsets.pmapRootPA,
                     &rawRootPA)) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"task 0x%016llx map/pmap root did not resolve", task]);
    }
    if (!rawRootVA && !rawRootPA) {
        return KREPMFail(error, @"pmap root is empty");
    }
    krewalk_state_init(&context->walk, bits);

    // Candidate 1: stored root VA normalized for 42-bit top-byte tags while
    // preserving the tag (or kept verbatim when it is an aperture pointer).
    // On 42-bit MTE kernels this pointer can carry low offset bits such as
    // 0x3800; the walk uses it as the table base exactly as stored.
    if (rawRootVA) {
        uint64_t rootVirtual = KREPMMappingPointer(rawRootVA, bits);
        KREPMAddRoot(context, rootVirtual);
    }
    // Candidate 2: PTOV/aperture alias of the raw root PA. The raw PA may not
    // be 16 KiB aligned; mapping it preserves the low offset so reads land at
    // the same bytes as the original mapping (lara-f2 krw_ptov(root_pa)).
    if (rawRootPA) {
        uint64_t physicalAlias = 0;
        if (KREPMMapPhysicalAny(context, rawRootPA, &physicalAlias, NULL)) {
            KREPMAddRoot(context, physicalAlias);
        }
    }
    // Candidate 3: PTOV alias of the 16 KiB-aligned root PA page
    // (lara-f2 krw_ptov(root_pa & 0x0000ffffffffc000)).
    if (rawRootPA) {
        uint64_t pageAlias = 0;
        if (KREPMMapPhysical(context, rawRootPA & kKRETableMask, &pageAlias,
                             NULL)) {
            KREPMAddRoot(context, pageAlias);
        }
    }
    if (context->walk.root_count == 0) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"pmap root is invalid raw=0x%016llx pa=0x%016llx",
            rawRootVA, rawRootPA]);
    }
    return YES;
}

static BOOL KREPMResolveContext(pid_t pid, KREPMContext *context,
                                uint64_t *taskOut, uint64_t *mapOut,
                                NSString **error) {
    KREKernelBackend *backend = KREKernelBackendCurrent();
    if (!KREKernelBackendReady(backend)) {
        return KREPMFail(error, @"KRW is not initialized");
    }
    KREKernelOffsets offsets;
    if (!KREKernelBackendOffsets(backend, &offsets)) {
        return KREPMFail(error, @"target layout is not resolved");
    }
    if (pid <= 0) {
        return KREPMFail(error,
            @"kernel_task (pid 0) has no user address space; attach an app process such as SpringBoard or the game");
    }
    if (offsets.kernelVaBits != 42) {
        return KREPMFail(error,
            @"process memory requires the 42-bit kernel target");
    }
    memset(context, 0, sizeof(*context));
    context->backend = backend;
    context->offsets = offsets;

    uint64_t proc = 0, task = 0, map = 0;
    NSString *resolveError = nil;
    if (!KREKernelBackendResolveProc(backend, &offsets, pid, &proc,
                                     &resolveError)) {
        return KREPMFail(error, resolveError ?:
            [NSString stringWithFormat:@"PID %d was not found", pid]);
    }
    uint64_t procRO = 0;
    if (!KREPMReadPointer(context, proc + offsets.procRO, offsets.kernelVaBits,
                          &procRO) ||
        !KREPMReadPointer(context, procRO + offsets.procROTask,
                          offsets.kernelVaBits, &task) ||
        !KREPMReadPointer(context, task + offsets.taskMap,
                          offsets.kernelVaBits, &map)) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"proc 0x%016llx -> proc_ro -> task -> map did not resolve", proc]);
    }
    if (!KREKernelBackendApertureGlobals(
            backend, &context->countPointerAddress,
            &context->tablePointerAddress)) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"physical aperture is unavailable: %@",
            KREKernelBackendLastError(backend)]);
    }
    if (!KREPMResolveRoot(context, task, error)) return NO;
    if (taskOut) *taskOut = task;
    if (mapOut) *mapOut = map;
    return YES;
}

static uint64_t KREPMWalkRead64(void *rawContext, uint64_t address,
                                uint64_t *value) {
    KREPMContext *context = rawContext;
    return KREPMRead64(context, address, value) ? 1 : 0;
}

static int KREPMWalkMapPhysical(void *rawContext, uint64_t physical,
                                uint64_t *alias) {
    KREPMContext *context = rawContext;
    return KREPMMapPhysicalAny(context, physical, alias, NULL) ? 0 : -1;
}

static BOOL KREPMTranslate(KREPMContext *context, uint64_t va,
                           uint64_t *physical, NSString **error) {
    KREWalkOps ops = {
        .read64 = KREPMWalkRead64,
        .map_physical = KREPMWalkMapPhysical,
        .ctx = context,
    };
    uint64_t result = 0;
    int status = krewalk_translate(&context->walk, &ops, va, &result);
    if (status != KREWALK_OK) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"page-table walk failed for 0x%016llx: %s", va,
            krewalk_error_string(status)]);
    }
    *physical = result;
    return YES;
}

static BOOL KREPMReadRangeWithContext(KREPMContext *context,
                                      uint64_t address, size_t length,
                                      void *output, NSString **error) {
    uint8_t *bytes = output;
    size_t done = 0;
    while (done < length) {
        uint64_t va = address + done;
        size_t pageOffset = (size_t)(va & kKREPageMask);
        size_t chunk = length - done;
        size_t room = (size_t)(kKREPageSize - pageOffset);
        if (chunk > room) chunk = room;
        uint64_t physical = 0, pageAlias = 0;
        NSString *stepError = nil;
        if (!KREPMTranslate(context, va, &physical, &stepError) ||
            !KREPMMapPhysical(context, physical & ~kKREPageMask, &pageAlias,
                              &stepError)) {
            if (error) *error = stepError ?: @"page translation failed";
            return NO;
        }
        if (!KREKernelBackendRead(context->backend, pageAlias + pageOffset,
                                  bytes + done, chunk)) {
            if (error) {
                *error = [NSString stringWithFormat:
                    @"page read at 0x%016llx failed: %@", va,
                    KREKernelBackendLastError(context->backend)];
            }
            return NO;
        }
        done += chunk;
    }
    return YES;
}

static BOOL KREPMWriteRangeWithContext(KREPMContext *context,
                                       uint64_t address, const void *input,
                                       size_t length, NSString **error) {
    const uint8_t *bytes = input;
    size_t done = 0;
    uint8_t verify[0x4000];
    while (done < length) {
        uint64_t va = address + done;
        size_t pageOffset = (size_t)(va & kKREPageMask);
        size_t chunk = length - done;
        size_t room = (size_t)(kKREPageSize - pageOffset);
        if (chunk > room) chunk = room;
        uint64_t physical = 0, pageAlias = 0;
        NSString *stepError = nil;
        if (!KREPMTranslate(context, va, &physical, &stepError) ||
            !KREPMMapPhysical(context, physical & ~kKREPageMask, &pageAlias,
                              &stepError)) {
            if (error) *error = stepError ?: @"page translation failed";
            return NO;
        }
        uint64_t alias = pageAlias + pageOffset;
        if (!KREKernelBackendWrite(context->backend, alias, bytes + done,
                                   chunk)) {
            if (error) {
                *error = [NSString stringWithFormat:
                    @"page write at 0x%016llx failed: %@", va,
                    KREKernelBackendLastError(context->backend)];
            }
            return NO;
        }
        if (!KREKernelBackendRead(context->backend, alias, verify, chunk) ||
            memcmp(verify, bytes + done, chunk) != 0) {
            if (error) {
                *error = [NSString stringWithFormat:
                    @"write readback mismatch at 0x%016llx", va];
            }
            return NO;
        }
        done += chunk;
    }
    return YES;
}

BOOL KREPMRead(pid_t pid, uint64_t address, size_t length, NSData **output,
               NSString **error) {
    if (output) *output = nil;
    if (error) *error = nil;
    KREKernelBackend *backend = KREKernelBackendCurrent();
    if (!KREKernelBackendReady(backend)) {
        return KREPMFail(error, @"KRW is not initialized");
    }
    if (length == 0) {
        if (output) *output = [NSData data];
        return YES;
    }
    if (length > kKREMaxTransfer) {
        return KREPMFail(error, @"length exceeds the 1 MiB transfer limit");
    }
    uint64_t end = 0;
    if (__builtin_add_overflow(address, (uint64_t)length - 1, &end)) {
        return KREPMFail(error, @"address range overflows");
    }

    // Canonical kernel addresses use the kernel R/W primitive directly.
    if (address >= UINT64_C(0xffff000000000000)) {
        NSMutableData *data = [NSMutableData dataWithLength:length];
        if (!data) return KREPMFail(error, @"allocation failed");
        if (!KREKernelBackendRead(backend, address, data.mutableBytes,
                                  length)) {
            return KREPMFail(error, [NSString stringWithFormat:
                @"kernel read at 0x%016llx failed: %@", address,
                KREKernelBackendLastError(backend)]);
        }
        if (output) *output = [data copy];
        return YES;
    }
    if (end > kKREUserVAMax) {
        return KREPMFail(error, @"address range is not a user virtual address");
    }
    KREPMContext context;
    if (!KREPMResolveContext(pid, &context, NULL, NULL, error)) return NO;

    NSMutableData *data = [NSMutableData dataWithLength:length];
    if (!data) return KREPMFail(error, @"allocation failed");
    if (!KREPMReadRangeWithContext(&context, address, length,
                                   data.mutableBytes, error)) return NO;
    if (output) *output = [data copy];
    return YES;
}

BOOL KREPMWrite(pid_t pid, uint64_t address, NSData *data, NSString **error) {
    if (error) *error = nil;
    if (!KREWriteAccessEnabled()) {
        return KREPMFail(error,
            @"read-only mode: enable write access to modify process memory");
    }
    if (!data) return KREPMFail(error, @"missing write data");
    size_t length = data.length;
    if (length == 0) return YES;
    KREKernelBackend *backend = KREKernelBackendCurrent();
    if (!KREKernelBackendReady(backend)) {
        return KREPMFail(error, @"KRW is not initialized");
    }
    if (length > kKREMaxTransfer) {
        return KREPMFail(error, @"length exceeds the 1 MiB transfer limit");
    }
    uint64_t end = 0;
    if (__builtin_add_overflow(address, (uint64_t)length - 1, &end)) {
        return KREPMFail(error, @"address range overflows");
    }
    if (address < UINT64_C(0x1000) || end > kKREUserVAMax) {
        return KREPMFail(error,
            @"pm_write accepts user virtual addresses only");
    }
    KREPMContext context;
    if (!KREPMResolveContext(pid, &context, NULL, NULL, error)) return NO;
    return KREPMWriteRangeWithContext(&context, address, data.bytes,
                                      length, error);
}

void KREPMReadBatch(pid_t pid, const uint64_t *addresses, size_t count,
                    size_t size, uint8_t *output8, uint8_t *ok) {
    if (!addresses || !output8 || !ok) return;
    memset(ok, 0, count);
    KREKernelBackend *backend = KREKernelBackendCurrent();
    if (count == 0 || size == 0 || size > 8 ||
        !KREKernelBackendReady(backend)) {
        return;
    }
    KREPMContext context;
    if (!KREPMResolveContext(pid, &context, NULL, NULL, NULL)) return;
    for (size_t i = 0; i < count; ++i) {
        uint64_t address = addresses[i];
        uint64_t end = 0;
        if (__builtin_add_overflow(address, (uint64_t)size - 1, &end) ||
            address < 0x1000 || end > kKREUserVAMax) continue;
        uint8_t *destination = output8 + i * 8;
        memset(destination, 0, 8);
        if (KREPMReadRangeWithContext(&context, address, size,
                                      destination, NULL)) {
            ok[i] = 1;
        }
    }
}

static BOOL KREPMReadSelfTest(NSString **error) {
    const uint64_t original = gKREPMSelfTestWord;
    const uint64_t address = (uint64_t)(uintptr_t)&gKREPMSelfTestWord;
    NSData *output = nil;
    NSString *reason = nil;
    if (!KREPMRead(getpid(), address, sizeof(original), &output, &reason) ||
        output.length != sizeof(original)) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"pm_read self-test failed: %@", reason ?: @"no data"]);
    }
    uint64_t observed = 0;
    [output getBytes:&observed length:sizeof(observed)];
    if (observed != original) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"pm_read self-test mismatch: got=0x%016llx expected=0x%016llx",
            observed, original]);
    }
    return YES;
}

BOOL KREPMWriteSelfTest(NSString **error) {
    if (error) *error = nil;
    if (!KREWriteAccessEnabled()) {
        return KREPMFail(error, @"read-only mode: write access is disabled");
    }
    NSString *reason = nil;
    if (!KREPMReadSelfTest(&reason)) return KREPMFail(error, reason);
    const uint64_t original = gKREPMSelfTestWord;
    const uint64_t address = (uint64_t)(uintptr_t)&gKREPMSelfTestWord;
    uint64_t changed = original ^ UINT64_C(0x0101010101010101);
    NSData *changedData = [NSData dataWithBytes:&changed length:sizeof(changed)];
    if (!KREPMWrite(getpid(), address, changedData, &reason)) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"pm_write self-test failed: %@", reason ?: @"unknown"]);
    }
    if (gKREPMSelfTestWord != changed) {
        return KREPMFail(error,
            @"pm_write self-test did not update the marker");
    }
    NSData *restoreData =
        [NSData dataWithBytes:&original length:sizeof(original)];
    if (!KREPMWrite(getpid(), address, restoreData, &reason)) {
        return KREPMFail(error, [NSString stringWithFormat:
            @"pm_write self-test restore failed: %@", reason ?: @"unknown"]);
    }
    if (gKREPMSelfTestWord != original) {
        return KREPMFail(error, @"pm_write self-test restore mismatch");
    }
    return YES;
}

BOOL KREPMSelfTest(NSString **error) {
    if (error) *error = nil;
    NSString *reason = nil;
    if (!KREPMReadSelfTest(&reason)) return KREPMFail(error, reason);
    if (!KREWriteAccessEnabled()) return YES;
    return KREPMWriteSelfTest(error);
}

#pragma mark - Regions

static NSString *KREProtectionString(uint32_t prot) {
    char text[4] = {'-', '-', '-'};
    if (prot & 1) text[0] = 'r';
    if (prot & 2) text[1] = 'w';
    if (prot & 4) text[2] = 'x';
    return [[NSString alloc] initWithBytes:text length:3
                                  encoding:NSASCIIStringEncoding];
}

static BOOL KREReadRegions(KREPMContext *context, uint64_t map,
                           NSArray<NSDictionary<NSString *, id> *> **out,
                           NSString **error) {
    const KREKernelOffsets *offsets = &context->offsets;
    uint32_t bits = offsets->kernelVaBits;
    uint64_t sentinel = map + offsets->vmMapHdr;
    uint32_t nentries = 0;
    if (!KREPMRead32(context, map + offsets->vmMapHdrNEntries, &nentries) ||
        nentries > kKREMaxRegions) {
        return KREPMFail(error, @"vm_map header did not validate");
    }
    uint64_t entry = 0;
    if (!KREPMReadPointer(context, map + offsets->vmMapHdrNext, bits,
                          &entry)) {
        return KREPMFail(error, @"vm_map first entry pointer is invalid");
    }
    NSMutableArray<NSDictionary<NSString *, id> *> *regions =
        [NSMutableArray array];
    uint64_t limit = (uint64_t)nentries + 16;
    if (limit < 16) limit = 16;
    if (limit > kKREMaxRegions) limit = kKREMaxRegions;
    uint64_t previousAddress = 0;
    for (uint64_t index = 0; index < limit; ++index) {
        if (!entry || entry == sentinel) break;
        if (!KREPMIsKernelPointer(entry, bits)) {
            if (regions.count == 0) {
                return KREPMFail(error,
                    @"vm_map entry pointer did not validate");
            }
            break;
        }
        uint64_t start = 0, end = 0, next = 0;
        uint32_t flags = 0, objectBits = 0;
        if (!KREPMRead64(context, entry + offsets->vmEntryStart, &start) ||
            !KREPMRead64(context, entry + offsets->vmEntryEnd, &end) ||
            !KREPMRead32(context, entry + offsets->vmEntryFlags, &flags) ||
            !KREPMRead32(context, entry + offsets->vmEntryObject,
                         &objectBits)) {
            if (regions.count == 0) {
                return KREPMFail(error, @"vm_map entry fields were unreadable");
            }
            break;
        }
        if (start < 0x1000 || start >= end || end > kKREMaxUserAddress) {
            if (regions.count == 0) {
                return KREPMFail(error, [NSString stringWithFormat:
                    @"vm_map entry bounds did not validate (0x%016llx-0x%016llx)",
                    start, end]);
            }
            break;
        }
        uint32_t prot = (uint32_t)((flags >> offsets->vmEntryProtShift) &
                                   offsets->vmEntryProtMask);
        [regions addObject:@{
            @"start": @(start),
            @"end": @(end),
            @"size": @(end - start),
            @"prot": @(prot),
            @"protString": KREProtectionString(prot),
            @"isSubMap": @((objectBits & 3U) == 3U),
        }];
        if (!KREPMReadPointer(context, entry + offsets->vmEntryNext, bits,
                              &next) || next == entry ||
            next == previousAddress) {
            break;
        }
        previousAddress = entry;
        entry = next;
    }
    if (out) *out = [regions copy];
    return YES;
}

NSArray<NSDictionary<NSString *, id> *> *
KRERegions(pid_t pid, NSString **error) {
    if (error) *error = nil;
    KREKernelBackend *backend = KREKernelBackendCurrent();
    if (!KREKernelBackendReady(backend)) {
        KREPMFail(error, @"KRW is not initialized");
        return nil;
    }
    KREPMContext context;
    uint64_t map = 0;
    if (!KREPMResolveContext(pid, &context, NULL, &map, error)) return nil;
    NSArray<NSDictionary<NSString *, id> *> *regions = nil;
    if (!KREReadRegions(&context, map, &regions, error)) return nil;
    return regions ?: @[];
}

#pragma mark - Engine bridge wrappers (moved from engine_bridge.m)

BOOL KREReadMemory(pid_t pid, uint64_t address, size_t length,
                   NSData **output, NSString **error) {
    if (!KREEngineReady()) {
        if (error) *error = @"KRW is not ready; run the exploit first";
        return NO;
    }
    return KREPMRead(pid, address, length, output, error);
}

BOOL KREWriteMemory(pid_t pid, uint64_t address, NSData *data,
                    NSString **error) {
    if (!KREEngineReady()) {
        if (error) *error = @"KRW is not ready; run the exploit first";
        return NO;
    }
    BOOL ok = KREPMWrite(pid, address, data, error);
    if (!ok) {
        KRELogFormat(@"[write] pid=%d addr=0x%llx len=%lu refused/failed: %@",
            pid, address, (unsigned long)data.length,
            (error && *error) ? *error : @"unknown error");
    }
    return ok;
}

NSArray<NSDictionary<NSString *, id> *> *
KREListRegions(pid_t pid, NSString **error) {
    if (!KREEngineReady()) {
        if (error) *error = @"KRW is not ready; run the exploit first";
        return nil;
    }
    NSArray<NSDictionary<NSString *, id> *> *regions = KRERegions(pid, error);
    if (regions) {
        KRELogFormat(@"[regions] pid=%d listed %lu vm_map regions",
            pid, (unsigned long)regions.count);
    } else if (error && *error) {
        KRELogFormat(@"[regions] pid=%d failed: %@", pid, *error);
    }
    return regions;
}
