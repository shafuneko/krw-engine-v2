#import "engine_bridge.h"

#import "FloatingHUD.h"
#import "FloatingSystem.h"
#import "demo_target.h"
#import "engine_js.h"
#import "engine_log.h"
#import "engine_mem.h"
#import "engine_process.h"
#import "h5gg_engine.h"
#import "krw.h"
#import "krw_private.h"

#import <mach-o/loader.h>
#import <stdatomic.h>
#import <unistd.h>

static NSString *gKREExploitSummary = @"KRW is not initialized.";
static NSString *gKREExploitFailure = @"";
static KREExploitStage gKREExploitStage = KREExploitStageIdle;
static pid_t gKREAttachedPID = 0;
static NSString *gKREAttachedName = @"";
static uint32_t gKREAttachedUID = 0;
static uint32_t gKREAttachedGID = 0;
static uint64_t gKREAttachedKaddr = 0;

NSNotificationName const KREAttachDidChangeNotification =
    @"KREAttachDidChangeNotification";
NSNotificationName const KREExploitDidChangeNotification =
    @"KREExploitDidChangeNotification";

static _Atomic int gKREExploitOperation = 0;

static BOOL KRETryBeginExploitOperation(void) {
    int expected = 0;
    return atomic_compare_exchange_strong(&gKREExploitOperation, &expected, 1);
}

static void KREEndExploitOperation(void) {
    atomic_store(&gKREExploitOperation, 0);
}

BOOL KREExploitOperationBusy(void) {
    return atomic_load(&gKREExploitOperation) != 0;
}

static void KREPostExploitDidChange(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:KREExploitDidChangeNotification
                          object:nil];
    });
}

static NSObject *KREBridgeLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSObject new];
    });
    return lock;
}

NSString *KREEngineVersion(void) {
    return @"3.0.0";
}

void KRESetAttachedProcess(pid_t pid, NSString *name) {
    KRESetAttachedProcessInfo(pid, name, 0, 0, 0);
}

void KRESetAttachedProcessInfo(pid_t pid, NSString *name, uint32_t uid,
                               uint32_t gid, uint64_t kaddr) {
    @synchronized(KREBridgeLock()) {
        gKREAttachedPID = pid > 0 ? pid : 0;
        gKREAttachedName = pid > 0 ? ([name copy] ?: @"") : @"";
        gKREAttachedUID = pid > 0 ? uid : 0;
        gKREAttachedGID = pid > 0 ? gid : 0;
        gKREAttachedKaddr = pid > 0 ? kaddr : 0;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:KREAttachDidChangeNotification
                          object:nil];
    });
    if (pid > 0) {
        KRELogFormat(@"[attach] pid=%d name=%@ uid=%u gid=%u kaddr=0x%llx",
            pid, name ?: @"", uid, gid, kaddr);
    } else {
        KRELogWrite(@"[attach] target cleared");
    }
}

pid_t KREAttachedPID(void) {
    @synchronized(KREBridgeLock()) {
        return gKREAttachedPID;
    }
}

NSString *KREAttachedName(void) {
    @synchronized(KREBridgeLock()) {
        return gKREAttachedName ?: @"";
    }
}

uint32_t KREAttachedUID(void) {
    @synchronized(KREBridgeLock()) {
        return gKREAttachedUID;
    }
}

uint32_t KREAttachedGID(void) {
    @synchronized(KREBridgeLock()) {
        return gKREAttachedGID;
    }
}

uint64_t KREAttachedKaddr(void) {
    @synchronized(KREBridgeLock()) {
        return gKREAttachedKaddr;
    }
}

static void KRESetExploitSummary(NSString *summary) {
    @synchronized(KREBridgeLock()) {
        gKREExploitSummary = [summary copy] ?: @"";
    }
}

static void KRESetExploitFailure(NSString *failure) {
    @synchronized(KREBridgeLock()) {
        gKREExploitFailure = [failure copy] ?: @"";
    }
}

static void KRESetExploitStage(KREExploitStage stage) {
    @synchronized(KREBridgeLock()) {
        gKREExploitStage = stage;
    }
}

NSString *KREExploitSummary(void) {
    @synchronized(KREBridgeLock()) {
        return gKREExploitSummary;
    }
}

