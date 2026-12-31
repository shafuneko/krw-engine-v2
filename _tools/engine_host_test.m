// Host-side unit test for the portable memory engine: backend mock pm_read,
// regions, process snapshot, scanner (h5gg_engine core), MCP dispatch, and the
// jinsb backend adapter against mock jinsb headers.
//
// Build (CI macOS):
//   clang -fobjc-arc -fblocks -std=gnu11 -Wall -Wextra \
//     -DKRE_JINSB_PORT -Iengine -I_tools/jinsb_mock -IFloating \
//     engine/pm_walk.c engine/proc_util.c engine/hud_stage.c \
//     engine/kre_kernel_backend.m engine/kre_backend_jinsb.m \
//     engine/kre_engine_runtime.m engine/kre_engine_util.m \
//     engine/engine_mem.m engine/engine_process.m engine/h5gg_engine.m \
//     engine/engine_mcp_dispatch.m \
//     Floating/FloatingHUD.m Floating/FloatingSystem.m \
//     _tools/host_stubs.m _tools/engine_host_test.m \
//     -framework Foundation -lproc -o engine_host_test

#import <Foundation/Foundation.h>
#import <string.h>
#import <unistd.h>

#import "engine_mcp_dispatch.h"
#import "engine_mem.h"
#import "engine_process.h"
#import "h5gg_engine.h"
#import "kre_backend_jinsb.h"
#import "kre_engine_runtime.h"
#import "kre_engine_util.h"
#import "kre_kernel_backend.h"

#ifdef KRE_JINSB_PORT
#import "Kernel.h"
#import "krw.h"
#import "krw_ext.h"
#endif

extern int proc_name(int pid, void *buffer, uint32_t bufferSize);

#define TABLE_MASK 0x0000ffffffffc000ULL

static const uint64_t kHostKernelSlide = 0x4000000ULL;
static const uint64_t kHostKernelBase = 0xfffffe1000000000ULL + 0x4000000ULL;
static const uint64_t kHostAllprocHead = 0xfffffe3000000000ULL;
static const uint64_t kHostProcRegion = 0xfffffe4000000000ULL;
static const uint64_t kHostProcRORegion = 0xfffffe5000000000ULL;
static const uint64_t kHostUcredRegion = 0xfffffe5100000000ULL;
static const uint64_t kHostTaskRegion = 0xfffffe6000000000ULL;
static const uint64_t kHostMapRegion = 0xfffffe7000000000ULL;
static const uint64_t kHostEntryRegion = 0xfffffe7100000000ULL;
static const uint64_t kHostPmapRegion = 0xfffffe7200000000ULL;
static const uint64_t kHostRootTableVA = 0xfffffe7300000000ULL;
static const uint64_t kHostGlobalRegion = 0xfffffe8000000000ULL;
static const uint64_t kHostPhysBase = 0x101000000ULL;
static const uint64_t kHostApertureVA = 0xfffffd1000000000ULL;

static const uint64_t kHostCountPtrAddr = 0xfffffe8000000100ULL;
static const uint64_t kHostCountWordAddr = 0xfffffe8000000200ULL;
static const uint64_t kHostTablePtrAddr = 0xfffffe8000000108ULL;
static const uint64_t kHostApertureTableAddr = 0xfffffe8000000300ULL;
static const uint64_t kHostDescriptorAddr = 0xfffffe8000000400ULL;
static const uint64_t kHostHashTableAddr = 0xfffffe8000001000ULL;

typedef struct {
    uint64_t base;
    size_t size;
    uint8_t *data;
} HostRegion;

typedef struct {
    HostRegion regions[32];
    int regionCount;
    uint64_t kernelBase;
    uint64_t kernelSlide;
    uint64_t allprocHeadRt;
    uint64_t countPtrAddr;
    uint64_t tablePtrAddr;
    uint64_t descriptorAddr;
    uint64_t selfProc;
    uint64_t selfTask;
    uint64_t targetProc;
    uint64_t springProc;
    KREKernelOffsets offsets;
    BOOL ready;
    BOOL disablePidHash;
} HostFixture;

static HostFixture gFixture;
static int gFailures = 0;

static void check(const char *name, int condition) {
    if (condition) {
        printf("PASS %s\n", name);
    } else {
        printf("FAIL %s\n", name);
        gFailures++;
    }
}

static void checkString(const char *name, NSString *got, NSString *want) {
    if ([got isEqualToString:want]) {
        printf("PASS %s\n", name);
    } else {
        printf("FAIL %s: got=%s want=%s\n", name,
               got.UTF8String ?: "(null)", want.UTF8String ?: "(null)");
        gFailures++;
    }
}

static HostRegion *host_region_for(uint64_t address, size_t size) {
    for (int i = 0; i < gFixture.regionCount; ++i) {
        HostRegion *region = &gFixture.regions[i];
        if (address < region->base) continue;
        uint64_t offset = address - region->base;
        if (offset <= region->size && size <= region->size - offset) {
            return region;
        }
    }
    return NULL;
}

BOOL KREHostFixtureRead(uint64_t address, void *out, size_t size) {
    if (!out) return NO;
    if (size == 0) return YES;
    HostRegion *region = host_region_for(address, size);
    if (!region) return NO;
    memcpy(out, region->data + (address - region->base), size);
    return YES;
}

