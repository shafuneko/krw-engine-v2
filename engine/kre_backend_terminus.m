#import "kre_backend_terminus.h"

#import "demo_target.h"
#import "krw.h"
#import "krw_private.h"

#import <string.h>

static const uint64_t kKRETerminusProcROUcredOffset = 0x30;

static BOOL KRETerminusReady(void *context) {
    (void)context;
    return krw_is_ready() ? YES : NO;
}

static BOOL KRETerminusExploitReady(void *context) {
    (void)context;
    return (krw_is_ready() &&
            RCDemoCurrentTarget() != RCDemoTargetUnsupported &&
            RCDemoCurrentLayout() != NULL) ? YES : NO;
}

static int KRETerminusRead(void *context, uint64_t address, void *output,
                           size_t size) {
    (void)context;
    return krw_kreadbuf(address, output, size) == KRWStatusOK ? 0 : -1;
}

static int KRETerminusWrite(void *context, uint64_t address, const void *input,
                            size_t size) {
    (void)context;
    return krw_kwritebuf(address, input, size) == KRWStatusOK ? 0 : -1;
}

static uint64_t KRETerminusKernelBase(void *context) {
    (void)context;
    KRWInfo info = krw_info();
    return info.kernelBase;
}

static uint64_t KRETerminusKernelSlide(void *context) {
    (void)context;
    KRWInfo info = krw_info();
    return info.kernelSlide;
}

static NSString *KRETerminusLastError(void *context) {
    (void)context;
    return krw_last_error() ?: @"";
}

static BOOL KRETerminusGetOffsets(void *context, KREKernelOffsets *offsets) {
    (void)context;
    if (!offsets) return NO;
    const RCDemoLayout *layout = RCDemoCurrentLayout();
    if (!layout || RCDemoCurrentTarget() == RCDemoTargetUnsupported) return NO;
    KREKernelOffsets resolved = KREKernelOffsetsDefault24B156(
        layout->kernel_va_bits);
    resolved.kernelVaBits = layout->kernel_va_bits;
    resolved.allproc = 0;
    resolved.procListNext = layout->proc_list_next;
    resolved.procPid = layout->proc_pid;
    resolved.procPidHashLink = layout->proc_pid_hash_link;
    resolved.procRO = layout->proc_ro;
    resolved.procROTask = layout->proc_ro_task;
    resolved.procROUcred = (uint32_t)kKRETerminusProcROUcredOffset;
    resolved.procComm = layout->proc_comm_offset;
    resolved.procName = layout->proc_name_offset;
    resolved.procNameCount = layout->proc_name_count > 4 ?
        4 : layout->proc_name_count;
    for (uint32_t index = 0; index < 4; ++index) {
        resolved.procNameOffsets[index] = layout->proc_name[index];
    }
    resolved.procUid = layout->proc_uid_offset;
    resolved.procGid = layout->proc_gid_offset;
    *offsets = resolved;
    return YES;
}

static BOOL KRETerminusPIDHashDescriptor(void *context, uint64_t *address) {
    (void)context;
    if (!address) return NO;
    return krw_pid_hash_descriptor(address) == KRWStatusOK;
}

static BOOL KRETerminusApertureGlobals(void *context,
                                       uint64_t *countPointerAddress,
                                       uint64_t *tablePointerAddress) {
    (void)context;
    if (!countPointerAddress || !tablePointerAddress) return NO;
    return krw_physical_aperture_globals(countPointerAddress,
                                         tablePointerAddress) == KRWStatusOK;
}

static BOOL KRETerminusResolveProc(void *context, pid_t pid, uint64_t *proc,
                                   NSString **error) {
    (void)context;
    return RCDemoResolveProcByPID(pid, proc, error);
}

static NSString *KRETerminusCarrierName(void *context) {
    (void)context;
    if (!krw_is_ready()) return @"-";
    return krw_uses_socket_carrier() ? @"socket" : @"kernel R/W";
}

static const KREKernelBackendOps gKRETerminusOps = {
    .name = "terminus",
    .isReady = KRETerminusReady,
    .kread = KRETerminusRead,
    .kwrite = KRETerminusWrite,
    .kernelBase = KRETerminusKernelBase,
    .kernelSlide = KRETerminusKernelSlide,
    .lastError = KRETerminusLastError,
    .getOffsets = KRETerminusGetOffsets,
    .pidHashDescriptor = KRETerminusPIDHashDescriptor,
    .physicalApertureGlobals = KRETerminusApertureGlobals,
    .mapPhysical = NULL,
    .resolveProc = KRETerminusResolveProc,
    .carrierName = KRETerminusCarrierName,
};

static KREKernelBackend gKRETerminusBackend = {
    .ops = &gKRETerminusOps,
    .context = NULL,
};

KREKernelBackend *KREBackendTerminusShared(void) {
    return &gKRETerminusBackend;
}

void KREBackendTerminusInstall(void) {
    KREKernelBackendSetCurrent(&gKRETerminusBackend);
}

BOOL KREBackendTerminusExploitReady(void) {
    return KRETerminusExploitReady(NULL);
}

__attribute__((constructor)) static void KREBackendTerminusAutoInstall(void) {
    KREBackendTerminusInstall();
}