NSString *KREExploitFailureText(void) {
    @synchronized(KREBridgeLock()) {
        return gKREExploitFailure;
    }
}

KREExploitStage KREExploitStageNow(void) {
    @synchronized(KREBridgeLock()) {
        return gKREExploitStage;
    }
}

NSString *KREExploitStageName(KREExploitStage stage) {
    switch (stage) {
        case KREExploitStageKASLR: return @"KASLR";
        case KREExploitStageANE: return @"ANE";
        case KREExploitStageCarrier: return @"carrier";
        case KREExploitStageLayout: return @"layout";
        case KREExploitStageReady: return @"ready";
        case KREExploitStageIdle:
        default: return @"idle";
    }
}

NSString *KREKernelSlideText(void) {
    KRWInfo info = krw_info();
    return info.kernelSlide ? [NSString stringWithFormat:@"0x%llx",
        info.kernelSlide] : @"-";
}

NSString *KREKernelBaseText(void) {
    KRWInfo info = krw_info();
    return info.kernelBase ? [NSString stringWithFormat:@"0x%llx",
        info.kernelBase] : @"-";
}

NSString *KRECarrierText(void) {
    if (!krw_is_ready()) return @"-";
    if (krw_uses_socket_carrier()) return @"socket";
    return @"kernel R/W";
}

BOOL KREExploitReady(void) {
    return krw_is_ready() &&
        RCDemoCurrentTarget() != RCDemoTargetUnsupported &&
        RCDemoCurrentLayout() != NULL;
}

static KREExploitStage KREStageForLogLine(NSString *line,
                                          KREExploitStage current) {
    NSString *lower = line.lowercaseString;
    KREExploitStage detected = current;
    if ([lower containsString:@"carrier selected"]) {
        detected = KREExploitStageCarrier;
    } else if ([lower containsString:@"krw ready:"]) {
        detected = KREExploitStageCarrier;
    } else if ([lower containsString:@"ane transport"] ||
               [lower containsString:@"ane primitive"] ||
               [lower containsString:@"grabkernel"] ||
               [lower containsString:@"kernelcache"]) {
        if (current < KREExploitStageANE) detected = KREExploitStageANE;
    } else if ([lower containsString:@"kaslr"]) {
        if (current < KREExploitStageKASLR) detected = KREExploitStageKASLR;
    }
    return detected > current ? detected : current;
}

static void KREProgress(KREProgressBlock progress, KREExploitStage stage,
                        NSString *detail) {
    KRESetExploitStage(stage);
    if (progress) {
        progress((NSInteger)stage, detail ?: @"");
    }
}

static void KRELogCleanupResult(const char *context, int status,
                                KRELogBlock log) {
    if (status == KRWStatusOK) return;
    log([NSString stringWithFormat:@"%s cleanup failed: %@", context,
        krw_last_error()]);
}