BOOL KREHostFixtureWrite(uint64_t address, const void *input, size_t size) {
    if (!input) return NO;
    if (size == 0) return YES;
    HostRegion *region = host_region_for(address, size);
    if (!region) return NO;
    memcpy(region->data + (address - region->base), input, size);
    return YES;
}

static uint8_t *host_add_region(HostFixture *fixture, uint64_t base,
                                size_t size) {
    if (fixture->regionCount >= 32) {
        printf("FAIL fixture region limit\n");
        gFailures++;
        return NULL;
    }
    uint8_t *data = calloc(1, size);
    HostRegion *region = &fixture->regions[fixture->regionCount++];
    region->base = base;
    region->size = size;
    region->data = data;
    return data;
}

static void host_add_alias_region(HostFixture *fixture, uint64_t base,
                                  size_t size, uint8_t *data) {
    if (fixture->regionCount >= 32) {
        printf("FAIL fixture alias region limit\n");
        gFailures++;
        return;
    }
    HostRegion *region = &fixture->regions[fixture->regionCount++];
    region->base = base;
    region->size = size;
    region->data = data;
}

static void host_write_bytes(uint64_t address, const void *bytes, size_t size) {
    if (!KREHostFixtureWrite(address, bytes, size)) {
        printf("FAIL fixture write 0x%llx (%zu bytes)\n",
               (unsigned long long)address, size);
        gFailures++;
    }
}

static void host_write64(uint64_t address, uint64_t value) {
    host_write_bytes(address, &value, sizeof(value));
}

static void host_write32(uint64_t address, uint32_t value) {
    host_write_bytes(address, &value, sizeof(value));
}

static uint64_t host_read64(uint64_t address) {
    uint64_t value = 0;
    KREHostFixtureRead(address, &value, sizeof(value));
    return value;
}

static uint32_t host_pid_hash(uint32_t pid) {
    pid ^= pid >> 16;
    pid *= UINT32_C(0x7feb352d);
    pid ^= pid >> 15;
    pid *= UINT32_C(0x846ca68b);
    pid ^= pid >> 16;
    return pid;
}

static uint64_t host_proc_addr(int index) {
    return kHostProcRegion + (uint64_t)index * 0x2000;
}

static uint64_t host_setup_proc(HostFixture *fixture, int index, uint32_t pid,
                                const char *comm, const char *pname,
                                uint32_t uid, uint32_t gid) {
    uint64_t proc = host_proc_addr(index);
    uint64_t procRO = kHostProcRORegion + (uint64_t)index * 0x1000;
    uint64_t ucred = kHostUcredRegion + (uint64_t)index * 0x1000;
    uint64_t task = kHostTaskRegion + (uint64_t)index * 0x1000;
    uint64_t map = kHostMapRegion + (uint64_t)index * 0x1000;
    uint64_t pmap = kHostPmapRegion + (uint64_t)index * 0x1000;
    uint64_t entry1 = kHostEntryRegion + (uint64_t)(index * 4) * 0x100;
    uint64_t entry2 = entry1 + 0x100;

    host_write32(proc + 0x60, pid);
    host_write64(proc + 0x18, procRO);
    char commBuf[17] = {0};
    strncpy(commBuf, comm ?: "", 16);
    char nameBuf[33] = {0};
    strncpy(nameBuf, pname ?: comm ?: "", 32);
    host_write_bytes(proc + 0x55c, commBuf, sizeof(commBuf));
    host_write_bytes(proc + 0x56d, nameBuf, sizeof(nameBuf));
    host_write32(proc + 0x28, uid);
    host_write32(proc + 0x2c, gid);

    host_write64(procRO + 0x8, task);
    host_write64(procRO + 0x30, ucred);
    host_write32(ucred + 0x18, uid);
    host_write32(ucred + 0x28, gid);

    host_write64(task + 0x28, map);
    host_write64(map + 0x00, entry1);
    host_write32(map + 0x28, 2);
    host_write64(map + 0x58, pmap);

    host_write64(entry1 + 0x08, entry2);
    host_write64(entry1 + 0x10, 0x100000000ULL);
    host_write64(entry1 + 0x18, 0x100004000ULL);
    host_write32(entry1 + 0x38, 3U << 4);
    host_write64(entry2 + 0x08, map);
    host_write64(entry2 + 0x10, 0x100004000ULL);
    host_write64(entry2 + 0x18, 0x100008000ULL);
    host_write32(entry2 + 0x38, 5U << 4);

    host_write64(pmap + 0, kHostRootTableVA);
    host_write64(pmap + 8, 0);

    if (index == 2) fixture->selfTask = task;
    return proc;
}

static void host_link_hash_bucket(HostFixture *fixture, uint64_t proc,
                                  uint32_t pid) {
    (void)fixture;
    uint32_t index = host_pid_hash(pid) & 0x3f;
    uint64_t bucket = kHostHashTableAddr + (uint64_t)index * 8;
    uint64_t link = proc + 0xa0;
    uint64_t old = host_read64(bucket);
    host_write64(proc + 0xa0, old);
    host_write64(bucket, link);
}

