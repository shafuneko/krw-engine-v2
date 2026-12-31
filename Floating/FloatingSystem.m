#import "FloatingSystem.h"

#import "FloatingHUD.h"
#import "engine_log.h"

static NSLock *KREFloatingLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSLock new];
        lock.name = @"KRWEngine.floating";
    });
    return lock;
}

static NSUInteger gKREFloatingCalls = 0;
static NSUInteger gKREFloatingHUDCalls = 0;
static BOOL gKREFloatingStarted = NO;
static NSString *gKREFloatingLastError = @"";

static NSString *KREFloatingStubError(void) {
    return @"Floating System backend is not installed in this build (stub only; "
            "jinsb Inject/Pump/Hook/Bridge/RLTweak integration pending)";
}

static BOOL KREFloatingFail(NSString *operation, NSString * _Nullable * _Nullable error) {
    NSString *message = [NSString stringWithFormat:@"%@: %@",
        operation ?: @"operation", KREFloatingStubError()];
    [KREFloatingLock() lock];
    gKREFloatingCalls += 1;
    gKREFloatingLastError = [message copy];
    [KREFloatingLock() unlock];
    if (error) *error = message;
    KRELogFormat(@"[floating] %@", message);
    return NO;
}

BOOL FloatingSystemStart(NSString * _Nullable * _Nullable error) {
    NSString *message = [NSString stringWithFormat:@"start requested: %@",
        KREFloatingStubError()];
    [KREFloatingLock() lock];
    gKREFloatingCalls += 1;
    gKREFloatingStarted = NO;
    gKREFloatingLastError = [message copy];
    [KREFloatingLock() unlock];
    if (error) *error = message;
    KRELogFormat(@"[floating] %@", message);
    return NO;
}

void FloatingSystemStop(void) {
    [KREFloatingLock() lock];
    BOOL wasStarted = gKREFloatingStarted;
    gKREFloatingStarted = NO;
    gKREFloatingCalls += 1;
    [KREFloatingLock() unlock];
    FloatingHUDClear();
    if (wasStarted) {
        KRELogWrite(@"[floating] stopped");
    } else {
        KRELogWrite(@"[floating] stop requested (backend not installed; nothing to stop)");
    }
}

BOOL FloatingSystemIsReady(void) {
    return NO;
}

NSString *FloatingSystemStatusText(void) {
    return @"Not installed (stub)";
}

NSDictionary<NSString *, id> *FloatingSystemStatus(void) {
    [KREFloatingLock() lock];
    NSUInteger calls = gKREFloatingCalls;
    BOOL started = gKREFloatingStarted;
    NSString *lastError = gKREFloatingLastError ?: @"";
    [KREFloatingLock() unlock];
    return @{
        @"available": @NO,
        @"ready": @NO,
        @"backend": @"stub",
        @"state": @"not-installed",
        @"started": @(started),
        @"calls": @(calls),
        @"pending": @"Worker J jinsb Inject/Pump/Hook/Bridge/RLTweak validation",
        @"lastError": lastError,
        @"components": @{
            @"inject": @NO,
            @"pump": @NO,
            @"hook": @NO,
            @"bridge": @NO,
            @"rltweak": @NO,
            @"overlay": @NO,
            @"hud": @NO,
        },
        @"hud": FloatingHUDStatus(),
    };
}

BOOL OverlayShow(NSString * _Nullable identifier,
                 NSString * _Nullable jsonConfig,
                 NSString * _Nullable * _Nullable error) {
    NSString *name = identifier.length ? identifier : @"main";
    (void)jsonConfig;
    return KREFloatingFail([NSString stringWithFormat:@"OverlayShow(%@)", name], error);
}

BOOL OverlayHide(NSString * _Nullable identifier,
                 NSString * _Nullable * _Nullable error) {
    NSString *name = identifier.length ? identifier : @"main";
    return KREFloatingFail([NSString stringWithFormat:@"OverlayHide(%@)", name], error);
}

BOOL OverlayUpdate(NSString * _Nullable identifier,
                   NSString * _Nullable jsonPayload,
                   NSString * _Nullable * _Nullable error) {
    NSString *name = identifier.length ? identifier : @"main";
    (void)jsonPayload;
    return KREFloatingFail([NSString stringWithFormat:@"OverlayUpdate(%@)", name], error);
}

BOOL HUDSetData(NSString * _Nullable jsonPayload,
                NSString * _Nullable * _Nullable error) {
    NSString *message = [NSString stringWithFormat:@"HUDSetData: %@",
        KREFloatingStubError()];
    [KREFloatingLock() lock];
    gKREFloatingCalls += 1;
    gKREFloatingHUDCalls += 1;
    NSUInteger count = gKREFloatingHUDCalls;
    gKREFloatingLastError = [message copy];
    [KREFloatingLock() unlock];
    if (error) *error = message;
    // JS render loops call hud.commit() every frame; keep the log bounded.
    if (count == 1 || (count % 512) == 0) {
        KRELogFormat(@"[floating] HUDSetData payload=%lu bytes (call #%lu; %@)",
            (unsigned long)(jsonPayload.length ?: 0), (unsigned long)count,
            KREFloatingStubError());
    }
    return NO;
}
