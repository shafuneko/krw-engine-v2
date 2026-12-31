#import "kre_engine_runtime.h"

#import "engine_log.h"
#import "kre_kernel_backend.h"

static NSObject *KREEngineRuntimeLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSObject new];
    });
    return lock;
}

static KREEngineReadyProvider gKREReadyProvider = NULL;
static void *gKREReadyContext = NULL;
static KREEngineStatusExtrasProvider gKREStatusExtrasProvider = NULL;
static void *gKREStatusExtrasContext = NULL;
static NSString *gKREEngineVersion = @"3.0.0";

static pid_t gKREAttachedPID = 0;
static NSString *gKREAttachedName = @"";
static uint32_t gKREAttachedUID = 0;
static uint32_t gKREAttachedGID = 0;
static uint64_t gKREAttachedKaddr = 0;

NSNotificationName const KREAttachDidChangeNotification =
    @"KREAttachDidChangeNotification";

void KREEngineRuntimeSetReadyProvider(KREEngineReadyProvider provider,
                                      void *context) {
    @synchronized(KREEngineRuntimeLock()) {
        gKREReadyProvider = provider;
        gKREReadyContext = context;
    }
}

BOOL KREEngineReady(void) {
    KREEngineReadyProvider provider = NULL;
    void *context = NULL;
    @synchronized(KREEngineRuntimeLock()) {
        provider = gKREReadyProvider;
        context = gKREReadyContext;
    }
    if (provider) return provider(context) ? YES : NO;
    return KREKernelBackendReady(KREKernelBackendCurrent());
}

void KREEngineRuntimeSetStatusExtrasProvider(
    KREEngineStatusExtrasProvider provider, void *context) {
    @synchronized(KREEngineRuntimeLock()) {
        gKREStatusExtrasProvider = provider;
        gKREStatusExtrasContext = context;
    }
}

NSDictionary<NSString *, id> *KREEngineStatusExtras(void) {
    KREEngineStatusExtrasProvider provider = NULL;
    void *context = NULL;
    @synchronized(KREEngineRuntimeLock()) {
        provider = gKREStatusExtrasProvider;
        context = gKREStatusExtrasContext;
    }
    if (!provider) return nil;
    NSDictionary<NSString *, id> *extras = provider(context);
    return [extras isKindOfClass:NSDictionary.class] ? extras : nil;
}

void KREEngineRuntimeSetVersion(NSString *version) {
    @synchronized(KREEngineRuntimeLock()) {
        gKREEngineVersion = [version copy] ?: @"3.0.0";
    }
}

NSString *KREEngineVersion(void) {
    @synchronized(KREEngineRuntimeLock()) {
        return gKREEngineVersion ?: @"3.0.0";
    }
}

void KREEngineRuntimeReset(void) {
    @synchronized(KREEngineRuntimeLock()) {
        gKREReadyProvider = NULL;
        gKREReadyContext = NULL;
        gKREStatusExtrasProvider = NULL;
        gKREStatusExtrasContext = NULL;
        gKREEngineVersion = @"3.0.0";
        gKREAttachedPID = 0;
        gKREAttachedName = @"";
        gKREAttachedUID = 0;
        gKREAttachedGID = 0;
        gKREAttachedKaddr = 0;
    }
}

void KRESetAttachedProcess(pid_t pid, NSString *name) {
    KRESetAttachedProcessInfo(pid, name, 0, 0, 0);
}

void KRESetAttachedProcessInfo(pid_t pid, NSString *name, uint32_t uid,
                               uint32_t gid, uint64_t kaddr) {
    @synchronized(KREEngineRuntimeLock()) {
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
    @synchronized(KREEngineRuntimeLock()) {
        return gKREAttachedPID;
    }
}

NSString *KREAttachedName(void) {
    @synchronized(KREEngineRuntimeLock()) {
        return gKREAttachedName ?: @"";
    }
}

uint32_t KREAttachedUID(void) {
    @synchronized(KREEngineRuntimeLock()) {
        return gKREAttachedUID;
    }
}

uint32_t KREAttachedGID(void) {
    @synchronized(KREEngineRuntimeLock()) {
        return gKREAttachedGID;
    }
}

uint64_t KREAttachedKaddr(void) {
    @synchronized(KREEngineRuntimeLock()) {
        return gKREAttachedKaddr;
    }
}