static BOOL KRERunExploitBody(KRELogBlock log, KREProgressBlock progress) {
    if (!log) log = ^(NSString *line) {};
    NSString *device = KREDeviceSummary();
    KRELogWrite([NSString stringWithFormat:@"=== KRW Engine %@ ===", device]);
    KRELogWrite(@"Starting KASLR recovery + Terminus kernel exploit");
    KRESetExploitFailure(@"");
    KRESetWriteAccess(NO);
    KREH5GGClearResults();
    FloatingHUDClear();
    KREResetJSContext();

    if (KREExploitReady()) {
        log(@"KRW is already active; reusing the current session.");
        KREProgress(progress, KREExploitStageReady, @"Kernel R/W ready");
        return YES;
    }
    if (krw_is_ready()) {
        log(@"KRW primitive is active without a resolved layout; stopping it first.");
        int cleanup = krw_deinit();
        KRELogCleanupResult("pre-run", cleanup, log);
    }

    KREProgress(progress, KREExploitStageKASLR, @"Recovering KASLR slide…");
    __block KREExploitStage currentStage = KREExploitStageKASLR;
    int status = krw_init(^(NSString *line) {
        NSString *text = line ?: @"";
        log(text);
        KREExploitStage next = KREStageForLogLine(text, currentStage);
        if (next > currentStage) {
            currentStage = next;
            KREProgress(progress, next, text);
        }
    });
    if (status != KRWStatusOK) {
        NSString *message = krw_last_error();
        NSString *failure = [NSString stringWithFormat:
            @"Exploit initialization failed (status=%d): %@",
            status, message.length ? message : @"unknown error"];
        log(failure);
        KRESetExploitFailure(failure);
        int cleanup = krw_deinit();
        KRELogCleanupResult("failed init", cleanup, log);
        KRESetExploitSummary(
            @"KRW init failed. Reboot before retrying if this persists.");
        KRESetExploitStage(KREExploitStageIdle);
        return NO;
    }

    KRWInfo info = krw_info();
    BOOL socketCarrier = krw_uses_socket_carrier();
    log([NSString stringWithFormat:
        @"KRW ready: slide=0x%016llx base=0x%016llx carrier=%@",
        info.kernelSlide, info.kernelBase,
        socketCarrier ? @"socket" : @"model"]);
    if (currentStage < KREExploitStageCarrier) {
        currentStage = KREExploitStageCarrier;
        KREProgress(progress, KREExploitStageCarrier,
                    socketCarrier ? @"Socket carrier ready" : @"Kernel R/W carrier ready");
    }

    uint32_t magic = 0;
    if (krw_kreadbuf(info.kernelBase, &magic, sizeof(magic)) != KRWStatusOK ||
        magic != MH_MAGIC_64) {
        NSString *failure = [NSString stringWithFormat:
            @"Kernel Mach-O header check failed: magic=0x%x error=%@",
            magic, krw_last_error()];
        log(failure);
        KRESetExploitFailure(failure);
        int cleanup = krw_deinit();
        KRELogCleanupResult("header check", cleanup, log);
        KRESetExploitSummary(@"Kernel header verification failed.");
        KRESetExploitStage(KREExploitStageIdle);
        return NO;
    }

    KREProgress(progress, KREExploitStageLayout,
                @"Resolving live kernel layout…");
    NSString *layoutError = nil;
    if (!RCDemoResolveTarget(&layoutError)) {
        NSString *failure = [NSString stringWithFormat:
            @"Layout resolution failed: %@", layoutError ?: @"unknown error"];
        log(failure);
        KRESetExploitFailure(failure);
        int cleanup = krw_deinit();
        KRELogCleanupResult("layout resolution", cleanup, log);
        KRESetExploitSummary(@"Layout resolution failed; kernel state restored.");
        KRESetExploitStage(KREExploitStageIdle);
        return NO;
    }

    RCDemoTarget target = RCDemoCurrentTarget();
    const RCDemoLayout *layout = RCDemoCurrentLayout();
    NSString *targetName = target == RCDemoTargetDuo ? @"duo" : @"legacy";
    log([NSString stringWithFormat:
        @"layout resolved: target=%@ kernel_va_bits=%u proc_names=%u p_comm=0x%x p_name=0x%x p_uid=0x%x p_gid=0x%x remote_lock=0x%llx",
        targetName, layout->kernel_va_bits, layout->proc_name_count,
        layout->proc_comm_offset, layout->proc_name_offset,
        layout->proc_uid_offset, layout->proc_gid_offset,
        layout->tro_lock_return]);

    KRESetWriteAccess(NO);
    NSString *pmError = nil;
    BOOL pmPassed = KREPMSelfTest(&pmError);
    if (!pmPassed) {
        NSString *failure = [NSString stringWithFormat:
            @"Process-memory self-test failed: %@",
            pmError ?: @"unknown error"];
        log(failure);
        KRESetExploitFailure(failure);
        int cleanup = krw_deinit();
        KRELogCleanupResult("pm self-test", cleanup, log);
        KRESetExploitSummary(
            @"Process-memory self-test failed; kernel state restored.");
        KRESetExploitStage(KREExploitStageIdle);
        return NO;
    }
    log(@"pm self-test PASS (own process read via page tables + aperture; writes skipped in read-only mode)");

    KRESetExploitSummary([NSString stringWithFormat:
        @"KRW ready | slide=0x%llx base=0x%llx | layout=%@ va=%u | carrier=%@ | read-only | pm=PASS",
        info.kernelSlide, info.kernelBase, targetName, layout->kernel_va_bits,
        socketCarrier ? @"socket" : @"model"]);
    KREProgress(progress, KREExploitStageReady, @"Kernel R/W ready");
    log(@"Exploit flow complete. Memory writes stay disabled until explicitly enabled.");
    return YES;
}