static void fixture_init(HostFixture *fixture) {
    memset(fixture, 0, sizeof(*fixture));
    fixture->kernelBase = kHostKernelBase;
    fixture->kernelSlide = kHostKernelSlide;
    fixture->allprocHeadRt = kHostAllprocHead;
    fixture->countPtrAddr = kHostCountPtrAddr;
    fixture->tablePtrAddr = kHostTablePtrAddr;
    fixture->descriptorAddr = kHostDescriptorAddr;
    fixture->ready = YES;

    host_add_region(fixture, kHostAllprocHead, 0x1000);
    host_add_region(fixture, kHostProcRegion, 0x20000);
    host_add_region(fixture, kHostProcRORegion, 0x10000);
    host_add_region(fixture, kHostUcredRegion, 0x10000);
    host_add_region(fixture, kHostTaskRegion, 0x10000);
    host_add_region(fixture, kHostMapRegion, 0x10000);
    host_add_region(fixture, kHostEntryRegion, 0x10000);
    host_add_region(fixture, kHostPmapRegion, 0x10000);
    host_add_region(fixture, kHostRootTableVA, 0x4000);
    host_add_region(fixture, kHostGlobalRegion, 0x4000);
    uint8_t *physical = host_add_region(fixture, kHostPhysBase, 4 * 0x4000);
    host_add_alias_region(fixture, kHostApertureVA, 4 * 0x4000, physical);

    KREKernelOffsets offsets = KREKernelOffsetsDefault24B156(42);
    offsets.allproc = kHostAllprocHead - kHostKernelSlide;
    offsets.procPid = 0x60;
    offsets.procPidHashLink = 0xa0;
    offsets.procRO = 0x18;
    offsets.procROTask = 0x8;
    offsets.procROUcred = 0x30;
    offsets.procComm = 0x55c;
    offsets.procName = 0x56d;
    offsets.procNameCount = 2;
    offsets.procNameOffsets[0] = 0x55c;
    offsets.procNameOffsets[1] = 0x56d;
    offsets.procUid = 0;
    offsets.procGid = 0;
    offsets.ucredUid = 0x18;
    offsets.ucredGid = 0x28;
    fixture->offsets = offsets;

    char selfName[64] = {0};
    if (proc_name(getpid(), selfName, sizeof(selfName)) <= 0 ||
        selfName[0] == '\0') {
        strncpy(selfName, "hosttest", sizeof(selfName) - 1);
    }
    char selfShort[17] = {0};
    strncpy(selfShort, selfName, 16);

    uint64_t spring = host_setup_proc(fixture, 0, 54, "SpringBoard",
                                      "SpringBoard", 501, 501);
    uint64_t target = host_setup_proc(fixture, 1, 501, "Game",
                                      "GameLongProcessName", 501, 501);
    uint64_t self = host_setup_proc(fixture, 2, (uint32_t)getpid(), selfShort,
                                    selfName, (uint32_t)getuid(),
                                    (uint32_t)getgid());
    fixture->springProc = spring;
    fixture->targetProc = target;
    fixture->selfProc = self;

    host_write64(kHostAllprocHead + 0, spring);
    host_write64(kHostAllprocHead + 8, 0);
    host_write64(spring + 0x00, target);
    host_write64(spring + 0x08, kHostAllprocHead);
    host_write64(target + 0x00, self);
    host_write64(target + 0x08, spring);
    host_write64(self + 0x00, 0);
    host_write64(self + 0x08, target);

    // Real 42-bit descriptors keep the table's MTE tag in bits 59:56; the
    // shift lives in bits 55:48 and the table low bits in 41:0.
    uint64_t descriptor = (kHostHashTableAddr & 0x3ffffffffffULL) |
                          (58ULL << 48) | (0xfULL << 56);
    host_write64(kHostDescriptorAddr, descriptor);
    host_link_hash_bucket(fixture, spring, 54);
    host_link_hash_bucket(fixture, target, 501);
    host_link_hash_bucket(fixture, self, (uint32_t)getpid());

    host_write64(kHostCountPtrAddr, kHostCountWordAddr);
    host_write64(kHostCountWordAddr, 1);
    host_write64(kHostTablePtrAddr, kHostApertureTableAddr);
    host_write64(kHostApertureTableAddr + 0, kHostPhysBase);
    host_write64(kHostApertureTableAddr + 8, kHostApertureVA);
    host_write64(kHostApertureTableAddr + 16, 4);

    uint64_t t2pa = kHostPhysBase;
    uint64_t t3pa = kHostPhysBase + 0x4000;
    uint64_t data0pa = kHostPhysBase + 0x8000;
    uint64_t data1pa = kHostPhysBase + 0xc000;
    host_write64(kHostRootTableVA + 0 * 8, (t2pa & TABLE_MASK) | 3ULL);
    host_write64(kHostPhysBase + 0x80 * 8, (t3pa & TABLE_MASK) | 3ULL);
    host_write64(kHostPhysBase + 0x4000 + 0 * 8,
                 (data0pa & TABLE_MASK) | 3ULL);
    host_write64(kHostPhysBase + 0x4000 + 1 * 8,
                 (data1pa & TABLE_MASK) | 3ULL);

    host_write32(kHostPhysBase + 0x8000 + 0x100, 0x12345678U);
    host_write32(kHostPhysBase + 0x8000 + 0x200, 0x12345678U);
    host_write32(kHostPhysBase + 0x8000 + 0x300, 0x11223344U);
}

// ---------------------------------------------------------------------------
// Mock backend (function table only; exercises the generic engine path)

static BOOL mockReady(void *context) {
    (void)context;
    return gFixture.ready;
}

static int mockRead(void *context, uint64_t address, void *output,
                    size_t size) {
    (void)context;
    return KREHostFixtureRead(address, output, size) ? 0 : -1;
}

static int mockWrite(void *context, uint64_t address, const void *input,
                     size_t size) {
    (void)context;
    return KREHostFixtureWrite(address, input, size) ? 0 : -1;
}

static uint64_t mockKernelBase(void *context) {
    (void)context;
    return gFixture.kernelBase;
}

static uint64_t mockKernelSlide(void *context) {
    (void)context;
    return gFixture.kernelSlide;
}

static NSString *mockLastError(void *context) {
    (void)context;
    return @"mock backend error";
}

static BOOL mockGetOffsets(void *context, KREKernelOffsets *offsets) {
    (void)context;
    if (!offsets || !gFixture.ready) return NO;
    *offsets = gFixture.offsets;
    return YES;
}

static BOOL mockPidHashDescriptor(void *context, uint64_t *address) {
    (void)context;
    if (gFixture.disablePidHash || !address) return NO;
    *address = gFixture.descriptorAddr;
    return YES;
}

static BOOL mockApertureGlobals(void *context, uint64_t *countPointerAddress,
                                uint64_t *tablePointerAddress) {
    (void)context;
    if (!countPointerAddress || !tablePointerAddress) return NO;
    *countPointerAddress = gFixture.countPtrAddr;
    *tablePointerAddress = gFixture.tablePtrAddr;
    return YES;
}

static NSString *mockCarrierName(void *context) {
    (void)context;
    return @"mock";
}

static const KREKernelBackendOps gMockOps = {
    .name = "mock",
    .isReady = mockReady,
    .kread = mockRead,
    .kwrite = mockWrite,
    .kernelBase = mockKernelBase,
    .kernelSlide = mockKernelSlide,
    .lastError = mockLastError,
    .getOffsets = mockGetOffsets,
    .pidHashDescriptor = mockPidHashDescriptor,
    .physicalApertureGlobals = mockApertureGlobals,
    .mapPhysical = NULL,
    .resolveProc = NULL,
    .carrierName = mockCarrierName,
};

static KREKernelBackend gMockBackend = {
    .ops = &gMockOps,
    .context = NULL,
};

// ---------------------------------------------------------------------------
// jinsb backend mock functions (compiled with -DKRE_JINSB_PORT)

#ifdef KRE_JINSB_PORT
int krw_kreadbuf(uint64_t kaddr, void *output, size_t size) {
    return KREHostFixtureRead(kaddr, output, size) ? KRWStatusOK :
        KRWStatusPrimitiveFailed;
}

int krw_kwritebuf(uint64_t kaddr, const void *input, size_t size) {
    return KREHostFixtureWrite(kaddr, input, size) ? KRWStatusOK :
        KRWStatusPrimitiveFailed;
}

BOOL krw_is_ready(void) {
    return gFixture.ready;
}

KRWInfo krw_info(void) {
    KRWInfo info = {gFixture.kernelSlide, gFixture.kernelBase};
    return info;
}

NSString *krw_last_error(void) {
    return @"mock-krw-error";
}

BOOL krw_process_layout(KRWProcessLayout *layout) {
    if (!layout || !gFixture.ready) return NO;
    KRWProcessLayout value = {
        .allproc = gFixture.offsets.allproc,
        .procPidOffset = gFixture.offsets.procPid,
        .procROOffset = gFixture.offsets.procRO,
        .procROCredOffset = gFixture.offsets.procROUcred,
        .credLabelOffset = 0x78,
        .labelSandboxOffset = 0,
    };
    *layout = value;
    return YES;
}

NSString *krw_ext_last_error(void) {
    return @"mock-ext-error";
}

int krw_kzero64(uint64_t kaddr) {
    uint64_t zero = 0;
    return krw_kwritebuf(kaddr, &zero, sizeof(zero));
}

BOOL krw_ext_socket_carrier(void) {
    return NO;
}

BOOL krw_ext_bulk_useful(void) {
    return NO;
}

BOOL krw_ext_clean_exact_write(void) {
    return NO;
}

int krw_pid_hash_descriptor(uint64_t *address) {
    if (!gFixture.ready || gFixture.disablePidHash || !address) {
        return KRWStatusNotReady;
    }
    *address = gFixture.descriptorAddr;
    return KRWStatusOK;
}

int krw_physical_aperture_globals(uint64_t *countPointerAddress,
                                  uint64_t *tablePointerAddress) {
    if (!gFixture.ready || !countPointerAddress || !tablePointerAddress) {
        return KRWStatusNotReady;
    }
    *countPointerAddress = gFixture.countPtrAddr;
    *tablePointerAddress = gFixture.tablePtrAddr;
    return KRWStatusOK;
}

uint64_t fc_proc(void) {
    return gFixture.selfProc;
}

uint64_t fc_task(void) {
    return gFixture.selfTask;
}

uint64_t fc_strip(uint64_t pointer) {
    return pointer & 0x00ffffffffffffffULL;
}

int fc_kernel_39bit(void) {
    return 0;
}

int fc_kread(uint64_t address, void *out, uint32_t size) {
    return KREHostFixtureRead(address, out, size) ? 0 : -1;
}

int fc_kwrite64(const char *what, uint64_t address, uint64_t value, int live) {
    (void)what;
    (void)live;
    return KREHostFixtureWrite(address, &value, sizeof(value)) ? 0 : -1;
}