BOOL KRERunExploit(KRELogBlock log, KREProgressBlock progress) {
    if (!KRETryBeginExploitOperation()) {
        if (log) log(@"Another exploit operation is already in progress.");
        return NO;
    }
    BOOL ok = KRERunExploitBody(log, progress);
    KREEndExploitOperation();
    KREPostExploitDidChange();
    return ok;
}

static BOOL KREStopExploitBody(KRELogBlock log) {
    if (!log) log = ^(NSString *line) {};
    KRESetExploitFailure(@"");
    KRESetWriteAccess(NO);
    KREH5GGClearResults();
    KREResetJSContext();
    if (FloatingSystemIsReady()) {
        FloatingSystemStop();
    }
    FloatingHUDClear();
    KRESetAttachedProcess(0, nil);
    if (!krw_is_ready()) {
        // A failed initialization can still leave cleanup pending inside KRW.
        int cleanup = krw_deinit();
        KRESetExploitStage(KREExploitStageIdle);
        if (cleanup != KRWStatusOK) {
            NSString *message = [NSString stringWithFormat:@"KRW cleanup failed: %@",
                krw_last_error()];
            log(message);
            KRESetExploitSummary(message);
            KRESetExploitFailure(message);
            return NO;
        }
        KRESetExploitSummary(@"KRW is not initialized.");
        log(@"KRW is not active; nothing to stop.");
        return YES;
    }
    log(@"Stopping KRW and restoring kernel state...");
    int status = krw_deinit();
    KRESetExploitStage(KREExploitStageIdle);
    if (status != KRWStatusOK) {
        NSString *message = [NSString stringWithFormat:@"KRW cleanup failed: %@",
            krw_last_error()];
        log(message);
        KRESetExploitSummary(message);
        KRESetExploitFailure(message);
        return NO;
    }
    KRESetExploitSummary(@"KRW stopped; kernel state restored.");
    log(@"KRW stopped; kernel state restored and write gate closed.");
    return YES;
}

BOOL KREStopExploit(KRELogBlock log) {
    if (!KRETryBeginExploitOperation()) {
        if (log) log(@"Another exploit operation is already in progress.");
        return NO;
    }
    BOOL ok = KREStopExploitBody(log);
    KREEndExploitOperation();
    KREPostExploitDidChange();
    return ok;
}

NSArray<NSDictionary<NSString *, id> *> *
KREListProcesses(NSString **error) {
    return KREListProcessesMatching(nil, error);
}

NSArray<NSDictionary<NSString *, id> *> *
KREListProcessesMatching(NSString *search, NSString **error) {
    if (!KREExploitReady()) {
        if (error) *error = @"KRW is not ready; run the exploit first";
        return nil;
    }
    NSArray<NSDictionary<NSString *, id> *> *list =
        KRESnapshotProcessesMatching(search, error);
    if (list) {
        KRELogFormat(@"[process] listed %lu processes via %@",
            (unsigned long)list.count, KREProcessSnapshotSource());
    } else if (error && *error) {
        KRELogFormat(@"[process] list failed: %@", *error);
    }
    return list;
}

BOOL KREReadMemory(pid_t pid, uint64_t address, size_t length, NSData **output,
                   NSString **error) {
    if (!KREExploitReady()) {
        if (error) *error = @"KRW is not ready; run the exploit first";
        return NO;
    }
    return KREPMRead(pid, address, length, output, error);
}