int kernel_run(void (*hook)(void)) {
    if (hook) hook();
    return 0;
}

int kernel_selftest(void) {
    return 0;
}
#endif

// ---------------------------------------------------------------------------
// MCP dispatch helpers

static NSDictionary *dispatchCall(NSString *tool, id arguments) {
    NSString *argumentsJSON = nil;
    if ([arguments isKindOfClass:NSString.class]) {
        argumentsJSON = arguments;
    } else if (arguments) {
        NSData *data = [NSJSONSerialization dataWithJSONObject:arguments
                                                       options:0
                                                         error:nil];
        argumentsJSON = data ? [[NSString alloc] initWithData:data
                                                    encoding:NSUTF8StringEncoding]
                             : nil;
    }
    NSString *result = KREEngineMCPDispatch(tool, argumentsJSON);
    NSData *data = [result dataUsingEncoding:NSUTF8StringEncoding];
    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data
                                                       options:0
                                                         error:nil] : nil;
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}

static NSString *envelopeText(NSDictionary *envelope) {
    NSArray *content = envelope[@"content"];
    if (![content isKindOfClass:NSArray.class] || content.count == 0) return nil;
    NSDictionary *first = content[0];
    return [first isKindOfClass:NSDictionary.class] ? first[@"text"] : nil;
}

static id parseJSONText(NSString *text) {
    if (!text.length) return nil;
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    return data ? [NSJSONSerialization JSONObjectWithData:data options:0
                                                    error:nil] : nil;
}

static NSDictionary *testStatusExtras(void *context) {
    (void)context;
    return @{@"app": @"host-test", @"overlay": @{@"backend": @"stub"}};
}

// ---------------------------------------------------------------------------
// Tests

static void test_pm_read_write_regions(void) {
    NSString *error = nil;
    NSData *data = nil;
    BOOL ok = KREPMRead(501, 0x100000100ULL, 16, &data, &error);
    check("pm_read user page succeeds", ok && data.length == 16);
    if (ok && data.length == 16) {
        uint32_t first = 0;
        [data getBytes:&first length:sizeof(first)];
        check("pm_read user page data matches fixture",
              first == 0x12345678U);
    }

    uint64_t kernelWord = 0;
    check("pm_read kernel address direct path",
          KREPMRead(0, kHostProcRegion, sizeof(kernelWord), &data, &error) &&
          data.length == sizeof(kernelWord));
    if (data.length == sizeof(kernelWord)) {
        [data getBytes:&kernelWord length:sizeof(kernelWord)];
        check("pm_read kernel word matches fixture",
              kernelWord == host_read64(kHostProcRegion));
    }

    check("pm_read rejects pid 0", !KREPMRead(0, 0x100000000ULL, 4, &data, &error));

    NSArray<NSDictionary<NSString *, id> *> *regions =
        KRERegions(501, &error);
    check("regions lists two vm_map entries", regions.count == 2);
    if (regions.count == 2) {
        check("region 0 bounds",
              [regions[0][@"start"] unsignedLongLongValue] == 0x100000000ULL &&
              [regions[0][@"end"] unsignedLongLongValue] == 0x100004000ULL);
        checkString("region 0 prot", regions[0][@"protString"], @"rw-");
        checkString("region 1 prot", regions[1][@"protString"], @"r-x");
    }

    KRESetWriteAccess(NO);
    check("write gate closed by default", !KREWriteAccessEnabled());
    NSData *writeData = [NSData dataWithBytes:"\xde\xad\xbe\xef" length:4];
    check("pm_write refused while gate closed",
          !KREPMWrite(501, 0x100000300ULL, writeData, &error));
    KRESetWriteAccess(YES);
    check("write gate opens", KREWriteAccessEnabled());
    check("pm_write succeeds when gate open",
          KREPMWrite(501, 0x100000300ULL, writeData, &error));
    uint8_t verifyBytes[4] = {0};
    check("pm_write readback in fixture",
          KREHostFixtureRead(kHostPhysBase + 0x8000 + 0x300, verifyBytes,
                             sizeof(verifyBytes)) &&
          memcmp(verifyBytes, "\xde\xad\xbe\xef", 4) == 0);
    KRESetWriteAccess(NO);
    check("write gate closes", !KREWriteAccessEnabled());
}

static void test_process_snapshot(void) {
    NSString *error = nil;
    NSArray<NSDictionary<NSString *, id> *> *list =
        KRESnapshotProcessesMatching(nil, &error);
    check("process snapshot succeeds", list != nil);
    check("process snapshot returns at least 3 procs", list.count >= 3);
    checkString("process snapshot source", KREProcessSnapshotSource(),
                @"allproc");

    NSArray<NSDictionary<NSString *, id> *> *game =
        KRESnapshotProcessesMatching(@"game", &error);
    check("process search finds Game only", game.count == 1);
    if (game.count == 1) {
        NSDictionary *row = game[0];
        check("Game pid", [row[@"pid"] intValue] == 501);
        checkString("Game name", row[@"name"], @"Game");
        check("Game uid from ucred chain", [row[@"uid"] unsignedIntValue] == 501);
        check("Game gid from ucred chain", [row[@"gid"] unsignedIntValue] == 501);
        checkString("Game nameSource", row[@"nameSource"], @"p_comm");
        checkString("Game kaddr",
                    row[@"proc"],
                    [NSString stringWithFormat:@"0x%llx", gFixture.targetProc]);
    }
    NSArray<NSDictionary<NSString *, id> *> *spring =
        KRESnapshotProcessesMatching(@"spring", &error);
    check("process search is case-insensitive", spring.count == 1 &&
          [spring[0][@"pid"] intValue] == 54);
    NSArray<NSDictionary<NSString *, id> *> *byPid =
        KRESnapshotProcessesMatching(@"501", &error);
    check("process search matches pid", byPid.count >= 1);
}

static void test_scanner_and_values(void) {
    KRESetAttachedProcessInfo(501, @"Game", 501, 501, gFixture.targetProc);
    host_write32(kHostPhysBase + 0x8000 + 0x100, 0x12345678U);
    host_write32(kHostPhysBase + 0x8000 + 0x200, 0x12345678U);
    host_write32(kHostPhysBase + 0x8000 + 0x300, 0x11223344U);
    KREH5GGClearResults();
    NSString *error = nil;
    KRESetWriteAccess(NO);
    NSDictionary *stats = KREH5GGSearchNumber(@"305419896", @"I32",
                                              @"0x100000000",
                                              @"0x100004000", 0, &error);
    check("scan_number first scan succeeds", stats != nil);
    check("scan_number finds two I32 matches", [stats[@"count"] intValue] == 2);
    check("scan results count", KREH5GGResultsCount() == 2);
    NSArray<NSDictionary<NSString *, id> *> *results =
        KREH5GGGetResults(10, 0);
    check("get_results returns rows with address/value/type",
          results.count == 2 &&
          [results[0][@"address"] isKindOfClass:NSString.class] &&
          [results[0][@"value"] isEqualToString:@"305419896"] &&
          [results[0][@"type"] isEqualToString:@"I32"]);

    NSString *value = KREH5GGGetValue(501, @"0x100000100", @"I32", &error);
    checkString("get_value I32", value, @"305419896");

    check("set_value refused while read-only",
          !KREH5GGSetValue(501, @"0x100000100", @"42", @"I32", &error));
    KRESetWriteAccess(YES);
    check("set_value succeeds when gate open",
          KREH5GGSetValue(501, @"0x100000100", @"42", @"I32", &error));
    checkString("set_value readback", KREH5GGGetValue(501, @"0x100000100",
                                                      @"I32", &error),
                @"42");

    NSDictionary *nextStats = KREH5GGNext(@"42", @"I32", &error);
    check("next scan refines to one match",
          nextStats != nil && [nextStats[@"count"] intValue] == 1);
    KREH5GGClearResults();
    check("clear results", KREH5GGResultsCount() == 0);

    NSArray *ranges = KREH5GGRangesList(501, @"", &error);
    check("ranges list returns module array", ranges != nil);
    KRESetWriteAccess(NO);
}