BOOL KREWriteMemory(pid_t pid, uint64_t address, NSData *data,
                    NSString **error) {
    if (!KREExploitReady()) {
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
    if (!KREExploitReady()) {
        if (error) *error = @"KRW is not ready; run the exploit first";
        return nil;
    }
    NSArray<NSDictionary<NSString *, id> *> *regions =
        KRERegions(pid, error);
    if (regions) {
        KRELogFormat(@"[regions] pid=%d listed %lu vm_map regions",
            pid, (unsigned long)regions.count);
    } else if (error && *error) {
        KRELogFormat(@"[regions] pid=%d failed: %@", pid, *error);
    }
    return regions;
}

NSString *KREHexDump(NSData *data, uint64_t baseAddress) {
    if (!data) return @"";
    NSMutableString *output = [NSMutableString string];
    const uint8_t *bytes = data.bytes;
    for (NSUInteger offset = 0; offset < data.length; offset += 16) {
        NSUInteger count = MIN((NSUInteger)16, data.length - offset);
        [output appendFormat:@"%016llx  ", baseAddress + offset];
        for (NSUInteger i = 0; i < 16; ++i) {
            if (i < count) {
                [output appendFormat:@"%02x ", bytes[offset + i]];
            } else {
                [output appendString:@"   "];
            }
            if (i == 7) [output appendString:@" "];
        }
        [output appendString:@" |"];
        for (NSUInteger i = 0; i < count; ++i) {
            uint8_t c = bytes[offset + i];
            [output appendFormat:@"%c",
                (c >= 0x20 && c <= 0x7e) ? (char)c : '.'];
        }
        [output appendString:@"|\n"];
    }
    return output;
}

BOOL KREParseHexUInt64(NSString *text, uint64_t *value) {
    if (!text || !value) return NO;
    NSString *trimmed = [[text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if ([trimmed hasPrefix:@"0x"]) trimmed = [trimmed substringFromIndex:2];
    if (trimmed.length == 0 || trimmed.length > 16) return NO;
    uint64_t result = 0;
    for (NSUInteger i = 0; i < trimmed.length; ++i) {
        unichar c = [trimmed characterAtIndex:i];
        unsigned nibble = 0;
        if (c >= '0' && c <= '9') nibble = (unsigned)(c - '0');
        else if (c >= 'a' && c <= 'f') nibble = (unsigned)(c - 'a' + 10);
        else return NO;
        result = (result << 4) | nibble;
    }
    *value = result;
    return YES;
}

static BOOL KREHexNibble(unichar c, unsigned *nibble) {
    if (c >= '0' && c <= '9') {
        *nibble = (unsigned)(c - '0');
        return YES;
    }
    if (c >= 'a' && c <= 'f') {
        *nibble = (unsigned)(c - 'a' + 10);
        return YES;
    }
    if (c >= 'A' && c <= 'F') {
        *nibble = (unsigned)(c - 'A' + 10);
        return YES;
    }
    return NO;
}

NSData *KREParseHexBytes(NSString *text) {
    if (!text) return nil;
    NSString *stripped = [text stringByReplacingOccurrencesOfString:@"0x"
                                                         withString:@""];
    stripped = [stripped stringByReplacingOccurrencesOfString:@"0X"
                                                   withString:@""];
    NSCharacterSet *separators = [NSCharacterSet
        characterSetWithCharactersInString:@" \t\r\n,"];
    NSArray<NSString *> *tokens =
        [stripped componentsSeparatedByCharactersInSet:separators];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *token in tokens) {
        if (token.length) [parts addObject:token];
    }
    if (parts.count == 0) return nil;

    NSMutableData *data = [NSMutableData data];
    if (parts.count == 1 && parts[0].length > 2) {
        NSString *token = parts[0];
        if ((token.length % 2) != 0) return nil;
        for (NSUInteger i = 0; i < token.length; i += 2) {
            unsigned high = 0, low = 0;
            if (!KREHexNibble([token characterAtIndex:i], &high) ||
                !KREHexNibble([token characterAtIndex:i + 1], &low)) {
                return nil;
            }
            uint8_t byte = (uint8_t)((high << 4) | low);
            [data appendBytes:&byte length:1];
        }
        return data.length ? data : nil;
    }
    for (NSString *token in parts) {
        if (token.length != 2) return nil;
        unsigned high = 0, low = 0;
        if (!KREHexNibble([token characterAtIndex:0], &high) ||
            !KREHexNibble([token characterAtIndex:1], &low)) {
            return nil;
        }
        uint8_t byte = (uint8_t)((high << 4) | low);
        [data appendBytes:&byte length:1];
    }
    return data.length ? data : nil;
}