static void test_mcp_dispatch(void) {
    KREEngineRuntimeReset();
    KREEngineRuntimeSetStatusExtrasProvider(testStatusExtras, NULL);
    KREKernelBackendSetCurrent(&gMockBackend);
    KREEngineRuntimeSetVersion(@"3.0.0");
    KRESetWriteAccess(NO);
    KREH5GGClearResults();
    KRESetAttachedProcessInfo(501, @"Game", 501, 501, gFixture.targetProc);
    host_write32(kHostPhysBase + 0x8000 + 0x100, 0x12345678U);
    host_write32(kHostPhysBase + 0x8000 + 0x200, 0x12345678U);
    host_write32(kHostPhysBase + 0x8000 + 0x300, 0x11223344U);

    NSDictionary *env = dispatchCall(@"engine_status", @{});
    check("dispatch engine_status ok", env != nil && [env[@"ok"] boolValue] &&
          ![env[@"isError"] boolValue]);
    NSDictionary *status = parseJSONText(envelopeText(env));
    check("engine_status text is JSON", [status isKindOfClass:NSDictionary.class]);
    checkString("engine_status backend", status[@"backend"], @"mock");
    checkString("engine_status version", status[@"version"], @"3.0.0");
    check("engine_status attachedPid", [status[@"attachedPid"] intValue] == 501);
    check("engine_status kernelBase matches",
          [status[@"kernelBase"] isEqualToString:
              [NSString stringWithFormat:@"0x%llx", kHostKernelBase]]);
    check("engine_status merges extras", [status[@"app"] isEqualToString:@"host-test"]);
    check("engine_status structured matches text",
          [env[@"structured"] isKindOfClass:NSDictionary.class] &&
          [env[@"structured"][@"writeEnabled"] boolValue] == NO);
    check("engine_status includes offsetsReady",
          [status[@"offsetsReady"] boolValue] == YES);

    env = dispatchCall(@"list_processes", @{@"search": @"game"});
    check("dispatch list_processes ok", env != nil && ![env[@"isError"] boolValue]);
    NSArray *rows = parseJSONText(envelopeText(env));
    check("list_processes returns Game row", rows.count == 1 &&
          [rows[0][@"pid"] intValue] == 501 &&
          [rows[0][@"name"] isEqualToString:@"Game"] &&
          [rows[0][@"kaddr"] isKindOfClass:NSString.class]);

    env = dispatchCall(@"attach", @{@"name": @"SpringBoard"});
    check("dispatch attach by name ok", env != nil && ![env[@"isError"] boolValue]);
    NSDictionary *attached = parseJSONText(envelopeText(env));
    check("attach sets attached pid", [attached[@"pid"] intValue] == 54 &&
          KREAttachedPID() == 54);
    checkString("attach sets attached name", KREAttachedName(), @"SpringBoard");

    env = dispatchCall(@"attach", @{@"pid": @501});
    check("dispatch attach by pid ok", env != nil && ![env[@"isError"] boolValue] &&
          KREAttachedPID() == 501);

    env = dispatchCall(@"list_regions", @{});
    check("dispatch list_regions ok", env != nil && ![env[@"isError"] boolValue]);
    NSDictionary *regionPayload = parseJSONText(envelopeText(env));
    check("list_regions payload tracks attached pid",
          [regionPayload[@"pid"] intValue] == 501 &&
          [regionPayload[@"regions"] count] == 2);

    env = dispatchCall(@"read_memory", @{@"addr": @"0x100000100",
                                         @"length": @16});
    check("dispatch read_memory ok", env != nil && ![env[@"isError"] boolValue]);
    NSString *readText = envelopeText(env);
    check("read_memory text has hex and ascii",
          [readText hasPrefix:@"78563412"] &&
          [readText containsString:@"ASCII:"]);

    env = dispatchCall(@"write_memory", @{@"addr": @"0x100000200",
                                          @"hexdata": @"01020304"});
    check("dispatch write_memory refused while read-only",
          env != nil && [env[@"isError"] boolValue]);

    env = dispatchCall(@"set_value", @{@"addr": @"0x100000100",
                                       @"type": @"I32",
                                       @"value": @"7"});
    check("dispatch set_value refused while read-only",
          env != nil && [env[@"isError"] boolValue]);

    env = dispatchCall(@"write_gate", @{@"enabled": @YES});
    check("dispatch write_gate enable ok", env != nil && ![env[@"isError"] boolValue]);
    check("write_gate opened gate", KREWriteAccessEnabled());

    env = dispatchCall(@"write_memory", @{@"addr": @"0x100000300",
                                          @"hexdata": @"a1 b2 c3 d4"});
    check("dispatch write_memory ok when gate open",
          env != nil && ![env[@"isError"] boolValue]);
    uint8_t written[4] = {0};
    check("write_memory wrote fixture bytes",
          KREHostFixtureRead(kHostPhysBase + 0x8000 + 0x300, written, 4) &&
          written[0] == 0xa1 && written[3] == 0xd4);

    env = dispatchCall(@"set_value", @{@"addr": @"0x100000104",
                                       @"type": @"I32",
                                       @"value": @"99"});
    check("dispatch set_value ok when gate open",
          env != nil && ![env[@"isError"] boolValue]);
    env = dispatchCall(@"get_value", @{@"addr": @"0x100000104",
                                       @"type": @"I32"});
    check("dispatch get_value reads back 99",
          env != nil && ![env[@"isError"] boolValue] &&
          [envelopeText(env) isEqualToString:@"99"]);

    env = dispatchCall(@"write_gate", @{@"enabled": @NO});
    check("dispatch write_gate disable ok",
          env != nil && ![env[@"isError"] boolValue] &&
          !KREWriteAccessEnabled());

    env = dispatchCall(@"scan_number", @{@"value": @"305419896",
                                         @"type": @"I32",
                                         @"maxBytes": @65536,
                                         @"mode": @"new"});
    check("dispatch scan_number ok", env != nil && ![env[@"isError"] boolValue]);
    NSDictionary *scanStats = parseJSONText(envelopeText(env));
    check("dispatch scan_number finds matches",
          [scanStats[@"count"] intValue] >= 1);

    env = dispatchCall(@"get_results", @{@"count": @5});
    check("dispatch get_results ok", env != nil && ![env[@"isError"] boolValue]);
    NSArray *scanRows = parseJSONText(envelopeText(env));
    check("dispatch get_results returns rows",
          [scanRows isKindOfClass:NSArray.class] && scanRows.count >= 1);

    env = dispatchCall(@"clear_results", @{});
    check("dispatch clear_results ok", env != nil && ![env[@"isError"] boolValue] &&
          KREH5GGResultsCount() == 0);

    env = dispatchCall(@"write_gate", @{@"enabled": @"maybe"});
    check("dispatch write_gate rejects invalid bool",
          env != nil && [env[@"isError"] boolValue]);

    env = dispatchCall(@"not_a_tool", @{});
    check("dispatch unknown tool errors",
          env != nil && [env[@"isError"] boolValue] &&
          [envelopeText(env) containsString:@"unknown tool"]);

    env = dispatchCall(@"read_memory", @"not-json");
    check("dispatch invalid arguments JSON errors",
          env != nil && [env[@"isError"] boolValue]);

    env = dispatchCall(@"read_memory", @{@"addr": @"0x100000100",
                                         @"length": @65537});
    check("dispatch read_memory rejects oversized length",
          env != nil && [env[@"isError"] boolValue]);

    env = dispatchCall(@"list_processes", @{@"search": @"game"});
    check("dispatch list_processes works with write gate closed",
          env != nil && ![env[@"isError"] boolValue]);

    // Manifest consistency: runtime manifest vs engine_mcp_manifest.json.
    NSString *manifestJSON = KREEngineMCPManifestJSON();
    NSDictionary *runtimeManifest = parseJSONText(manifestJSON);
    check("runtime manifest is JSON", [runtimeManifest isKindOfClass:NSDictionary.class]);
    NSArray<NSDictionary *> *defs = KREEngineMCPToolDefinitions();
    check("runtime manifest lists 12 tools", [runtimeManifest[@"tools"] count] == 12 &&
          defs.count == 12);
    NSData *fileData = [NSData dataWithContentsOfFile:@"engine/engine_mcp_manifest.json"];
    NSDictionary *fileManifest = fileData ?
        [NSJSONSerialization JSONObjectWithData:fileData options:0 error:nil] : nil;
    check("engine_mcp_manifest.json parses",
          [fileManifest isKindOfClass:NSDictionary.class]);
    check("runtime manifest matches file tools",
          [runtimeManifest[@"tools"] isEqualToArray:fileManifest[@"tools"]]);
    check("runtime manifest matches file version/handler",
          [runtimeManifest[@"version"] isEqualToString:fileManifest[@"version"]] &&
          [runtimeManifest[@"handler"] isEqualToString:fileManifest[@"handler"]]);
}

#ifdef KRE_JINSB_PORT
static void test_jinsb_backend_adapter(void) {
    KREBackendJinsbInstall();
    check("jinsb backend available", KREBackendJinsbAvailable());
    checkString("jinsb backend installed",
                KREKernelBackendName(KREKernelBackendCurrent()), @"jinsb");
    check("jinsb backend ready", KREKernelBackendReady(KREKernelBackendCurrent()));

    KREKernelOffsets offsets;
    check("jinsb backend resolves offsets",
          KREKernelBackendOffsets(KREKernelBackendCurrent(), &offsets));
    check("jinsb offsets kernelVaBits 42", offsets.kernelVaBits == 42);
    check("jinsb offsets allproc from krw_process_layout",
          offsets.allproc == kHostAllprocHead - kHostKernelSlide);
    check("jinsb offsets procPid/procRO/procROUcred",
          offsets.procPid == 0x60 && offsets.procRO == 0x18 &&
          offsets.procROUcred == 0x30);
    check("jinsb offsets calibrated names",
          offsets.procComm == 0x55c && offsets.procName == 0x56d &&
          offsets.procNameCount >= 1);
    check("jinsb offsets calibrated uid/gid or ucred fallback",
          (offsets.procUid == 0x28 && offsets.procGid == 0x2c) ||
          (offsets.procUid == 0 && offsets.procGid == 0));

    KREEngineRuntimeReset();
    KRESetWriteAccess(NO);
    KREH5GGClearResults();
    KRESetAttachedProcessInfo(501, @"Game", 501, 501, gFixture.targetProc);

    NSString *error = nil;
    NSData *data = nil;
    check("jinsb pm_read via adapter",
          KREPMRead(501, 0x100000100ULL, 8, &data, &error) &&
          data.length == 8);
    NSArray<NSDictionary<NSString *, id> *> *regions =
        KRERegions(501, &error);
    check("jinsb regions via adapter", regions.count == 2);

    NSArray<NSDictionary<NSString *, id> *> *game =
        KRESnapshotProcessesMatching(@"game", &error);
    check("jinsb snapshot via PID hash", game.count == 1 &&
          [game[0][@"pid"] intValue] == 501 &&
          [game[0][@"name"] isEqualToString:@"Game"]);
    if (game.count == 1) {
        check("jinsb snapshot uid/gid", [game[0][@"uid"] unsignedIntValue] == 501 &&
              [game[0][@"gid"] unsignedIntValue] == 501);
    }

    gFixture.disablePidHash = YES;
    NSArray<NSDictionary<NSString *, id> *> *fallback =
        KRESnapshotProcessesMatching(@"spring", &error);
    check("jinsb snapshot falls back to allproc when PID hash unavailable",
          fallback.count == 1 && [fallback[0][@"pid"] intValue] == 54);
    gFixture.disablePidHash = NO;

    KRESetWriteAccess(YES);
    NSData *writeData = [NSData dataWithBytes:"\x11\x22\x33\x44" length:4];
    check("jinsb pm_write via adapter",
          KREPMWrite(501, 0x100000380ULL, writeData, &error));
    KRESetWriteAccess(NO);

    NSDictionary *env = dispatchCall(@"engine_status", @{});
    NSDictionary *status = parseJSONText(envelopeText(env));
    checkString("jinsb dispatch engine_status backend", status[@"backend"],
                @"jinsb");
    check("jinsb dispatch engine_status offsetsReady",
          [status[@"offsetsReady"] boolValue] == YES);

    KREBackendJinsbResetLayout();
    check("jinsb layout cache resets",
          KREKernelBackendOffsets(KREKernelBackendCurrent(), &offsets) &&
          offsets.procPid == 0x60);
}
#endif

int main(void) {
    @autoreleasepool {
        fixture_init(&gFixture);
        KREKernelBackendSetCurrent(&gMockBackend);
        KREEngineRuntimeReset();
        KRESetWriteAccess(NO);

        test_pm_read_write_regions();
        test_process_snapshot();
        test_scanner_and_values();
        test_mcp_dispatch();
#ifdef KRE_JINSB_PORT
        test_jinsb_backend_adapter();
#else
        printf("SKIP jinsb adapter tests (KRE_JINSB_PORT not defined)\n");
#endif
        printf("engine_host_test: %s (%d failure(s))\n",
               gFailures == 0 ? "ALL PASS" : "FAILED", gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
